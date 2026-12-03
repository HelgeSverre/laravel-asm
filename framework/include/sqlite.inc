// framework/include/sqlite.inc
//
// The SQLite driver's constants and accessors, shared by framework/src/Database/SQLite/*.s.
// Everything here comes from https://www.sqlite.org/fileformat2.html and lockingv3.html.

        .ifndef SQLITE_INC
        .set    SQLITE_INC, 1

        .set SQ_MAXPAGE, 65536          // the largest page size the format allows
        .set SQ_MAXDEPTH, 20            // a b-tree deeper than this is corrupt, or the universe
        .set SQ_CL_MAX, 32776           // cells a cell list can hold: a 64 KiB page has at most 32767

// The lock-byte page: one byte for PENDING, one for RESERVED, 510 for SHARED (os_unix.c)
        .set SQ_PENDING, 0x40000000
        .set SQ_RESERVED, 0x40000001
        .set SQ_SHARED_FIRST, 0x40000002
        .set SQ_SHARED_SIZE, 510

// sq_lock
        .set LOCK_NONE, 0
        .set LOCK_SHARED, 1
        .set LOCK_RESERVED, 2
        .set LOCK_EXCLUSIVE, 4

// b-tree page types
        .set PG_INTERIOR_INDEX, 0x02
        .set PG_INTERIOR_TABLE, 0x05
        .set PG_LEAF_INDEX, 0x0a
        .set PG_LEAF_TABLE, 0x0d

// sq_begin flags
        .set TX_WRITE, 1
        .set TX_CREATE, 2

// fcntl(2) record locks
        .set F_GETLK, 5
        .set F_SETLK, 6
        .set F_RDLCK, 0
        .set F_WRLCK, 1
        .set F_UNLCK, 2

// ldbe16 w0, [x1, #3]: a big-endian u16. Every multi-byte integer in the format is big-endian.
        .macro  ldbe16 wd, addr:vararg
        ldrh    \wd, \addr
        rev16   \wd, \wd
        .endm

        .macro  ldbe32 wd, addr:vararg
        ldr     \wd, \addr
        rev     \wd, \wd
        .endm

// stbe16 w0, [x1, #3]. The stores clobber w16.
        .macro  stbe16 ws, addr:vararg
        rev16   w16, \ws
        strh    w16, \addr
        .endm

        .macro  stbe32 ws, addr:vararg
        rev     w16, \ws
        str     w16, \addr
        .endm

// sq_error "text": abort 500 with an SQLSTATE-shaped message. Never returns.
        .macro  sq_error text
        lit     x0, x1, "\text"
        bl      sq_fail
        .endm

        .endif  // SQLITE_INC
