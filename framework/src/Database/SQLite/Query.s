// framework/src/Database/SQLite/Query.s
//
// SELECT beyond one table read row by row: aggregates and GROUP BY, DISTINCT, joins and
// subqueries. The parser marks such a statement (ST_complex); rs_select hands it here to be
// resolved and planned, and ex_select hands it to Select.s to run.
//
// Every FROM item of every SELECT in the statement gets its own ex_row slots, after the 257 the
// single-table path uses, so a subquery's columns never overwrite its outer query's. Aggregates
// get a slot each too: Aggregate.s puts a group's result there before the result columns,
// HAVING and ORDER BY are evaluated, and ex_eval reads it like a column.
//
// Names resolve as sqlite3 resolves them (resolve.c): a column of the innermost SELECT's FROM
// items, then a result column's alias where the clause allows one, then the enclosing SELECTs'
// FROM items; "ambiguous column name" when two items have it, unless USING or NATURAL joined
// them.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

        .set QX_FIRSTSLOT, UP_XBASE + SQ_MAXCOL + 1    // after a table's row and excluded.*

        .section .rodata
qx_ordinals:    .ascii "thstndrd"

        .bss
        .balign 8
        .global ex_gen, qx_curq, qx_floor, qx_used, qx_rstmt
ex_gen:         .skip 8                 // bumped by every statement: what was made for an older one is stale
qx_curq:        .skip 8                 // the SELECT being resolved, or 0
qx_rstmt:       .skip 8                 // the statement being resolved
qx_aggok:       .skip 8                 // aggregates are allowed where names are being resolved
qx_aggmsg:      .skip 8                 // else: 0 "misuse of aggregate function", 1 "misuse of
                                        // aggregate:", 2 not allowed in GROUP BY
qx_inagg:       .skip 8                 // resolving an aggregate's arguments
qx_nslot:       .skip 8                 // the next free ex_row slot
qx_floor:       .skip 8                 // arena memory below this outlives the current row
qx_used:        .skip QX_MAXSLOT        // a byte per slot: 1 read outside an aggregate's
                                        // arguments, | 2 read anywhere

        .text

// ---------------------------------------------------------------------------------------------
// Memory
// ---------------------------------------------------------------------------------------------

// qx_reset(x0 stmt): ex_resolve, before a statement's names are resolved
leaf qx_reset
        la      x9, qx_rstmt
        str     x0, [x9]
        la      x9, qx_curq
        str     xzr, [x9]
        la      x9, qx_aggok
        str     xzr, [x9]
        la      x9, qx_aggmsg
        str     xzr, [x9]
        la      x9, qx_inagg
        str     xzr, [x9]
        la      x9, qx_nslot
        mov     x10, #QX_FIRSTSLOT
        str     x10, [x9]
        ret

// qx_begin(): db_statement, before a statement runs
fn qx_begin
        la      x9, ex_gen
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        bl      qx_settle
        ret_fn

// qx_settle(): what the arena holds now outlives the current row (a consumer kept it)
fn qx_settle
        bl      arena_top
        la      x9, qx_floor
        str     x0, [x9]
        ret_fn

// qx_keep_alloc(x0 n) -> x0 = memory for the rest of the statement's execution
fn qx_keep_alloc
        bl      arena_alloc
        str     x0, [sp, #-16]!
        bl      qx_settle
        ldr     x0, [sp], #16
        ret_fn

// qx_rewind(x0 mark): give back what the row took since arena_top() returned mark
fn qx_rewind
        la      x9, qx_floor
        ldr     x9, [x9]
        cmp     x0, x9
        csel    x0, x0, x9, hs
        bl      arena_rewind
        ret_fn

// ---------------------------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------------------------

// qx_fail(x0 text, x1 len): "SQLSTATE[HY000]: General error: 1 <text>"
fn qx_fail
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// qx_agg_name(x0 node) -> x0, x1 = the aggregate's name
fn qx_agg_name
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COUNT
        b.ne    1f
        lit     x0, x1, "count"
        ret_fn
1:      bl      fx_name
        ret_fn

// qx_agg_error(x0 node, x1 kind): an aggregate where the clause allows none
fn qx_agg_error
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #2
        b.ne    1f
        lit     x0, x1, "aggregate functions are not allowed in the GROUP BY clause"
        bl      qx_fail
1:      bl      px_err_start
        lit     x1, x2, "misuse of aggregate function "
        cbz     x20, 2f
        lit     x1, x2, "misuse of aggregate: "
2:      bl      sq_append
        mov     x21, x0
        mov     x0, x19
        bl      qx_agg_name
        mov     x2, x1
        mov     x1, x0
        mov     x0, x21
        bl      sq_append
        lit     x1, x2, "()"
        bl      sq_append
        bl      px_err_end

// qx_range_error(x0 term, from 0, x1 clause, x2 its length, x3 result columns):
// "2nd GROUP BY term out of range - should be between 1 and 3"
fn qx_range_error
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        bl      px_err_start
        mov     x1, x0
        mov     x0, x19
        bl      qx_ordinal
        mov     w9, #' '
        strb    w9, [x0], #1
        mov     x1, x20
        mov     x2, x21
        bl      sq_append
        lit     x1, x2, " BY term out of range - should be between 1 and "
        bl      sq_append
        mov     x23, x0
        mov     x0, x22
        mov     x1, x23
        bl      u64_to_dec
        add     x0, x23, x0
        bl      px_err_end

// qx_ordinal(x0 term, from 0, x1 cursor) -> x0 = the cursor past "1st", "2nd", "11th", ...
fn qx_ordinal
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        add     x0, x19, #1
        bl      u64_to_dec
        add     x20, x20, x0
        add     x9, x19, #1
        mov     x10, #10
        udiv    x11, x9, x10
        msub    x12, x11, x10, x9       // the last digit
        udiv    x13, x11, x10
        msub    x13, x13, x10, x11      // the tens
        cmp     x12, #4
        csel    x12, xzr, x12, hs
        cmp     x13, #1
        csel    x12, xzr, x12, eq
        la      x9, qx_ordinals
        add     x9, x9, x12, lsl #1
        ldrh    w10, [x9]
        strh    w10, [x20], #2
        mov     x0, x20
        restore x19, x20
        ret_fn

// qx_slots(x0 n) -> x0 = the first of n new ex_row slots
fn qx_slots
        la      x9, qx_nslot
        ldr     x10, [x9]
        add     x11, x10, x0
        cmp     x11, #QX_MAXSLOT
        b.hi    1f
        str     x11, [x9]
        mov     x0, x10
        ret_fn
1:      lit     x0, x1, "this driver reads at most 1534 columns and aggregates in one statement"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_refuse3

// ---------------------------------------------------------------------------------------------
// Walking expressions
// ---------------------------------------------------------------------------------------------

// qx_walk(x0 node, x1 callback, x2 context): callback(x0 node, x1 context) for the node and
// every node under it, parents first. A subquery's statement is the callback's business.
fn qx_walk
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        cbz     x19, 9f
        mov     x0, x19
        mov     x1, x21
        blr     x20
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_CMP
        b.eq    .Lqw_ab
        cmp     x9, #EK_AND
        b.eq    .Lqw_ab
        cmp     x9, #EK_OR
        b.eq    .Lqw_ab
        cmp     x9, #EK_IS
        b.eq    .Lqw_ab
        cmp     x9, #EK_ARITH
        b.eq    .Lqw_ab
        cmp     x9, #EK_CONCAT
        b.eq    .Lqw_ab
        cmp     x9, #EK_BITOP
        b.eq    .Lqw_ab
        cmp     x9, #EK_LIKE
        b.eq    .Lqw_like
        cmp     x9, #EK_NOT
        b.eq    .Lqw_a
        cmp     x9, #EK_NEG
        b.eq    .Lqw_a
        cmp     x9, #EK_ISNULL
        b.eq    .Lqw_a
        cmp     x9, #EK_CAST
        b.eq    .Lqw_a
        cmp     x9, #EK_COLLATE
        b.eq    .Lqw_a
        cmp     x9, #EK_BITNOT
        b.eq    .Lqw_a
        cmp     x9, #EK_INSUB
        b.eq    .Lqw_a
        cmp     x9, #EK_IN
        b.eq    .Lqw_in
        cmp     x9, #EK_CASE
        b.eq    .Lqw_case
        cmp     x9, #EK_FUNC
        b.eq    .Lqw_args
        cmp     x9, #EK_AGG
        b.eq    .Lqw_args
        b       9f
.Lqw_like:
        ldr     x0, [x19, #EX_d]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
.Lqw_ab:
        ldr     x0, [x19, #EX_b]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
.Lqw_a:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
        b       9f
.Lqw_in:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
.Lqw_args:
        mov     x22, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x22, x9
        b.hs    9f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x22, lsl #3]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
        add     x22, x22, #1
        b       1b
.Lqw_case:
        ldr     x0, [x19, #EX_a]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
        mov     x22, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x22, x9
        b.hs    2f
        ldr     x9, [x19, #EX_b]
        add     x23, x9, x22, lsl #4
        ldr     x0, [x23]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
        ldr     x0, [x23, #8]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
        add     x22, x22, #1
        b       1b
2:      ldr     x0, [x19, #EX_d]
        mov     x1, x20
        mov     x2, x21
        bl      qx_walk
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_cb_agg(x0 node, x1 &found): the first aggregate into found
fn qx_cb_agg
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_AGG
        b.eq    1f
        cmp     x9, #EK_COUNT
        b.ne    9f
1:      ldr     x9, [x1]
        cbnz    x9, 9f
        str     x0, [x1]
9:      ret_fn

// qx_first_agg(x0 node) -> x0 = the first aggregate in the expression, or 0
fn qx_first_agg
        sub     sp, sp, #16
        str     xzr, [sp]
        la      x1, qx_cb_agg
        mov     x2, sp
        bl      qx_walk
        ldr     x0, [sp]
        add     sp, sp, #16
        ret_fn

// qx_same(x0 a, x1 b) -> x0 = 1 if the expressions are the same (sqlite3ExprCompare, for the
// kinds an aggregate's argument usually is)
fn qx_same
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x19, x20
        b.eq    .Lqs_yes
        cbz     x19, .Lqs_no
        cbz     x20, .Lqs_no
        ldr     x9, [x19, #EX_op]
        ldr     x10, [x20, #EX_op]
        cmp     x9, x10
        b.ne    .Lqs_no
        cmp     x9, #EK_COL
        b.eq    .Lqs_field_a
        cmp     x9, #EK_PARAM
        b.eq    .Lqs_field_a
        cmp     x9, #EK_COUNT
        b.eq    .Lqs_yes
        cmp     x9, #EK_LIT
        b.eq    .Lqs_lit
        cmp     x9, #EK_CMP
        b.eq    .Lqs_cab
        cmp     x9, #EK_IS
        b.eq    .Lqs_cab
        cmp     x9, #EK_ARITH
        b.eq    .Lqs_cab
        cmp     x9, #EK_BITOP
        b.eq    .Lqs_cab
        cmp     x9, #EK_AND
        b.eq    .Lqs_ab
        cmp     x9, #EK_OR
        b.eq    .Lqs_ab
        cmp     x9, #EK_CONCAT
        b.eq    .Lqs_ab
        cmp     x9, #EK_NOT
        b.eq    .Lqs_a
        cmp     x9, #EK_NEG
        b.eq    .Lqs_a
        cmp     x9, #EK_BITNOT
        b.eq    .Lqs_a
        cmp     x9, #EK_ISNULL
        b.eq    .Lqs_ca
        cmp     x9, #EK_CAST
        b.eq    .Lqs_ba
        cmp     x9, #EK_COLLATE
        b.eq    .Lqs_ba
        cmp     x9, #EK_FUNC
        b.eq    .Lqs_call
        cmp     x9, #EK_AGG
        b.eq    .Lqs_call
        b       .Lqs_no
.Lqs_field_a:
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x20, #EX_a]
        cmp     x9, x10
        b.eq    .Lqs_yes
        b       .Lqs_no
.Lqs_lit:
        ldr     x19, [x19, #EX_a]
        ldr     x20, [x20, #EX_a]
        ldr     x9, [x19, #SV_type]
        ldr     x10, [x20, #SV_type]
        cmp     x9, x10
        b.ne    .Lqs_no
        cmp     x9, #SV_TEXT
        b.hs    1f
        ldr     x9, [x19, #SV_i]
        ldr     x10, [x20, #SV_i]
        cmp     x9, x10
        b.eq    .Lqs_yes
        b       .Lqs_no
1:      ldp     x0, x1, [x19, #SV_i]
        ldp     x2, x3, [x20, #SV_i]
        bl      memeq
        b       .Lqs_done
.Lqs_cab:
        ldr     x9, [x19, #EX_c]
        ldr     x10, [x20, #EX_c]
        cmp     x9, x10
        b.ne    .Lqs_no
.Lqs_ab:
        ldr     x0, [x19, #EX_b]
        ldr     x1, [x20, #EX_b]
        bl      qx_same
        cbz     x0, .Lqs_done
.Lqs_a:
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x20, #EX_a]
        bl      qx_same
        b       .Lqs_done
.Lqs_ca:
        ldr     x9, [x19, #EX_c]
        ldr     x10, [x20, #EX_c]
        cmp     x9, x10
        b.ne    .Lqs_no
        b       .Lqs_a
.Lqs_ba:
        ldr     x9, [x19, #EX_b]
        ldr     x10, [x20, #EX_b]
        cmp     x9, x10
        b.ne    .Lqs_no
        b       .Lqs_a
.Lqs_call:
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x20, #EX_a]
        cmp     x9, x10
        b.ne    .Lqs_no
        ldp     x9, x10, [x19, #EX_c]   // arguments, DISTINCT
        ldp     x11, x12, [x20, #EX_c]
        cmp     x9, x11
        b.ne    .Lqs_no
        cmp     x10, x12
        b.ne    .Lqs_no
        mov     x21, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x21, x9
        b.hs    .Lqs_yes
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x21, lsl #3]
        ldr     x9, [x20, #EX_b]
        ldr     x1, [x9, x21, lsl #3]
        bl      qx_same
        cbz     x0, .Lqs_done
        add     x21, x21, #1
        b       1b
.Lqs_yes:
        mov     x0, #1
        b       .Lqs_done
.Lqs_no:
        mov     x0, #0
.Lqs_done:
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_coll(x0 node) -> x0 = the collation the expression brings (BINARY when it brings none)
fn qx_coll
        bl      rs_coll
        cmp     x0, #0
        csel    x0, x0, xzr, gt
        ret_fn

// ---------------------------------------------------------------------------------------------
// FROM items
// ---------------------------------------------------------------------------------------------

// qx_fi_named(x0 item, x1 name, x2 len) -> x0 = 1 if a qualifier names the item: its alias if
// it has one, else its table's name
fn qx_fi_named
        mov     x3, x2
        mov     x2, x1
        ldp     x9, x10, [x0, #FI_alias]
        cbnz    x9, 1f
        ldp     x9, x10, [x0, #FI_name]
        cbz     x9, 8f
1:      mov     x0, x9
        mov     x1, x10
        bl      memieq
        ret_fn
8:      mov     x0, #0
        ret_fn

// qx_fi_column(x0 item, x1 name, x2 len) -> x0 = the item's column with the name, or -1
fn qx_fi_column
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x19, #FI_table]
        cbz     x9, 1f
        mov     x0, x20
        mov     x1, x21
        mov     x2, x9
        bl      sc_column
        b       9f
1:      ldr     x22, [x19, #FI_sub]     // a subquery: its result columns' names
        mov     x23, #0
2:      ldr     x9, [x22, #ST_ncol]
        cmp     x23, x9
        b.hs    8f
        ldr     x9, [x22, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x23, x10, x9
        ldp     x0, x1, [x9, #RC_name]
        mov     x2, x20
        mov     x3, x21
        bl      memieq
        cbnz    x0, 3f
        add     x23, x23, #1
        b       2b
3:      mov     x0, x23
        b       9f
8:      mov     x0, #-1
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_fi_colname(x0 item, x1 column) -> x0, x1 = the name a result column that is just the
// column gets
fn qx_fi_colname
        ldr     x9, [x0, #FI_table]
        cbz     x9, 1f
        mov     x0, x1
        mov     x1, x9
        bl      rs_colname
        ret_fn
1:      ldr     x9, [x0, #FI_sub]
        ldr     x9, [x9, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x1, x10, x9
        ldp     x0, x1, [x9, #RC_name]
        ret_fn

// qx_fi_type(x0 item, x1 column) -> x0 = its affinity, x1 = its collation
fn qx_fi_type
        save    x19, x20
        ldr     x9, [x0, #FI_table]
        cbz     x9, 2f
        ldr     x10, [x9, #TB_ncols]
        cmp     x1, x10
        b.hs    1f
        ldr     x10, [x9, #TB_cols]
        mov     x11, #CO_SIZE
        madd    x10, x1, x11, x10
        ldr     x0, [x10, #CO_aff]
        ldr     x1, [x10, #CO_coll]
        b       9f
1:      mov     x0, #AFF_INTEGER        // the rowid
        mov     x1, #COLL_BINARY
        b       9f
2:      ldr     x9, [x0, #FI_sub]       // a subquery's column: its expression's
        ldr     x10, [x9, #ST_outer]
        cbz     x10, 3f
        mov     x0, x9                  // a compound's: Compound.s
        bl      cq_coltype
        b       9f
3:      ldr     x9, [x9, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x1, x10, x9
        ldr     x19, [x9, #RC_expr]
        mov     x0, x19
        bl      rs_aff
        mov     x20, x0
        mov     x0, x19
        bl      qx_coll
        mov     x1, x0
        mov     x0, x20
9:      restore x19, x20
        ret_fn

// qx_bind(x0 node, x1 item, x2 column, x3 the SELECT the item belongs to): the name is the
// item's column
fn qx_bind
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x0, x20
        mov     x1, x21
        bl      qx_fi_type
        mov     x9, #EK_COL
        str     x9, [x19, #EX_op]
        ldr     x9, [x20, #FI_base]
        add     x9, x9, x21             // the slot
        stp     x9, x0, [x19, #EX_a]
        stp     x1, xzr, [x19, #EX_c]
        str     xzr, [x19, #EX_e]
        mov     x0, x9
        mov     x1, x22
        bl      qx_note_slot
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_note_slot(x0 slot, x1 the SELECT whose item it is): the current SELECT reads it. Inside
// an aggregate's arguments only an enclosing SELECT's columns count as read; every SELECT in
// between reads an enclosing one's column, and its result depends on that row.
fn qx_note_slot
        la      x9, qx_used             // referenced at all: Access.s's covering indexes
        ldrb    w10, [x9, x0]
        orr     w10, w10, #2
        strb    w10, [x9, x0]
        la      x9, qx_curq
        ldr     x10, [x9]
        cmp     x10, x1
        b.ne    2f
        la      x9, qx_inagg
        ldr     x9, [x9]
        cbnz    x9, 9f
        b       3f
2:      cmp     x10, x1                 // each SELECT between: correlated
        b.eq    3f
        cbz     x10, 3f
        mov     x9, #1
        str     x9, [x10, #QX_corr]
        ldr     x9, [x10, #QX_refmax]
        cmp     x9, x0
        csel    x9, x9, x0, gt
        str     x9, [x10, #QX_refmax]
        ldr     x10, [x10, #QX_up]
        b       2b
3:      la      x9, qx_used
        ldrb    w10, [x9, x0]
        orr     w10, w10, #1
        strb    w10, [x9, x0]
9:      ret_fn

// ---------------------------------------------------------------------------------------------
// Names
// ---------------------------------------------------------------------------------------------

// qx_resolve_name(x0 node): rs_expr hands EK_NAME here while a SELECT is being resolved
fn qx_resolve_name
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        la      x9, qx_curq
        ldr     x20, [x9]
.Lrn_level:
        mov     x23, #0                 // items with the column
        mov     x26, #0                 // items with a rowid, when none has the column
        mov     x21, #0
1:      ldr     x9, [x20, #QX_nfrom]
        cmp     x21, x9
        b.hs    5f
        ldr     x9, [x20, #QX_from]
        mov     x10, #FI_SIZE
        madd    x28, x21, x10, x9
        ldr     x9, [x19, #EX_c]        // qualified: only the item it names
        cbz     x9, 2f
        mov     x0, x28
        ldp     x1, x2, [x19, #EX_c]
        bl      qx_fi_named
        cbz     x0, 4f
2:      mov     x0, x28
        ldp     x1, x2, [x19, #EX_a]
        bl      qx_fi_column
        tbnz    x0, #63, 3f
        ldr     x9, [x19, #EX_c]        // unqualified: USING and NATURAL hide the right one
        cbnz    x9, 21f
        ldr     x10, [x28, #FI_hide]
        ldrb    w10, [x10, x0]
        cbnz    w10, 4f
21:     add     x23, x23, #1
        mov     x24, x28
        mov     x25, x0
        b       4f
3:      ldr     x9, [x28, #FI_table]    // rowid, oid or _rowid_
        cbz     x9, 4f
        ldp     x0, x1, [x19, #EX_a]
        bl      rs_isrowid
        cbz     x0, 4f
        add     x26, x26, #1
        mov     x27, x28
4:      add     x21, x21, #1
        b       1b
5:      cbnz    x23, 6f
        cbz     x26, 7f
        mov     x23, x26
        mov     x24, x27
        ldr     x25, [x27, #FI_ncols]
6:      cmp     x23, #1
        b.hi    .Lrn_ambiguous
        mov     x0, x19
        mov     x1, x24
        mov     x2, x25
        mov     x3, x20
        bl      qx_bind
        b       9f
7:      ldr     x9, [x20, #QX_alias]    // a result column's alias
        cbz     x9, 8f
        ldr     x9, [x19, #EX_c]
        cbnz    x9, 8f
        mov     x0, x20
        mov     x1, x19
        bl      qx_alias
        cbnz    x0, 9f
8:      ldr     x20, [x20, #QX_up]      // the enclosing SELECT
        cbnz    x20, .Lrn_level
        mov     x0, x19                 // the table an UPDATE or DELETE writes: Subquery.s
        bl      qs_outer_name
        cbnz    x0, 9f
        ldr     x9, [x19, #EX_c]        // TRUE and FALSE, when nothing has the name
        cbnz    x9, .Lrn_none
        ldp     x0, x1, [x19, #EX_a]
        lit     x2, x3, "TRUE"
        bl      memieq
        la      x10, ex_sv_one
        cbnz    x0, 81f
        ldp     x0, x1, [x19, #EX_a]
        lit     x2, x3, "FALSE"
        bl      memieq
        cbz     x0, .Lrn_none
        la      x10, ex_sv_zero
81:     mov     x9, #EK_LIT
        str     x9, [x19, #EX_op]
        str     x10, [x19, #EX_a]
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrn_ambiguous:
        bl      px_err_start
        lit     x1, x2, "ambiguous column name: "
        b       1f
.Lrn_none:
        bl      px_err_start
        lit     x1, x2, "no such column: "
1:      bl      sq_append
        ldr     x9, [x19, #EX_c]
        cbz     x9, 2f
        ldp     x1, x2, [x19, #EX_c]
        cmp     x2, #256
        mov     x9, #256
        csel    x2, x2, x9, ls
        bl      sq_append
        mov     w9, #'.'
        strb    w9, [x0], #1
2:      ldp     x1, x2, [x19, #EX_a]
        cmp     x2, #256
        mov     x9, #256
        csel    x2, x2, x9, ls
        bl      sq_append
        bl      px_err_end

// qx_alias(x0 SELECT, x1 node) -> x0 = 1 if the name is one of its result columns' aliases:
// the node becomes that column's expression
fn qx_alias
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x19, #QX_stmt]
        mov     x22, #0
1:      ldr     x9, [x21, #ST_ncol]
        cmp     x22, x9
        b.hs    8f
        ldr     x9, [x21, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x23, x22, x10, x9
        ldr     x9, [x23, #RC_alias]
        cbz     x9, 2f
        ldp     x0, x1, [x20, #EX_a]
        ldp     x2, x3, [x23, #RC_name]
        bl      memieq
        cbnz    x0, 3f
2:      add     x22, x22, #1
        b       1b
3:      ldr     x23, [x23, #RC_expr]
        la      x9, qx_aggok
        ldr     x9, [x9]
        cbnz    x9, 4f
        mov     x0, x23
        bl      qx_first_agg
        cbz     x0, 4f
        la      x9, qx_aggmsg
        ldr     x1, [x9]
        bl      qx_agg_error
4:      ldp     x9, x10, [x23]          // a copy of the resolved expression's node
        stp     x9, x10, [x20]
        ldp     x9, x10, [x23, #16]
        stp     x9, x10, [x20, #16]
        ldp     x9, x10, [x23, #32]
        stp     x9, x10, [x20, #32]
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_colname(x0 slot) -> x0, x1 = the name of the column in the slot, as a result column
fn qx_colname
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, qx_curq
        ldr     x20, [x9]
1:      cbz     x20, 8f
        mov     x21, #0
2:      ldr     x9, [x20, #QX_nfrom]
        cmp     x21, x9
        b.hs    4f
        ldr     x9, [x20, #QX_from]
        mov     x10, #FI_SIZE
        madd    x22, x21, x10, x9
        ldr     x9, [x22, #FI_base]
        subs    x1, x19, x9
        b.lo    3f
        ldr     x10, [x22, #FI_ncols]
        cmp     x1, x10
        b.hi    3f
        mov     x0, x22
        bl      qx_fi_colname
        b       9f
3:      add     x21, x21, #1
        b       2b
4:      ldr     x20, [x20, #QX_up]
        b       1b
8:      lit     x0, x1, "?"
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Aggregates
// ---------------------------------------------------------------------------------------------

// qx_resolve_agg(x0 node): an aggregate call (EK_AGG, or EK_COUNT for count(*)). It belongs to
// the SELECT being resolved, which keeps one slot per distinct aggregate.
fn qx_resolve_agg
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        la      x9, qx_curq
        ldr     x20, [x9]
        cbz     x20, .Lra_misuse
        la      x9, qx_aggok
        ldr     x9, [x9]
        cbz     x9, .Lra_misuse
        la      x9, qx_aggok            // its arguments hold no aggregate
        str     xzr, [x9]
        la      x9, qx_aggmsg
        ldr     x23, [x9]
        str     xzr, [x9]
        la      x9, qx_inagg
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AGG
        b.ne    2f
        mov     x21, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x21, x9
        b.hs    2f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x21, lsl #3]
        bl      rs_expr
        add     x21, x21, #1
        b       1b
2:      la      x9, qx_inagg
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        la      x9, qx_aggmsg
        str     x23, [x9]
        la      x9, qx_aggok
        mov     x10, #1
        str     x10, [x9]
        mov     x21, #0                 // the same aggregate again shares the slot
3:      ldr     x9, [x20, #QX_naggs]
        cmp     x21, x9
        b.hs    5f
        ldr     x9, [x20, #QX_aggs]
        ldr     x22, [x9, x21, lsl #3]
        mov     x0, x22
        mov     x1, x19
        bl      qx_same
        cbz     x0, 4f
        ldr     x9, [x22, #EX_e]
        str     x9, [x19, #EX_e]
        b       9f
4:      add     x21, x21, #1
        b       3b
5:      mov     x0, #1
        bl      qx_slots
        str     x0, [x19, #EX_e]
        ldr     x0, [x20, #QX_aggs]
        ldr     x1, [x20, #QX_naggs]
        ldr     x2, [x20, #QX_acap]
        mov     x3, #8
        bl      px_vec
        str     x0, [x20, #QX_aggs]
        str     x1, [x20, #QX_acap]
        ldr     x9, [x20, #QX_naggs]
        str     x19, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x20, #QX_naggs]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lra_misuse:
        mov     x0, x19
        la      x9, qx_aggmsg
        ldr     x1, [x9]
        bl      qx_agg_error

// qx_agg_kind(x0 node) -> x0 = AGK_*
fn qx_agg_kind
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COUNT
        b.ne    1f
        mov     x0, #AGK_COUNTSTAR
        ret_fn
1:      ldr     x9, [x0, #EX_a]         // by its place among the aggregates in Func.s's table
        la      x10, fx_agg_count
        sub     x9, x9, x10
        mov     x10, #48
        udiv    x9, x9, x10
        cmp     x9, #6
        mov     x10, #6
        csel    x9, x9, x10, ls         // string_agg is group_concat
        add     x0, x9, #AGK_COUNT
        ret_fn

// qx_cb_mm(x0 node, x1 context): the aggregates in the order sqlite3 meets them; a min() or
// max() met for the first time is the latest candidate. Context: SELECT, seen bytes, candidate.
fn qx_cb_mm
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AGG
        b.eq    1f
        cmp     x9, #EK_COUNT
        b.ne    9f
1:      ldr     x21, [x20]              // the SELECT
        mov     x22, #0
2:      ldr     x9, [x21, #QX_naggs]
        cmp     x22, x9
        b.hs    9f
        ldr     x9, [x21, #QX_aggs]
        ldr     x9, [x9, x22, lsl #3]
        ldr     x10, [x9, #EX_e]
        ldr     x11, [x19, #EX_e]
        cmp     x10, x11
        b.eq    3f
        add     x22, x22, #1
        b       2b
3:      ldr     x9, [x20, #8]           // met before: it keeps its place
        ldrb    w10, [x9, x22]
        cbnz    w10, 9f
        mov     w10, #1
        strb    w10, [x9, x22]
        ldr     x9, [x21, #QX_akind]
        ldr     x9, [x9, x22, lsl #3]
        cmp     x9, #AGK_MIN
        b.eq    4f
        cmp     x9, #AGK_MAX
        b.ne    9f
4:      str     x22, [x20, #16]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Resolving a SELECT
// ---------------------------------------------------------------------------------------------

// qx_resolve_top(x0 stmt): rs_select hands a statement the parser marked here
fn qx_resolve_top
        save    x19, x20
        mov     x19, x0
        str     xzr, [x19, #ST_count]
        la      x0, qx_used
        mov     w1, #0
        mov     x2, #QX_MAXSLOT
        bl      memset
        mov     x0, x19
        mov     x1, #0
        bl      qx_resolve_select
        restore x19, x20
        ret_fn

// qx_star(x0 SELECT, x1 qualifier or 0, x2 its length, x3 result columns or 0 to count, x4 the
// next one) -> x0 = the next one after * or t.*: the columns of every item, or of the one named
fn qx_star
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, #0                 // the item
        mov     x28, #0                 // matched
1:      ldr     x9, [x19, #QX_nfrom]
        cmp     x24, x9
        b.hs    8f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x25, x24, x10, x9
        cbz     x20, 2f
        mov     x0, x25
        mov     x1, x20
        mov     x2, x21
        bl      qx_fi_named
        cbz     x0, 7f
2:      mov     x28, #1
        mov     x26, #0                 // the column
3:      ldr     x9, [x25, #FI_ncols]
        cmp     x26, x9
        b.hs    7f
        cbnz    x20, 4f
        ldr     x9, [x25, #FI_hide]
        ldrb    w9, [x9, x26]
        cbnz    w9, 6f
4:      cbz     x22, 5f
        mov     x0, #EK_COL
        bl      px_node
        mov     x27, x0
        mov     x1, x25
        mov     x2, x26
        mov     x3, x19
        bl      qx_bind
        mov     x0, x25
        mov     x1, x26
        bl      qx_fi_colname
        mov     x9, #RC_SIZE
        madd    x10, x23, x9, x22
        str     x27, [x10, #RC_expr]
        stp     x0, x1, [x10, #RC_name]
        str     xzr, [x10, #RC_alias]
5:      add     x23, x23, #1
6:      add     x26, x26, #1
        b       3b
7:      add     x24, x24, #1
        b       1b
8:      cbz     x20, 9f
        cbnz    x28, 9f
        lit     x0, x1, "no such table: "
        mov     x2, x20
        mov     x3, x21
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
9:      mov     x0, x23
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_expand(x0 SELECT): * and t.* in the result columns become the columns they stand for
fn qx_expand
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x9, [x20, #ST_star]
        cbnz    x9, 2f
        mov     x21, #0                 // a * among the result columns?
1:      ldr     x9, [x20, #ST_ncol]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x20, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x21, x10, x9
        ldr     x9, [x9, #RC_expr]
        ldr     x9, [x9, #EX_op]
        cmp     x9, #EK_STAR
        b.eq    2f
        add     x21, x21, #1
        b       1b
2:      mov     x25, #0                 // pass 0 counts, pass 1 fills
        mov     x22, #0
3:      mov     x23, #0                 // the next result column
        ldr     x9, [x20, #ST_star]
        cbz     x9, 4f
        ldr     x9, [x19, #QX_nfrom]
        cbz     x9, .Lqe_notables
        mov     x0, x19
        mov     x1, #0
        mov     x2, #0
        mov     x3, x22
        mov     x4, x23
        bl      qx_star
        mov     x23, x0
        b       7f
4:      mov     x21, #0
5:      ldr     x9, [x20, #ST_ncol]
        cmp     x21, x9
        b.hs    7f
        ldr     x9, [x20, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x24, x21, x10, x9
        ldr     x26, [x24, #RC_expr]
        ldr     x9, [x26, #EX_op]
        cmp     x9, #EK_STAR
        b.ne    6f
        ldr     x1, [x26, #EX_a]
        cbnz    x1, 51f
        ldr     x9, [x19, #QX_nfrom]
        cbz     x9, .Lqe_notables
51:     mov     x0, x19
        ldp     x1, x2, [x26, #EX_a]
        mov     x3, x22
        mov     x4, x23
        bl      qx_star
        mov     x23, x0
        b       61f
6:      cbz     x22, 60f
        mov     x9, #RC_SIZE
        madd    x10, x23, x9, x22
        ldp     x11, x12, [x24]
        stp     x11, x12, [x10]
        ldp     x11, x12, [x24, #16]
        stp     x11, x12, [x10, #16]
60:     add     x23, x23, #1
61:     add     x21, x21, #1
        b       5b
7:      cbnz    x25, 8f
        cmp     x23, #SQ_MAXCOL
        b.hi    .Lqe_many
        mov     x9, #RC_SIZE
        mul     x0, x23, x9
        cmp     x0, #0
        mov     x9, #RC_SIZE
        csel    x0, x0, x9, ne
        bl      px_alloc
        mov     x22, x0
        mov     x25, #1
        b       3b
8:      stp     x23, x22, [x20, #ST_ncol]
        str     xzr, [x20, #ST_star]
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lqe_notables:
        lit     x0, x1, "no tables specified"
        bl      qx_fail
.Lqe_many:
        lit     x0, x1, "too many columns in result set"
        bl      qx_fail

// qx_from(x0 SELECT): the FROM items' tables and slots
fn qx_from
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldp     x21, x22, [x20, #ST_nfrom]
        cbnz    x21, 1f
        ldr     x9, [x20, #ST_name]     // one table: the single-table path's fields
        cbz     x9, 1f
        mov     x0, #FI_SIZE
        bl      px_alloc
        mov     x22, x0
        ldp     x9, x10, [x20, #ST_name]
        stp     x9, x10, [x22, #FI_name]
        ldp     x9, x10, [x20, #ST_alias]
        stp     x9, x10, [x22, #FI_alias]
        mov     x21, #1
        stp     x21, x22, [x20, #ST_nfrom]
1:      stp     x21, x22, [x19, #QX_nfrom]
        la      x9, qx_nslot
        ldr     x9, [x9]
        str     x9, [x19, #QX_lo]
        mov     x23, #0
2:      cmp     x23, x21
        b.hs    8f
        mov     x9, #FI_SIZE
        madd    x24, x23, x9, x22
        ldr     x9, [x24, #FI_sub]
        cbz     x9, 3f
        mov     x0, x19
        mov     x1, x24
        bl      qx_from_sub
        b       4f
3:      ldp     x0, x1, [x24, #FI_name]
        bl      sc_table
        cbz     x0, .Lqf_none
        str     x0, [x24, #FI_table]
        ldr     x9, [x0, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.ne    .Lqf_unusable
        ldr     x9, [x0, #TB_ncols]
        str     x9, [x24, #FI_ncols]
4:      ldr     x0, [x24, #FI_ncols]
        add     x0, x0, #1
        bl      qx_slots
        str     x0, [x24, #FI_base]
        ldr     x0, [x24, #FI_ncols]
        add     x0, x0, #1
        bl      px_alloc
        str     x0, [x24, #FI_hide]
        add     x23, x23, #1
        b       2b
8:      la      x9, qx_nslot
        ldr     x9, [x9]
        str     x9, [x19, #QX_fhi]
        cbz     x21, 9f                 // names in messages: the first table
        ldr     x9, [x22, #FI_table]
        la      x10, rs_tb
        str     x9, [x10]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lqf_none:
        lit     x0, x1, "no such table: "
        ldp     x2, x3, [x24, #FI_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
.Lqf_unusable:
        mov     x21, x0
        bl      qx_err_start0
        lit     x1, x2, "this driver cannot read "
        bl      sq_append
        ldp     x1, x2, [x21, #TB_name]
        bl      sq_append
        lit     x1, x2, " because of "
        bl      sq_append
        ldp     x1, x2, [x21, #TB_why]
        bl      sq_append
        bl      px_err_end

// qx_err_start0() -> x0: px_msg with "SQLSTATE[HY000]: General error: " and no code, for what
// this driver does not do
fn qx_err_start0
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: "
        bl      sq_append
        ret_fn

// qx_from_sub(x0 SELECT, x1 item): (SELECT ...) in FROM, resolved as a SELECT of its own whose
// names see the SELECTs around this one but not this one's FROM items. Its rows are made when
// the item is opened (Subquery.s); reading an enclosing SELECT, it makes this one correlated.
fn qx_from_sub
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x20, #FI_sub]
        ldr     x1, [x19, #QX_up]
        bl      qx_resolve_select
        mov     x21, x0
        ldr     x0, [x20, #FI_sub]      // a WITH table's column names (Grammar.s)
        bl      px_cte_columns
        ldr     x9, [x20, #FI_sub]
        ldr     x9, [x9, #ST_ncol]
        str     x9, [x20, #FI_ncols]
        ldr     x9, [x21, #QX_corr]
        cbz     x9, 9f
        str     x9, [x19, #QX_corr]
        ldr     x9, [x21, #QX_refmax]
        ldr     x10, [x19, #QX_refmax]
        cmp     x10, x9
        csel    x10, x10, x9, gt
        str     x10, [x19, #QX_refmax]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_using(x0 SELECT): USING (...) and NATURAL become ON terms; the right item's columns are
// hidden from unqualified names and from *
fn qx_using
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, #1                 // the item: the first has nothing on its left
1:      ldr     x9, [x19, #QX_nfrom]
        cmp     x20, x9
        b.hs    9f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x20, x10, x9
        ldr     x9, [x21, #FI_join]
        tst     x9, #JT_NATURAL
        b.eq    5f
        ldr     x10, [x21, #FI_on]      // NATURAL: every column the right has and the left too
        ldr     x11, [x21, #FI_nusing]
        orr     x10, x10, x11
        cbnz    x10, .Lqu_natural
        mov     x22, #0
2:      ldr     x9, [x21, #FI_ncols]
        cmp     x22, x9
        b.hs    8f
        mov     x0, x21
        mov     x1, x22
        bl      qx_fi_colname
        mov     x23, x0
        mov     x24, x1
        mov     x0, x19
        mov     x1, x20
        mov     x2, x23
        mov     x3, x24
        bl      qx_left_column
        tbnz    x0, #63, 3f
        mov     x3, x0                  // left item
        mov     x4, x1                  // left column
        mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        bl      qx_join_eq
3:      add     x22, x22, #1
        b       2b
5:      mov     x22, #0                 // USING (a, b)
6:      ldr     x9, [x21, #FI_nusing]
        cmp     x22, x9
        b.hs    8f
        ldr     x9, [x21, #FI_using]
        add     x9, x9, x22, lsl #4
        ldp     x23, x24, [x9]
        mov     x0, x21
        mov     x1, x23
        mov     x2, x24
        bl      qx_fi_column
        tbnz    x0, #63, .Lqu_missing
        mov     x25, x0
        mov     x0, x19
        mov     x1, x20
        mov     x2, x23
        mov     x3, x24
        bl      qx_left_column
        tbnz    x0, #63, .Lqu_missing
        mov     x3, x0
        mov     x4, x1
        mov     x0, x19
        mov     x1, x21
        mov     x2, x25
        bl      qx_join_eq
        add     x22, x22, #1
        b       6b
8:      add     x20, x20, #1
        b       1b
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lqu_natural:
        lit     x0, x1, "a NATURAL join may not have an ON or USING clause"
        bl      qx_fail
.Lqu_missing:
        bl      px_err_start
        lit     x1, x2, "cannot join using column "
        bl      sq_append
        mov     x1, x23
        mov     x2, x24
        bl      sq_append
        lit     x1, x2, " - column not present in both tables"
        bl      sq_append
        bl      px_err_end

// qx_left_column(x0 SELECT, x1 item, x2 name, x3 len) -> x0 = the leftmost item before it with
// the column (not hidden), x1 = the column; x0 = -1 if none has it
fn qx_left_column
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0
1:      cmp     x23, x20
        b.hs    8f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x24, x23, x10, x9
        mov     x0, x24
        mov     x1, x21
        mov     x2, x22
        bl      qx_fi_column
        tbnz    x0, #63, 2f
        ldr     x9, [x24, #FI_hide]
        ldrb    w9, [x9, x0]
        cbnz    w9, 2f
        mov     x1, x0
        mov     x0, x24
        b       9f
2:      add     x23, x23, #1
        b       1b
8:      mov     x0, #-1
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_join_eq(x0 SELECT, x1 right item, x2 its column, x3 left item, x4 its column): left = right
// joins the item's ON terms, and the right column is hidden
fn qx_join_eq
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x0, #EK_COL
        bl      px_node
        mov     x24, x0
        mov     x1, x22
        mov     x2, x23
        mov     x3, x19
        bl      qx_bind
        mov     x0, #EK_COL
        bl      px_node
        mov     x25, x0
        mov     x1, x20
        mov     x2, x21
        mov     x3, x19
        bl      qx_bind
        mov     x0, #EK_CMP
        mov     x1, x24
        mov     x2, x25
        bl      px_node2
        mov     x26, x0
        str     xzr, [x26, #EX_c]       // CMP_EQ
        mov     x0, x24
        mov     x1, x25
        bl      rs_cmpcoll
        str     x0, [x26, #EX_e]
        mov     x0, x24
        mov     x1, x25
        bl      rs_cmpaff
        str     x0, [x26, #EX_d]
        ldr     x0, [x20, #FI_on]
        mov     x1, x26
        bl      qx_and
        str     x0, [x20, #FI_on]
        ldr     x9, [x20, #FI_hide]
        mov     w10, #1
        strb    w10, [x9, x21]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_and(x0 a or 0, x1 b) -> x0 = a AND b
fn qx_and
        cbnz    x0, 1f
        mov     x0, x1
        ret_fn
1:      mov     x2, x1
        mov     x1, x0
        mov     x0, #EK_AND
        bl      px_node2
        ret_fn

// qx_resolve_select(x0 stmt, x1 the enclosing SELECT or 0) -> x0 = its plan (QX)
fn qx_resolve_select
        ldr     x9, [x0, #ST_outer]     // UNION, INTERSECT, EXCEPT: Compound.s
        cbz     x9, 0f
        bl      cq_resolve
        ret_fn
0:      save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x21, x1
        la      x9, qx_curq             // what resolving the enclosing SELECT was doing
        ldr     x22, [x9]
        la      x9, qx_aggok
        ldr     x23, [x9]
        la      x9, qx_aggmsg
        ldr     x24, [x9]
        la      x9, qx_inagg
        ldr     x25, [x9]
        la      x9, rs_tb
        ldr     x26, [x9]
        stp     x22, x23, [sp, #-48]!
        stp     x24, x25, [sp, #16]
        str     x26, [sp, #32]
        la      x9, qx_inagg
        str     xzr, [x9]
        la      x9, rs_tb
        str     xzr, [x9]
        mov     x0, #QX_SIZE
        bl      px_alloc
        mov     x20, x0
        str     x19, [x20, #QX_stmt]
        str     x21, [x20, #QX_up]
        mov     x9, #-1
        str     x9, [x20, #QX_refmax]
        str     x9, [x20, #QX_mm]
        str     x20, [x19, #ST_q]
        la      x9, qx_curq
        str     x20, [x9]
        mov     x0, x20
        bl      qx_from
        mov     x0, x20
        bl      qx_using
        mov     x0, x20
        bl      qx_expand
        // the result columns: aggregates allowed
        la      x9, qx_aggok
        mov     x10, #1
        str     x10, [x9]
        la      x9, qx_aggmsg
        str     xzr, [x9]
        str     xzr, [x20, #QX_alias]
        mov     x27, #0
1:      ldr     x9, [x19, #ST_ncol]
        cmp     x27, x9
        b.hs    3f
        ldr     x9, [x19, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x28, x27, x10, x9
        ldr     x0, [x28, #RC_expr]
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL             // from a *: resolved already
        b.eq    2f
        bl      rs_expr
        ldr     x9, [x28, #RC_alias]
        cbnz    x9, 2f
        ldr     x0, [x28, #RC_expr]
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL
        b.ne    2f
        ldr     x0, [x0, #EX_a]
        bl      qx_colname
        stp     x0, x1, [x28, #RC_name]
2:      add     x27, x27, #1
        b       1b
3:      ldr     x9, [x19, #ST_ngroup]   // an aggregate query: GROUP BY, or an aggregate so far
        ldr     x10, [x20, #QX_naggs]
        orr     x9, x9, x10
        cmp     x9, #0
        cset    x9, ne
        str     x9, [x20, #QX_isagg]
        // WHERE and ON: no aggregates; aliases after columns
        la      x10, qx_aggok
        str     xzr, [x10]
        la      x10, qx_aggmsg
        str     x9, [x10]
        mov     x10, #1
        str     x10, [x20, #QX_alias]
        ldr     x0, [x19, #ST_where]
        cbz     x0, 4f
        bl      rs_expr
4:      mov     x27, #0
41:     ldr     x9, [x20, #QX_nfrom]
        cmp     x27, x9
        b.hs    5f
        ldr     x9, [x20, #QX_from]
        mov     x10, #FI_SIZE
        madd    x9, x27, x10, x9
        ldr     x0, [x9, #FI_on]
        cbz     x0, 42f
        ldr     x10, [x9, #FI_nusing]   // USING's terms are resolved already
        cbnz    x10, 42f
        ldr     x10, [x9, #FI_join]
        tst     x10, #JT_NATURAL
        b.ne    42f
        bl      rs_expr
42:     add     x27, x27, #1
        b       41b
5:      mov     x0, x20
        bl      qx_group
        ldr     x0, [x19, #ST_having]   // HAVING
        cbz     x0, 6f
        ldr     x9, [x20, #QX_isagg]
        cbz     x9, .Lrq_having
        la      x9, qx_aggok
        mov     x10, #1
        str     x10, [x9]
        bl      rs_expr
6:      la      x9, qx_aggok            // ORDER BY: aggregates if it is an aggregate query
        ldr     x10, [x20, #QX_isagg]
        str     x10, [x9]
        la      x9, qx_aggmsg
        mov     x10, #1
        str     x10, [x9]
        mov     x0, x19
        bl      rs_order
        str     xzr, [x20, #QX_alias]
        la      x9, qx_curq             // LIMIT and OFFSET: no names at all
        str     xzr, [x9]
        la      x9, qx_aggok
        str     xzr, [x9]
        la      x9, qx_aggmsg
        str     xzr, [x9]
        ldr     x0, [x19, #ST_limit]
        cbz     x0, 7f
        bl      rs_noscope
7:      ldr     x0, [x19, #ST_offset]
        cbz     x0, 71f
        bl      rs_noscope
71:     la      x9, qx_curq
        str     x20, [x9]
        mov     x0, x20
        bl      qx_finish
        mov     x0, x20
        bl      qx_plan
        ldp     x22, x23, [sp]          // back to the enclosing SELECT
        ldp     x24, x25, [sp, #16]
        ldr     x26, [sp, #32]
        add     sp, sp, #48
        la      x9, qx_curq
        str     x22, [x9]
        la      x9, qx_aggok
        str     x23, [x9]
        la      x9, qx_aggmsg
        str     x24, [x9]
        la      x9, qx_inagg
        str     x25, [x9]
        la      x9, rs_tb
        str     x26, [x9]
        mov     x0, x20
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrq_having:
        lit     x0, x1, "HAVING clause on a non-aggregate query"
        bl      qx_fail

// qx_limits(x0 stmt): LIMIT and OFFSET, where no name is in scope and no aggregate allowed
fn qx_limits
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, qx_curq
        ldr     x20, [x9]
        str     xzr, [x9]
        la      x9, qx_aggok
        ldr     x21, [x9]
        str     xzr, [x9]
        la      x9, qx_aggmsg
        ldr     x22, [x9]
        str     xzr, [x9]
        ldr     x0, [x19, #ST_limit]
        cbz     x0, 1f
        bl      rs_noscope
1:      ldr     x0, [x19, #ST_offset]
        cbz     x0, 2f
        bl      rs_noscope
2:      la      x9, qx_curq
        str     x20, [x9]
        la      x9, qx_aggok
        str     x21, [x9]
        la      x9, qx_aggmsg
        str     x22, [x9]
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_group(x0 SELECT): GROUP BY terms. A whole number is a result column (from 1); anything
// else an expression, where a result column's alias may stand for a column; no aggregates.
fn qx_group
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        la      x9, qx_aggok
        str     xzr, [x9]
        la      x9, qx_aggmsg
        mov     x10, #2
        str     x10, [x9]
        mov     x21, #0
1:      ldr     x9, [x20, #ST_ngroup]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x20, #ST_group]
        ldr     x22, [x9, x21, lsl #3]
        ldr     x9, [x22, #EX_op]
        cmp     x9, #EK_LIT
        b.ne    3f
        ldr     x10, [x22, #EX_a]
        ldr     x11, [x10, #SV_type]
        cmp     x11, #SV_INT
        b.ne    3f
        ldr     x23, [x10, #SV_i]       // GROUP BY 2
        ldr     x9, [x20, #ST_ncol]
        sub     x10, x23, #1
        cmp     x10, x9
        b.hs    .Lqg_range
        ldr     x9, [x20, #ST_cols]
        mov     x11, #RC_SIZE
        madd    x9, x10, x11, x9
        ldr     x22, [x9, #RC_expr]
        ldr     x9, [x20, #ST_group]
        str     x22, [x9, x21, lsl #3]
        mov     x0, x22
        bl      qx_first_agg
        cbz     x0, 4f
        mov     x1, #2
        bl      qx_agg_error
3:      mov     x0, x22
        bl      rs_expr
4:      add     x21, x21, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lqg_range:
        mov     x0, x21
        lit     x1, x2, "GROUP"
        ldr     x3, [x20, #ST_ncol]
        bl      qx_range_error

// qx_colls(x0 count, x1 array, x2 stride, x3 offset of the expression) -> x0 = each one's
// collation, as an array of quadwords
fn qx_colls
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        lsl     x0, x19, #3
        add     x0, x0, #8
        bl      px_alloc
        mov     x23, x0
        mov     x24, #0
1:      cmp     x24, x19
        b.hs    9f
        madd    x9, x24, x21, x20
        ldr     x0, [x9, x22]
        bl      qx_coll
        str     x0, [x23, x24, lsl #3]
        add     x24, x24, #1
        b       1b
9:      mov     x0, x23
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_finish(x0 SELECT): what running it needs to know beyond the tree: collations, aggregate
// kinds, the min() or max() that picks the bare columns' row, the slots those columns are in
fn qx_finish
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x0, [x20, #ST_ngroup]
        ldr     x1, [x20, #ST_group]
        mov     x2, #8
        mov     x3, #0
        bl      qx_colls
        str     x0, [x19, #QX_gcoll]
        ldr     x0, [x20, #ST_ncol]
        ldr     x1, [x20, #ST_cols]
        mov     x2, #RC_SIZE
        mov     x3, #RC_expr
        bl      qx_colls
        str     x0, [x19, #QX_rcoll]
        ldr     x0, [x20, #ST_norder]
        ldr     x1, [x20, #ST_order]
        mov     x2, #16
        mov     x3, #0
        bl      qx_colls
        str     x0, [x19, #QX_ocoll]
        ldr     x21, [x19, #QX_naggs]   // the aggregates' kinds and their arguments' collations
        lsl     x0, x21, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_akind]
        lsl     x0, x21, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_acoll]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    2f
        ldr     x9, [x19, #QX_aggs]
        ldr     x23, [x9, x22, lsl #3]
        mov     x0, x23
        bl      qx_agg_kind
        ldr     x9, [x19, #QX_akind]
        str     x0, [x9, x22, lsl #3]
        mov     x0, #COLL_BINARY
        ldr     x9, [x23, #EX_op]
        cmp     x9, #EK_AGG
        b.ne    11f
        ldr     x9, [x23, #EX_b]
        ldr     x0, [x9]
        bl      qx_coll
11:     ldr     x9, [x19, #QX_acoll]
        str     x0, [x9, x22, lsl #3]
        add     x22, x22, #1
        b       1b
2:      ldr     x9, [x19, #QX_isagg]
        cbz     x9, 9f
        add     x0, x21, #8             // the designated min() or max()
        bl      px_alloc
        sub     sp, sp, #32
        str     x19, [sp]
        str     x0, [sp, #8]
        mov     x9, #-1
        str     x9, [sp, #16]
        mov     x22, #0
3:      ldr     x9, [x20, #ST_ncol]
        cmp     x22, x9
        b.hs    4f
        ldr     x9, [x20, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x22, x10, x9
        ldr     x0, [x9, #RC_expr]
        la      x1, qx_cb_mm
        mov     x2, sp
        bl      qx_walk
        add     x22, x22, #1
        b       3b
4:      mov     x22, #0
41:     ldr     x9, [x20, #ST_norder]
        cmp     x22, x9
        b.hs    42f
        ldr     x9, [x20, #ST_order]
        lsl     x10, x22, #4
        ldr     x0, [x9, x10]
        la      x1, qx_cb_mm
        mov     x2, sp
        bl      qx_walk
        add     x22, x22, #1
        b       41b
42:     ldr     x0, [x20, #ST_having]
        la      x1, qx_cb_mm
        mov     x2, sp
        bl      qx_walk
        ldr     x9, [sp, #16]
        str     x9, [x19, #QX_mm]
        add     sp, sp, #32
        ldr     x21, [x19, #QX_lo]      // the bare columns' slots
        ldr     x22, [x19, #QX_fhi]
        sub     x0, x22, x21
        lsl     x0, x0, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_snap]
        mov     x23, #0
5:      cmp     x21, x22
        b.hs    6f
        la      x9, qx_used
        ldrb    w9, [x9, x21]
        tbz     w9, #0, 51f
        ldr     x10, [x19, #QX_snap]
        str     x21, [x10, x23, lsl #3]
        add     x23, x23, #1
51:     add     x21, x21, #1
        b       5b
6:      str     x23, [x19, #QX_nsnap]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Planning
// ---------------------------------------------------------------------------------------------

// qx_cb_level(x0 node, x1 [SELECT, latest position, its item]): qx_walk's callback for
// qx_level. A column is in one item; a subquery reads at most up to its QX_refmax, so any item
// that starts by then may be one it reads.
fn qx_cb_level
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL
        b.ne    1f
        ldr     x10, [x0, #EX_a]
        mov     x3, #0
        b       5f
1:      cmp     x9, #EK_SUBQ
        b.eq    2f
        cmp     x9, #EK_EXISTS
        b.ne    3f
2:      ldr     x10, [x0, #EX_a]
        b       4f
3:      cmp     x9, #EK_INSUB
        b.ne    9f
        ldr     x10, [x0, #EX_b]
4:      ldr     x10, [x10, #ST_q]       // a subquery reads what it reads of ours
        cbz     x10, 9f
        ldr     x10, [x10, #QX_refmax]
        mov     x3, #1
5:      ldr     x11, [x1]
        ldr     x12, [x11, #QX_lo]
        cmp     x10, x12
        b.lt    9f
        ldr     x12, [x11, #QX_fhi]
        cmp     x10, x12
        b.ge    9f
        ldr     x12, [x11, #QX_nfrom]
        ldr     x13, [x11, #QX_from]
        mov     x14, #0
6:      cmp     x14, x12
        b.hs    9f
        mov     x15, #FI_SIZE
        madd    x15, x14, x15, x13
        ldr     x16, [x15, #FI_base]
        cmp     x10, x16
        b.lt    8f
        cbnz    x3, 7f
        ldr     x17, [x15, #FI_ncols]
        add     x17, x16, x17
        cmp     x10, x17
        b.gt    8f
7:      ldr     x16, [x15, #FI_pos]
        ldr     x17, [x1, #8]
        cmp     x16, x17
        b.le    8f
        str     x16, [x1, #8]
        str     x14, [x1, #16]
8:      add     x14, x14, #1
        b       6b
9:      ret_fn

// qx_level(x0 SELECT, x1 node) -> x0 = the FROM item, of those the expression reads, whose loop
// runs innermost, or -1 when it reads none
fn qx_level
        sub     sp, sp, #32
        str     x0, [sp]
        mov     x9, #-1
        str     x9, [sp, #8]
        str     x9, [sp, #16]
        mov     x0, x1
        la      x1, qx_cb_level
        mov     x2, sp
        bl      qx_walk
        ldr     x0, [sp, #16]
        add     sp, sp, #32
        ret_fn

// qx_place(x0 SELECT, x1 node): each AND-ed term goes to the FROM item after which everything
// it reads is in ex_row, or before the loops when it reads none of them
fn qx_place
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cbz     x20, 9f
        ldr     x9, [x20, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x1, [x20, #EX_a]
        bl      qx_place
        mov     x0, x19
        ldr     x1, [x20, #EX_b]
        bl      qx_place
        b       9f
1:      mov     x0, x19
        mov     x1, x20
        bl      qx_level
        tbz     x0, #63, 2f
        ldr     x0, [x19, #QX_pre]
        mov     x1, x20
        bl      qx_and
        str     x0, [x19, #QX_pre]
        b       9f
2:      ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x0, x10, x9
        ldr     x0, [x21, #FI_filt]
        mov     x1, x20
        bl      qx_and
        str     x0, [x21, #FI_filt]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_plan(x0 SELECT): the order of the loops, where each term is tested, how each item is
// read, whether to sort
fn qx_plan
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x9, [x19, #QX_nfrom]    // FROM's order to start with
        lsl     x0, x9, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_ord]
        mov     x21, #0
1:      ldr     x9, [x19, #QX_nfrom]
        cmp     x21, x9
        b.hs    2f
        ldr     x10, [x19, #QX_ord]
        str     x21, [x10, x21, lsl #3]
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x9, x21, x10, x9
        str     x21, [x9, #FI_pos]
        add     x21, x21, #1
        b       1b
2:      mov     x0, x19                 // WHERE's terms, and an inner join's ON terms
        ldr     x1, [x20, #ST_where]
        bl      qx_term_add
        mov     x21, #0
3:      ldr     x9, [x19, #QX_nfrom]
        cmp     x21, x9
        b.hs    4f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x22, x21, x10, x9
        add     x21, x21, #1
        ldr     x9, [x22, #FI_join]
        tst     x9, #JT_LEFT
        b.ne    3b
        mov     x0, x19
        ldr     x1, [x22, #FI_on]
        bl      qx_term_add
        b       3b
4:      mov     x0, x19
        bl      qx_order
        mov     x21, #0                 // each term where what it reads is in ex_row
5:      ldr     x9, [x19, #QX_nterms]
        cmp     x21, x9
        b.hs    6f
        ldr     x9, [x19, #QX_terms]
        ldr     x1, [x9, x21, lsl #3]
        mov     x0, x19
        bl      qx_place
        add     x21, x21, #1
        b       5b
6:      mov     x21, #0                 // each item's access
7:      ldr     x9, [x19, #QX_nfrom]
        cmp     x21, x9
        b.hs    8f
        mov     x0, x19
        mov     x1, x21
        mov     x2, #1
        bl      qx_access
        add     x21, x21, #1
        b       7b
8:      mov     x0, x19
        bl      qx_aorder
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_term_add(x0 SELECT, x1 node): each AND-ed term onto QX_terms
fn qx_term_add
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        cbz     x20, 9f
        ldr     x9, [x20, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x1, [x20, #EX_a]
        bl      qx_term_add
        mov     x0, x19
        ldr     x1, [x20, #EX_b]
        bl      qx_term_add
        b       9f
1:      ldr     x0, [x19, #QX_terms]
        ldr     x1, [x19, #QX_nterms]
        ldr     x2, [x19, #QX_tcap]
        mov     x3, #8
        bl      px_vec
        str     x0, [x19, #QX_terms]
        str     x1, [x19, #QX_tcap]
        ldr     x9, [x19, #QX_nterms]
        str     x20, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x19, #QX_nterms]
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Subqueries
// ---------------------------------------------------------------------------------------------

// qx_resolve_node(x0 node): EK_SUBQ, EK_EXISTS and EK_INSUB, for rs_expr (through fx_resolve)
fn qx_resolve_node
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_STAR
        b.eq    1f
        bl      qs_resolve              // Subquery.s
        ret_fn
1:      lit     x0, x1, "near \"*\": syntax error"
        bl      qx_fail

// qx_eval_node(x0 node, x1 out): aggregates (their slot holds the group's result) and
// subqueries, for ex_eval
fn qx_eval_node
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_AGG
        b.eq    1f
        cmp     x9, #EK_COUNT
        b.ne    8f
1:      ldr     x9, [x0, #EX_e]
        la      x10, ex_row
        add     x10, x10, x9, lsl #5
        svcopy  x1, x10
        ret_fn
8:      sub     x9, x9, #EK_SUBQ        // subqueries: Subquery.s
        cmp     x9, #(EK_INSUB - EK_SUBQ)
        b.hi    81f
        bl      qs_eval
        ret_fn
81:     mov     x0, x1
        bl      fx_null
        ret_fn
