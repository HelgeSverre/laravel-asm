// framework/src/Database/SQLite/Pager.s
//
// The pager: the database file, its locks, the transaction's page cache and the rollback journal.
// It speaks SQLite's own protocol (lockingv3.html), so the sqlite3 CLI can share the file:
//
//   read   SHARED (a read lock on PENDING while taking the SHARED range), roll back a hot journal
//   write  then RESERVED; copy the original pages to <db>-journal and fsync it; then PENDING and
//          the SHARED range for EXCLUSIVE; write the pages, fsync, delete the journal (the commit)
//
// Locks are fcntl(F_SETLK) byte ranges on the lock-byte page, as in os_unix.c. Nobody waits while
// holding SHARED: a busy lock drops everything, sleeps a millisecond and tries again, for five
// seconds, and then it is "database is locked".
//
// Between transactions a worker keeps two things, as pager.c does: the file descriptor, and the
// pages it has read. The descriptor is reopened when the path names another file (deleted, or
// replaced). The pages are kept while bytes 24..40 of the header (the file change counter, the
// page count and the freelist) are what they were when the pages were read: every writer bumps
// the counter, so a match means the file has not changed since.
//
// A transaction's changes stay in the page cache until it commits; nothing reaches the file
// before then, so other processes go on reading the last committed state. Inside an explicit
// transaction (Txn.s) every statement, and every SAVEPOINT, opens a savepoint here: the first
// change to a page after the innermost savepoint opened saves the page as it was, in the
// sub-journal, as pager.c's statement journal does. Rolling back to a savepoint copies its pages
// back, newest record first, so the oldest copy of each page is the one that stays.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set SQ_PATH_MAX, 4096
        .set SQ_CACHE_MAX, 2048                 // pages one transaction may touch
        .set SQ_CACHE_BYTES, 0x1000000          // 16 MiB of page buffers (pages and their originals)
        .set SQ_KEEP_MAX, 256                   // pages kept from one transaction to the next
        .set SQ_KEEP_BYTES, 0x200000            // and the bytes they may take
        .set SQ_SECTOR, 4096                    // the journal's sector size, as this sqlite3 build assumes
        .set SQ_WRITER_VERSION, 3045003         // header offset 96: the format we were checked against
        .set SJ_MAX, 8192                       // sub-journal records one transaction may hold

        .bss
        .balign 16
        .global sq_fd, sq_pgsz, sq_usable, sq_npages, sq_orig_npages, sq_path, sq_pathlen, sq_epoch
        .global sq_lock, sq_txn
sq_fd:          .skip 8
sq_epoch:       .skip 8                 // counts opens: a schema read from another file is stale
sq_isopen:      .skip 8
sq_dev:         .skip 8                 // st_dev and st_ino of the open file
sq_ino:         .skip 8
sq_lock:        .skip 8                 // LOCK_*
sq_txn:         .skip 8                 // 0 none, 1 read, 2 write
sq_jstate:      .skip 8                 // 0 no journal, 1 journal written, 2 database being written
sq_pgsz:        .skip 8
sq_usable:      .skip 8                 // page size less the reserved bytes
sq_npages:      .skip 8
sq_orig_npages: .skip 8                 // the size when the transaction began: the journal's mxPg
sq_cvalid:      .skip 8                 // 1: the cached pages are the file as of sq_cvers
sq_cpgsz:       .skip 8                 // and of this page size
sq_cvers:       .skip 16                // header bytes 24..40 when the cached pages were read
sq_deadline:    .skip 8
sq_crash:       .skip 8                 // DB_TEST_CRASH=1: die after the first database page
sq_pathlen:     .skip 8
sq_path:        .skip SQ_PATH_MAX + 16
sq_jpath:       .skip SQ_PATH_MAX + 32
sq_dirpath:     .skip SQ_PATH_MAX + 16
sq_msg:         .skip SQ_PATH_MAX + 256
        .global sq_hdr
sq_hdr:         .skip 128               // the first 100 bytes of the file
sq_flock:       .skip 32                // struct flock
sq_stat:        .skip 128
sq_u32:         .skip 16
sq_nc:          .skip 8
sq_c_pgno:      .skip 8 * SQ_CACHE_MAX
sq_c_buf:       .skip 8 * SQ_CACHE_MAX
sq_c_orig:      .skip 8 * SQ_CACHE_MAX  // the page as it was, for the journal (0: not journaled)
sq_c_dirty:     .skip 8 * SQ_CACHE_MAX
sq_c_sprec:     .skip 8 * SQ_CACHE_MAX  // 1 + the sub-journal record that last saved the page
sq_region_used: .skip 8
        .global sq_sj_on, sq_sj_floor, sq_sj_npages, sq_sj_n
sq_sj_on:       .skip 8                 // a savepoint is open: pages are saved before they change
sq_sj_floor:    .skip 8                 // the innermost savepoint's first record
sq_sj_npages:   .skip 8                 // and the page count it opened at: later pages need no copy
sq_sj_n:        .skip 8                 // records
sq_sj_nfree:    .skip 8
sq_sj_pgno:     .skip 8 * SJ_MAX
sq_sj_slot:     .skip 8 * SJ_MAX
sq_sj_buf:      .skip 8 * SJ_MAX
sq_sj_own:      .skip 8 * SJ_MAX        // 1: the buffer is the record's; 0: it is the page's original
sq_sj_free:     .skip 8 * SJ_MAX        // record buffers to use again
        .balign 16
sq_region:      .skip SQ_CACHE_BYTES
        .balign 16
sq_jbuf:        .skip SQ_MAXPAGE + 64   // one journal record, or the journal header

        .section .rodata
        .global sq_magic
sq_magic:       .ascii "SQLite format 3\0"
sq_jmagic:      .byte 0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7

        .text

// ---------------------------------------------------------------------------------------------
// Errors. Laravel would wrap these in a QueryException; we wrap them in udf #500.
// ---------------------------------------------------------------------------------------------

// sq_fail(x0 message, x1 len): abort 500. The exception handler drops the locks. During a
// statement the message names the SQL, as Laravel's QueryException does.
fn sq_fail
        la      x9, ex_sql
        ldr     x9, [x9]
        cbz     x9, 1f
        bl      ex_decorate
1:      la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

fn sq_corrupt
        sq_error "SQLSTATE[HY000]: General error: 11 database disk image is malformed"

fn sq_notadb
        sq_error "SQLSTATE[HY000]: General error: 26 file is not a database"

fn sq_locked
        sq_error "SQLSTATE[HY000]: General error: 5 database is locked"

fn sq_ioerr
        sq_error "SQLSTATE[HY000]: General error: 10 disk I/O error"

// sq_append(x0 dst, x1 src, x2 n) -> x0 = dst + n
fn sq_append
        save    x19, x20
        add     x19, x0, x2
        bl      memcpy
        mov     x0, x19
        restore x19, x20
        ret_fn

// sq_missing(): Illuminate\Database\SQLiteDatabaseDoesNotExistException
fn sq_missing
        la      x0, sq_msg
        lit     x1, x2, "Database file at path ["
        bl      sq_append
        la      x1, sq_path
        la      x9, sq_pathlen
        ldr     x2, [x9]
        bl      sq_append
        lit     x1, x2, "] does not exist. Ensure this is an absolute path to the database."
        bl      sq_append
        la      x1, sq_msg
        sub     x1, x0, x1
        la      x0, sq_msg
        bl      sq_fail

// ---------------------------------------------------------------------------------------------
// Configuration: config('database.connections.sqlite.database')
// ---------------------------------------------------------------------------------------------

// sq_config(): DB_DATABASE (default storage/database/database.sqlite), its -journal and directory
fn sq_config
        save    x19, x20
        la      x9, sq_pathlen
        ldr     x9, [x9]
        cbnz    x9, 9f
        lit     x0, x1, "DB_DATABASE"
        bl      env
        cbz     x1, 1f
        cmp     x1, #SQ_PATH_MAX - 16
        b.lo    2f
1:      lit     x0, x1, "storage/database/database.sqlite"
2:      mov     x19, x0
        mov     x20, x1
        la      x0, sq_path
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        strb    wzr, [x0]
        la      x0, sq_jpath
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        lit     x1, x2, "-journal\0"
        bl      sq_append
        la      x0, sq_dirpath          // the directory, for fsync after the journal is created
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        mov     x9, x20
3:      cbz     x9, 4f
        sub     x9, x9, #1
        la      x10, sq_dirpath
        ldrb    w11, [x10, x9]
        cmp     w11, #'/'
        b.ne    3b
        cbnz    x9, 5f                  // "/x" lives in "/"
        mov     x9, #1
        b       5f
4:      la      x10, sq_dirpath         // no slash: the working directory
        mov     w11, #'.'
        strb    w11, [x10]
        mov     x9, #1
5:      la      x10, sq_dirpath
        strb    wzr, [x10, x9]
        la      x9, sq_pathlen
        str     x20, [x9]
        lit     x0, x1, "DB_TEST_CRASH"
        lit     x2, x3, "1"
        bl      env_is
        la      x9, sq_crash
        str     x0, [x9]
9:      restore x19, x20
        ret_fn

// sq_db_exists() -> x0 = 1 if the database file exists
fn sq_db_exists
        bl      sq_config
        mov     x0, #AT_FDCWD
        la      x1, sq_path
        mov     x2, #0                  // F_OK
        mov     x3, #0
        syscall SYS_faccessat
        mvn     x0, x0
        lsr     x0, x0, #63             // 1 when the result was not negative
        ret_fn

// ---------------------------------------------------------------------------------------------
// Locks
// ---------------------------------------------------------------------------------------------

// sq_fcntl(x0 cmd, x1 type, x2 start, x3 len) -> x0 = 0, or -errno
fn sq_fcntl
        la      x9, sq_flock
        strh    w1, [x9]                // l_type
        strh    wzr, [x9, #2]           // l_whence = SEEK_SET
        str     wzr, [x9, #4]
        stp     x2, x3, [x9, #8]        // l_start, l_len
        str     xzr, [x9, #24]          // l_pid
        mov     x1, x0
        la      x0, sq_fd
        ldr     x0, [x0]
        mov     x2, x9
        syscall SYS_fcntl
        ret_fn

// sq_lock_shared() -> x0 = 0, or 1 if a writer holds PENDING (and then nothing is held)
fn sq_lock_shared
        save    x19, x20
        mov     x0, #F_SETLK
        mov     x1, #F_RDLCK
        mov     x2, #SQ_PENDING
        mov     x3, #1
        bl      sq_fcntl
        tbnz    x0, #63, 8f
        mov     x0, #F_SETLK
        mov     x1, #F_RDLCK
        ldr     x2, =SQ_SHARED_FIRST
        mov     x3, #SQ_SHARED_SIZE
        bl      sq_fcntl
        mov     x19, x0
        mov     x0, #F_SETLK            // PENDING was only a turnstile
        mov     x1, #F_UNLCK
        mov     x2, #SQ_PENDING
        mov     x3, #1
        bl      sq_fcntl
        tbnz    x19, #63, 8f
        mov     x9, #LOCK_SHARED
        la      x10, sq_lock
        str     x9, [x10]
        mov     x0, #0
        b       9f
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// sq_lock_reserved() -> x0 = 0, or 1 if another writer holds RESERVED
fn sq_lock_reserved
        mov     x0, #F_SETLK
        mov     x1, #F_WRLCK
        ldr     x2, =SQ_RESERVED
        mov     x3, #1
        bl      sq_fcntl
        tbnz    x0, #63, 8f
        mov     x9, #LOCK_RESERVED
        la      x10, sq_lock
        str     x9, [x10]
        mov     x0, #0
        ret_fn
8:      mov     x0, #1
        ret_fn

// sq_lock_exclusive() -> x0 = 0, or 1 on timeout. PENDING first, so no new reader gets in, then
// the whole SHARED range once the readers already inside have finished.
fn sq_lock_exclusive
1:      mov     x0, #F_SETLK
        mov     x1, #F_WRLCK
        mov     x2, #SQ_PENDING
        mov     x3, #1
        bl      sq_fcntl
        tbz     x0, #63, 2f
        bl      sq_busy_wait
        cbnz    x0, 1b
        b       8f
2:      mov     x0, #F_SETLK
        mov     x1, #F_WRLCK
        ldr     x2, =SQ_SHARED_FIRST
        mov     x3, #SQ_SHARED_SIZE
        bl      sq_fcntl
        tbz     x0, #63, 3f
        bl      sq_busy_wait
        cbnz    x0, 2b
        b       8f
3:      mov     x9, #LOCK_EXCLUSIVE
        la      x10, sq_lock
        str     x9, [x10]
        mov     x0, #0
        ret_fn
8:      mov     x0, #1
        ret_fn

// sq_lock_downgrade(): EXCLUSIVE back to SHARED
fn sq_lock_downgrade
        mov     x0, #F_SETLK
        mov     x1, #F_RDLCK
        ldr     x2, =SQ_SHARED_FIRST
        mov     x3, #SQ_SHARED_SIZE
        bl      sq_fcntl
        mov     x0, #F_SETLK
        mov     x1, #F_UNLCK
        mov     x2, #SQ_PENDING
        mov     x3, #2                  // PENDING and RESERVED
        bl      sq_fcntl
        mov     x9, #LOCK_SHARED
        la      x10, sq_lock
        str     x9, [x10]
        ret_fn

// sq_unlock(): drop every lock (os_unix.c unlocks the whole file the same way)
fn sq_unlock
        la      x9, sq_lock
        ldr     x9, [x9]
        cbz     x9, 1f
        mov     x0, #F_SETLK
        mov     x1, #F_UNLCK
        mov     x2, #0
        mov     x3, #0
        bl      sq_fcntl
        la      x9, sq_lock
        str     xzr, [x9]
1:      ret_fn

// sq_reserved_elsewhere() -> x0 = 1 if another process holds RESERVED: a journal is not hot then
fn sq_reserved_elsewhere
        mov     x0, #F_GETLK
        mov     x1, #F_WRLCK
        ldr     x2, =SQ_RESERVED
        mov     x3, #1
        bl      sq_fcntl
        tbnz    x0, #63, 1f
        la      x9, sq_flock
        ldrh    w9, [x9]
        cmp     w9, #F_UNLCK
        cset    x0, ne
        ret_fn
1:      mov     x0, #1                  // cannot tell: assume a writer
        ret_fn

// sq_busy_reset(): busy_timeout starts now (five seconds)
fn sq_busy_reset
        bl      hrtime
        ldr     x9, =5000000000
        add     x0, x0, x9
        la      x9, sq_deadline
        str     x0, [x9]
        ret_fn

// sq_busy_wait() -> x0 = 1 after sleeping half a millisecond, 0 when the five seconds are up
fn sq_busy_wait
        bl      hrtime
        la      x9, sq_deadline
        ldr     x9, [x9]
        cmp     x0, x9
        b.hs    8f
        sub     sp, sp, #16
        ldr     x9, =500000
        stp     xzr, x9, [sp]
        mov     x0, sp
        mov     x1, #0
        syscall SYS_nanosleep
        add     sp, sp, #16
        mov     x0, #1
        ret_fn
8:      mov     x0, #0
        ret_fn

// ---------------------------------------------------------------------------------------------
// The file and its header
// ---------------------------------------------------------------------------------------------

// sq_open(x0 create): the database, open read-write. The descriptor stays open from one
// transaction to the next; when the path names another file (deleted, or replaced) it is closed
// and the path opened again. Called with no lock held, so the close drops none. A missing file is
// a 500 unless create is set.
fn sq_open
        save    x19, x20
        mov     x19, x0
        bl      sq_config
        la      x9, sq_isopen
        ldr     x9, [x9]
        cbz     x9, 1f
        mov     x0, #AT_FDCWD
        la      x1, sq_path
        la      x2, sq_stat
        mov     x3, #0
        syscall SYS_newfstatat
        tbnz    x0, #63, 0f
        la      x9, sq_stat
        ldp     x10, x11, [x9]          // st_dev, st_ino
        la      x9, sq_dev
        ldp     x12, x13, [x9]
        cmp     x10, x12
        ccmp    x11, x13, #0, eq
        b.eq    9f                      // still the file we have open
0:      bl      sq_close
1:      mov     x0, #AT_FDCWD
        la      x1, sq_path
        mov     x2, #O_RDWR
        orr     x2, x2, #O_CLOEXEC
        cbz     x19, 2f
        orr     x2, x2, #O_CREAT
2:      mov     x3, #0644
        syscall SYS_openat
        tbz     x0, #63, 4f
        cmn     x0, #ENOENT
        b.eq    3f
        bl      sq_ioerr
3:      bl      sq_missing
4:      la      x9, sq_fd
        str     x0, [x9]
        mov     x9, #1
        la      x10, sq_isopen
        str     x9, [x10]
        la      x10, sq_epoch
        ldr     x9, [x10]
        add     x9, x9, #1
        str     x9, [x10]
        la      x1, sq_stat
        syscall SYS_fstat
        tbz     x0, #63, 5f
        bl      sq_ioerr
5:      la      x9, sq_stat
        ldp     x10, x11, [x9]
        la      x9, sq_dev
        stp     x10, x11, [x9]
        bl      sq_cache_invalidate     // another file: nothing cached is from it
9:      restore x19, x20
        ret_fn

// sq_close(): close the descriptor (no lock may be held) and forget the pages read through it
fn sq_close
        la      x9, sq_isopen
        ldr     x10, [x9]
        cbz     x10, 1f
        str     xzr, [x9]
        la      x9, sq_fd
        ldr     x0, [x9]
        syscall SYS_close
1:      bl      sq_cache_invalidate
        ret_fn

// sq_read_header(): validate the header; set the page size, usable size and page count, and keep
// the cached pages only if header bytes 24..40 are what they were when the pages were read.
// The page count is the in-header size when the change counter matches version-valid-for (every
// writer since 3.7.0 keeps them equal), so no fstat is needed; otherwise the file's size.
// An empty file is an empty database: no pages, and 4096-byte pages once it gets one.
fn sq_read_header
        save    x19, x20
        la      x9, sq_fd
        ldr     x0, [x9]
        la      x1, sq_hdr
        mov     x2, #100
        mov     x3, #0
        syscall SYS_pread64
        tbz     x0, #63, 0f
        bl      sq_ioerr
0:      cbnz    x0, 1f
        mov     x9, #4096
        la      x10, sq_pgsz
        str     x9, [x10]
        la      x10, sq_usable
        str     x9, [x10]
        la      x10, sq_npages
        str     xzr, [x10]
        bl      sq_cache_invalidate
        b       9f
1:      cmp     x0, #100
        b.ne    .Lnotadb
        la      x0, sq_hdr
        mov     x1, #16
        la      x2, sq_magic
        mov     x3, #16
        bl      memeq
        cbz     x0, .Lnotadb
        la      x20, sq_hdr
        ldbe16  w9, [x20, #16]          // page size; 1 means 65536
        cmp     w9, #1
        b.ne    2f
        mov     w9, #0x10000
2:      sub     w10, w9, #1
        tst     w9, w10
        b.ne    .Lnotadb
        cmp     w9, #512
        b.lo    .Lnotadb
        la      x10, sq_pgsz
        str     x9, [x10]
        ldrb    w11, [x20, #19]         // read version: 1 rollback journal, 2 WAL
        cmp     w11, #2
        b.hi    .Lnotadb
        b.eq    .Lwal
        ldrb    w11, [x20, #18]
        cmp     w11, #2
        b.eq    .Lwal
        ldrb    w11, [x20, #20]         // reserved bytes at the end of each page
        sub     x12, x9, x11
        cmp     x12, #480
        b.lo    .Lnotadb
        la      x10, sq_usable
        str     x12, [x10]
        ldrb    w11, [x20, #21]         // payload fractions: 64, 32, 32, always
        cmp     w11, #64
        b.ne    .Lnotadb
        ldrb    w11, [x20, #22]
        cmp     w11, #32
        b.ne    .Lnotadb
        ldrb    w11, [x20, #23]
        cmp     w11, #32
        b.ne    .Lnotadb
        ldbe32  w11, [x20, #56]         // UTF-8 (or 0: no schema yet)
        cmp     w11, #1
        b.hi    .Lutf16
        ldbe32  w11, [x20, #24]         // the in-header size counts when the change counter
        ldbe32  w12, [x20, #92]         // matches version-valid-for and it is not zero
        ldbe32  w13, [x20, #28]
        cmp     w11, w12
        b.ne    3f
        cbnz    w13, 4f
3:      mov     x19, x9
        la      x9, sq_fd
        ldr     x0, [x9]
        la      x1, sq_stat
        syscall SYS_fstat
        tbz     x0, #63, 31f
        bl      sq_ioerr
31:     la      x9, sq_stat
        ldr     x13, [x9, #48]          // st_size, in whole pages
        add     x13, x13, x19
        sub     x13, x13, #1
        udiv    x13, x13, x19
4:      la      x10, sq_npages
        str     x13, [x10]
        la      x9, sq_cvalid           // pager.c: the cache stands if bytes 24..40 are the same
        ldr     x9, [x9]
        cbz     x9, 5f
        ldp     x10, x11, [x20, #24]
        la      x9, sq_cvers
        ldp     x12, x13, [x9]
        cmp     x10, x12
        ccmp    x11, x13, #0, eq
        b.ne    5f
        la      x9, sq_cpgsz
        ldr     x9, [x9]
        la      x10, sq_pgsz
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    9f
5:      bl      sq_cache_reset          // another writer has been: start over from the file
        mov     x0, x20
        bl      sq_cache_stamp
9:      restore x19, x20
        ret_fn
.Lnotadb:
        bl      sq_notadb
.Lwal:
        sq_error "SQLSTATE[HY000]: General error: this driver speaks the rollback journal, and the database is in WAL mode. Run PRAGMA journal_mode=DELETE."
.Lutf16:
        sq_error "SQLSTATE[HY000]: General error: the database is UTF-16. This driver reads UTF-8."

// sq_writable(): writes need a database without auto_vacuum: there are no pointer-map pages here
fn sq_writable
        la      x9, sq_npages
        ldr     x9, [x9]
        cbz     x9, 1f
        la      x9, sq_hdr
        ldr     w10, [x9, #52]
        cbnz    w10, 2f
1:      ret_fn
2:      sq_error "SQLSTATE[HY000]: General error: auto_vacuum databases are read-only to this driver: it does not maintain pointer-map pages."

// sq_lockbyte_page() -> x0 = the page that holds byte 0x40000000. Never used for data.
leaf sq_lockbyte_page
        la      x9, sq_pgsz
        ldr     x9, [x9]
        mov     x10, #SQ_PENDING
        udiv    x0, x10, x9
        add     x0, x0, #1
        ret

// ---------------------------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------------------------

// sq_begin(x0 flags): a statement starts. Outside an explicit transaction it is a transaction of
// its own (sq_acquire); inside one, Txn.s takes what locks it still needs and opens the
// statement's savepoint.
fn sq_begin
        la      x9, tx_open
        ldr     x9, [x9]
        ldp     x29, x30, [sp], #16
        autiasp
        cbnz    x9, tx_join
        b       sq_acquire

// sq_acquire(x0 flags): TX_WRITE for a write transaction, TX_CREATE to create a missing file.
// Ends holding SHARED (read) or RESERVED (write), with any hot journal rolled back.
fn sq_acquire
        save    x19, x20
        mov     x19, x0
        and     x0, x19, #TX_CREATE
        bl      sq_open
        bl      sq_cache_trim
        bl      sq_busy_reset
1:      bl      sq_lock_shared
        cbz     x0, 2f
        bl      sq_busy_wait
        cbnz    x0, 1b
        b       8f
2:      bl      sq_hot_journal
        cbz     x0, 3f
        bl      sq_rollback_hot         // x0 = 0: rolled back, SHARED again; 1: busy, nothing held
        cbz     x0, 3f
        bl      sq_busy_wait
        cbnz    x0, 1b
        b       8f
3:      tbz     x19, #0, 4f             // TX_WRITE
        bl      sq_lock_reserved
        cbz     x0, 4f
        bl      sq_unlock               // never wait while holding SHARED: a writer may be waiting on us
        bl      sq_busy_wait
        cbnz    x0, 1b
        b       8f
4:      bl      sq_read_header
        la      x9, sq_npages
        ldr     x9, [x9]
        la      x10, sq_orig_npages
        str     x9, [x10]
        and     x9, x19, #TX_WRITE
        add     x9, x9, #1
        la      x10, sq_txn
        str     x9, [x10]
        tbz     x19, #0, 5f
        bl      sq_writable
5:      restore x19, x20
        ret_fn
8:      bl      sq_locked

// sq_end(): a statement that read ends. Inside an explicit transaction only its savepoint goes.
fn sq_end
        la      x9, tx_open
        ldr     x9, [x9]
        ldp     x29, x30, [sp], #16
        autiasp
        cbnz    x9, tx_stmt_done
        b       sq_end_tx

// sq_end_tx(): drop the locks. Ends every transaction, committed or not. The file stays open.
fn sq_end_tx
        bl      sq_unlock
        la      x9, sq_txn
        str     xzr, [x9]
        la      x9, sq_jstate
        str     xzr, [x9]
        ret_fn

// sqlite_abort_cleanup(x0 1 if a catch will take the throw): called by the exception handler,
// so an abort mid-transaction cannot keep the database locked. Before any database page is
// written the journal is just deleted; after that it stays, hot, and the next reader rolls the
// half-written transaction back. The cached pages go too: a write transaction's changes never
// reached the file. Inside an explicit transaction Txn.s decides: a statement that fails into a
// catch undoes only itself, and anything else rolls the whole transaction back.
fn sqlite_abort_cleanup
        save    x19, x20
        mov     x19, x0
        bl      sql_abort_cleanup
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, 0f
        mov     x0, x19
        bl      tx_abort
        b       9f
0:      la      x9, sq_isopen
        ldr     x9, [x9]
        cbz     x9, 9f
        la      x9, sq_jstate
        ldr     x9, [x9]
        cmp     x9, #1
        b.ne    1f
        bl      sq_journal_delete
1:      la      x9, sq_txn
        ldr     x9, [x9]
        la      x10, sq_lock
        ldr     x10, [x10]
        orr     x9, x9, x10
        cbz     x9, 2f                  // between transactions: nothing to undo
        bl      sq_cache_invalidate
2:      bl      sq_end_tx
9:      restore x19, x20
        ret_fn

// sq_commit(): a statement that wrote ends. Outside an explicit transaction it commits
// (sq_commit_tx); inside one, only its savepoint goes.
fn sq_commit
        la      x9, tx_open
        ldr     x9, [x9]
        ldp     x29, x30, [sp], #16
        autiasp
        cbnz    x9, tx_stmt_done
        b       sq_commit_tx

// sq_commit_tx(): write the transaction and end it. Nothing dirty: just end it.
fn sq_commit_tx
        save    x19, x20
        save    x21, x22
        la      x9, sq_nc
        ldr     x10, [x9]
        la      x11, sq_c_dirty
        mov     x12, #0
1:      cmp     x12, x10
        b.hs    9f                      // nothing to write
        ldr     x13, [x11, x12, lsl #3]
        cbnz    x13, 2f
        add     x12, x12, #1
        b       1b
2:      mov     x0, #1                  // the header changes in every write transaction
        bl      sq_write
        mov     x19, x0
        ldbe32  w9, [x19, #24]
        add     w9, w9, #1
        stbe32  w9, [x19, #24]          // file change counter: tells every reader its cache is stale
        stbe32  w9, [x19, #92]          // version-valid-for, so the in-header size below counts
        la      x10, sq_npages
        ldr     x10, [x10]
        stbe32  w10, [x19, #28]
        ldr     w10, =SQ_WRITER_VERSION
        stbe32  w10, [x19, #96]
        bl      sq_journal_write
        bl      sq_lock_exclusive
        cbz     x0, 3f
        bl      sq_journal_delete       // the readers never left: nothing was written, give up
        la      x9, sq_jstate
        str     xzr, [x9]
        bl      sq_locked
3:      mov     x9, #2
        la      x10, sq_jstate
        str     x9, [x10]
        la      x9, sq_nc
        ldr     x20, [x9]
        mov     x21, #0
4:      cmp     x21, x20
        b.hs    6f
        la      x9, sq_c_dirty
        ldr     x9, [x9, x21, lsl #3]
        cbz     x9, 5f
        la      x9, sq_c_pgno
        ldr     x22, [x9, x21, lsl #3]
        la      x9, sq_fd
        ldr     x0, [x9]
        la      x9, sq_c_buf
        ldr     x1, [x9, x21, lsl #3]
        la      x9, sq_pgsz
        ldr     x2, [x9]
        sub     x3, x22, #1
        mul     x3, x3, x2
        syscall SYS_pwrite64
        la      x9, sq_pgsz
        ldr     x9, [x9]
        cmp     x0, x9
        b.eq    41f
        bl      sq_ioerr                // the journal stays hot
41:     bl      sq_test_crash
5:      add     x21, x21, #1
        b       4b
6:      la      x9, sq_fd
        ldr     x0, [x9]
        syscall SYS_fsync
        bl      sq_journal_delete       // the commit point
        bl      sq_cache_clean          // the cached pages are the file now
        mov     x0, x19
        bl      sq_cache_stamp
9:      bl      sq_end_tx
        restore x21, x22
        restore x19, x20
        ret_fn

// sq_test_crash(): DB_TEST_CRASH=1 makes a write transaction die with SIGKILL after its first
// database page, journal hot. The suite uses it to prove sqlite3 can roll back our journal.
fn sq_test_crash
        la      x9, sq_crash
        ldr     x9, [x9]
        cbz     x9, 1f
        syscall SYS_getpid
        mov     x1, #SIGKILL
        syscall SYS_kill
1:      ret_fn

// ---------------------------------------------------------------------------------------------
// The page cache. Every page a write transaction changes lives here until it commits, with its
// original copied aside before the first change. Pages outlive their transaction: the next one
// keeps them if the header says the file has not changed (sq_read_header), and starts with an
// empty cache when more than SQ_KEEP_MAX pages or SQ_KEEP_BYTES are left over.
// ---------------------------------------------------------------------------------------------

fn sq_cache_reset
        la      x9, sq_nc
        str     xzr, [x9]
        la      x9, sq_region_used
        str     xzr, [x9]
        la      x9, sq_sj_n             // the sub-journal's buffers were in the region too
        str     xzr, [x9]
        la      x9, sq_sj_nfree
        str     xzr, [x9]
        ret_fn

// sq_cache_invalidate(): empty the cache, and keep nothing until a header has been read
fn sq_cache_invalidate
        bl      sq_cache_reset
        la      x9, sq_cvalid
        str     xzr, [x9]
        ret_fn

// sq_cache_stamp(x0 header): the cache is the file whose header bytes 24..40 these are
fn sq_cache_stamp
        ldp     x10, x11, [x0, #24]
        la      x9, sq_cvers
        stp     x10, x11, [x9]
        la      x9, sq_pgsz
        ldr     x10, [x9]
        la      x9, sq_cpgsz
        str     x10, [x9]
        mov     x10, #1
        la      x9, sq_cvalid
        str     x10, [x9]
        ret_fn

// sq_cache_clean(): after the commit every page is as the file has it: nothing dirty, no originals
leaf sq_cache_clean
        la      x9, sq_nc
        ldr     x10, [x9]
        la      x11, sq_c_dirty
        la      x12, sq_c_orig
1:      cbz     x10, 2f
        sub     x10, x10, #1
        str     xzr, [x11, x10, lsl #3]
        str     xzr, [x12, x10, lsl #3]
        b       1b
2:      ret

// sq_cache_trim(): between transactions, a cache past SQ_KEEP_MAX pages or SQ_KEEP_BYTES starts
// over, so every transaction has most of the region to itself
fn sq_cache_trim
        la      x9, sq_nc
        ldr     x9, [x9]
        cmp     x9, #SQ_KEEP_MAX
        b.hi    1f
        la      x9, sq_region_used
        ldr     x9, [x9]
        ldr     x10, =SQ_KEEP_BYTES
        cmp     x9, x10
        b.ls    9f
1:      bl      sq_cache_reset
9:      ret_fn

// sq_cache_room() -> x0 = 1 if a page read for its own sake may stay in the cache
leaf sq_cache_room
        la      x9, sq_nc
        ldr     x9, [x9]
        cmp     x9, #SQ_KEEP_MAX
        b.hs    1f
        la      x9, sq_region_used
        ldr     x9, [x9]
        la      x10, sq_pgsz
        ldr     x10, [x10]
        add     x9, x9, x10
        ldr     x10, =SQ_KEEP_BYTES
        cmp     x9, x10
        b.hi    1f
        mov     x0, #1
        ret
1:      mov     x0, #0
        ret

// sq_cache_find(x0 pgno) -> x0 = slot, or -1
leaf sq_cache_find
        la      x9, sq_nc
        ldr     x10, [x9]
        la      x11, sq_c_pgno
        mov     x12, #0
1:      cmp     x12, x10
        b.hs    2f
        ldr     x13, [x11, x12, lsl #3]
        cmp     x13, x0
        b.eq    3f
        add     x12, x12, #1
        b       1b
2:      mov     x0, #-1
        ret
3:      mov     x0, x12
        ret

// sq_alloc_buf() -> x0 = a page-sized buffer from the transaction's region. 507 when it is full.
fn sq_alloc_buf
        la      x9, sq_region_used
        ldr     x10, [x9]
        la      x11, sq_pgsz
        ldr     x11, [x11]
        add     x12, x10, x11
        ldr     x13, =SQ_CACHE_BYTES
        cmp     x12, x13
        b.hi    1f
        str     x12, [x9]
        la      x0, sq_region
        add     x0, x0, x10
        ret_fn
1:      lit     x0, x1, "The transaction touched more pages than the page cache holds."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   507

// sq_check_pgno(x0 pgno): 1 <= pgno <= the page count, or the database is corrupt
fn sq_check_pgno
        cbz     x0, 1f
        la      x9, sq_npages
        ldr     x9, [x9]
        cmp     x0, x9
        b.hi    1f
        ret_fn
1:      bl      sq_corrupt

// sq_page(x0 pgno) -> x0 = the page, x1 = its cache slot. Read from the file on first use; a page
// this transaction appended starts as zeros.
fn sq_page
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        bl      sq_check_pgno
        mov     x0, x19
        bl      sq_cache_find
        tbz     x0, #63, 7f
        la      x9, sq_nc
        ldr     x20, [x9]
        cmp     x20, #SQ_CACHE_MAX
        b.lo    1f
        lit     x0, x1, "The transaction touched more pages than the page cache holds."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   507
1:      bl      sq_alloc_buf
        mov     x21, x0
        mov     x22, #0                 // bytes that came from the file
        la      x9, sq_orig_npages
        ldr     x9, [x9]
        cmp     x19, x9
        b.hi    2f
        la      x9, sq_fd
        ldr     x0, [x9]
        mov     x1, x21
        la      x9, sq_pgsz
        ldr     x2, [x9]
        sub     x3, x19, #1
        mul     x3, x3, x2
        syscall SYS_pread64
        cmp     x0, #0
        csel    x22, x0, xzr, gt
2:      add     x0, x21, x22            // a short read is zeros, as in os_unix.c
        mov     w1, #0
        la      x9, sq_pgsz
        ldr     x2, [x9]
        sub     x2, x2, x22
        bl      memset
        la      x9, sq_c_pgno
        str     x19, [x9, x20, lsl #3]
        la      x9, sq_c_buf
        str     x21, [x9, x20, lsl #3]
        la      x9, sq_c_orig
        str     xzr, [x9, x20, lsl #3]
        la      x9, sq_c_dirty
        str     xzr, [x9, x20, lsl #3]
        la      x9, sq_c_sprec
        str     xzr, [x9, x20, lsl #3]
        add     x9, x20, #1
        la      x10, sq_nc
        str     x9, [x10]
        mov     x0, x20
7:      mov     x1, x0
        la      x9, sq_c_buf
        ldr     x0, [x9, x1, lsl #3]
        restore x21, x22
        restore x19, x20
        ret_fn

// sq_write(x0 pgno) -> x0 = the page, marked dirty. Call it before changing a single byte:
// the first call copies the original aside for the journal, and the first call after a
// savepoint opened copies the page aside for the savepoint.
fn sq_write
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        bl      sq_page
        mov     x20, x0
        mov     x21, x1
        mov     x22, #0                 // made dirty now
        la      x9, sq_c_dirty
        ldr     x10, [x9, x21, lsl #3]
        cbnz    x10, 8f
        mov     x10, #1
        str     x10, [x9, x21, lsl #3]
        mov     x22, #1
        la      x9, sq_orig_npages
        ldr     x9, [x9]
        cmp     x19, x9
        b.hi    8f                      // appended: on rollback the file is truncated instead
        bl      sq_alloc_buf
        la      x9, sq_c_orig
        str     x0, [x9, x21, lsl #3]
        mov     x1, x20
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memcpy
8:      la      x9, sq_sj_on
        ldr     x9, [x9]
        cbz     x9, 9f
        mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        bl      sq_sj_note
9:      mov     x0, x20
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The sub-journal: pages as they were when a savepoint opened (pager.c's statement journal, kept
// in the page region). Records are (page, cache slot, copy); a page's slot does not move while
// the transaction lasts.
// ---------------------------------------------------------------------------------------------

// sq_sj_note(x0 pgno, x1 slot, x2 1 if the page has just become dirty): save the page for the
// innermost savepoint, unless it has been saved since that savepoint opened or did not exist
// then. A page dirtied for the first time is its own original, so the record shares that copy.
fn sq_sj_note
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x9, sq_c_sprec
        ldr     x10, [x9, x20, lsl #3]
        la      x11, sq_sj_floor
        ldr     x11, [x11]
        cmp     x10, x11
        b.hi    9f                      // saved since the savepoint opened
        la      x11, sq_sj_npages
        ldr     x11, [x11]
        cmp     x19, x11
        b.hi    9f                      // appended since: rolling back drops it
        la      x9, sq_sj_n
        ldr     x22, [x9]
        cmp     x22, #SJ_MAX
        b.hs    .Lsj_full
        cbz     x21, 1f
        la      x9, sq_c_orig
        ldr     x0, [x9, x20, lsl #3]
        cbz     x0, 1f
        mov     x1, #0                  // the original is the page as it is now
        b       3f
1:      la      x9, sq_sj_nfree
        ldr     x10, [x9]
        cbz     x10, 2f
        sub     x10, x10, #1
        str     x10, [x9]
        la      x9, sq_sj_free
        ldr     x0, [x9, x10, lsl #3]
        b       21f
2:      bl      sq_alloc_buf
21:     la      x9, sq_c_buf
        ldr     x1, [x9, x20, lsl #3]
        la      x9, sq_pgsz
        ldr     x2, [x9]
        str     x0, [sp, #-16]!
        bl      memcpy
        ldr     x0, [sp], #16
        mov     x1, #1
3:      la      x9, sq_sj_pgno
        str     x19, [x9, x22, lsl #3]
        la      x9, sq_sj_slot
        str     x20, [x9, x22, lsl #3]
        la      x9, sq_sj_buf
        str     x0, [x9, x22, lsl #3]
        la      x9, sq_sj_own
        str     x1, [x9, x22, lsl #3]
        add     x22, x22, #1
        la      x9, sq_sj_n
        str     x22, [x9]
        la      x9, sq_c_sprec
        str     x22, [x9, x20, lsl #3]
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lsj_full:
        lit     x0, x1, "The transaction touched more pages than the page cache holds."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   507

// sq_sj_truncate(x0 floor): forget the records from floor on; their buffers are free again
fn sq_sj_truncate
        la      x9, sq_sj_n
        ldr     x10, [x9]
        cmp     x0, x10
        b.hs    9f
        str     x0, [x9]
        la      x11, sq_sj_own
        la      x12, sq_sj_buf
        la      x13, sq_sj_free
        la      x14, sq_sj_nfree
        ldr     x15, [x14]
1:      cmp     x10, x0                 // own buffers onto the free list
        b.ls    2f
        sub     x10, x10, #1
        ldr     x9, [x11, x10, lsl #3]
        cbz     x9, 1b
        ldr     x9, [x12, x10, lsl #3]
        str     x9, [x13, x15, lsl #3]
        add     x15, x15, #1
        b       1b
2:      str     x15, [x14]
        la      x9, sq_nc               // a page saved past the floor must be saved again
        ldr     x10, [x9]
        la      x11, sq_c_sprec
3:      cbz     x10, 9f
        sub     x10, x10, #1
        ldr     x12, [x11, x10, lsl #3]
        cmp     x12, x0
        b.ls    3b
        str     xzr, [x11, x10, lsl #3]
        b       3b
9:      ret_fn

// sq_sj_rollback(x0 floor, x1 npages): every page as it was when the savepoint whose records
// start at floor opened, when the database had npages pages. Pages added since are forgotten:
// zeroed and clean, as a page appended later must start. Then the records are gone.
fn sq_sj_rollback
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x9, sq_sj_n
        ldr     x21, [x9]
1:      cmp     x21, x19                // newest first: the oldest copy of a page is the last
        b.ls    3f
        sub     x21, x21, #1
        la      x9, sq_sj_pgno
        ldr     x9, [x9, x21, lsl #3]
        cmp     x9, x20
        b.hi    1b
        la      x9, sq_sj_slot
        ldr     x9, [x9, x21, lsl #3]
        la      x10, sq_c_buf
        ldr     x0, [x10, x9, lsl #3]
        la      x10, sq_sj_buf
        ldr     x1, [x10, x21, lsl #3]
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memcpy
        b       1b
3:      la      x9, sq_nc
        ldr     x21, [x9]
        mov     x22, #0
4:      cmp     x22, x21
        b.hs    6f
        la      x9, sq_c_pgno
        ldr     x9, [x9, x22, lsl #3]
        cmp     x9, x20
        b.ls    5f
        la      x9, sq_c_dirty
        str     xzr, [x9, x22, lsl #3]
        la      x9, sq_c_buf
        ldr     x0, [x9, x22, lsl #3]
        mov     w1, #0
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memset
5:      add     x22, x22, #1
        b       4b
6:      la      x9, sq_npages
        str     x20, [x9]
        mov     x0, x19
        bl      sq_sj_truncate
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sq_cookie() -> x0 = the schema cookie as this transaction sees it (page 1 in the cache, else
// the header read at the start), so a rollback can tell whether it undid a CREATE or a DROP
fn sq_cookie
        mov     x0, #1
        bl      sq_cache_find
        tbnz    x0, #63, 1f
        la      x9, sq_c_buf
        ldr     x9, [x9, x0, lsl #3]
        ldbe32  w0, [x9, #40]
        ret_fn
1:      la      x9, sq_hdr
        ldbe32  w0, [x9, #40]
        ret_fn

// sq_read(x0 pgno, x1 dst): copy a page, as this transaction sees it, into dst. A page read from
// the file stays in the cache while there is room under SQ_KEEP_MAX: the schema page, and the
// leaves of a small table, are then read once and not again until another writer changes the file.
fn sq_read
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      sq_check_pgno
        mov     x0, x19
        bl      sq_cache_find
        tbz     x0, #63, 2f
        la      x9, sq_orig_npages
        ldr     x9, [x9]
        cmp     x19, x9
        b.hi    1f
        bl      sq_cache_room
        cbz     x0, 1f
        mov     x0, x19
        bl      sq_page
        mov     x0, x1
2:      la      x9, sq_c_buf
        ldr     x1, [x9, x0, lsl #3]
        mov     x0, x20
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memcpy
        b       9f
1:      la      x9, sq_fd
        ldr     x0, [x9]
        mov     x1, x20
        la      x9, sq_pgsz
        ldr     x2, [x9]
        sub     x3, x19, #1
        mul     x3, x3, x2
        syscall SYS_pread64
        cmp     x0, #0
        csel    x9, x0, xzr, gt
        add     x0, x20, x9
        mov     w1, #0
        la      x10, sq_pgsz
        ldr     x2, [x10]
        sub     x2, x2, x9
        bl      memset
9:      restore x19, x20
        ret_fn

// sq_read_u32(x0 pgno) -> x0 = the big-endian integer at the start of the page (overflow links)
fn sq_read_u32
        save    x19, x20
        mov     x19, x0
        bl      sq_check_pgno
        mov     x0, x19
        bl      sq_cache_find
        tbnz    x0, #63, 1f
        la      x9, sq_c_buf
        ldr     x9, [x9, x0, lsl #3]
        ldbe32  w0, [x9]
        b       9f
1:      la      x9, sq_fd
        ldr     x0, [x9]
        la      x1, sq_u32
        mov     x2, #4
        la      x9, sq_pgsz
        ldr     x3, [x9]
        sub     x9, x19, #1
        mul     x3, x3, x9
        syscall SYS_pread64
        cmp     x0, #4
        b.eq    2f
        bl      sq_corrupt
2:      la      x9, sq_u32
        ldbe32  w0, [x9]
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Pages in and out: the freelist (fileformat2.html, 1.5)
// ---------------------------------------------------------------------------------------------

// sq_alloc_page() -> x0 = a zeroed, dirty page: off the freelist if it has one, else appended
fn sq_alloc_page
        save    x19, x20
        save    x21, x22
        mov     x0, #1
        bl      sq_write
        mov     x19, x0                 // page 1
        ldbe32  w20, [x19, #36]         // freelist pages
        cbz     w20, 5f
        ldbe32  w21, [x19, #32]         // the first trunk
        mov     x0, x21
        bl      sq_page
        ldbe32  w9, [x0, #4]            // leaves on this trunk
        cbz     w9, 3f
        la      x10, sq_usable
        ldr     x10, [x10]
        lsr     x10, x10, #2
        sub     x10, x10, #2
        cmp     x9, x10
        b.hi    .Lfl_corrupt
        sub     x9, x9, #1
        add     x10, x0, x9, lsl #2
        ldbe32  w22, [x10, #8]          // take the last leaf
        str     x9, [sp, #-16]!
        mov     x0, x21
        bl      sq_write
        ldr     x9, [sp], #16
        stbe32  w9, [x0, #4]
        cmp     x22, #2
        b.lo    .Lfl_corrupt
        b       4f
3:      ldbe32  w9, [x0]                // an empty trunk is itself the page: its successor leads
        stbe32  w9, [x19, #32]
        mov     x22, x21
4:      sub     w20, w20, #1
        stbe32  w20, [x19, #36]
        mov     x0, x22
        bl      sq_write
        mov     w1, #0
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memset
        mov     x0, x22
        b       9f
5:      la      x9, sq_npages           // append, stepping over the lock-byte page
        ldr     x22, [x9]
        add     x22, x22, #1
        bl      sq_lockbyte_page
        cmp     x0, x22
        b.ne    6f
        add     x22, x22, #1
6:      la      x9, sq_npages
        str     x22, [x9]
        mov     x0, x22
        bl      sq_write
        mov     x0, x22
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lfl_corrupt:
        bl      sq_corrupt

// sq_free_page(x0 pgno): onto the freelist, as a leaf of the first trunk, or as a new trunk
fn sq_free_page
        save    x19, x20
        save    x21, x22
        mov     x22, x0
        cmp     x22, #2
        b.lo    .Lfl_corrupt
        mov     x0, #1
        bl      sq_write
        mov     x19, x0
        ldbe32  w20, [x19, #32]         // the first trunk
        cbz     w20, 2f
        mov     x0, x20
        bl      sq_page
        ldbe32  w21, [x0, #4]
        la      x9, sq_usable           // SQLite leaves the last six slots empty, for 3.5.x
        ldr     x9, [x9]
        lsr     x9, x9, #2
        sub     x9, x9, #8
        cmp     x21, x9
        b.hs    2f
        mov     x0, x20
        bl      sq_write
        add     x9, x0, x21, lsl #2
        stbe32  w22, [x9, #8]
        add     w21, w21, #1
        stbe32  w21, [x0, #4]
        b       3f
2:      mov     x0, x22                 // the freed page becomes the first trunk
        bl      sq_write
        mov     x21, x0
        mov     w1, #0
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memset
        stbe32  w20, [x21]
        stbe32  w22, [x19, #32]
3:      ldbe32  w9, [x19, #36]
        add     w9, w9, #1
        stbe32  w9, [x19, #36]
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The rollback journal (fileformat2.html, 3)
// ---------------------------------------------------------------------------------------------

fn sq_journal_delete
        mov     x0, #AT_FDCWD
        la      x1, sq_jpath
        mov     x2, #0
        syscall SYS_unlinkat
        ret_fn

// sq_cksum(x0 data, w1 nonce) -> w0: the nonce plus every 200th byte, counting down from N - 200
leaf sq_cksum
        la      x9, sq_pgsz
        ldr     x9, [x9]
        sub     x9, x9, #200
1:      cmp     x9, #0
        b.le    2f
        ldrb    w10, [x0, x9]
        add     w1, w1, w10
        sub     x9, x9, #200
        b       1b
2:      mov     w0, w1
        ret

// sq_journal_write(): the original of every page this transaction changed, synced to disk
// (and the directory, so the journal's name survives a power cut) before the database is touched
fn sq_journal_write
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x0, #AT_FDCWD
        la      x1, sq_jpath
        mov     x2, #(O_RDWR | O_CREAT | O_TRUNC)
        mov     x3, #0644
        syscall SYS_openat
        tbz     x0, #63, 1f
        sq_error "SQLSTATE[HY000]: General error: 14 unable to open the rollback journal"
1:      mov     x19, x0                 // jfd
        mov     x9, #1
        la      x10, sq_jstate
        str     x9, [x10]               // from here an abort deletes the journal
        la      x9, sq_nc               // records: the dirty pages that existed before
        ldr     x10, [x9]
        la      x11, sq_c_orig
        mov     x12, #0
        mov     x20, #0
2:      cmp     x12, x10
        b.hs    3f
        ldr     x13, [x11, x12, lsl #3]
        cmp     x13, #0
        cinc    x20, x20, ne
        add     x12, x12, #1
        b       2b
3:      la      x21, sq_jbuf
        mov     x0, x21
        mov     w1, #0
        mov     x2, #SQ_SECTOR
        bl      memset
        la      x9, sq_jmagic
        ldr     x9, [x9]
        str     x9, [x21]
        stbe32  w20, [x21, #8]          // page count
        add     x0, x21, #12            // nonce
        mov     x1, #4
        mov     x2, #0
        syscall SYS_getrandom
        ldbe32  w22, [x21, #12]
        la      x9, sq_orig_npages
        ldr     x9, [x9]
        stbe32  w9, [x21, #16]          // initial size: a rollback truncates to it
        mov     w9, #SQ_SECTOR
        stbe32  w9, [x21, #20]
        la      x9, sq_pgsz
        ldr     x23, [x9]
        stbe32  w23, [x21, #24]
        mov     x0, x19
        mov     x1, x21
        mov     x2, #SQ_SECTOR
        mov     x3, #0
        syscall SYS_pwrite64
        cmp     x0, #SQ_SECTOR
        b.ne    .Ljioerr
        mov     x24, #SQ_SECTOR         // file offset
        mov     x25, #0                 // slot
4:      la      x9, sq_nc
        ldr     x9, [x9]
        cmp     x25, x9
        b.hs    6f
        la      x9, sq_c_orig
        ldr     x26, [x9, x25, lsl #3]
        cbz     x26, 5f
        la      x9, sq_c_pgno
        ldr     x9, [x9, x25, lsl #3]
        stbe32  w9, [x21]
        add     x0, x21, #4
        mov     x1, x26
        mov     x2, x23
        bl      memcpy
        mov     x0, x26
        mov     w1, w22
        bl      sq_cksum
        add     x9, x21, x23
        stbe32  w0, [x9, #4]
        mov     x0, x19
        mov     x1, x21
        add     x2, x23, #8
        mov     x3, x24
        syscall SYS_pwrite64
        add     x9, x23, #8
        cmp     x0, x9
        b.ne    .Ljioerr
        add     x24, x24, x9
5:      add     x25, x25, #1
        b       4b
6:      mov     x0, x19
        syscall SYS_fsync
        mov     x0, x19
        syscall SYS_close
        mov     x0, #AT_FDCWD
        la      x1, sq_dirpath
        mov     x2, #O_DIRECTORY
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 7f
        mov     x19, x0
        syscall SYS_fsync
        mov     x0, x19
        syscall SYS_close
7:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Ljioerr:
        mov     x0, x19
        syscall SYS_close
        bl      sq_ioerr

// sq_hot_journal() -> x0 = 1 if <db>-journal is hot: it exists, starts with a non-zero byte, the
// database is not empty, and nobody holds RESERVED (a live writer's journal is not hot)
fn sq_hot_journal
        save    x19, x20
        mov     x0, #AT_FDCWD
        la      x1, sq_jpath
        mov     x2, #0
        mov     x3, #0
        syscall SYS_faccessat
        tbnz    x0, #63, 8f
        bl      sq_reserved_elsewhere
        cbnz    x0, 8f
        la      x9, sq_fd               // an empty database has nothing to roll back
        ldr     x0, [x9]
        la      x1, sq_stat
        syscall SYS_fstat
        la      x9, sq_stat
        ldr     x9, [x9, #48]
        cbz     x9, 8f
        mov     x0, #AT_FDCWD
        la      x1, sq_jpath
        mov     x2, #O_RDONLY
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 8f
        mov     x19, x0
        la      x1, sq_u32
        str     xzr, [x1]
        mov     x2, #1
        mov     x3, #0
        syscall SYS_pread64
        mov     x20, x0
        mov     x0, x19
        syscall SYS_close
        cmp     x20, #1
        b.ne    8f
        la      x9, sq_u32
        ldrb    w9, [x9]
        cbz     w9, 8f
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// sq_rollback_hot() -> x0 = 0 when the journal has been played back (SHARED held again), or 1
// when another process is on it (nothing held). EXCLUSIVE without passing through RESERVED, so
// that nobody else mistakes the journal for a live writer's.
fn sq_rollback_hot
        save    x19, x20
        mov     x0, #F_SETLK
        mov     x1, #F_WRLCK
        mov     x2, #SQ_PENDING
        mov     x3, #1
        bl      sq_fcntl
        tbnz    x0, #63, 8f
1:      mov     x0, #F_SETLK
        mov     x1, #F_WRLCK
        ldr     x2, =SQ_SHARED_FIRST
        mov     x3, #SQ_SHARED_SIZE
        bl      sq_fcntl
        tbz     x0, #63, 2f
        bl      sq_busy_wait
        cbnz    x0, 1b
        b       8f
2:      mov     x9, #LOCK_EXCLUSIVE
        la      x10, sq_lock
        str     x9, [x10]
        mov     x0, #AT_FDCWD           // someone may have beaten us to it
        la      x1, sq_jpath
        mov     x2, #O_RDONLY
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 3f
        mov     x19, x0
        bl      sq_playback
        mov     x0, x19
        syscall SYS_close
        bl      sq_journal_delete
3:      bl      sq_cache_invalidate     // the file was rewritten under the cache
        bl      sq_lock_downgrade
        mov     x0, #0
        b       9f
8:      bl      sq_unlock
        mov     x0, #1
9:      restore x19, x20
        ret_fn

// sq_playback(x0 jfd): write every intact record back, truncate to the first header's size.
// A bad magic, a short record or a checksum that does not add up ends the journal.
fn sq_playback
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        la      x1, sq_stat
        syscall SYS_fstat
        la      x9, sq_stat
        ldr     x20, [x9, #48]          // journal size
        mov     x21, #0                 // offset
        mov     x22, #1                 // the first header
        la      x23, sq_jbuf
1:      add     x9, x21, #28
        cmp     x9, x20
        b.hi    9f
        mov     x0, x19
        mov     x1, x23
        mov     x2, #28
        mov     x3, x21
        syscall SYS_pread64
        cmp     x0, #28
        b.ne    9f
        ldr     x9, [x23]
        la      x10, sq_jmagic
        ldr     x10, [x10]
        cmp     x9, x10
        b.ne    9f
        ldbe32  w24, [x23, #8]          // records
        ldbe32  w25, [x23, #12]         // nonce
        ldbe32  w26, [x23, #20]         // sector size
        ldbe32  w27, [x23, #24]         // page size
        sub     w9, w26, #1             // both powers of two, in range
        tst     w26, w9
        b.ne    9f
        cmp     w26, #32
        b.lo    9f
        cmp     w26, #0x10000
        b.hi    9f
        sub     w9, w27, #1
        tst     w27, w9
        b.ne    9f
        cmp     w27, #512
        b.lo    9f
        cmp     w27, #0x10000
        b.hi    9f
        cbz     x22, 2f
        mov     x22, #0
        la      x9, sq_pgsz             // play back with the journal's page size
        str     x27, [x9]
        ldbe32  w28, [x23, #16]         // mxPg: the size before the transaction
        mul     x1, x28, x27
        la      x9, sq_fd
        ldr     x0, [x9]
        syscall SYS_ftruncate
2:      mov     w9, #0xffffffff         // -1: every record to the end of the file
        cmp     w24, w9
        b.ne    3f
        sub     x9, x20, x21
        sub     x9, x9, x26
        add     x10, x27, #8
        udiv    x24, x9, x10
3:      add     x21, x21, x26           // past the header's sector
4:      cbz     x24, 6f
        add     x2, x27, #8
        add     x9, x21, x2
        cmp     x9, x20
        b.hi    9f
        mov     x0, x19
        mov     x1, x23
        mov     x3, x21
        syscall SYS_pread64
        add     x9, x27, #8
        cmp     x0, x9
        b.ne    9f
        ldbe32  w9, [x23]               // page number
        cbz     w9, 9f
        str     x9, [sp, #-16]!
        bl      sq_lockbyte_page
        ldr     x9, [sp], #16
        cmp     x9, x0
        b.eq    9f
        add     x0, x23, #4
        mov     w1, w25
        bl      sq_cksum
        add     x10, x23, x27
        ldbe32  w10, [x10, #4]
        cmp     w0, w10
        b.ne    9f                      // torn: the transaction never got this far
        ldbe32  w9, [x23]
        cmp     x9, x28
        b.hi    5f                      // past the old end of the file: truncated already
        la      x10, sq_fd
        ldr     x0, [x10]
        add     x1, x23, #4
        mov     x2, x27
        sub     x3, x9, #1
        mul     x3, x3, x27
        syscall SYS_pwrite64
5:      add     x21, x21, x27
        add     x21, x21, #8
        sub     x24, x24, #1
        b       4b
6:      add     x21, x21, x26           // the next header starts on a sector boundary
        sub     x21, x21, #1
        udiv    x21, x21, x26
        mul     x21, x21, x26
        b       1b
9:      la      x9, sq_fd
        ldr     x0, [x9]
        syscall SYS_fsync
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
