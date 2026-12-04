// framework/src/Database/SQLite/Exec.s
//
// Running a statement: db_statement() takes SQL text and its bindings, as PDO's prepare() and
// execute() do, and runs it as one transaction. A SELECT reads under SHARED; everything else
// takes RESERVED and commits. Inside an explicit transaction (Txn.s) it is one statement of that
// transaction instead, and BEGIN, COMMIT and the savepoint statements go to Txn.s.
//
// Statements are prepared once per worker: parsed (Parser.s), their names resolved against the
// schema and an access path chosen, then kept in a cache keyed by the SQL text. The cache is
// emptied whenever the schema is read again (Schema.s), since a prepared statement points at
// the tables and indexes it was resolved against.
//
// The executor walks the statement's tree directly. Every statement has one of a few shapes (a
// rowid seek, an index seek or a scan, then a filter, an optional sort and a limit), so there is
// nothing for a bytecode compiler to gain. The access path is chosen when the statement is
// prepared:
//
//   rowid   WHERE has rowid = constant, or the INTEGER PRIMARY KEY column = constant
//   index   WHERE has column = constant for the leading columns of an index: the one with most
//   scan    anything else, in rowid order
//
// The full WHERE is checked on every row the access path produces, so the access path only has
// to find a superset. ORDER BY sorts in the arena unless the rows come in that order already.
// INSERT, UPDATE, DELETE and the DDL statements are in Write.s.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set ST_SLOTS, 256
        .set ST_MAX, 128                // statements cached; past that the cache starts again
        .set STE_hash, 0
        .set STE_text, 8
        .set STE_len, 16
        .set STE_stmt, 24
        .set STE_SIZE, 32
        .set PD_used, 8
        .set ST_POOL_HALF, 0x100000
        .set EX_KEYMAX, 0x10000
        .set EX_MSG, 8192

        .section .rodata
        .balign 8
        .global ex_sv_zero, ex_sv_one
ex_sv_zero:     .quad SV_INT, 0, 0, 0
ex_sv_one:      .quad SV_INT, 1, 0, 0
ex_ordinals:    .ascii "thstndrd"

        .bss
        .balign 16
        .global ex_sql, ex_binds, ex_stmt, ex_tb, ex_last, ex_stop, ex_row, ex_rvec, rs_tb, rs_qual
        .global ex_sink
ex_sql:         .skip 16                // the running statement's SQL, for error messages
ex_binds:       .skip 16                // its bindings: values, count
ex_sink:        .skip 16                // where its rows go: function, context
ex_stmt:        .skip 8
ex_tb:          .skip 8
ex_last:        .skip 8                 // the last INSERT's rowid (PDO::lastInsertId)
ex_limit:       .skip 8                 // rows still to deliver, or -1 for no limit
ex_offset:      .skip 8                 // rows still to skip
ex_nout:        .skip 8                 // rows delivered
ex_stop:        .skip 8                 // a row handler sets it to end the walk
ex_handler:     .skip 8
ex_count:       .skip 8
ex_svec:        .skip 24                // the sorter's rows: array, count, capacity
ex_rvec:        .skip 24                // rowids for UPDATE and DELETE: array, count, capacity
st_n:           .skip 8
rs_tb:          .skip 8                 // the table names resolve against, or 0
rs_qual:        .skip 16                // the name that may qualify its columns
        .balign 16
pl_eq:          .skip 8 * (SQ_MAXCOL + 1)
st_tab:         .skip STE_SIZE * ST_SLOTS
ex_row:         .skip SV_SIZE * QX_MAXSLOT     // a table's row from 0, then excluded.* (Upsert.s) at
                                                // UP_XBASE; Query.s places its tables after both
ex_out:         .skip SV_SIZE * SQ_MAXCOL
ex_kv:          .skip SV_SIZE * (SQ_MAXIDXCOL + 1)
ex_key:         .skip EX_KEYMAX
ex_msg:         .skip EX_MSG

        .text

// ---------------------------------------------------------------------------------------------
// The statement cache
// ---------------------------------------------------------------------------------------------

// st_cache_clear(): forget every prepared statement, and the memory they took
fn st_cache_clear
        la      x0, st_tab
        mov     w1, #0
        mov     x2, #(STE_SIZE * ST_SLOTS)
        bl      memset
        la      x9, st_n
        str     xzr, [x9]
        la      x9, pd_stmt
        str     xzr, [x9, #PD_used]
        ret_fn

// st_hash(x0 p, x1 n) -> x0 = FNV-1a of the bytes
leaf st_hash
        ldr     x9, =0xcbf29ce484222325
        ldr     x10, =0x100000001b3
1:      cbz     x1, 2f
        ldrb    w11, [x0], #1
        eor     x9, x9, x11
        mul     x9, x9, x10
        sub     x1, x1, #1
        b       1b
2:      mov     x0, x9
        ret

// st_prepare(x0 sql, x1 len) -> x0 = the statement, ready to run: from the cache, or parsed and
// resolved now (and cached, unless it is DDL)
fn st_prepare
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        bl      st_hash
        mov     x21, x0
        and     x22, x21, #(ST_SLOTS - 1)
1:      la      x9, st_tab
        add     x23, x9, x22, lsl #5
        ldr     x9, [x23, #STE_stmt]
        cbz     x9, 5f
        ldr     x10, [x23, #STE_hash]
        cmp     x10, x21
        b.ne    2f
        ldr     x10, [x23, #STE_len]
        cmp     x10, x20
        b.ne    2f
        ldr     x0, [x23, #STE_text]
        mov     x1, x20
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 2f
        ldr     x0, [x23, #STE_stmt]
        b       9f
2:      add     x22, x22, #1
        and     x22, x22, #(ST_SLOTS - 1)
        b       1b
5:      la      x9, st_n                // a miss: room for it first
        ldr     x9, [x9]
        cmp     x9, #ST_MAX
        b.hs    6f
        la      x9, pd_stmt
        ldr     x9, [x9, #PD_used]
        mov     x10, #ST_POOL_HALF
        cmp     x9, x10
        b.lo    7f
6:      bl      st_cache_clear
        and     x22, x21, #(ST_SLOTS - 1)
        la      x9, st_tab
        add     x23, x9, x22, lsl #5
7:      la      x0, pd_stmt
        bl      px_pool_set
        mov     x0, x19
        mov     x1, x20
        bl      px_statement
        mov     x24, x0
        bl      ex_resolve
        ldr     x9, [x24, #ST_kind]
        cmp     x9, #SK_DELETE
        b.hi    8f
        mov     x0, x19
        mov     x1, x20
        bl      px_dup
        str     x21, [x23, #STE_hash]
        str     x0, [x23, #STE_text]
        str     x20, [x23, #STE_len]
        str     x24, [x23, #STE_stmt]
        la      x9, st_n
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
8:      mov     x0, x24
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running a statement
// ---------------------------------------------------------------------------------------------

// ex_reads(x0 sql, x1 len) -> x0 = 1 if the statement is a SELECT, which needs only SHARED: it
// begins with SELECT, or with a WITH clause that a SELECT follows (ex_reads_with)
leaf ex_reads
1:      cbz     x1, 8f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.eq    2f
        sub     w10, w9, #9             // tab, newline, vertical tab, form feed, return
        cmp     w10, #4
        b.hi    3f
2:      add     x0, x0, #1
        sub     x1, x1, #1
        b       1b
3:      cmp     x1, #6
        b.lo    .Lrd_with
        lit     x10, x11, "select"
        mov     x12, #0
4:      ldrb    w9, [x0, x12]
        orr     w9, w9, #0x20
        ldrb    w13, [x10, x12]
        cmp     w9, w13
        b.ne    .Lrd_with
        add     x12, x12, #1
        cmp     x12, #6
        b.lo    4b
        cmp     x1, #6
        b.eq    7f
        ldrb    w9, [x0, #6]            // "selected" is not SELECT
        cmp     w9, #'_'
        b.eq    8f
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    8f
        orr     w9, w9, #0x20
        sub     w10, w9, #'a'
        cmp     w10, #25
        b.ls    8f
7:      mov     x0, #1
        ret
8:      mov     x0, #0
        ret
.Lrd_with:
        cmp     x1, #5                  // "with" and at least the character after it
        b.lo    8b
        ldr     w9, [x0]
        orr     w9, w9, #0x20202020
        movz    w10, #0x6977            // "wi"
        movk    w10, #0x6874, lsl #16   // "th"
        cmp     w9, w10
        b.ne    8b
        ldrb    w9, [x0, #4]            // "without" is not WITH
        cmp     w9, #'_'
        b.eq    8b
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    8b
        orr     w9, w9, #0x20
        sub     w10, w9, #'a'
        cmp     w10, #25
        b.ls    8b
        add     x0, x0, #4
        sub     x1, x1, #4
        b       ex_reads_with

// ex_reads_with(x0 p, x1 n) -> x0 = 1 if the text after WITH goes on, past its tables, with
// SELECT or VALUES; 0 at INSERT, REPLACE, UPDATE, DELETE or the end. Only words outside every
// parenthesis count; quoted names, strings and comments are stepped over.
leaf ex_reads_with
        mov     x10, #0                 // depth
1:      cbz     x1, 8f
        ldrb    w9, [x0]
        cmp     w9, #'('
        b.ne    2f
        add     x10, x10, #1
        b       6f
2:      cmp     w9, #')'
        b.ne    3f
        sub     x10, x10, #1
        b       6f
3:      mov     w11, w9                 // a quote closes with itself, [ with ]
        cmp     w9, #0x27
        b.eq    31f
        cmp     w9, #'"'
        b.eq    31f
        cmp     w9, #'`'
        b.eq    31f
        mov     w11, #']'
        cmp     w9, #'['
        b.ne    4f
31:     add     x0, x0, #1
        sub     x1, x1, #1
32:     cbz     x1, 8f
        ldrb    w9, [x0]
        cmp     w9, w11
        b.eq    6f
        add     x0, x0, #1
        sub     x1, x1, #1
        b       32b
4:      cmp     x1, #2                  // -- to the end of the line, /* to */
        b.lo    5f
        ldrb    w12, [x0, #1]
        cmp     w9, #'-'
        b.ne    42f
        cmp     w12, #'-'
        b.ne    5f
41:     cbz     x1, 8f
        ldrb    w9, [x0]
        cmp     w9, #'\n'
        b.eq    6f
        add     x0, x0, #1
        sub     x1, x1, #1
        b       41b
42:     cmp     w9, #'/'
        b.ne    5f
        cmp     w12, #'*'
        b.ne    5f
        add     x0, x0, #2
        sub     x1, x1, #2
43:     cmp     x1, #2
        b.lo    8f
        ldrb    w9, [x0]
        ldrb    w12, [x0, #1]
        add     x0, x0, #1
        sub     x1, x1, #1
        cmp     w9, #'*'
        b.ne    43b
        cmp     w12, #'/'
        b.ne    43b
        b       6f
5:      cbnz    x10, 6f                 // a word outside the parentheses: its first seven
        cmp     w9, #'_'                // bytes, folded, as one number
        b.eq    50f
        orr     w12, w9, #0x20
        sub     w12, w12, #'a'
        cmp     w12, #25
        b.hi    6f
50:     mov     x11, #0
        mov     x12, #0                 // its length
51:     ldrb    w9, [x0, x12]
        orr     w13, w9, #0x20
        sub     w14, w13, #'a'
        cmp     w14, #25
        b.ls    52f
        sub     w14, w9, #'0'
        cmp     w14, #9
        b.ls    52f
        cmp     w9, #'_'
        b.ne    53f
52:     cmp     x12, #7
        b.hs    54f
        lsl     x15, x12, #3
        and     x13, x13, #0xff
        lsl     x13, x13, x15
        orr     x11, x11, x13
        b       55f
54:     mov     x11, #-1                // longer than any of them
55:     add     x12, x12, #1
        cmp     x12, x1
        b.lo    51b
53:     add     x0, x0, x12
        sub     x1, x1, x12
        ldr     x13, =0x7463656c6573    // select
        cmp     x11, x13
        b.eq    7f
        ldr     x13, =0x7365756c6176    // values
        cmp     x11, x13
        b.eq    7f
        ldr     x13, =0x747265736e69    // insert
        cmp     x11, x13
        b.eq    8f
        ldr     x13, =0x657461647075    // update
        cmp     x11, x13
        b.eq    8f
        ldr     x13, =0x6574656c6564    // delete
        cmp     x11, x13
        b.eq    8f
        ldr     x13, =0x6563616c706572  // replace
        cmp     x11, x13
        b.eq    8f
        b       1b
6:      add     x0, x0, #1
        sub     x1, x1, #1
        b       1b
7:      mov     x0, #1
        ret
8:      mov     x0, #0
        ret

// db_statement(x0 sql, x1 len, x2 bindings, x3 count, x4 sink, x5 context) -> x0 = rows changed
// (INSERT, UPDATE, DELETE), rows delivered (SELECT), or 0 (DDL). Bindings are values (SV_SIZE
// each) for the ? parameters, in order. A SELECT hands each row to sink(x0 context, x1 values,
// x2 count, x3 statement), which returns 1 to stop; the values last until it returns.
fn db_statement
        save    x19, x20
        save    x21, x22
        la      x9, ex_sql
        stp     x0, x1, [x9]
        la      x9, ex_binds
        stp     x2, x3, [x9]
        la      x9, ex_sink
        stp     x4, x5, [x9]
        bl      ex_reads                // x0, x1: the SQL, as this function received it
        mov     x19, x0
        la      x9, dt_now              // 'now' is read once per statement
        str     xzr, [x9]
        bl      qx_begin                // Query.s: a new execution
        cbnz    x19, 0f
        bl      tx_control              // BEGIN, COMMIT, ROLLBACK, SAVEPOINT, RELEASE, PRAGMA (Txn.s)
        mov     x21, x1
        cbnz    x0, 8f
0:      eor     x0, x19, #TX_WRITE
        bl      sq_begin
        bl      sc_check
        la      x9, ex_sql
        ldp     x0, x1, [x9]
        bl      st_prepare
        mov     x20, x0
        la      x9, ex_stmt
        str     x20, [x9]
        ldr     x9, [x20, #ST_nparam]
        la      x10, ex_binds
        ldr     x10, [x10, #8]
        cmp     x10, x9
        b.hi    .Lds_range
        ldr     x9, [x20, #ST_kind]
        mov     x0, x20
        cmp     x9, #SK_SELECT
        b.ne    1f
        bl      ex_select
        b       5f
1:      cmp     x9, #SK_INSERT
        b.ne    2f
        bl      ex_insert
        b       5f
2:      cmp     x9, #SK_UPDATE
        b.ne    3f
        bl      ex_update
        b       5f
3:      cmp     x9, #SK_DELETE
        b.ne    4f
        bl      ex_delete
        b       5f
4:      bl      ex_ddl
5:      mov     x21, x0
        ldr     x9, [x20, #ST_kind]     // changes() and total_changes()
        sub     x9, x9, #SK_INSERT
        cmp     x9, #(SK_DELETE - SK_INSERT)
        b.hi    50f
        la      x9, ex_changes
        str     x21, [x9]
        la      x9, ex_total_changes
        ldr     x10, [x9]
        add     x10, x10, x21
        str     x10, [x9]
50:     la      x9, fk_count            // foreign key violations it left (Constraint.s)
        ldr     x9, [x9]
        cbz     x9, 51f
        bl      fk_stmt_end
51:     cbnz    x19, 6f
        bl      sq_commit
        b       7f
6:      bl      sq_end
7:      ldr     x9, [x20, #ST_kind]
        cmp     x9, #SK_DELETE
        b.ls    8f
        bl      sc_invalidate           // our own DDL: read the schema again next time
8:      la      x9, ex_sql
        stp     xzr, xzr, [x9]
        mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn
.Lds_range:
        sq_error "SQLSTATE[HY000]: General error: 25 column index out of range"

// ed_put(x0 dst, x1 src, x2 n) -> x0: as much as fits in ex_msg
fn ed_put
        la      x9, ex_msg
        mov     x10, #(EX_MSG - 2)
        add     x9, x9, x10
        sub     x9, x9, x0
        cmp     x2, x9
        csel    x2, x2, x9, ls
        add     x9, x0, x2
        str     x9, [sp, #-16]!
        bl      memcpy
        ldr     x0, [sp], #16
        ret_fn

// ex_decorate(x0 message, x1 len) -> x0, x1: the message as Laravel's QueryException words it,
// "<message> (Connection: sqlite, SQL: <the SQL, each ? replaced by its binding>)"
fn ex_decorate
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        la      x9, ex_sql              // once: an error while decorating is not decorated again
        ldp     x21, x22, [x9]
        stp     xzr, xzr, [x9]
        la      x9, ex_binds
        ldp     x23, x24, [x9]
        cmp     x20, #2048
        mov     x9, #2048
        csel    x2, x20, x9, ls
        la      x0, ex_msg
        mov     x1, x19
        bl      ed_put
        lit     x1, x2, " (Connection: sqlite, SQL: "
        bl      ed_put
        mov     x26, x0
        mov     x19, #0                 // position in the SQL
        mov     x20, #0                 // the next binding
1:      cmp     x19, x22
        b.hs    6f
        ldrb    w9, [x21, x19]
        cmp     w9, #'?'
        b.ne    5f
        cmp     x20, x24
        b.hs    5f
        add     x25, x23, x20, lsl #5
        add     x20, x20, #1
        ldr     x11, [x25, #SV_type]
        cbz     x11, 5f                 // NULL leaves the ? (Str::replaceArray)
        cmp     x11, #SV_INT
        b.ne    2f
        ldr     x0, [x25, #SV_i]
        la      x1, sv_tmp
        bl      sv_fmt_int
        mov     x2, x0
        la      x1, sv_tmp
        b       4f
2:      cmp     x11, #SV_REAL
        b.ne    3f
        ldr     d0, [x25, #SV_i]
        la      x0, sv_tmp
        bl      sv_fmt_real
        mov     x2, x0
        la      x1, sv_tmp
        b       4f
3:      ldp     x1, x2, [x25, #SV_i]
4:      mov     x0, x26
        bl      ed_put
        mov     x26, x0
        add     x19, x19, #1
        b       1b
5:      mov     x0, x26
        add     x1, x21, x19
        mov     x2, #1
        bl      ed_put
        mov     x26, x0
        add     x19, x19, #1
        b       1b
6:      mov     w9, #')'
        strb    w9, [x26], #1
        la      x0, ex_msg
        sub     x1, x26, x0
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sql_abort_cleanup(): from the exception handler. No statement is running any more.
fn sql_abort_cleanup
        la      x9, px_lenient
        str     xzr, [x9]
        la      x0, pd_stmt
        bl      px_pool_set
        la      x9, ex_sql
        stp     xzr, xzr, [x9]
        la      x9, ex_stop
        str     xzr, [x9]
        la      x9, bt_stop
        str     xzr, [x9]
        la      x9, cn_nb
        str     xzr, [x9]
        bl      fk_reset
        ret_fn

// ---------------------------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------------------------

// ex_fail3(x0 t1, x1 l1, x2 name, x3 nlen, x4 t2, x5 l2): "SQLSTATE[HY000]: General error: 1
// <t1><name><t2>", as SQLite reports a statement it cannot prepare
fn ex_fail3
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        bl      px_err_start
        b       ex_msg3

// ex_refuse3(x0 t1, x1 l1, x2 name, x3 nlen, x4 t2, x5 l2): "SQLSTATE[HY000]: General error:
// <t1><name><t2>", for what this driver does not do
fn ex_refuse3
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: "
        bl      sq_append
ex_msg3:
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        mov     x1, x21
        cmp     x22, #256
        mov     x9, #256
        csel    x2, x22, x9, ls
        bl      sq_append
        mov     x1, x23
        mov     x2, x24
        bl      sq_append
        bl      px_err_end

// ex_mismatch(): SQLITE_MISMATCH
fn ex_mismatch
        sq_error "SQLSTATE[HY000]: General error: 20 datatype mismatch"

// ---------------------------------------------------------------------------------------------
// Resolving names
// ---------------------------------------------------------------------------------------------

// ex_resolve(x0 stmt): names to columns, and an access path. DDL is resolved when it runs.
fn ex_resolve
        save    x19, x20
        mov     x19, x0
        bl      qx_reset
        la      x9, rs_tb
        str     xzr, [x9]
        ldr     x9, [x19, #ST_kind]
        cmp     x9, #SK_SELECT
        b.ne    1f
        bl      rs_select
        b       9f
1:      cmp     x9, #SK_INSERT
        b.ne    2f
        ldr     x9, [x19, #ST_ins]      // OR, SELECT, DEFAULT VALUES, ON CONFLICT (Upsert.s)
        cbnz    x9, 11f
        bl      rs_insert
        b       9f
11:     bl      up_resolve
        b       9f
2:      cmp     x9, #SK_UPDATE
        b.ne    3f
        bl      rs_update
        b       9f
3:      cmp     x9, #SK_DELETE
        b.ne    9f
        bl      rs_delete
9:      restore x19, x20
        ret_fn

// rs_table(x0 stmt, x1 1 to write) -> x0 = its table, which names now resolve against
fn rs_table
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        cbz     x0, .Lrt_none
        mov     x21, x0
        ldr     x9, [x21, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.ne    .Lrt_unusable
        cbz     x20, 1f
        tst     x9, #TBF_SYSTEM
        b.ne    .Lrt_system
        tst     x9, #TBF_READONLY
        b.ne    .Lrt_readonly
1:      str     x21, [x19, #ST_table]
        la      x9, rs_tb
        str     x21, [x9]
        ldp     x10, x11, [x19, #ST_alias]
        cbnz    x10, 2f
        ldp     x10, x11, [x19, #ST_name]
2:      la      x9, rs_qual
        stp     x10, x11, [x9]
        mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrt_none:
        lit     x0, x1, "no such table: "
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
.Lrt_system:
        lit     x0, x1, "table sqlite_master may not be modified"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
.Lrt_unusable:
        lit     x0, x1, "this driver cannot read "
        b       1f
.Lrt_readonly:
        lit     x0, x1, "this driver cannot write to "
1:      ldp     x2, x3, [x21, #TB_name]
        ldp     x4, x5, [x21, #TB_why]
        stp     x4, x5, [sp, #-16]!
        mov     x19, x0
        mov     x20, x1
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: "
        bl      sq_append
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        ldp     x1, x2, [x21, #TB_name]
        bl      sq_append
        lit     x1, x2, " because of "
        bl      sq_append
        ldp     x1, x2, [sp], #16
        bl      sq_append
        bl      px_err_end

// rs_isrowid(x0 name, x1 len) -> x0 = 1 for rowid, oid or _rowid_
fn rs_isrowid
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "rowid"
        bl      memieq
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "oid"
        bl      memieq
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "_rowid_"
        bl      memieq
9:      restore x19, x20
        ret_fn

// rs_slot(x0 name, x1 len, x2 table) -> x0 = the column's slot (ncols for the rowid), or -1
fn rs_slot
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      sc_column
        tbz     x0, #63, 9f
        mov     x0, x19
        mov     x1, x20
        bl      rs_isrowid
        cbz     x0, 8f
        ldr     x0, [x21, #TB_ncols]
        b       9f
8:      mov     x0, #-1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rs_colname(x0 slot, x1 table) -> x0, x1 = the name SQLite gives a result column that is just
// that column: as declared; the rowid is named after the INTEGER PRIMARY KEY, if there is one
fn rs_colname
        ldr     x9, [x1, #TB_ncols]
        cmp     x0, x9
        b.lo    1f
        ldr     x0, [x1, #TB_ipk]
        tbz     x0, #63, 1f
        lit     x0, x1, "rowid"
        ret_fn
1:      ldr     x9, [x1, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x0, x10, x9
        ldp     x0, x1, [x9, #CO_name]
        ret_fn

// rs_aff(x0 node) -> x0 = its affinity (sqlite3ExprAffinity): a column's, a CAST's type's, the
// operand's under COLLATE, a subquery's first column's; AFF_NONE for anything else
leaf rs_aff
1:      ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL
        b.eq    2f
        cmp     x9, #EK_CAST
        b.eq    2f
        cmp     x9, #EK_COLLATE
        b.ne    3f
        ldr     x0, [x0, #EX_a]
        b       1b
2:      ldr     x0, [x0, #EX_b]
        ret
3:      cmp     x9, #EK_SUBQ
        b.ne    4f
        ldr     x0, [x0, #EX_a]         // the statement's first result column
        ldr     x9, [x0, #ST_outer]     // a compound's: its last SELECT's (sqlite3's x.pSelect)
        cbz     x9, 32f
31:     mov     x0, x9
        ldr     x9, [x0, #ST_compound]
        cbnz    x9, 31b
32:     ldr     x0, [x0, #ST_cols]
        ldr     x0, [x0, #RC_expr]
        b       1b
4:      mov     x0, #AFF_NONE
        ret

// rs_cmpaff(x0 left, x1 right) -> x0 = the affinity a comparison applies (sqlite3CompareAffinity):
// two columns, numeric if either is; one column, its own; none, none
fn rs_cmpaff
        save    x19, x20
        mov     x19, x1
        bl      rs_aff
        mov     x20, x0
        mov     x0, x19
        bl      rs_aff
        cbz     x20, 2f
        cbz     x0, 1f
        cmp     x20, #AFF_NUMERIC
        ccmp    x0, #AFF_NUMERIC, #2, lo
        mov     x9, #AFF_NUMERIC
        mov     x10, #AFF_BLOB
        csel    x0, x10, x9, lo
        b       9f
1:      mov     x0, x20
2:
9:      restore x19, x20
        ret_fn

// rs_expr(x0 node): resolve every name in the expression
fn rs_expr
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_NAME
        b.eq    .Lrs_name
        cmp     x9, #EK_CMP
        b.eq    1f
        cmp     x9, #EK_IS
        b.ne    2f
1:      ldr     x0, [x19, #EX_a]
        ldr     x1, [x19, #EX_b]
        bl      qs_rowvalue             // Subquery.s: (SELECT a, b) is a row value
        ldr     x0, [x19, #EX_a]
        bl      rs_expr
        ldr     x0, [x19, #EX_b]
        bl      rs_expr
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x19, #EX_b]
        bl      rs_cmpcoll
        str     x0, [x19, #EX_e]
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x19, #EX_b]
        bl      rs_cmpaff
        str     x0, [x19, #EX_d]
        b       9f
2:      cmp     x9, #EK_AND
        b.eq    3f
        cmp     x9, #EK_OR
        b.eq    3f
        cmp     x9, #EK_LIKE
        b.ne    4f
3:      ldr     x0, [x19, #EX_a]
        bl      rs_expr
        ldr     x0, [x19, #EX_b]
        bl      rs_expr
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_LIKE
        b.ne    9f
        ldr     x0, [x19, #EX_d]
        cbz     x0, 9f
        bl      rs_expr
        b       9f
4:      cmp     x9, #EK_NOT
        b.eq    5f
        cmp     x9, #EK_NEG
        b.eq    5f
        cmp     x9, #EK_ISNULL
        b.ne    6f
5:      ldr     x0, [x19, #EX_a]
        bl      rs_expr
        b       9f
6:      cmp     x9, #EK_IN
        b.ne    7f
        ldr     x0, [x19, #EX_a]
        bl      rs_expr
        mov     x20, #0
61:     ldr     x9, [x19, #EX_c]
        cmp     x20, x9
        b.hs    62f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x20, lsl #3]
        bl      rs_expr
        add     x20, x20, #1
        b       61b
62:     ldr     x0, [x19, #EX_a]
        mov     x1, x0
        bl      rs_cmpcoll
        mov     x20, x0
        ldr     x0, [x19, #EX_a]
        bl      rs_aff
        orr     x0, x0, x20, lsl #8     // affinity | collation << 8
        str     x0, [x19, #EX_e]
        b       9f
7:      cmp     x9, #EK_ARITH
        b.lo    71f
        mov     x0, x19                 // everything from EK_ARITH on: Func.s
        bl      fx_resolve
        b       9f
71:     cmp     x9, #EK_COUNT
        b.ne    9f
        mov     x0, x19                 // count(*): Query.s
        bl      qx_resolve_agg
9:      restore x21, x22
        restore x19, x20
        ret_fn

.Lrs_name:
        la      x9, qx_curq             // inside a SELECT Query.s resolves
        ldr     x9, [x9]
        cbz     x9, 0f
        mov     x0, x19
        bl      qx_resolve_name
        b       9b
0:      ldr     x9, [x19, #EX_c]        // table.column: the table must be ours
        cbz     x9, 1f
        la      x10, rs_tb
        ldr     x10, [x10]
        cbz     x10, .Lrs_nocol
        ldp     x0, x1, [x19, #EX_c]
        la      x9, rs_qual
        ldp     x2, x3, [x9]
        bl      memieq
        cbz     x0, .Lrs_nocol
1:      la      x9, rs_tb
        ldr     x21, [x9]
        cbz     x21, 3f
        ldp     x0, x1, [x19, #EX_a]
        mov     x2, x21
        bl      rs_slot
        tbnz    x0, #63, 3f
        mov     x20, x0
        mov     x10, #AFF_INTEGER       // the rowid
        mov     x11, #0
        ldr     x9, [x21, #TB_ncols]
        cmp     x20, x9
        b.hs    2f
        ldr     x9, [x21, #TB_cols]
        mov     x12, #CO_SIZE
        madd    x9, x20, x12, x9
        ldr     x10, [x9, #CO_aff]
        ldr     x11, [x9, #CO_coll]
2:      mov     x9, #EK_COL
        str     x9, [x19, #EX_op]
        stp     x20, x10, [x19, #EX_a]
        stp     x11, xzr, [x19, #EX_c]
        b       9b
3:      ldr     x9, [x19, #EX_c]        // TRUE and FALSE, when no column has the name
        cbnz    x9, .Lrs_nocol
        ldp     x0, x1, [x19, #EX_a]
        lit     x2, x3, "TRUE"
        bl      memieq
        la      x10, ex_sv_one
        cbnz    x0, 4f
        ldp     x0, x1, [x19, #EX_a]
        lit     x2, x3, "FALSE"
        bl      memieq
        cbz     x0, .Lrs_nocol
        la      x10, ex_sv_zero
4:      mov     x9, #EK_LIT
        str     x9, [x19, #EX_op]
        str     x10, [x19, #EX_a]
        b       9b
.Lrs_nocol:
        mov     x0, x19                 // excluded.column, in DO UPDATE (Upsert.s)
        bl      up_excluded
        cbnz    x0, 9b
        bl      px_err_start
        lit     x1, x2, "no such column: "
        bl      sq_append
        ldr     x9, [x19, #EX_c]
        cbz     x9, 1f
        ldp     x1, x2, [x19, #EX_c]
        cmp     x2, #256
        mov     x9, #256
        csel    x2, x2, x9, ls
        bl      sq_append
        mov     w9, #'.'
        strb    w9, [x0], #1
1:      ldp     x1, x2, [x19, #EX_a]
        cmp     x2, #256
        mov     x9, #256
        csel    x2, x2, x9, ls
        bl      sq_append
        bl      px_err_end

// rs_noscope(x0 node): resolve with no table in scope (VALUES, LIMIT, OFFSET)
fn rs_noscope
        save    x19, x20
        la      x9, rs_tb
        ldr     x19, [x9]
        str     xzr, [x9]
        bl      rs_expr
        la      x9, rs_tb
        str     x19, [x9]
        restore x19, x20
        ret_fn

// rs_select(x0 stmt)
fn rs_select
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x9, [x19, #ST_complex]  // past one table: Query.s
        cbnz    x9, 01f
        bl      qx_wants                // and ORDER BY, IN and ranges, which it reads by index
        cbnz    x0, 01f
        mov     x0, x19
        b       0f
01:     mov     x0, x19
        bl      qx_resolve_top
        b       .Lrsel_done
0:
        mov     x20, #0                 // the table
        ldr     x9, [x19, #ST_name]
        cbz     x9, 1f
        mov     x1, #0
        bl      rs_table
        mov     x20, x0
1:      ldr     x9, [x19, #ST_star]
        cbz     x9, .Lrsel_list
        cbnz    x20, 2f
        lit     x0, x1, "no tables specified"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
2:      ldr     x21, [x20, #TB_ncols]   // *: every column, as a column reference
        mov     x9, #RC_SIZE
        mul     x0, x21, x9
        bl      px_alloc
        mov     x22, x0
        stp     x21, x22, [x19, #ST_ncol]
        mov     x23, #0
3:      cmp     x23, x21
        b.hs    .Lrsel_where
        mov     x0, #EK_COL
        bl      px_node
        ldr     x9, [x20, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x23, x10, x9
        ldr     x10, [x9, #CO_aff]
        ldr     x11, [x9, #CO_coll]
        stp     x23, x10, [x0, #EX_a]
        str     x11, [x0, #EX_c]
        mov     x10, #RC_SIZE
        madd    x24, x23, x10, x22
        str     x0, [x24, #RC_expr]
        ldp     x10, x11, [x9, #CO_name]
        stp     x10, x11, [x24, #RC_name]
        add     x23, x23, #1
        b       3b
.Lrsel_list:
        ldp     x21, x22, [x19, #ST_ncol]
        cmp     x21, #SQ_MAXCOL
        b.ls    4f
        lit     x0, x1, "too many columns in result set"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
4:      mov     x23, #0
5:      cmp     x23, x21
        b.hs    .Lrsel_where
        mov     x9, #RC_SIZE
        madd    x24, x23, x9, x22
        ldr     x0, [x24, #RC_expr]
        ldr     x9, [x19, #ST_count]    // count(*) on its own is the statement's whole point
        cbnz    x9, 6f
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COUNT
        b.ne    51f
        lit     x0, x1, "count(*) is supported only as the only result column"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_refuse3
51:     bl      rs_expr
        ldr     x9, [x24, #RC_alias]
        cbnz    x9, 6f
        ldr     x0, [x24, #RC_expr]
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL
        b.ne    6f
        ldr     x0, [x0, #EX_a]
        mov     x1, x20
        bl      rs_colname
        stp     x0, x1, [x24, #RC_name]
6:      add     x23, x23, #1
        b       5b
.Lrsel_where:
        ldr     x0, [x19, #ST_where]
        cbz     x0, 7f
        bl      rs_expr
7:      mov     x0, x19
        bl      rs_order
        ldr     x0, [x19, #ST_limit]
        cbz     x0, 8f
        bl      rs_noscope
8:      ldr     x0, [x19, #ST_offset]
        cbz     x0, 81f
        bl      rs_noscope
81:     mov     x0, x19
        bl      ex_plan
.Lrsel_done:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// rs_order(x0 stmt): ORDER BY terms. A whole number is a result column (from 1); a bare name
// is a result column's alias first, then a column of the table.
fn rs_order
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, #0
1:      ldr     x9, [x19, #ST_norder]
        cmp     x20, x9
        b.hs    9f
        ldr     x9, [x19, #ST_order]
        add     x21, x9, x20, lsl #4    // (expression, desc)
        ldr     x22, [x21]
        ldr     x9, [x22, #EX_op]
        cmp     x9, #EK_LIT
        b.ne    3f
        ldr     x10, [x22, #EX_a]
        ldr     x11, [x10, #SV_type]
        cmp     x11, #SV_INT
        b.ne    5f
        ldr     x23, [x10, #SV_i]       // ORDER BY 2
        ldr     x9, [x19, #ST_ncol]
        sub     x10, x23, #1
        cmp     x10, x9
        b.hs    .Lro_range
2:      ldr     x9, [x19, #ST_cols]
        mov     x11, #RC_SIZE
        madd    x9, x10, x11, x9
        ldr     x9, [x9, #RC_expr]
        str     x9, [x21]
        b       6f
3:      cmp     x9, #EK_NAME
        b.ne    5f
        ldr     x9, [x22, #EX_c]
        cbnz    x9, 5f
        mov     x23, #0                 // an alias?
4:      ldr     x9, [x19, #ST_ncol]
        cmp     x23, x9
        b.hs    5f
        ldr     x9, [x19, #ST_cols]
        mov     x11, #RC_SIZE
        madd    x24, x23, x11, x9
        ldr     x9, [x24, #RC_alias]
        cbz     x9, 41f
        ldp     x0, x1, [x22, #EX_a]
        ldp     x2, x3, [x24, #RC_name]
        bl      memieq
        cbz     x0, 41f
        mov     x10, x23
        b       2b
41:     add     x23, x23, #1
        b       4b
5:      mov     x0, x22
        bl      rs_expr
6:      ldr     x0, [x21]
        mov     x1, x0
        bl      rs_cmpcoll              // a collation this driver knows
        add     x20, x20, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lro_range:     // "1st ORDER BY term out of range - should be between 1 and 3"
        bl      px_err_start
        mov     x21, x0
        add     x0, x20, #1
        mov     x1, x21
        bl      u64_to_dec
        add     x21, x21, x0
        add     x9, x20, #1
        mov     x10, #10
        udiv    x11, x9, x10
        msub    x12, x11, x10, x9       // last digit
        udiv    x13, x11, x10
        msub    x13, x13, x10, x11      // the tens
        cmp     x12, #4
        csel    x12, xzr, x12, hs
        cmp     x13, #1
        csel    x12, xzr, x12, eq
        la      x9, ex_ordinals
        add     x9, x9, x12, lsl #1
        ldrh    w10, [x9]
        strh    w10, [x21], #2
        mov     x0, x21
        lit     x1, x2, " ORDER BY term out of range - should be between 1 and "
        bl      sq_append
        mov     x21, x0
        ldr     x0, [x19, #ST_ncol]
        mov     x1, x21
        bl      u64_to_dec
        add     x0, x21, x0
        bl      px_err_end

// rs_insert(x0 stmt): the table, the column each value goes to (ST_ilist), the values
fn rs_insert
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x1, #1
        bl      rs_table
        mov     x20, x0
        ldr     x21, [x19, #ST_nvals]
        lsl     x0, x21, #3
        bl      px_alloc
        str     x0, [x19, #ST_ilist]
        mov     x22, x0
        ldr     x9, [x19, #ST_cols]
        cbnz    x9, 3f
        ldr     x9, [x20, #TB_ncols]    // no column list: every column, in order
        cmp     x21, x9
        b.ne    .Lri_count
        mov     x23, #0
1:      cmp     x23, x21
        b.hs    .Lri_values
        str     x23, [x22, x23, lsl #3]
        add     x23, x23, #1
        b       1b
3:      ldr     x9, [x19, #ST_ncol]
        cmp     x21, x9
        b.ne    .Lri_listcount
        mov     x23, #0
4:      cmp     x23, x21
        b.hs    .Lri_values
        ldr     x9, [x19, #ST_cols]
        add     x24, x9, x23, lsl #4
        ldp     x0, x1, [x24]
        mov     x2, x20
        bl      rs_slot
        tbnz    x0, #63, .Lri_nocol
        str     x0, [x22, x23, lsl #3]
        add     x23, x23, #1
        b       4b
.Lri_values:
        mov     x23, #0                 // rows
5:      ldr     x9, [x19, #ST_nrows]
        cmp     x23, x9
        b.hs    9f
        ldr     x9, [x19, #ST_rows]
        ldr     x24, [x9, x23, lsl #3]
        mov     x22, #0
6:      cmp     x22, x21
        b.hs    7f
        ldr     x0, [x24, x22, lsl #3]
        bl      rs_noscope
        add     x22, x22, #1
        b       6b
7:      add     x23, x23, #1
        b       5b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lri_nocol:
        bl      px_err_start
        mov     x19, x24
        lit     x1, x2, "table "
        bl      sq_append
        ldp     x1, x2, [x20, #TB_name]
        bl      sq_append
        lit     x1, x2, " has no column named "
        bl      sq_append
        ldp     x1, x2, [x19]
        cmp     x2, #256
        mov     x9, #256
        csel    x2, x2, x9, ls
        bl      sq_append
        bl      px_err_end
.Lri_count:     // "table users has 6 columns but 5 values were supplied"
        bl      px_err_start
        lit     x1, x2, "table "
        bl      sq_append
        ldp     x1, x2, [x20, #TB_name]
        bl      sq_append
        lit     x1, x2, " has "
        bl      sq_append
        mov     x23, x0
        ldr     x0, [x20, #TB_ncols]
        mov     x1, x23
        bl      u64_to_dec
        add     x0, x23, x0
        lit     x1, x2, " columns but "
        bl      sq_append
        mov     x23, x0
        mov     x0, x21
        mov     x1, x23
        bl      u64_to_dec
        add     x0, x23, x0
        lit     x1, x2, " values were supplied"
        bl      sq_append
        bl      px_err_end
.Lri_listcount: // "5 values for 4 columns"
        bl      px_err_start
        mov     x23, x0
        mov     x0, x21
        mov     x1, x23
        bl      u64_to_dec
        add     x0, x23, x0
        lit     x1, x2, " values for "
        bl      sq_append
        mov     x23, x0
        ldr     x0, [x19, #ST_ncol]
        mov     x1, x23
        bl      u64_to_dec
        add     x0, x23, x0
        lit     x1, x2, " columns"
        bl      sq_append
        bl      px_err_end

// rs_update(x0 stmt): the table, each assignment's column, the expressions, the WHERE
fn rs_update
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x1, #1
        bl      rs_table
        mov     x20, x0
        mov     x21, #0
1:      ldr     x9, [x19, #ST_ncol]
        cmp     x21, x9
        b.hs    3f
        ldr     x9, [x19, #ST_cols]
        add     x22, x9, x21, lsl #5
        ldp     x0, x1, [x22, #AS_name]
        mov     x2, x20
        bl      rs_slot
        tbnz    x0, #63, .Lru_nocol
        str     x0, [x22, #AS_slot]
        ldr     x0, [x22, #AS_expr]
        bl      rs_expr
        add     x21, x21, #1
        b       1b
3:      ldr     x0, [x19, #ST_where]
        cbz     x0, 4f
        bl      rs_expr
4:      mov     x0, x19
        bl      ex_plan
        restore x21, x22
        restore x19, x20
        ret_fn
.Lru_nocol:
        lit     x0, x1, "no such column: "
        ldp     x2, x3, [x22, #AS_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// rs_delete(x0 stmt)
fn rs_delete
        save    x19, x20
        mov     x19, x0
        mov     x1, #1
        bl      rs_table
        ldr     x0, [x19, #ST_where]
        cbz     x0, 1f
        bl      rs_expr
1:      mov     x0, x19
        bl      ex_plan
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The access path
// ---------------------------------------------------------------------------------------------

// pl_const(x0 node) -> x0 = 1 if its value does not depend on the row
fn pl_const
1:      ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_PARAM
        b.eq    8f
        cmp     x9, #EK_LIT
        b.eq    8f
        cmp     x9, #EK_NEG
        b.ne    9f
        ldr     x0, [x0, #EX_a]
        b       1b
8:      mov     x0, #1
        ret_fn
9:      mov     x0, #0
        ret_fn

// pl_try(x0 column side, x1 value side): column = constant goes into pl_eq
fn pl_try
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_COL
        b.ne    9f
        mov     x0, x20
        bl      pl_const
        cbz     x0, 9f
        ldr     x9, [x19, #EX_a]
        la      x10, pl_eq
        ldr     x11, [x10, x9, lsl #3]
        cbnz    x11, 9f
        str     x20, [x10, x9, lsl #3]
9:      restore x19, x20
        ret_fn

// pl_walk(x0 node): the equalities among WHERE's AND-ed terms
fn pl_walk
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x0, [x19, #EX_a]
        bl      pl_walk
        ldr     x0, [x19, #EX_b]
        bl      pl_walk
        b       9f
1:      cmp     x9, #EK_CMP
        b.ne    9f
        ldr     x9, [x19, #EX_c]
        cmp     x9, #CMP_EQ
        b.ne    9f
        ldr     x9, [x19, #EX_e]        // an index is in BINARY order
        cbnz    x9, 9f
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x19, #EX_b]
        bl      pl_try
        ldr     x0, [x19, #EX_b]
        ldr     x1, [x19, #EX_a]
        bl      pl_try
9:      restore x19, x20
        ret_fn

// ex_plan(x0 stmt): ST_access and its keys, and ST_sorted
fn ex_plan
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        str     xzr, [x19, #ST_access]
        str     xzr, [x19, #ST_anks]
        ldr     x20, [x19, #ST_table]
        cbz     x20, .Lpl_sorted
        ldr     x21, [x20, #TB_ncols]
        la      x0, pl_eq
        mov     w1, #0
        add     x2, x21, #1
        lsl     x2, x2, #3
        bl      memset
        ldr     x0, [x19, #ST_where]
        cbz     x0, .Lpl_sorted
        bl      pl_walk
        la      x22, pl_eq
        ldr     x9, [x20, #TB_ipk]      // the rowid, by any name
        tbnz    x9, #63, 1f
        ldr     x0, [x22, x9, lsl #3]
        cbnz    x0, 2f
1:      ldr     x0, [x22, x21, lsl #3]
        cbz     x0, 3f
2:      mov     x23, x0
        mov     x0, #8
        bl      px_alloc
        str     x23, [x0]
        str     x0, [x19, #ST_akeys]
        mov     x9, #1
        str     x9, [x19, #ST_anks]
        mov     x9, #AC_ROWID
        str     x9, [x19, #ST_access]
        b       .Lpl_sorted
3:      ldr     x23, [x20, #TB_index]   // the index whose leading columns are most covered
        mov     x24, #0
        mov     x25, #0
4:      cbz     x23, 6f
        ldr     x9, [x23, #IX_flags]
        cbnz    x9, 5f
        ldr     x10, [x23, #IX_ncols]
        mov     x11, #0
41:     cmp     x11, x10
        b.hs    42f
        add     x12, x23, #IX_cols
        ldr     x12, [x12, x11, lsl #3]
        ldr     x13, [x22, x12, lsl #3]
        cbz     x13, 42f
        add     x11, x11, #1
        b       41b
42:     cmp     x11, x24
        b.ls    5f
        mov     x24, x11
        mov     x25, x23
5:      ldr     x23, [x23, #IX_next]
        b       4b
6:      cbz     x24, .Lpl_sorted
        lsl     x0, x24, #3
        bl      px_alloc
        mov     x26, x0
        mov     x11, #0
7:      cmp     x11, x24
        b.hs    8f
        add     x12, x25, #IX_cols
        ldr     x12, [x12, x11, lsl #3]
        ldr     x13, [x22, x12, lsl #3]
        str     x13, [x26, x11, lsl #3]
        add     x11, x11, #1
        b       7b
8:      str     x26, [x19, #ST_akeys]
        str     x24, [x19, #ST_anks]
        str     x25, [x19, #ST_aindex]
        mov     x9, #AC_INDEX
        str     x9, [x19, #ST_access]
.Lpl_sorted:    // no sort needed: no ORDER BY, one row at most, or rowid order from a scan
        mov     x26, #1
        ldr     x9, [x19, #ST_norder]
        cbz     x9, 9f
        ldr     x10, [x19, #ST_access]
        cmp     x10, #AC_ROWID
        b.eq    9f
        mov     x26, #0
        cmp     x9, #1
        b.ne    9f
        cmp     x10, #AC_SCAN
        b.ne    9f
        cbz     x20, 9f
        ldr     x11, [x19, #ST_order]
        ldr     x12, [x11, #8]
        cbnz    x12, 9f
        ldr     x12, [x11]
        ldr     x13, [x12, #EX_op]
        cmp     x13, #EK_COL
        b.ne    9f
        ldr     x13, [x12, #EX_a]
        ldr     x14, [x20, #TB_ncols]
        cmp     x13, x14
        b.eq    81f
        ldr     x14, [x20, #TB_ipk]
        cmp     x13, x14
        b.ne    9f
81:     mov     x26, #1
9:      str     x26, [x19, #ST_sorted]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------------------------

// ex_load(x0 payload, x1 bytes, x2 rowid, x3 table): the row into ex_row. Columns the record
// does not have (added by ALTER TABLE since) take their DEFAULT; the INTEGER PRIMARY KEY, stored
// as NULL, and the slot after the last column are the rowid.
fn ex_load
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x2
        mov     x20, x3
        ldr     x21, [x20, #TB_ncols]
        la      x2, ex_row
        mov     x3, x21
        bl      rec_decode
        mov     x22, x0
        ldr     x23, [x20, #TB_cols]
        mov     x24, x22
1:      cmp     x24, x21
        b.hs    3f
        la      x9, ex_row
        add     x0, x9, x24, lsl #5
        mov     x10, #CO_SIZE
        madd    x11, x24, x10, x23
        ldr     x12, [x11, #CO_dkind]
        cmp     x12, #1
        b.ne    2f
        add     x1, x11, #CO_dval
        svcopy  x0, x1
        b       21f
2:      svnull  x0
21:     add     x24, x24, #1
        b       1b
3:      mov     x24, #0                 // REAL columns hand out REALs, however they are stored
4:      cmp     x24, x22
        b.hs    5f
        mov     x10, #CO_SIZE
        madd    x11, x24, x10, x23
        ldr     x12, [x11, #CO_aff]
        cmp     x12, #AFF_REAL
        b.ne    41f
        la      x9, ex_row
        add     x0, x9, x24, lsl #5
        ldr     x13, [x0, #SV_type]
        cmp     x13, #SV_INT
        b.ne    41f
        ldr     x13, [x0, #SV_i]
        scvtf   d0, x13
        mov     x13, #SV_REAL
        str     x13, [x0, #SV_type]
        str     d0, [x0, #SV_i]
41:     add     x24, x24, #1
        b       4b
5:      la      x9, ex_row
        mov     x10, #SV_INT
        add     x11, x9, x21, lsl #5
        stp     x10, x19, [x11]
        ldr     x12, [x20, #TB_ipk]
        tbnz    x12, #63, 9f
        add     x11, x9, x12, lsl #5
        stp     x10, x19, [x11]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_fetch(x0 table, x1 rowid) -> x0 = 1 if the row is there, and then it is in ex_row
fn ex_fetch
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #TB_root]
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 8f
        mov     x21, x0
        bl      bt_leaf
        mov     x2, x21
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        mov     x3, x19
        bl      ex_load
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ex_true(x0 node) -> x0 = 1 if the expression is true for the row (not false, not NULL)
fn ex_true
        sub     sp, sp, #32
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        bl      sv_truth
        add     sp, sp, #32
        cmp     x0, #1
        cset    x0, eq
        ret_fn

// ex_offer(): the row in ex_row to the handler, if WHERE accepts it
fn ex_offer
        la      x9, ex_stmt
        ldr     x9, [x9]
        ldr     x0, [x9, #ST_where]
        cbz     x0, 1f
        bl      ex_true
        cbz     x0, 9f
1:      la      x9, ex_handler
        ldr     x9, [x9]
        blr     x9
9:      ret_fn

// ex_scan_cb(x0 page, x1 header): every row on a leaf, for bt_each
fn ex_scan_cb
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        la      x9, ex_tb
        ldr     x3, [x9]
        bl      ex_load
        bl      ex_offer
        la      x9, ex_stop
        ldr     x9, [x9]
        cbnz    x9, 8f
        add     x22, x22, #1
        b       1b
8:      mov     x9, #1
        la      x10, bt_stop
        str     x9, [x10]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ex_seek_key(x0 stmt) -> x0 = the index key to seek, x1 = its bytes; x0 = 0 when a key value
// is NULL, which no row can equal. Each value takes its column's affinity first.
fn ex_seek_key
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #ST_aindex]
        ldr     x21, [x19, #ST_table]
        ldr     x22, [x19, #ST_anks]
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    3f
        ldr     x9, [x19, #ST_akeys]
        ldr     x0, [x9, x23, lsl #3]
        la      x24, ex_kv
        add     x24, x24, x23, lsl #5
        mov     x1, x24
        bl      ex_eval
        ldr     x9, [x24, #SV_type]
        cbz     x9, 8f
        add     x9, x20, #IX_cols
        ldr     x9, [x9, x23, lsl #3]
        ldr     x10, [x21, #TB_cols]
        mov     x11, #CO_SIZE
        madd    x10, x9, x11, x10
        ldr     x1, [x10, #CO_aff]
        mov     x0, x24
        bl      sv_affinity_cmp
        add     x23, x23, #1
        b       1b
3:      la      x0, ex_kv
        mov     x1, x22
        bl      rec_size
        mov     x9, #EX_KEYMAX
        cmp     x0, x9
        la      x2, ex_key
        b.ls    4f
        bl      arena_alloc
        mov     x2, x0
4:      mov     x23, x2
        la      x0, ex_kv
        mov     x1, x22
        bl      rec_encode
        mov     x1, x0
        mov     x0, x23
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_each(x0 stmt, x1 handler): handler() for every row of the statement's table that WHERE
// accepts, row in ex_row, by the statement's access path; the handler sets ex_stop to end it
fn ex_each
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        la      x9, ex_handler
        str     x1, [x9]
        la      x9, ex_stop
        str     xzr, [x9]
        ldr     x20, [x19, #ST_table]
        la      x9, ex_tb
        str     x20, [x9]
        la      x9, sq_npages           // an empty file: no tables, no rows
        ldr     x9, [x9]
        cbz     x9, 9f
        ldr     x9, [x19, #ST_access]
        cmp     x9, #AC_ROWID
        b.eq    .Le_rowid
        cmp     x9, #AC_INDEX
        b.eq    .Le_index
        ldr     x0, [x20, #TB_root]
        la      x1, ex_scan_cb
        bl      bt_each
        b       9f
.Le_rowid:      // the key as an integer: anything else matches no rowid
        ldr     x9, [x19, #ST_akeys]
        ldr     x0, [x9]
        sub     sp, sp, #32
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        mov     x1, #AFF_INTEGER
        bl      sv_affinity_cmp
        mov     x0, sp
        bl      sv_real_to_int
        ldr     x9, [sp, #SV_type]
        ldr     x21, [sp, #SV_i]
        add     sp, sp, #32
        cmp     x9, #SV_INT
        b.ne    9f
        mov     x0, x20
        mov     x1, x21
        bl      ex_fetch
        cbz     x0, 9f
        bl      ex_offer
        b       9f
.Le_index:
        mov     x0, x19
        bl      ex_seek_key
        cbz     x0, 9f
        mov     x21, x0
        mov     x22, x1
        ldr     x23, [x19, #ST_aindex]
        ldr     x0, [x23, #IX_root]
        mov     x1, x21
        mov     x2, x22
        ldr     x3, [x19, #ST_anks]
        bl      ix_seek
        cbz     x0, 9f
1:      bl      ix_entry
        mov     x24, x0
        mov     x25, x1
        ldr     x4, [x19, #ST_anks]
        mov     x2, x21
        mov     x3, x22
        mov     x5, #0
        bl      rec_cmp
        cbnz    x0, 9f                  // past the entries with this key
        mov     x0, x24
        mov     x1, x25
        bl      ix_key_rowid
        mov     x1, x0
        mov     x0, x20
        bl      ex_fetch
        cbz     x0, .Le_corrupt         // an index entry without its row
        bl      ex_offer
        la      x9, ex_stop
        ldr     x9, [x9]
        cbnz    x9, 9f
        bl      ix_next
        cbnz    x0, 1b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Le_corrupt:
        bl      sq_corrupt

// ex_h_rowid(): ex_each handler: the row's rowid onto ex_rvec
fn ex_h_rowid
        la      x9, ex_tb
        ldr     x9, [x9]
        ldr     x9, [x9, #TB_ncols]
        la      x10, ex_row
        add     x10, x10, x9, lsl #5
        ldr     x0, [x10, #SV_i]
        bl      ex_rv_push
        ret_fn

// ex_rv_push(x0 rowid)
fn ex_rv_push
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x20, ex_rvec
        ldp     x9, x10, [x20]
        ldr     x11, [x20, #16]
        cmp     x10, x11
        b.lo    1f
        lsl     x21, x11, #1
        cmp     x21, #256
        mov     x9, #256
        csel    x21, x21, x9, hs
        lsl     x0, x21, #3
        bl      arena_alloc
        mov     x22, x0
        ldp     x1, x2, [x20]
        lsl     x2, x2, #3
        bl      memcpy
        str     x22, [x20]
        str     x21, [x20, #16]
1:      ldp     x9, x10, [x20]
        str     x19, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x20, #8]
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_rowids(x0 stmt) -> x0 = the rowids WHERE accepts, x1 = how many: UPDATE and DELETE decide
// which rows first and change them after, so the walk never sees its own changes
fn ex_rowids
        save    x19, x20
        mov     x19, x0
        la      x9, ex_rvec
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        mov     x0, x19
        la      x1, ex_h_rowid
        bl      ex_each
        la      x9, ex_rvec
        ldp     x0, x1, [x9]
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Expressions
// ---------------------------------------------------------------------------------------------

// ex_compare(x0 a, x1 b, x2 affinity, x3 collation) -> x0 = -1, 0 or 1. Neither is NULL. The
// affinity applies to copies, as the VDBE's comparison opcodes restore their operands: numeric
// affinity to TEXT operands, TEXT affinity to numbers when the other operand is TEXT. Two TEXTs
// compare by the collation.
fn ex_compare
        save    x19, x20
        sub     sp, sp, #64
        mov     x19, x2
        mov     x20, x3
        svcopy  sp, x0
        add     x9, sp, #32
        svcopy  x9, x1
        cmp     x19, #AFF_NUMERIC
        b.lo    2f
        ldr     x9, [sp, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    1f
        mov     x0, sp
        mov     x1, x19
        bl      sv_affinity_cmp
1:      ldr     x9, [sp, #(32 + SV_type)]
        cmp     x9, #SV_TEXT
        b.ne    5f
        add     x0, sp, #32
        mov     x1, x19
        bl      sv_affinity_cmp
        b       5f
2:      cmp     x19, #AFF_TEXT
        b.ne    5f
        ldr     x9, [sp, #SV_type]
        ldr     x10, [sp, #(32 + SV_type)]
        cmp     x9, #SV_TEXT
        ccmp    x10, #SV_TEXT, #4, ne
        b.ne    5f
        sub     x9, x9, #SV_INT
        cmp     x9, #1
        b.hi    3f
        mov     x0, sp
        bl      sv_textify
3:      ldr     x10, [sp, #(32 + SV_type)]
        sub     x10, x10, #SV_INT
        cmp     x10, #1
        b.hi    5f
        add     x0, sp, #32
        bl      sv_textify
5:      mov     x0, sp
        add     x1, sp, #32
        mov     x2, x20
        bl      sv_cmp_coll
        add     sp, sp, #64
        restore x19, x20
        ret_fn

// ex_eval(x0 node, x1 out): the expression's value for the row in ex_row, into out
fn ex_eval
        save    x19, x20
        save    x21, x22
        save    x23, x24
        sub     sp, sp, #64
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_COL
        b.eq    .Lev_col
        cmp     x9, #EK_PARAM
        b.eq    .Lev_param
        cmp     x9, #EK_CMP
        b.eq    .Lev_cmp
        cmp     x9, #EK_LIT
        b.eq    .Lev_lit
        cmp     x9, #EK_AND
        b.eq    .Lev_and
        cmp     x9, #EK_OR
        b.eq    .Lev_or
        cmp     x9, #EK_NOT
        b.eq    .Lev_not
        cmp     x9, #EK_ISNULL
        b.eq    .Lev_isnull
        cmp     x9, #EK_IN
        b.eq    .Lev_in
        cmp     x9, #EK_LIKE
        b.eq    .Lev_like
        cmp     x9, #EK_NEG
        b.eq    .Lev_neg
        cmp     x9, #EK_IS
        b.eq    .Lev_is
        cmp     x9, #EK_ARITH
        b.lo    1f
        mov     x0, x19                 // everything from EK_ARITH on: Func.s
        mov     x1, x20
        bl      fx_eval
        b       .Lev_done
1:      mov     x0, x19                 // count(*) and subqueries: Query.s
        mov     x1, x20
        bl      qx_eval_node
        b       .Lev_done

.Lev_col:
        ldr     x10, [x19, #EX_a]
        la      x11, ex_row
        add     x11, x11, x10, lsl #5
        svcopy  x20, x11
        b       .Lev_done
.Lev_param:
        ldr     x10, [x19, #EX_a]
        la      x11, ex_binds
        ldp     x12, x13, [x11]
        cmp     x10, x13
        b.hs    .Lev_null               // not bound: NULL, as sqlite3 leaves it
        add     x11, x12, x10, lsl #5
        svcopy  x20, x11
        b       .Lev_done
.Lev_lit:
        ldr     x11, [x19, #EX_a]
        svcopy  x20, x11
        b       .Lev_done
.Lev_null:
        svnull  x20
        b       .Lev_done
.Lev_true:
        mov     x0, #1
        b       .Lev_int
.Lev_false:
        mov     x0, #0
.Lev_int:
        mov     x9, #SV_INT
        stp     x9, x0, [x20]
        stp     xzr, xzr, [x20, #16]
.Lev_done:
        add     sp, sp, #64
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

.Lev_cmp:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbz     x9, .Lev_null
        ldr     x9, [sp, #SV_type]
        cbz     x9, .Lev_null
        mov     x0, x20
        mov     x1, sp
        ldp     x2, x3, [x19, #EX_d]
        bl      ex_compare
        ldr     x9, [x19, #EX_c]
        cmp     x9, #CMP_NE
        b.eq    2f
        cmp     x9, #CMP_LT
        b.eq    3f
        cmp     x9, #CMP_LE
        b.eq    4f
        cmp     x9, #CMP_GT
        b.eq    5f
        cmp     x9, #CMP_GE
        b.eq    6f
        cmp     x0, #0
        cset    x0, eq
        b       .Lev_int
2:      cmp     x0, #0
        cset    x0, ne
        b       .Lev_int
3:      cmp     x0, #0
        cset    x0, lt
        b       .Lev_int
4:      cmp     x0, #0
        cset    x0, le
        b       .Lev_int
5:      cmp     x0, #0
        cset    x0, gt
        b       .Lev_int
6:      cmp     x0, #0
        cset    x0, ge
        b       .Lev_int

.Lev_is:        // IS: = where NULL equals NULL
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        ldr     x10, [sp, #SV_type]
        cbz     x9, 1f
        cbz     x10, 2f
        mov     x0, x20
        mov     x1, sp
        ldp     x2, x3, [x19, #EX_d]
        bl      ex_compare
        cmp     x0, #0
        cset    x0, eq
        b       3f
1:      cmp     x10, #0
        cset    x0, eq
        b       3f
2:      mov     x0, #0
3:      ldr     x9, [x19, #EX_c]
        eor     x0, x0, x9
        b       .Lev_int

.Lev_and:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        cbz     x0, .Lev_false
        mov     x21, x0
        ldr     x0, [x19, #EX_b]
        mov     x1, x20
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        cbz     x0, .Lev_false
        cmp     x21, #1
        ccmp    x0, #1, #0, eq
        b.eq    .Lev_true
        b       .Lev_null

.Lev_or:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        cmp     x0, #1
        b.eq    .Lev_true
        mov     x21, x0
        ldr     x0, [x19, #EX_b]
        mov     x1, x20
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        cmp     x0, #1
        b.eq    .Lev_true
        orr     x0, x0, x21
        cbz     x0, .Lev_false
        b       .Lev_null

.Lev_not:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        tbnz    x0, #63, .Lev_null
        eor     x0, x0, #1
        b       .Lev_int

.Lev_isnull:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cmp     x9, #SV_NULL
        cset    x0, eq
        ldr     x9, [x19, #EX_c]
        eor     x0, x0, x9
        b       .Lev_int

.Lev_in:        // found: 1; else NULL if the list had a NULL; else 0. NOT IN inverts the 1 and 0.
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x24, [x19, #EX_c]
        cbz     x24, 4f
        ldr     x9, [x20, #SV_type]
        cbz     x9, .Lev_null
        mov     x21, #0
        mov     x22, #0                 // saw a NULL
        ldr     x23, [x19, #EX_b]
1:      cmp     x21, x24
        b.hs    4f
        ldr     x0, [x23, x21, lsl #3]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [sp, #SV_type]
        cbnz    x9, 2f
        mov     x22, #1
        b       3f
2:      mov     x0, x20
        mov     x1, sp
        ldr     x2, [x19, #EX_e]
        lsr     x3, x2, #8              // affinity | collation << 8
        and     x2, x2, #0xff
        bl      ex_compare
        cbz     x0, 5f
3:      add     x21, x21, #1
        b       1b
4:      cbnz    x22, .Lev_null
        ldr     x0, [x19, #EX_d]
        b       .Lev_int
5:      ldr     x0, [x19, #EX_d]
        eor     x0, x0, #1
        b       .Lev_int

.Lev_like:      // a LIKE b: b is the pattern. Both as text; NULL if either is NULL.
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbz     x9, .Lev_null
        ldr     x9, [sp, #SV_type]
        cbz     x9, .Lev_null
        mov     x21, #-1
        ldr     x0, [x19, #EX_d]
        cbz     x0, 1f
        add     x1, sp, #32
        bl      ex_eval
        ldr     x9, [sp, #(32 + SV_type)]
        cbz     x9, .Lev_null
        add     x0, sp, #32
        bl      sv_textify
        ldr     x9, [sp, #(32 + SV_n)]
        cmp     x9, #1
        b.ne    .Lev_escape
        ldr     x10, [sp, #(32 + SV_i)]
        ldrb    w21, [x10]
1:      mov     x0, x20
        bl      sv_textify
        mov     x0, sp
        bl      sv_textify
        ldp     x0, x1, [x20, #SV_i]
        ldp     x2, x3, [sp, #SV_i]
        mov     x4, x21
        bl      sv_like
        ldr     x9, [x19, #EX_c]
        eor     x0, x0, x9
        b       .Lev_int
.Lev_escape:
        lit     x0, x1, "ESCAPE expression must be a single character"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

.Lev_neg:       // text by its numeric prefix, as arithmetic does; -(-2^63) is a REAL
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbz     x9, .Lev_done
        cmp     x9, #SV_TEXT
        b.lo    1f
        mov     x0, x20
        mov     x1, #0
        bl      sv_numeric
1:      ldr     x9, [x20, #SV_type]
        cmp     x9, #SV_INT
        b.ne    3f
        ldr     x10, [x20, #SV_i]
        mov     x11, #0x8000000000000000
        cmp     x10, x11
        b.eq    2f
        neg     x10, x10
        str     x10, [x20, #SV_i]
        b       .Lev_done
2:      mov     x9, #SV_REAL
        mov     x10, #0x43e0000000000000
        stp     x9, x10, [x20]
        b       .Lev_done
3:      cmp     x9, #SV_REAL
        b.ne    .Lev_done
        ldr     d0, [x20, #SV_i]
        fneg    d0, d0
        str     d0, [x20, #SV_i]
        b       .Lev_done

// ex_intexpr(x0 node) -> x0: LIMIT and OFFSET must be integers (OP_MustBeInt)
fn ex_intexpr
        sub     sp, sp, #32
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        mov     x1, #AFF_NUMERIC
        bl      sv_affinity_cmp
        mov     x0, sp
        bl      sv_real_to_int
        ldr     x9, [sp, #SV_type]
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x0, [sp, #SV_i]
        add     sp, sp, #32
        ret_fn
1:      bl      ex_mismatch

// ---------------------------------------------------------------------------------------------
// SELECT
// ---------------------------------------------------------------------------------------------

// ex_limits(x0 stmt): ex_limit (-1 for none, as a negative LIMIT is) and ex_offset
fn ex_limits
        save    x19, x20
        mov     x19, x0
        mov     x9, #-1
        la      x10, ex_limit
        str     x9, [x10]
        la      x10, ex_offset
        str     xzr, [x10]
        ldr     x0, [x19, #ST_limit]
        cbz     x0, 9f
        bl      ex_intexpr
        mov     x9, #-1
        cmp     x0, #0
        csel    x0, x9, x0, lt
        la      x10, ex_limit
        str     x0, [x10]
        ldr     x0, [x19, #ST_offset]
        cbz     x0, 9f
        bl      ex_intexpr
        cmp     x0, #0
        csel    x0, x0, xzr, gt
        la      x10, ex_offset
        str     x0, [x10]
9:      restore x19, x20
        ret_fn

// ex_skip() -> x0 = 1 if OFFSET still skips this row
leaf ex_skip
        la      x9, ex_offset
        ldr     x10, [x9]
        cbz     x10, 1f
        sub     x10, x10, #1
        str     x10, [x9]
        mov     x0, #1
        ret
1:      mov     x0, #0
        ret

// ex_deliver(x0 values): a result row to the sink; LIMIT counts it
fn ex_deliver
        save    x19, x20
        mov     x19, x0
        la      x9, ex_sink
        ldp     x10, x0, [x9]
        cbz     x10, 1f
        la      x11, ex_stmt
        ldr     x3, [x11]
        mov     x1, x19
        ldr     x2, [x3, #ST_ncol]
        blr     x10
        cbz     x0, 1f
        mov     x9, #1
        la      x10, ex_stop
        str     x9, [x10]
1:      la      x9, ex_nout
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        la      x9, ex_limit
        ldr     x10, [x9]
        tbnz    x10, #63, 9f
        sub     x10, x10, #1
        str     x10, [x9]
        cbnz    x10, 9f
        mov     x9, #1
        la      x10, ex_stop
        str     x9, [x10]
9:      restore x19, x20
        ret_fn

// ex_results(x0 dst): the result columns, evaluated for the row in ex_row
fn ex_results
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, ex_stmt
        ldr     x9, [x9]
        ldp     x20, x21, [x9, #ST_ncol]
        mov     x22, #0
1:      cmp     x22, x20
        b.hs    9f
        mov     x9, #RC_SIZE
        madd    x9, x22, x9, x21
        ldr     x0, [x9, #RC_expr]
        add     x1, x19, x22, lsl #5
        bl      ex_eval
        add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ex_h_emit(): ex_each handler: the row, straight to the sink
fn ex_h_emit
        bl      ex_skip
        cbnz    x0, 9f
        la      x0, ex_out
        bl      ex_results
        la      x0, ex_out
        bl      ex_deliver
9:      ret_fn

// sv_own(x0 value): TEXT or BLOB bytes copied into the arena, so the value outlives its page
fn sv_own
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    9f
        ldp     x1, x20, [x19, #SV_i]
        cbz     x20, 9f
        str     x1, [sp, #-16]!
        mov     x0, x20
        bl      arena_alloc
        ldr     x1, [sp], #16
        str     x0, [x19, #SV_i]
        mov     x2, x20
        bl      memcpy
9:      restore x19, x20
        ret_fn

// ex_h_collect(): ex_each handler: the result columns and the ORDER BY keys, kept for sorting
fn ex_h_collect
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, ex_stmt
        ldr     x19, [x9]
        ldr     x20, [x19, #ST_ncol]
        ldr     x21, [x19, #ST_norder]
        add     x0, x20, x21
        lsl     x0, x0, #5
        bl      arena_alloc
        mov     x22, x0
        bl      ex_results
        mov     x23, #0
1:      cmp     x23, x21
        b.hs    2f
        ldr     x9, [x19, #ST_order]
        lsl     x10, x23, #4
        ldr     x0, [x9, x10]
        add     x24, x20, x23
        add     x1, x22, x24, lsl #5
        bl      ex_eval
        add     x23, x23, #1
        b       1b
2:      add     x24, x20, x21
        mov     x23, #0
3:      cmp     x23, x24
        b.hs    4f
        add     x0, x22, x23, lsl #5
        bl      sv_own
        add     x23, x23, #1
        b       3b
4:      la      x19, ex_svec
        ldp     x9, x10, [x19]
        ldr     x11, [x19, #16]
        cmp     x10, x11
        b.lo    5f
        lsl     x23, x11, #1
        cmp     x23, #256
        mov     x9, #256
        csel    x23, x23, x9, hs
        lsl     x0, x23, #3
        bl      arena_alloc
        mov     x24, x0
        ldp     x1, x2, [x19]
        lsl     x2, x2, #3
        bl      memcpy
        str     x24, [x19]
        str     x23, [x19, #16]
5:      ldp     x9, x10, [x19]
        str     x22, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x19, #8]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_sortcmp(x0 row a, x1 row b) -> x0 < 0, 0 or > 0 by the ORDER BY terms
fn ex_sortcmp
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x9, ex_stmt
        ldr     x21, [x9]
        mov     x22, #0
1:      ldr     x9, [x21, #ST_norder]
        cmp     x22, x9
        b.hs    8f
        ldr     x9, [x21, #ST_ncol]
        add     x23, x9, x22
        ldr     x9, [x21, #ST_order]    // the term's collation, if it has one
        lsl     x10, x22, #4
        ldr     x0, [x9, x10]
        bl      rs_coll
        cmp     x0, #0
        csel    x2, x0, xzr, gt
        add     x0, x19, x23, lsl #5
        add     x1, x20, x23, lsl #5
        bl      sv_cmp_coll
        ldr     x9, [x21, #ST_order]
        add     x9, x9, x22, lsl #4
        ldr     x9, [x9, #8]
        cbz     x9, 2f
        neg     x0, x0
2:      cbnz    x0, 9f
        add     x22, x22, #1
        b       1b
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_sort(): ex_svec in ORDER BY order: a bottom-up merge sort, stable, so rows that tie keep
// the order the access path gave them
fn ex_sort
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        la      x9, ex_svec
        ldp     x19, x20, [x9]          // the rows, how many
        cmp     x20, #2
        b.lo    9f
        lsl     x0, x20, #3
        bl      arena_alloc
        mov     x21, x0                 // the other half of the ping-pong
        mov     x22, #1                 // run width
1:      cmp     x22, x20
        b.hs    8f
        mov     x23, #0                 // lo
2:      cmp     x23, x20
        b.hs    7f
        add     x24, x23, x22           // mid
        cmp     x24, x20
        csel    x24, x24, x20, ls
        add     x25, x24, x22           // hi
        cmp     x25, x20
        csel    x25, x25, x20, ls
        mov     x26, x23                // i
        mov     x27, x24                // j
        mov     x28, x23                // k
3:      cmp     x26, x24
        b.hs    5f
        cmp     x27, x25
        b.hs    5f
        ldr     x0, [x19, x27, lsl #3]
        ldr     x1, [x19, x26, lsl #3]
        bl      ex_sortcmp
        tbnz    x0, #63, 4f
        ldr     x9, [x19, x26, lsl #3]  // left first on a tie
        add     x26, x26, #1
        b       41f
4:      ldr     x9, [x19, x27, lsl #3]
        add     x27, x27, #1
41:     str     x9, [x21, x28, lsl #3]
        add     x28, x28, #1
        b       3b
5:      cmp     x26, x24
        b.hs    6f
        ldr     x9, [x19, x26, lsl #3]
        str     x9, [x21, x28, lsl #3]
        add     x26, x26, #1
        add     x28, x28, #1
        b       5b
6:      cmp     x27, x25
        b.hs    61f
        ldr     x9, [x19, x27, lsl #3]
        str     x9, [x21, x28, lsl #3]
        add     x27, x27, #1
        add     x28, x28, #1
        b       6b
61:     add     x23, x23, x22, lsl #1
        b       2b
7:      mov     x9, x19
        mov     x19, x21
        mov     x21, x9
        lsl     x22, x22, #1
        b       1b
8:      la      x9, ex_svec
        str     x19, [x9]
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ex_count_cb(x0 page, x1 header): count(*) with no WHERE counts cells, leaf by leaf
fn ex_count_cb
        ldbe16  w9, [x1, #3]
        la      x10, ex_count
        ldr     x11, [x10]
        add     x11, x11, x9
        str     x11, [x10]
        ret_fn

// ex_h_count(): ex_each handler
fn ex_h_count
        la      x10, ex_count
        ldr     x11, [x10]
        add     x11, x11, #1
        str     x11, [x10]
        ret_fn

// ex_select(x0 stmt) -> x0 = rows delivered
fn ex_select
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #ST_q]        // planned by Query.s
        cbz     x9, 0f
        bl      qx_select
        b       .Lsel_ret
0:
        la      x9, ex_nout
        str     xzr, [x9]
        la      x9, ex_stop
        str     xzr, [x9]
        bl      ex_limits
        la      x9, ex_limit
        ldr     x9, [x9]
        cbz     x9, 9f                  // LIMIT 0
        ldr     x9, [x19, #ST_count]
        cbnz    x9, .Lsel_count
        ldr     x9, [x19, #ST_table]
        cbz     x9, .Lsel_nofrom
        ldr     x9, [x19, #ST_sorted]
        cbz     x9, .Lsel_sort
        mov     x0, x19
        la      x1, ex_h_emit
        bl      ex_each
        b       9f
.Lsel_nofrom:   // SELECT 1: one row, and no columns to read
        ldr     x0, [x19, #ST_where]
        cbz     x0, 1f
        bl      ex_true
        cbz     x0, 9f
1:      bl      ex_h_emit
        b       9f
.Lsel_sort:
        la      x9, ex_svec
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        mov     x0, x19
        la      x1, ex_h_collect
        bl      ex_each
        la      x9, ex_stop
        str     xzr, [x9]
        bl      ex_sort
        la      x9, ex_svec
        ldp     x20, x21, [x9]
        mov     x22, #0
2:      cmp     x22, x21
        b.hs    9f
        bl      ex_skip
        cbnz    x0, 3f
        ldr     x0, [x20, x22, lsl #3]
        bl      ex_deliver
        la      x9, ex_stop
        ldr     x9, [x9]
        cbnz    x9, 9f
3:      add     x22, x22, #1
        b       2b
.Lsel_count:
        la      x9, ex_count
        str     xzr, [x9]
        ldr     x20, [x19, #ST_table]
        cbnz    x20, 4f
        ldr     x0, [x19, #ST_where]    // no FROM: one row, if WHERE lets it through
        mov     x9, #1
        cbz     x0, 41f
        bl      ex_true
        mov     x9, x0
41:     la      x10, ex_count
        str     x9, [x10]
        b       6f
4:      ldr     x9, [x19, #ST_where]
        cbnz    x9, 5f
        la      x9, sq_npages
        ldr     x9, [x9]
        cbz     x9, 6f
        ldr     x0, [x20, #TB_root]
        la      x1, ex_count_cb
        bl      bt_each
        b       6f
5:      mov     x0, x19
        la      x1, ex_h_count
        bl      ex_each
6:      bl      ex_skip
        cbnz    x0, 9f
        la      x0, ex_out
        la      x9, ex_count
        ldr     x10, [x9]
        mov     x9, #SV_INT
        stp     x9, x10, [x0]
        stp     xzr, xzr, [x0, #16]
        bl      ex_deliver
9:      la      x9, ex_nout
        ldr     x0, [x9]
.Lsel_ret:
        restore x21, x22
        restore x19, x20
        ret_fn
