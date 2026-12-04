// framework/src/Database/SQLite/Txn.s
//
// Transactions and savepoints, as SQLite runs them (lang_transaction.html, lang_savepoint.html):
//
//   BEGIN [DEFERRED]   no lock yet: the first statement that reads takes SHARED, the first that
//                      writes takes RESERVED
//   BEGIN IMMEDIATE    RESERVED at once; other connections may still read
//   BEGIN EXCLUSIVE    EXCLUSIVE at once; nobody else reads or writes until it ends
//   COMMIT, END        the journal, EXCLUSIVE, the pages and the syncs that Pager.s gives a single
//                      statement, once for everything the transaction changed
//   ROLLBACK           the changed pages are dropped: the file never saw them
//   SAVEPOINT name     a point to roll back to; outside a transaction it begins a DEFERRED one
//   RELEASE name       forgets the savepoint and every later one; releasing the savepoint that
//                      began the transaction commits it
//   ROLLBACK TO name   undoes everything since the savepoint, which stays open
//
// Each statement inside a transaction runs in a savepoint of its own, so a statement that fails
// undoes only its own changes and the transaction stays open (Pager.s keeps the copies). A
// transaction never outlives the request or queued job that began it: when that ends, or aborts
// with no catch to land in, whatever is still open is rolled back and its locks dropped.
//
// Locking follows sqlite3BtreeBeginTrans: the transaction's first lock is taken as a single
// statement takes it, waiting up to five seconds for a busy database. A later write that needs
// RESERVED while another connection holds it fails at once with "database is locked", because a
// connection that holds SHARED must not wait: the other writer may be waiting for it to leave.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set SP_MAX, 4096               // savepoints open at once (Laravel never releases its own)
        .set SP_NAMES, 65536            // bytes of their names
        .set SP_name, 0
        .set SP_nlen, 8
        .set SP_floor, 16               // the sub-journal's first record for it
        .set SP_npages, 24              // the page count when it opened, or -1 before any lock
        .set SP_begins, 32              // 1: this SAVEPOINT began the transaction
        .set SP_defer, 40               // deferred foreign key violations when it opened
        .set SP_SIZE, 48
        .set PD_used, 8
        .set TX_POOL, 0x10000

// The parser's token, as Parser.s lays it out
        .set TK_ID, 1
        .set TKF_type, 0

        .data
        .balign 8
        .global pd_tx
pd_tx:          .quad tx_pool, 0, TX_POOL       // transaction statements are parsed here

        .bss
        .balign 16
        .global tx_open
tx_open:        .skip 8                 // an explicit transaction is open
tx_stmt:        .skip 8                 // a statement's savepoint is open
tx_stmt_floor:  .skip 8                 // its first sub-journal record
tx_stmt_npages: .skip 8                 // and the page count it began with
tx_stmt_defer:  .skip 8                 // and the deferred foreign key violations
sp_n:           .skip 8
sp_nused:       .skip 8
sp_ent:         .skip SP_SIZE * SP_MAX
sp_names:       .skip SP_NAMES
        .balign 16
tx_pool:        .skip TX_POOL

        .section .rodata
tx_words:                               // the statements tx_control runs, length first
        .byte 5
        .ascii "BEGIN"
        .byte 6
        .ascii "COMMIT"
        .byte 3
        .ascii "END"
        .byte 8
        .ascii "ROLLBACK"
        .byte 9
        .ascii "SAVEPOINT"
        .byte 7
        .ascii "RELEASE"
        .byte 6
        .ascii "PRAGMA"
        .byte 0

        .text

        .macro  accept text
        lit     x0, x1, "\text"
        bl      px_accept
        .endm

        .macro  kw text
        lit     x0, x1, "\text"
        bl      px_kw
        .endm

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

// px_statement_more(x0 stmt) -> x0 = 1 if the statement at the current token is one of these:
//
//   BEGIN [DEFERRED | IMMEDIATE | EXCLUSIVE] [TRANSACTION [name]]
//   COMMIT [TRANSACTION [name]]   END [TRANSACTION [name]]
//   ROLLBACK [TRANSACTION [name]] [TO [SAVEPOINT] name]
//   SAVEPOINT name   RELEASE [SAVEPOINT] name
//   REPLACE INTO ...   PRAGMA ...   ALTER TABLE ... (Upsert.s, Pragma.s, Alter.s)
fn px_statement_more
        save    x19, x20
        mov     x19, x0
        accept  "BEGIN"
        cbz     x0, 1f
        mov     x9, #SK_BEGIN
        str     x9, [x19, #ST_kind]
        mov     x20, #0
        accept  "DEFERRED"
        cbnz    x0, 10f
        mov     x20, #1
        accept  "IMMEDIATE"
        cbnz    x0, 10f
        mov     x20, #2
        accept  "EXCLUSIVE"
        cbnz    x0, 10f
        mov     x20, #0
10:     str     x20, [x19, #ST_txmode]
        bl      px_trans_opt
        b       8f
1:      accept  "COMMIT"
        cbnz    x0, 11f
        accept  "END"
        cbz     x0, 2f
11:     mov     x9, #SK_COMMIT
        str     x9, [x19, #ST_kind]
        bl      px_trans_opt
        b       8f
2:      accept  "ROLLBACK"
        cbz     x0, 3f
        mov     x9, #SK_ROLLBACK
        str     x9, [x19, #ST_kind]
        bl      px_trans_opt
        accept  "TO"
        cbz     x0, 8f
        mov     x9, #1
        str     x9, [x19, #ST_rbto]
        accept  "SAVEPOINT"
        bl      px_name
        str     x0, [x19, #ST_spname]
        str     x1, [x19, #ST_splen]
        b       8f
3:      accept  "SAVEPOINT"
        cbz     x0, 4f
        mov     x9, #SK_SAVEPOINT
        str     x9, [x19, #ST_kind]
        bl      px_name
        str     x0, [x19, #ST_spname]
        str     x1, [x19, #ST_splen]
        b       8f
4:      accept  "RELEASE"
        cbz     x0, 5f
        mov     x9, #SK_RELEASE
        str     x9, [x19, #ST_kind]
        accept  "SAVEPOINT"
        bl      px_name
        str     x0, [x19, #ST_spname]
        str     x1, [x19, #ST_splen]
        b       8f
5:      mov     x0, x19
        bl      px_replace              // REPLACE INTO (Upsert.s)
        cbnz    x0, 9f
        mov     x0, x19
        bl      px_pragma               // PRAGMA (Pragma.s)
        cbnz    x0, 9f
        mov     x0, x19
        bl      px_alter                // ALTER TABLE (Alter.s)
        b       9f
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// px_trans_opt(): [TRANSACTION [name]]. TO is never the name: ROLLBACK TRANSACTION TO sp.
fn px_trans_opt
        accept  "TRANSACTION"
        cbz     x0, 9f
        kw      "TO"
        cbnz    x0, 9f
        bl      px_isname
        cbz     x0, 9f
        bl      px_name
9:      ret_fn

// ---------------------------------------------------------------------------------------------
// Running them
// ---------------------------------------------------------------------------------------------

// tx_word(x0 sql, x1 len) -> x0 = 1 if the first word, after spaces and comments, starts a
// statement tx_control runs
fn tx_word
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        add     x20, x0, x1
1:      cmp     x19, x20
        b.hs    8f
        ldrb    w9, [x19]
        cmp     w9, #' '
        b.eq    2f
        sub     w10, w9, #9
        cmp     w10, #4
        b.ls    2f
        add     x10, x19, #1
        mov     w11, #0
        cmp     x10, x20
        b.hs    3f
        ldrb    w11, [x10]
3:      cmp     w9, #'-'
        b.ne    4f
        cmp     w11, #'-'
        b.ne    8f
31:     add     x19, x19, #1            // -- to the end of the line
        cmp     x19, x20
        b.hs    8f
        ldrb    w9, [x19]
        cmp     w9, #10
        b.ne    31b
        b       2f
4:      cmp     w9, #'/'
        b.ne    5f
        cmp     w11, #'*'
        b.ne    8f
        add     x19, x19, #2            // /* to */
41:     add     x10, x19, #1
        cmp     x10, x20
        b.hs    8f
        ldrb    w9, [x19]
        ldrb    w11, [x10]
        cmp     w9, #'*'
        b.ne    42f
        cmp     w11, #'/'
        b.ne    42f
        add     x19, x19, #2
        b       1b
42:     add     x19, x19, #1
        b       41b
2:      add     x19, x19, #1
        b       1b
5:      mov     x21, x19                // the word
51:     cmp     x21, x20
        b.hs    52f
        ldrb    w0, [x21]
        bl      px_idchar
        cbz     x0, 52f
        add     x21, x21, #1
        b       51b
52:     sub     x21, x21, x19
        la      x22, tx_words
6:      ldrb    w3, [x22], #1
        cbz     w3, 8f
        mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        add     x22, x22, x3
        bl      memieq
        cbz     x0, 6b
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// tx_control() -> x0 = 1 if the statement in ex_sql is BEGIN, COMMIT, END, ROLLBACK, SAVEPOINT,
// RELEASE or PRAGMA, which then has run; x1 = the rows a PRAGMA delivered. db_statement asks
// before it takes any lock.
fn tx_control
        save    x19, x20
        la      x9, ex_sql
        ldp     x0, x1, [x9]
        bl      tx_word
        cbz     x0, 9f
        la      x0, pd_tx               // its own pool: nothing of it outlives the statement
        str     xzr, [x0, #PD_used]
        bl      px_pool_set
        la      x9, ex_sql
        ldp     x0, x1, [x9]
        bl      px_statement
        mov     x19, x0
        la      x0, pd_stmt
        bl      px_pool_set
        la      x9, ex_stmt
        str     x19, [x9]
        ldr     x9, [x19, #ST_nparam]   // bindings: none of these has a parameter
        la      x10, ex_binds
        ldr     x11, [x10, #8]
        cmp     x11, x9
        b.hi    .Ltc_range
        ldr     x9, [x19, #ST_kind]
        mov     x0, x19
        cmp     x9, #SK_BEGIN
        b.ne    2f
        bl      tx_begin
        b       8f
2:      cmp     x9, #SK_COMMIT
        b.ne    3f
        bl      tx_commit
        b       8f
3:      cmp     x9, #SK_ROLLBACK
        b.ne    4f
        bl      tx_rollback
        b       8f
4:      cmp     x9, #SK_SAVEPOINT
        b.ne    5f
        bl      tx_savepoint
        b       8f
5:      cmp     x9, #SK_PRAGMA
        b.ne    6f
        bl      pragma_run
        mov     x0, #1
        b       9f
6:      bl      tx_release
8:      mov     x0, #1
        mov     x1, #0
9:      restore x19, x20
        ret_fn
.Ltc_range:
        sq_error "SQLSTATE[HY000]: General error: 25 column index out of range"

// tx_inner(): the innermost savepoint, the statement's or the newest named one, is the one
// Pager.s copies pages for; none open, none copied
fn tx_inner
        la      x9, tx_stmt
        ldr     x9, [x9]
        cbz     x9, 1f
        la      x9, tx_stmt_floor
        ldr     x10, [x9]
        la      x9, tx_stmt_npages
        ldr     x11, [x9]
        b       3f
1:      la      x9, sp_n
        ldr     x12, [x9]
        cbz     x12, 2f
        sub     x12, x12, #1
        la      x9, sp_ent
        mov     x13, #SP_SIZE
        madd    x9, x12, x13, x9
        ldr     x10, [x9, #SP_floor]
        ldr     x11, [x9, #SP_npages]
        b       3f
2:      la      x9, sq_sj_on
        str     xzr, [x9]
        ret_fn
3:      la      x9, sq_sj_floor
        str     x10, [x9]
        la      x9, sq_sj_npages
        str     x11, [x9]
        mov     x12, #1
        la      x9, sq_sj_on
        str     x12, [x9]
        ret_fn

// tx_close(): no transaction, no savepoint, no record. The locks are the caller's business.
fn tx_close
        la      x9, tx_open
        str     xzr, [x9]
        la      x9, tx_stmt
        str     xzr, [x9]
        la      x9, sp_n
        str     xzr, [x9]
        la      x9, sp_nused
        str     xzr, [x9]
        la      x9, sq_sj_on
        str     xzr, [x9]
        la      x9, fk_deferred
        str     xzr, [x9]
        mov     x0, #0
        bl      sq_sj_truncate
        ret_fn

// tx_schema_changed() -> x0 = 1 if this transaction has changed the schema cookie: a CREATE,
// DROP or ALTER that the schema cache may have read from pages that never reach the file
fn tx_schema_changed
        la      x9, sq_txn
        ldr     x9, [x9]
        cmp     x9, #2
        b.ne    8f
        bl      sq_cookie
        la      x9, sq_hdr
        ldbe32  w10, [x9, #40]
        cmp     w0, w10
        cset    x0, ne
        ret_fn
8:      mov     x0, #0
        ret_fn

// tx_rollback_all(): the whole transaction, gone. The pages it changed are dropped from the
// cache (the file never had them), and so is a schema read from them.
fn tx_rollback_all
        bl      tx_close
        la      x9, sq_txn
        ldr     x9, [x9]
        cmp     x9, #2
        b.ne    1f
        bl      tx_schema_changed
        cbz     x0, 0f
        bl      sc_invalidate
0:      bl      sq_cache_invalidate
1:      bl      sq_end_tx
        ret_fn

// tx_begin(x0 stmt)
fn tx_begin
        save    x19, x20
        mov     x19, x0
        la      x9, tx_open
        ldr     x9, [x9]
        cbnz    x9, .Ltx_nested
        ldr     x20, [x19, #ST_txmode]
        cbz     x20, 2f                 // DEFERRED: no lock until a statement needs one
        mov     x0, #TX_WRITE           // IMMEDIATE and EXCLUSIVE: RESERVED, as a write takes it
        bl      sq_acquire
        cmp     x20, #2
        b.ne    2f
        bl      sq_lock_exclusive       // EXCLUSIVE: and the readers gone, as COMMIT would wait
        cbz     x0, 2f
        bl      sq_end_tx
        bl      sq_locked
2:      bl      tx_close
        mov     x9, #1
        la      x10, tx_open
        str     x9, [x10]
        restore x19, x20
        ret_fn
.Ltx_nested:
        lit     x0, x1, "cannot start a transaction within a transaction"
        bl      px_fail

// tx_commit(x0 stmt): COMMIT, END, or RELEASE of the savepoint that began the transaction
fn tx_commit
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, .Ltx_nocommit
        la      x9, fk_deferred         // deferred foreign keys still violated: it stays open
        ldr     x9, [x9]
        cmp     x9, #0
        b.gt    .Ltx_fk
        bl      tx_schema_changed
        cbz     x0, 1f
        bl      sc_invalidate           // read the schema again, whether the commit works or not
1:      bl      tx_close
        la      x9, sq_lock
        ldr     x9, [x9]
        cbz     x9, 9f                  // it never read or wrote
        bl      sq_commit_tx            // nothing changed: just the locks dropped
9:      ret_fn
.Ltx_nocommit:
        lit     x0, x1, "cannot commit - no transaction is active"
        bl      px_fail
.Ltx_fk:
        bl      fk_fail

// tx_rollback(x0 stmt): ROLLBACK, or ROLLBACK TO
fn tx_rollback
        ldr     x9, [x0, #ST_rbto]
        cbz     x9, 1f
        bl      tx_rollback_to
        ret_fn
1:      la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, .Ltx_norollback
        bl      tx_rollback_all
        ret_fn
.Ltx_norollback:
        lit     x0, x1, "cannot rollback - no transaction is active"
        bl      px_fail

// tx_find(x0 stmt) -> x0 = the newest savepoint with the statement's name (any case), or -1
fn tx_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, sp_n
        ldr     x20, [x9]
1:      cbz     x20, 8f
        sub     x20, x20, #1
        la      x9, sp_ent
        mov     x10, #SP_SIZE
        madd    x21, x20, x10, x9
        ldp     x0, x1, [x21, #SP_name]
        ldr     x2, [x19, #ST_spname]
        ldr     x3, [x19, #ST_splen]
        bl      memieq
        cbz     x0, 1b
        mov     x0, x20
        b       9f
8:      mov     x0, #-1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// tx_nosuch(x0 stmt): "no such savepoint: name". Never returns.
fn tx_nosuch
        ldr     x2, [x0, #ST_spname]
        ldr     x3, [x0, #ST_splen]
        cmp     x3, #256
        mov     x9, #256
        csel    x3, x3, x9, ls
        lit     x0, x1, "no such savepoint: "
        bl      px_fail_name

// tx_savepoint(x0 stmt)
fn tx_savepoint
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, tx_open             // outside a transaction it begins one, from a clean slate
        ldr     x10, [x9]
        cbnz    x10, 1f
        bl      tx_close
1:      la      x9, sp_n
        ldr     x20, [x9]
        cmp     x20, #SP_MAX
        b.hs    .Ltx_many
        ldr     x0, [x19, #ST_spname]
        ldr     x1, [x19, #ST_splen]
        la      x9, sp_nused
        ldr     x10, [x9]
        add     x11, x10, x1
        cmp     x11, #SP_NAMES
        b.hi    .Ltx_many
        str     x11, [x9]
        la      x12, sp_names
        add     x21, x12, x10
        mov     x22, x1
        mov     x2, x1
        mov     x1, x0
        mov     x0, x21
        bl      memcpy
        la      x9, sp_ent
        mov     x10, #SP_SIZE
        madd    x9, x20, x10, x9
        stp     x21, x22, [x9, #SP_name]
        la      x10, sq_sj_n
        ldr     x10, [x10]
        str     x10, [x9, #SP_floor]
        mov     x11, #-1
        la      x12, sq_lock
        ldr     x12, [x12]
        cbz     x12, 2f
        la      x12, sq_npages
        ldr     x11, [x12]
2:      str     x11, [x9, #SP_npages]
        la      x10, fk_deferred
        ldr     x10, [x10]
        str     x10, [x9, #SP_defer]
        la      x10, tx_open
        ldr     x11, [x10]
        cmp     x11, #0
        cset    x12, eq
        str     x12, [x9, #SP_begins]
        mov     x11, #1
        str     x11, [x10]
        add     x20, x20, #1
        la      x10, sp_n
        str     x20, [x10]
        bl      tx_inner
        restore x21, x22
        restore x19, x20
        ret_fn
.Ltx_many:
        sq_error "SQLSTATE[HY000]: General error: this driver keeps at most 4096 savepoints open, and 64 KiB of their names"

// tx_release(x0 stmt): RELEASE [SAVEPOINT] name
fn tx_release
        save    x19, x20
        mov     x19, x0
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, 7f
        mov     x0, x19
        bl      tx_find
        tbnz    x0, #63, 7f
        mov     x20, x0
        cbnz    x20, 1f
        la      x9, sp_ent
        ldr     x9, [x9, #SP_begins]
        cbz     x9, 1f
        mov     x0, x19                 // the savepoint that began the transaction: COMMIT
        bl      tx_commit
        b       9f
1:      la      x9, sp_n
        str     x20, [x9]
        la      x9, sp_ent
        mov     x10, #SP_SIZE
        madd    x9, x20, x10, x9
        ldr     x10, [x9, #SP_name]     // its name and every later one
        la      x11, sp_names
        sub     x10, x10, x11
        la      x11, sp_nused
        str     x10, [x11]
        cbnz    x20, 2f
        mov     x0, #0                  // none left: no copy is needed any more
        bl      sq_sj_truncate
2:      bl      tx_inner
9:      restore x19, x20
        ret_fn
7:      mov     x0, x19
        bl      tx_nosuch

// tx_rollback_to(x0 stmt): ROLLBACK [TRANSACTION] TO [SAVEPOINT] name. The savepoint stays;
// every later one goes.
fn tx_rollback_to
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, 7f
        mov     x0, x19
        bl      tx_find
        tbnz    x0, #63, 7f
        mov     x20, x0
        add     x9, x20, #1
        la      x10, sp_n
        str     x9, [x10]
        la      x9, sp_ent
        mov     x10, #SP_SIZE
        madd    x21, x20, x10, x9
        ldp     x10, x11, [x21, #SP_name]
        add     x10, x10, x11
        la      x11, sp_names
        sub     x10, x10, x11
        la      x11, sp_nused
        str     x10, [x11]
        ldr     x10, [x21, #SP_defer]   // and the deferred foreign key violations it counted
        la      x11, fk_deferred
        str     x10, [x11]
        la      x9, sq_lock
        ldr     x9, [x9]
        cbz     x9, 8f                  // nothing read or written since BEGIN
        ldr     x22, [x21, #SP_npages]
        cmn     x22, #1
        b.ne    1f
        la      x9, sq_orig_npages
        ldr     x22, [x9]
1:      bl      sq_cookie
        mov     x19, x0
        ldr     x0, [x21, #SP_floor]
        mov     x1, x22
        bl      sq_sj_rollback
        bl      sq_cookie
        cmp     x0, x19
        b.eq    8f
        bl      sc_invalidate           // it undid a CREATE, DROP or ALTER
8:      bl      tx_inner
        restore x21, x22
        restore x19, x20
        ret_fn
7:      mov     x0, x19
        bl      tx_nosuch

// ---------------------------------------------------------------------------------------------
// Statements inside a transaction (Pager.s routes sq_begin, sq_commit and sq_end here)
// ---------------------------------------------------------------------------------------------

// tx_join(x0 flags): a statement starts inside the transaction. Its first lock is taken as a
// statement of its own takes it; after that a write may still need RESERVED, which it tries for
// once. Then the statement's savepoint opens.
fn tx_join
        save    x19, x20
        mov     x19, x0
        la      x9, sq_lock
        ldr     x9, [x9]
        cbnz    x9, 2f
        mov     x0, x19
        bl      sq_acquire
        la      x9, sp_n                // savepoints made before any lock: the page count now
        ldr     x10, [x9]
        la      x11, sp_ent
        la      x12, sq_npages
        ldr     x12, [x12]
1:      cbz     x10, 4f
        sub     x10, x10, #1
        mov     x13, #SP_SIZE
        madd    x13, x10, x13, x11
        ldr     x14, [x13, #SP_npages]
        cmn     x14, #1
        b.ne    1b
        str     x12, [x13, #SP_npages]
        b       1b
2:      tbz     x19, #0, 4f             // TX_WRITE
        cmp     x9, #LOCK_RESERVED
        b.hs    4f
        bl      sq_lock_reserved
        cbz     x0, 3f
        bl      sq_locked
3:      mov     x9, #2
        la      x10, sq_txn
        str     x9, [x10]
        bl      sq_writable
4:      la      x9, sq_sj_n
        ldr     x10, [x9]
        la      x9, tx_stmt_floor
        str     x10, [x9]
        la      x9, sq_npages
        ldr     x10, [x9]
        la      x9, tx_stmt_npages
        str     x10, [x9]
        la      x9, fk_deferred
        ldr     x10, [x9]
        la      x9, tx_stmt_defer
        str     x10, [x9]
        mov     x9, #1
        la      x10, tx_stmt
        str     x9, [x10]
        bl      tx_inner
        restore x19, x20
        ret_fn

// tx_stmt_done(): the statement worked; its savepoint goes, and so do its copies when no named
// savepoint needs them
fn tx_stmt_done
        la      x9, tx_stmt
        ldr     x10, [x9]
        cbz     x10, 9f
        str     xzr, [x9]
        la      x9, sp_n
        ldr     x9, [x9]
        cbnz    x9, 1f
        la      x9, tx_stmt_floor
        ldr     x0, [x9]
        bl      sq_sj_truncate
1:      bl      tx_inner
9:      ret_fn

// tx_abort(x0 1 if a catch takes the throw): from the exception handler. Into a catch, the
// statement that failed is undone and the transaction stays open, as SQLite leaves it; with no
// catch the request is over, and so is the transaction.
fn tx_abort
        save    x19, x20
        la      x9, up_txkill           // INSERT OR ROLLBACK: the whole transaction (Upsert.s)
        ldr     x10, [x9]
        str     xzr, [x9]
        cbnz    x10, 5f
        cbz     x0, 5f
        la      x9, tx_stmt
        ldr     x9, [x9]
        cbz     x9, 9f
        bl      sq_cookie
        mov     x19, x0
        la      x9, tx_stmt_floor
        ldr     x0, [x9]
        la      x9, tx_stmt_npages
        ldr     x1, [x9]
        bl      sq_sj_rollback
        bl      sq_cookie
        cmp     x0, x19
        b.eq    1f
        bl      sc_invalidate
1:      la      x9, tx_stmt_defer
        ldr     x10, [x9]
        la      x9, fk_deferred
        str     x10, [x9]
        bl      tx_stmt_done
        b       9f
5:      bl      tx_rollback_all
9:      restore x19, x20
        ret_fn

// db_request_end(): a request, or a queued job, is over. A transaction it left open is rolled
// back and its locks dropped, as PHP does when the request's PDO connection goes away.
fn db_request_end
        la      x9, db_level            // DB::transactionLevel() starts at 0 again (DB.s)
        str     xzr, [x9]
        la      x9, fk_state            // and PRAGMA foreign_keys as DB_FOREIGN_KEYS has it
        str     xzr, [x9]
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, 1f
        bl      tx_rollback_all
1:      ret_fn
