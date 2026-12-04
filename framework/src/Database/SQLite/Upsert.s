// framework/src/Database/SQLite/Upsert.s
//
// INSERT's other forms, as SQLite 3.45 runs them (lang_insert.html, lang_upsert.html,
// lang_conflict.html, insert.c):
//
//   INSERT OR ROLLBACK | ABORT | FAIL | IGNORE | REPLACE INTO ...     REPLACE INTO ...
//   INSERT INTO t [AS alias] [(columns)] SELECT ...
//   INSERT INTO t [(columns)] DEFAULT VALUES
//   ... ON CONFLICT [(columns) [WHERE expr]] DO NOTHING
//   ... ON CONFLICT [(columns) [WHERE expr]] DO UPDATE SET column = expr, ... [WHERE expr]
//
// A plain INSERT stays in Write.s. Here a row's checks run in SQLite's order: NOT NULL, CHECK,
// then uniqueness: the ON CONFLICT targets in clause order, the rowid, the other UNIQUE indexes
// newest first. A conflict gets its clause's action, or else the statement's:
//
//   ABORT      the statement is undone (what INSERT does anyway)
//   FAIL       the statement stops, and the rows it already wrote stay
//   ROLLBACK   the whole transaction is rolled back
//   IGNORE     the row is skipped; a NOT NULL or CHECK failure skips it too
//   REPLACE    the rows in the way are deleted, with their foreign keys' actions; a NULL in a
//              NOT NULL column takes the column's DEFAULT
//   DO UPDATE  the row in the way is updated instead; excluded.column reads the row that was
//              not inserted
//
// INSERT ... SELECT reads every row before it writes one, so a table copied into itself is
// copied as it was. AUTOINCREMENT counts a rowid as soon as it is handed out, even to a row
// that is then skipped or updated instead, and sqlite_sequence is written when the statement
// ends, as SQLite does.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

// An ON CONFLICT clause
        .set UC_ntgt, 0                 // its target's columns: how many (0: no target)
        .set UC_tgt, 8                  // (name, length) pairs
        .set UC_twhere, 16              // the target's WHERE
        .set UC_upd, 24                 // 1: DO UPDATE
        .set UC_stmt, 32                // DO UPDATE: an UPDATE of the table (SK_UPDATE)
        .set UC_where, 40               // DO UPDATE ... WHERE
        .set UC_ix, 48                  // resolved: the target's UNIQUE index, or -1 for the rowid
        .set UC_dup, 56                 // 1: an earlier clause has the same target
        .set UC_next, 64
        .set UC_SIZE, 72

        .set OP_LP, 0x28
        .set OP_COMMA, 0x2c
        .set OP_EQ, 0x3d
        .set UP_KEYMAX, 0x10000         // ex_ixkey's buffer, as Write.s's

        .bss
        .balign 16
        .global up_xtb, up_txkill
up_xtb:         .skip 8                 // resolving DO UPDATE: the table excluded.* is, or 0
up_txkill:      .skip 8                 // 1: OR ROLLBACK failed; tx_abort ends the transaction
up_stmt:        .skip 8                 // the INSERT running
up_tb:          .skip 8                 // its table
up_rowid:       .skip 8                 // the row's rowid
up_given:       .skip 8                 // 1 if the row named its rowid
up_crowid:      .skip 8                 // the row in the way
up_seq0:        .skip 8                 // AUTOINCREMENT: the count when the statement started
up_mrows:       .skip 24                // INSERT ... SELECT: its rows: array, count, capacity
up_save:        .skip 24                // ex_stmt and ex_sink, while the SELECT runs
        .balign 16
up_tslot:       .skip 8 * SQ_MAXIDXCOL  // a target's columns
up_tmp:         .skip SV_SIZE
up_rid:         .skip SV_SIZE
up_vals:        .skip SV_SIZE * (SQ_MAXCOL + 1)    // the row
up_dflt:        .skip SV_SIZE * (SQ_MAXCOL + 1)    // the table's defaults, for REPLACE
up_key:         .skip UP_KEYMAX

        .text

        .macro  accept text
        lit     x0, x1, "\text"
        bl      px_accept
        .endm

        .macro  expect text
        lit     x0, x1, "\text"
        bl      px_expect
        .endm

        .macro  isop code
        mov     x0, #\code
        bl      px_isop
        .endm

        .macro  acceptop code
        mov     x0, #\code
        bl      px_acceptop
        .endm

        .macro  expectop code
        mov     x0, #\code
        bl      px_expectop
        .endm

// ---------------------------------------------------------------------------------------------
// Parsing (px_insert calls these in turn)
// ---------------------------------------------------------------------------------------------

// px_insert_head(x0 stmt): [OR action] INTO table [AS alias], after INSERT
fn px_insert_head
        save    x19, x20
        mov     x19, x0
        accept  "OR"
        cbz     x0, 2f
        mov     x20, #OE_ROLLBACK
        accept  "ROLLBACK"
        cbnz    x0, 1f
        mov     x20, #OE_ABORT
        accept  "ABORT"
        cbnz    x0, 1f
        mov     x20, #OE_FAIL
        accept  "FAIL"
        cbnz    x0, 1f
        mov     x20, #OE_IGNORE
        accept  "IGNORE"
        cbnz    x0, 1f
        mov     x20, #OE_REPLACE
        accept  "REPLACE"
        cbnz    x0, 1f
        bl      px_syntax
1:      str     x20, [x19, #ST_onerr]
        cbz     x20, 2f                 // OR ABORT: what INSERT does anyway
        mov     x9, #1
        str     x9, [x19, #ST_ins]
2:      expect  "INTO"
        mov     x0, x19
        bl      px_table
        accept  "AS"
        cbz     x0, 9f
        bl      px_name
        stp     x0, x1, [x19, #ST_alias]
9:      restore x19, x20
        ret_fn

// px_replace(x0 stmt) -> x0 = 1 if the statement is REPLACE INTO ...: INSERT OR REPLACE
fn px_replace
        save    x19, x20
        mov     x19, x0
        accept  "REPLACE"
        cbz     x0, 9f
        mov     x9, #OE_REPLACE
        str     x9, [x19, #ST_onerr]
        mov     x9, #1
        str     x9, [x19, #ST_ins]
        mov     x0, x19
        bl      px_insert
        mov     x0, #1
9:      restore x19, x20
        ret_fn

// px_insert_source(x0 stmt) -> x0 = 1 if the rows come from SELECT ... or DEFAULT VALUES, and
// not from VALUES
fn px_insert_source
        save    x19, x20
        mov     x19, x0
        accept  "DEFAULT"
        cbz     x0, 1f
        expect  "VALUES"
        mov     x9, #1
        str     x9, [x19, #ST_dflt]
        str     x9, [x19, #ST_ins]
        mov     x0, #8                  // one row, of no values
        bl      px_alloc
        mov     x9, #1
        stp     x9, x0, [x19, #ST_nrows]
        str     xzr, [x19, #ST_nvals]
        b       8f
1:      bl      px_kw_select            // SELECT, or WITH ... SELECT (Grammar.s)
        cbz     x0, 9f
        mov     x0, #ST_SIZE
        bl      px_alloc
        mov     x20, x0
        str     x20, [x19, #ST_sel]
        mov     x9, #1
        str     x9, [x19, #ST_ins]
        mov     x0, x20
        bl      px_select_with
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// px_insert_tail(x0 stmt): the ON CONFLICT clauses. One with no target must be the last, and
// DEFAULT VALUES takes none: px_end then finds the ON that follows, as SQLite's parser does.
fn px_insert_tail
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        ldr     x9, [x19, #ST_dflt]
        cbnz    x9, 9f
        ldr     x20, [x19, #ST_sel]
        cbz     x20, 1f
        ldr     x9, [x20, #ST_name]     // SELECT ... FROM t ON CONFLICT: SQLite reads that ON as
        cbz     x9, 1f                  // a join's, and fails at what follows it
        ldr     x9, [x20, #ST_where]
        ldr     x10, [x20, #ST_norder]
        orr     x9, x9, x10
        ldr     x10, [x20, #ST_limit]
        orr     x9, x9, x10
        cbnz    x9, 1f
        accept  "ON"
        cbz     x0, 9f
        accept  "CONFLICT"
        isop    OP_LP
        cbz     x0, 0f
        bl      px_skip_group
0:      bl      px_syntax
1:      mov     x21, #0                 // the clause before
2:      accept  "ON"
        cbz     x0, 9f
        expect  "CONFLICT"
        mov     x0, #UC_SIZE
        bl      px_alloc
        mov     x22, x0
        add     x9, x19, #ST_ups
        cbz     x21, 3f
        add     x9, x21, #UC_next
3:      str     x22, [x9]
        mov     x21, x22
        isop    OP_LP
        cbz     x0, 4f
        add     x0, x22, #UC_tgt
        add     x1, x22, #UC_ntgt
        bl      px_names
        accept  "WHERE"
        cbz     x0, 4f
        bl      px_expr
        str     x0, [x22, #UC_twhere]
4:      expect  "DO"
        accept  "NOTHING"
        cbnz    x0, 7f
        expect  "UPDATE"
        expect  "SET"
        mov     x9, #1
        str     x9, [x22, #UC_upd]
        mov     x0, #ST_SIZE
        bl      px_alloc
        mov     x23, x0
        str     x23, [x22, #UC_stmt]
        mov     x9, #SK_UPDATE
        str     x9, [x23, #ST_kind]
        mov     x24, #0                 // the assignments: array, count, capacity
        mov     x25, #0
        mov     x26, #0
5:      mov     x0, x24
        mov     x1, x25
        mov     x2, x26
        mov     x3, #AS_SIZE
        bl      px_vec
        mov     x24, x0
        mov     x26, x1
        add     x9, x24, x25, lsl #5
        str     x9, [sp, #-16]!
        bl      px_name
        ldr     x9, [sp]
        stp     x0, x1, [x9, #AS_name]
        expectop OP_EQ
        bl      px_expr
        ldr     x9, [sp], #16
        str     x0, [x9, #AS_expr]
        add     x25, x25, #1
        acceptop OP_COMMA
        cbnz    x0, 5b
        stp     x25, x24, [x23, #ST_ncol]
        accept  "WHERE"
        cbz     x0, 7f
        bl      px_expr
        str     x0, [x22, #UC_where]
7:      ldr     x9, [x22, #UC_ntgt]
        cbnz    x9, 2b
9:      ldr     x9, [x19, #ST_ups]
        cbz     x9, 10f
        mov     x9, #1
        str     x9, [x19, #ST_ins]
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Resolving names (ex_resolve, for an INSERT with ST_ins)
// ---------------------------------------------------------------------------------------------

// up_resolve(x0 stmt): what rs_insert does, then the ON CONFLICT clauses: every target to the
// rowid or the UNIQUE index it names, then each DO UPDATE as an UPDATE of the table that may
// also read excluded.*
fn up_resolve
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x1, #1
        bl      rs_table                // "no such table" before anything the SELECT says
        ldr     x20, [x19, #ST_sel]
        cbz     x20, 1f
        mov     x0, x20
        bl      ex_resolve
        ldr     x9, [x20, #ST_ncol]
        str     x9, [x19, #ST_nvals]
1:      ldr     x9, [x19, #ST_dflt]     // DEFAULT VALUES and no columns: nothing to place
        cbz     x9, 2f
        ldr     x9, [x19, #ST_cols]
        cbz     x9, 3f
2:      mov     x0, x19                 // the columns, and the "N values for M columns" checks
        bl      rs_insert
3:      ldr     x20, [x19, #ST_table]
        ldr     x21, [x19, #ST_ups]
        mov     x22, x21                // the targets, all of them first
4:      cbz     x22, 5f
        ldr     x9, [x22, #UC_ntgt]
        cbz     x9, 41f
        mov     x0, x22
        mov     x1, x21
        bl      up_target
41:     ldr     x22, [x22, #UC_next]
        b       4b
5:      mov     x22, x21                // then each DO UPDATE
6:      cbz     x22, 9f
        ldr     x23, [x22, #UC_stmt]
        cbz     x23, 61f
        ldp     x9, x10, [x19, #ST_name]
        stp     x9, x10, [x23, #ST_name]
        ldp     x9, x10, [x19, #ST_alias]
        stp     x9, x10, [x23, #ST_alias]
        la      x9, up_xtb
        str     x20, [x9]
        mov     x0, x23
        bl      rs_update
        ldr     x0, [x22, #UC_where]
        cbz     x0, 62f
        bl      rs_expr
62:     la      x9, up_xtb
        str     xzr, [x9]
61:     ldr     x22, [x22, #UC_next]
        b       6b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// up_target(x0 clause, x1 the first clause): the target's columns and its WHERE, then what
// they name: the rowid (one column: the INTEGER PRIMARY KEY, or rowid), or else a UNIQUE index
// on exactly those columns, in any order, looked for newest first as SQLite does
fn up_target
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x26, x1
        la      x9, rs_tb
        ldr     x20, [x9]
        ldr     x21, [x19, #UC_ntgt]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    2f
        ldr     x9, [x19, #UC_tgt]
        add     x23, x9, x22, lsl #4
        ldp     x0, x1, [x23]
        mov     x2, x20
        bl      rs_slot
        tbnz    x0, #63, .Lut_nocol
        cmp     x22, #SQ_MAXIDXCOL
        b.hs    11f
        la      x9, up_tslot
        str     x0, [x9, x22, lsl #3]
11:     add     x22, x22, #1
        b       1b
2:      ldr     x0, [x19, #UC_twhere]
        cbz     x0, 3f
        bl      rs_expr
3:      cmp     x21, #1
        b.ne    4f
        la      x9, up_tslot
        ldr     x9, [x9]
        ldr     x10, [x20, #TB_ncols]
        cmp     x9, x10
        b.eq    31f
        ldr     x10, [x20, #TB_ipk]
        cmp     x9, x10
        b.ne    4f
31:     mov     x23, #-1
        b       7f
4:      cmp     x21, #SQ_MAXIDXCOL
        b.hi    .Lut_nomatch
        mov     x0, x20
        bl      wr_ix_count
        mov     x24, x0
5:      cbz     x24, .Lut_nomatch
        sub     x24, x24, #1
        mov     x0, x20
        mov     x1, x24
        bl      wr_ix_at
        mov     x23, x0
        ldr     x9, [x23, #IX_unique]
        cbz     x9, 5b
        ldr     x9, [x23, #IX_ncols]
        cmp     x9, x21
        b.ne    5b
        mov     x25, #0                 // each of its columns among the target's
6:      cmp     x25, x21
        b.hs    7f
        add     x9, x23, #IX_cols
        ldr     x9, [x9, x25, lsl #3]
        mov     x10, #0
61:     cmp     x10, x21
        b.hs    5b
        la      x11, up_tslot
        ldr     x11, [x11, x10, lsl #3]
        cmp     x11, x9
        b.eq    62f
        add     x10, x10, #1
        b       61b
62:     add     x25, x25, #1
        b       6b
7:      str     x23, [x19, #UC_ix]
        mov     x9, x26                 // an earlier clause with the same target: this one is
71:     cmp     x9, x19                 // never reached
        b.eq    9f
        ldr     x10, [x9, #UC_ix]
        cmp     x10, x23
        b.ne    72f
        mov     x10, #1
        str     x10, [x19, #UC_dup]
        b       9f
72:     ldr     x9, [x9, #UC_next]
        b       71b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lut_nocol:
        lit     x0, x1, "no such column: "
        ldp     x2, x3, [x23]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
.Lut_nomatch:
        lit     x0, x1, "ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// up_excluded(x0 node) -> x0 = 1 if the name, unresolved by rs_expr, is excluded.column inside a
// DO UPDATE: it becomes a column at UP_XBASE, where up_do_update puts the row not inserted
fn up_excluded
        save    x19, x20
        mov     x19, x0
        la      x9, up_xtb
        ldr     x20, [x9]
        cbz     x20, 8f
        ldp     x0, x1, [x19, #EX_c]
        cbz     x0, 8f
        lit     x2, x3, "excluded"
        bl      memieq
        cbz     x0, 8f
        ldp     x0, x1, [x19, #EX_a]
        mov     x2, x20
        bl      rs_slot
        tbnz    x0, #63, 8f
        mov     x10, #AFF_INTEGER       // the rowid
        mov     x11, #0
        ldr     x9, [x20, #TB_ncols]
        cmp     x0, x9
        b.hs    1f
        ldr     x9, [x20, #TB_cols]
        mov     x12, #CO_SIZE
        madd    x9, x0, x12, x9
        ldr     x10, [x9, #CO_aff]
        ldr     x11, [x9, #CO_coll]
1:      add     x0, x0, #UP_XBASE
        mov     x9, #EK_COL
        str     x9, [x19, #EX_op]
        stp     x0, x10, [x19, #EX_a]
        stp     x11, xzr, [x19, #EX_c]
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running
// ---------------------------------------------------------------------------------------------

// up_insert(x0 stmt) -> x0 = rows changed: inserted, and updated by DO UPDATE (ex_insert)
fn up_insert
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        ldr     x20, [x19, #ST_table]
        ldr     x21, [x20, #TB_ncols]
        la      x9, up_stmt
        str     x19, [x9]
        la      x9, up_tb
        str     x20, [x9]
        ldr     x9, [x19, #ST_sel]
        cbz     x9, 1f
        mov     x0, x19
        bl      up_select
        mov     x23, x0                 // the rows: values
        mov     x24, x1
        b       2f
1:      ldp     x24, x23, [x19, #ST_nrows]      // or expressions
2:      la      x9, ex_tb
        str     x20, [x9]
        mov     x26, #0                 // rows changed
        mov     x27, #0                 // AUTOINCREMENT: the largest rowid so far
        mov     x28, #0                 // and its sqlite_sequence row
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_AUTOINC
        b.eq    3f
        mov     x0, x20
        bl      wr_seq_find
        mov     x27, x0
        mov     x28, x1
3:      la      x9, up_seq0
        str     x27, [x9]
        mov     x22, #0
.Lup_row:
        cmp     x22, x24
        b.hs    .Lup_done
        mov     x0, x20                 // the defaults, kept for REPLACE too
        bl      wr_defaults
        la      x0, up_vals
        la      x1, wr_vals
        lsl     x2, x21, #5
        bl      memcpy
        la      x0, up_dflt
        la      x1, wr_vals
        lsl     x2, x21, #5
        bl      memcpy
        la      x9, up_rid
        svnull  x9
        mov     x25, #0                 // a rowid given?
        ldr     x9, [x23, x22, lsl #3]
        stp     x9, xzr, [sp, #-16]!    // the row, and the value at
4:      ldr     x10, [sp, #8]
        ldr     x9, [x19, #ST_nvals]
        cmp     x10, x9
        b.hs    6f
        ldr     x11, [x19, #ST_ilist]
        ldr     x11, [x11, x10, lsl #3] // its column
        la      x1, up_rid
        cmp     x11, x21
        b.eq    41f                     // rowid, oid or _rowid_
        la      x1, up_vals
        add     x1, x1, x11, lsl #5
        ldr     x12, [x20, #TB_ipk]
        cmp     x11, x12
        b.ne    42f
41:     mov     x25, #1
42:     ldr     x9, [sp]
        ldr     x12, [x19, #ST_sel]
        cbz     x12, 43f
        add     x9, x9, x10, lsl #5     // a value the SELECT gave
        svcopy  x1, x9
        b       44f
43:     ldr     x0, [x9, x10, lsl #3]   // an expression
        str     x1, [sp, #-16]!
        bl      ex_eval
        ldr     x1, [sp], #16
44:     ldr     x10, [sp, #8]           // the INTEGER PRIMARY KEY is the rowid too
        ldr     x11, [x19, #ST_ilist]
        ldr     x11, [x11, x10, lsl #3]
        ldr     x12, [x20, #TB_ipk]
        cmp     x11, x12
        b.ne    45f
        la      x0, up_rid
        svcopy  x0, x1
45:     add     x10, x10, #1
        str     x10, [sp, #8]
        b       4b
6:      add     sp, sp, #16
        cbz     x25, 7f                 // the rowid
        la      x0, up_rid
        ldr     x9, [x0, #SV_type]
        cbz     x9, 7f                  // NULL: as if there were none
        bl      wr_mustbeint
        mov     x25, #1
        b       8f
7:      ldr     x0, [x20, #TB_root]
        bl      bt_max_rowid
        cmp     x0, x27
        csel    x0, x0, x27, ge
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    .Lup_full
        add     x0, x0, #1
        mov     x25, #0
8:      la      x9, up_rowid
        str     x0, [x9]
        la      x9, up_given
        str     x25, [x9]
        ldr     x9, [x20, #TB_flags]    // AUTOINCREMENT counts it now, whatever becomes of the row
        tst     x9, #TBF_AUTOINC
        b.eq    81f
        cmp     x0, x27
        csel    x27, x0, x27, gt
81:     bl      up_row
        cmp     x0, #1
        b.ne    82f
        add     x26, x26, #1
        b       83f
82:     cmp     x0, #2
        b.ne    83f
        add     x26, x26, x1
83:     add     x22, x22, #1
        b       .Lup_row
.Lup_done:
        la      x9, up_seq0             // sqlite_sequence, if the count went up
        ldr     x9, [x9]
        cmp     x27, x9
        b.le    9f
        mov     x0, x20
        mov     x1, x27
        mov     x2, x28
        bl      wr_seq_put
9:      mov     x0, x26
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lup_full:
        bl      wr_full

// up_select(x0 stmt) -> x0 = the SELECT's rows (each its values, SV_SIZE apiece), x1 = how many,
// all read before the INSERT writes anything
fn up_select
        save    x19, x20
        mov     x19, x0
        la      x9, up_mrows
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        la      x9, ex_stmt
        ldr     x10, [x9]
        la      x11, ex_sink
        ldp     x12, x13, [x11]
        la      x14, up_save
        str     x10, [x14]
        stp     x12, x13, [x14, #8]
        ldr     x20, [x19, #ST_sel]
        str     x20, [x9]
        la      x12, up_collect
        stp     x12, xzr, [x11]
        mov     x0, x20
        bl      ex_select
        la      x14, up_save
        ldr     x10, [x14]
        ldp     x12, x13, [x14, #8]
        la      x9, ex_stmt
        str     x10, [x9]
        la      x11, ex_sink
        stp     x12, x13, [x11]
        la      x9, up_mrows
        ldp     x0, x1, [x9]
        restore x19, x20
        ret_fn

// up_collect(x0 context, x1 values, x2 count, x3 stmt) -> x0 = 0: the SELECT's sink. The row is
// copied into the arena, its text and blobs too, so that it outlives the pages it came from.
fn up_collect
        save    x19, x20
        save    x21, x22
        mov     x19, x1
        mov     x20, x2
        lsl     x0, x20, #5
        add     x0, x0, #16
        bl      arena_alloc
        mov     x21, x0
        mov     x1, x19
        lsl     x2, x20, #5
        bl      memcpy
        mov     x22, #0
1:      cmp     x22, x20
        b.hs    2f
        add     x0, x21, x22, lsl #5
        bl      sv_own
        add     x22, x22, #1
        b       1b
2:      la      x19, up_mrows
        ldr     x10, [x19, #8]
        ldr     x11, [x19, #16]
        cmp     x10, x11
        b.lo    3f
        lsl     x20, x11, #1
        cmp     x20, #64
        mov     x9, #64
        csel    x20, x20, x9, hs
        lsl     x0, x20, #3
        bl      arena_alloc
        mov     x22, x0
        ldp     x1, x2, [x19]
        lsl     x2, x2, #3
        bl      memcpy
        str     x22, [x19]
        str     x20, [x19, #16]
3:      ldp     x9, x10, [x19]
        str     x21, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x19, #8]
        mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// up_row() -> x0 = 0 if the row was skipped, 1 inserted, 2 if the row in its way was updated
// instead (x1 = rows changed): the row in up_vals, with up_rowid, through its checks
fn up_row
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, up_tb
        ldr     x19, [x9]
        la      x9, up_stmt
        ldr     x20, [x9]
        mov     x21, #0                 // affinity, and NOT NULL
1:      ldr     x9, [x19, #TB_ncols]
        cmp     x21, x9
        b.hs    4f
        la      x22, up_vals
        add     x22, x22, x21, lsl #5
        ldr     x9, [x19, #TB_ipk]
        cmp     x21, x9
        b.ne    2f
        svnull  x22                     // the INTEGER PRIMARY KEY is stored as NULL
        b       3f
2:      ldr     x9, [x19, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x23, x21, x10, x9
        mov     x0, x22
        ldr     x1, [x23, #CO_aff]
        bl      sv_affinity_store
        ldr     x9, [x23, #CO_notnull]
        cbz     x9, 3f
        ldr     x9, [x22, #SV_type]
        cbnz    x9, 3f
        ldr     x24, [x20, #ST_onerr]
        cmp     x24, #OE_IGNORE
        b.eq    .Lur_skip
        cmp     x24, #OE_REPLACE
        b.ne    21f
        mov     x24, #OE_ABORT          // REPLACE: the DEFAULT, if the column has one
        ldr     x9, [x23, #CO_dkind]
        cbz     x9, 21f
        la      x9, up_dflt
        add     x9, x9, x21, lsl #5
        svcopy  x22, x9
        mov     x0, x22
        ldr     x1, [x23, #CO_aff]
        bl      sv_affinity_store
        ldr     x9, [x22, #SV_type]
        cbnz    x9, 3f
21:     mov     x0, x24
        bl      up_raise_prep
        str     x21, [sp, #-16]!
        lit     x0, x1, "NOT NULL"
        mov     x2, x19
        mov     x3, sp
        mov     x4, #1
        bl      wr_constraint
3:      add     x21, x21, #1
        b       1b
4:      ldr     x9, [x19, #TB_nchk]     // CHECK: asked quietly first, so IGNORE can skip
        cbz     x9, 5f
        la      x9, ck_soft
        mov     x10, #1
        str     x10, [x9]
        mov     x0, x19
        la      x1, up_vals
        la      x9, up_rowid
        ldr     x2, [x9]
        bl      ck_row
        la      x9, ck_soft
        ldr     x10, [x9]
        str     xzr, [x9]
        cmp     x10, #2
        b.ne    5f
        ldr     x24, [x20, #ST_onerr]
        cmp     x24, #OE_IGNORE
        b.eq    .Lur_skip
        cmp     x24, #OE_REPLACE        // REPLACE does nothing for a CHECK: ABORT
        b.ne    41f
        mov     x24, #OE_ABORT
41:     mov     x0, x24
        bl      up_raise_prep
        mov     x0, x19                 // and again, out loud
        la      x1, up_vals
        la      x9, up_rowid
        ldr     x2, [x9]
        bl      ck_row
5:      ldr     x21, [x20, #ST_ups]     // uniqueness: the targets, in clause order
51:     cbz     x21, 6f
        ldr     x9, [x21, #UC_ntgt]
        cbz     x9, 6f
        ldr     x9, [x21, #UC_dup]
        cbnz    x9, 52f
        ldr     x0, [x21, #UC_ix]
        bl      up_unique
        cbnz    x0, 9f
52:     ldr     x21, [x21, #UC_next]
        b       51b
6:      mov     x0, #-1                 // the rowid, unless it was a target
        bl      up_targeted
        cbnz    x0, 7f
        mov     x0, #-1
        bl      up_unique
        cbnz    x0, 9f
7:      mov     x0, x19                 // every other UNIQUE index, newest first
        bl      wr_ix_count
        mov     x21, x0
71:     cbz     x21, 8f
        sub     x21, x21, #1
        mov     x0, x19
        mov     x1, x21
        bl      wr_ix_at
        mov     x22, x0
        ldr     x9, [x22, #IX_unique]
        cbz     x9, 71b
        mov     x0, x22
        bl      up_targeted
        cbnz    x0, 71b
        mov     x0, x22
        bl      up_unique
        cbnz    x0, 9f
        b       71b
8:      bl      up_write                // nothing in the way
        mov     x0, #1
        b       10f
9:      cmp     x0, #1                  // up_unique: 1 skip, 2 updated
        b.ne    10f
.Lur_skip:
        mov     x0, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// up_targeted(x0 -1 for the rowid, or an index) -> x0 = 1 if an ON CONFLICT target is it: its
// check ran with the targets
leaf up_targeted
        la      x9, up_stmt
        ldr     x9, [x9]
        ldr     x10, [x9, #ST_ups]
1:      cbz     x10, 8f
        ldr     x11, [x10, #UC_ntgt]
        cbz     x11, 8f
        ldr     x11, [x10, #UC_ix]
        cmp     x11, x0
        b.eq    7f
        ldr     x10, [x10, #UC_next]
        b       1b
7:      mov     x0, #1
        ret
8:      mov     x0, #0
        ret

// up_action(x0 -1 for the rowid, or an index) -> x0 = OE_*, x1 = the ON CONFLICT clause (or 0):
// the first clause whose target it is, or one with no target; else the statement's OR action
leaf up_action
        la      x9, up_stmt
        ldr     x9, [x9]
        ldr     x10, [x9, #ST_ups]
1:      cbz     x10, 8f
        ldr     x11, [x10, #UC_ntgt]
        cbz     x11, 2f
        ldr     x11, [x10, #UC_ix]
        cmp     x11, x0
        b.eq    2f
        ldr     x10, [x10, #UC_next]
        b       1b
2:      mov     x1, x10
        ldr     x9, [x10, #UC_upd]
        mov     x0, #OE_IGNORE
        cbz     x9, 9f
        mov     x0, #OE_UPDATE
        ret
8:      ldr     x0, [x9, #ST_onerr]
        mov     x1, #0
9:      ret

// up_unique(x0 -1 for the rowid, or a UNIQUE index) -> x0 = 0 to go on (nothing in the way, or
// it was deleted), 1 to skip the row, 2 when the row in the way was updated (x1 = rows changed)
fn up_unique
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, up_tb
        ldr     x20, [x9]
        cmn     x19, #1
        b.ne    1f
        la      x9, up_given            // the rowid: only one the row named can be taken
        ldr     x9, [x9]
        cbz     x9, 8f
        ldr     x0, [x20, #TB_root]
        la      x9, up_rowid
        ldr     x1, [x9]
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 8f
        la      x9, up_rowid
        ldr     x0, [x9]
        b       2f
1:      mov     x0, x19                 // an index: any entry with the key, whatever its rowid
        la      x1, up_vals
        la      x9, up_rowid
        ldr     x2, [x9]
        la      x3, up_key
        bl      ex_ixkey
        cbnz    x2, 8f                  // a key with a NULL in it is never a duplicate
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x19, #IX_root]
        ldr     x3, [x19, #IX_ncols]
        bl      up_ix_find
        cbz     x0, 8f
        mov     x0, x1
2:      la      x9, up_crowid
        str     x0, [x9]
        mov     x0, x19
        bl      up_action
        mov     x21, x1
        cmp     x0, #OE_IGNORE
        b.eq    7f
        cmp     x0, #OE_REPLACE
        b.eq    5f
        cmp     x0, #OE_UPDATE
        b.eq    6f
        bl      up_raise_prep           // ABORT, FAIL, ROLLBACK
        cmn     x19, #1
        b.ne    3f
        ldr     x9, [x20, #TB_ipk]
        ldr     x10, [x20, #TB_ncols]
        tst     x9, x9
        csel    x9, x10, x9, mi
        str     x9, [sp, #-16]!
        lit     x0, x1, "UNIQUE"
        mov     x2, x20
        mov     x3, sp
        mov     x4, #1
        bl      wr_constraint
3:      lit     x0, x1, "UNIQUE"
        mov     x2, x20
        add     x3, x19, #IX_cols
        ldr     x4, [x19, #IX_ncols]
        bl      wr_constraint
5:      mov     x0, x20                 // REPLACE: the row in the way goes, as DELETE takes it
        la      x1, up_crowid
        mov     x2, #1
        bl      ex_delete_rows
        la      x9, ex_tb
        str     x20, [x9]
        b       8f
6:      mov     x0, x21
        bl      up_do_update
        mov     x1, x0
        mov     x0, #2
        b       9f
7:      mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// up_ix_find(x0 root, x1 key, x2 keylen, x3 fields) -> x0 = 1 if an entry has the key's first
// `fields` fields, x1 = its rowid. Unlike ix_conflict no rowid is exempt: an INSERT's own rowid
// may still be taken when a target's check runs before the rowid's.
fn up_ix_find
        save    x19, x20
        save    x21, x22
        mov     x19, x1
        mov     x20, x2
        mov     x21, x3
        bl      ix_seek
        cbz     x0, 8f
        bl      ix_entry
        mov     x22, x0
        str     x1, [sp, #-16]!
        mov     x2, x0
        mov     x3, x1
        mov     x0, x19
        mov     x1, x20
        mov     x4, x21
        mov     x5, #0
        bl      rec_cmp
        ldr     x1, [sp], #16
        cbnz    x0, 8f
        mov     x0, x22
        bl      ix_key_rowid
        mov     x1, x0
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// up_raise_prep(x0 OE_*): a constraint is about to fail the statement. FAIL keeps the rows
// written so far: the statement ends there as if it had worked, unless it left a foreign key
// broken, which fails it as ABORT (sqlite3VdbeHalt). ROLLBACK takes the transaction with it.
fn up_raise_prep
        cmp     x0, #OE_FAIL
        b.ne    2f
        la      x9, fk_count
        ldr     x9, [x9]
        cmp     x9, #0
        b.le    1f
        bl      fk_fail
1:      bl      sq_commit
        ret_fn
2:      cmp     x0, #OE_ROLLBACK
        b.ne    9f
        la      x9, tx_open
        ldr     x9, [x9]
        cbz     x9, 9f
        mov     x9, #1
        la      x10, up_txkill
        str     x9, [x10]
9:      ret_fn

// up_do_update(x0 clause) -> x0 = rows changed: DO UPDATE on the row in the way, if the clause's
// WHERE lets it, with excluded.* the row that was not inserted
fn up_do_update
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, up_tb
        ldr     x20, [x9]
        ldr     x21, [x20, #TB_ncols]
        la      x0, ex_row
        mov     x9, #(UP_XBASE * SV_SIZE)
        add     x0, x0, x9
        la      x1, up_vals
        lsl     x2, x21, #5
        bl      memcpy
        la      x9, up_rowid            // excluded.rowid, and the INTEGER PRIMARY KEY
        ldr     x10, [x9]
        mov     x11, #SV_INT
        la      x9, ex_row
        mov     x12, #(UP_XBASE * SV_SIZE)
        add     x9, x9, x12
        add     x12, x9, x21, lsl #5
        stp     x11, x10, [x12]
        stp     xzr, xzr, [x12, #16]
        ldr     x13, [x20, #TB_ipk]
        tbnz    x13, #63, 1f
        add     x12, x9, x13, lsl #5
        stp     x11, x10, [x12]
        stp     xzr, xzr, [x12, #16]
1:      ldr     x22, [x19, #UC_where]
        cbz     x22, 2f
        mov     x0, x20
        la      x9, up_crowid
        ldr     x1, [x9]
        bl      ex_fetch
        mov     x0, x22
        la      x1, up_tmp
        bl      ex_eval
        la      x0, up_tmp
        bl      sv_truth
        cmp     x0, #1
        b.ne    8f
2:      ldr     x0, [x19, #UC_stmt]
        la      x1, up_crowid
        mov     x2, #1
        bl      ex_update_rows
        la      x9, ex_tb
        str     x20, [x9]
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// up_write(): the row goes in, as ex_insert writes one
fn up_write
        save    x19, x20
        la      x9, up_tb
        ldr     x19, [x9]
        la      x9, up_rowid
        ldr     x20, [x9]
        ldr     x9, [x19, #TB_nfk]      // foreign keys, its own or other tables' (Constraint.s)
        ldr     x10, [x19, #TB_refs]
        orr     x9, x9, x10
        cbz     x9, 1f
        mov     x0, x19
        la      x1, up_vals
        mov     x2, x20
        bl      fk_insert
1:      la      x0, up_vals
        ldr     x1, [x19, #TB_ncols]
        mov     x2, x20
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        ldr     x0, [x19, #TB_root]
        mov     x1, x20
        bl      wr_put
        mov     x0, x19
        la      x1, up_vals
        mov     x2, x20
        bl      wr_index_add
        la      x9, ex_last
        str     x20, [x9]
        restore x19, x20
        ret_fn
