// framework/src/Database/SQLite/Subquery.s
//
// Subqueries in expressions: (SELECT ...), EXISTS (SELECT ...) and x [NOT] IN (SELECT ...).
// Query.s resolves and plans each one as a SELECT of its own, nested in the one around it
// (QX_up), and Select.s runs it with a consumer from here.
//
// A subquery that reads no column of a SELECT around it gives the same answer all through an
// execution of the statement: it runs the first time it is needed and the answer is kept
// (QX_cgen). One that does (QX_corr) runs each time it is evaluated, reading the outer row's
// values as constants, so "users"."id" = "posts"."user_id" seeks the index on posts.user_id.
// What such a run leaves in the arena goes back when it ends, unless the run made something
// meant to last the execution (qx_ncache counts those: a cursor, a page, a result row, another
// subquery's kept answer).
//
// IN (SELECT ...) compares as sqlite3's ephemeral index does: the comparison's affinity applied
// to both sides, then the collation. The values of one that runs once are kept sorted and
// searched.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

        .bss
        .balign 8
        .global qx_ncache
qx_ncache:      .skip 8                 // allocations made to last the execution, so far
qs_otb:         .skip 8                 // UPDATE or DELETE: the table it writes, whose row the
qs_oqual:       .skip 16                // subqueries in it may read, and its qualifier

        .text

// qx_cache_alloc(x0 n) -> x0 = memory that lasts the execution and is reused by later runs of a
// correlated subquery: a run that makes any leaves the arena as it is
fn qx_cache_alloc
        la      x9, qx_ncache
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        bl      qx_keep_alloc
        ret_fn

// qs_kept(): an answer was kept for the rest of the execution
leaf qs_kept
        la      x9, qx_ncache
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        ret

// ---------------------------------------------------------------------------------------------
// Resolving
// ---------------------------------------------------------------------------------------------

// qs_resolve(x0 node): EK_SUBQ, EK_EXISTS or EK_INSUB, for qx_resolve_node. A value and IN want
// one column; IN compares with the affinity and the collation of left = column.
fn qs_resolve
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_INSUB
        b.ne    1f
        ldr     x0, [x19, #EX_a]        // the left operand, in the SELECT it is in
        bl      rs_expr
        ldr     x20, [x19, #EX_b]
        b       2f
1:      ldr     x20, [x19, #EX_a]
2:      la      x9, qs_otb              // the table around it, outside any SELECT
        ldr     x10, [x9]
        la      x11, qs_oqual
        ldp     x12, x13, [x11]
        stp     x10, x12, [sp, #-32]!
        str     x13, [sp, #16]
        la      x9, qx_curq
        ldr     x9, [x9]
        cbnz    x9, 3f
        la      x9, qx_rstmt
        ldr     x9, [x9]
        ldr     x9, [x9, #ST_kind]
        cmp     x9, #SK_UPDATE
        ccmp    x9, #SK_DELETE, #4, ne
        b.ne    3f
        la      x9, rs_tb
        ldr     x10, [x9]
        la      x9, qs_otb
        str     x10, [x9]
        la      x9, rs_qual
        ldp     x12, x13, [x9]
        stp     x12, x13, [x11]
3:      mov     x0, x20
        la      x9, qx_curq
        ldr     x1, [x9]
        bl      qx_resolve_select
        ldp     x10, x12, [sp]
        ldr     x13, [sp, #16]
        add     sp, sp, #32
        la      x9, qs_otb
        str     x10, [x9]
        la      x9, qs_oqual
        stp     x12, x13, [x9]
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_EXISTS
        b.eq    9f
        ldr     x21, [x20, #ST_ncol]
        cmp     x21, #1
        b.ne    .Lqr_cols
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_INSUB
        b.ne    9f
        mov     x0, x20                 // of a compound, its last SELECT's column
        bl      cq_last
        ldr     x22, [x0, #ST_cols]
        ldr     x22, [x22, #RC_expr]
        ldr     x0, [x19, #EX_a]
        mov     x1, x22
        bl      rs_cmpcoll
        mov     x21, x0
        ldr     x0, [x19, #EX_a]
        mov     x1, x22
        bl      rs_cmpaff
        orr     x0, x0, x21, lsl #8     // affinity | collation << 8
        str     x0, [x19, #EX_e]
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lqr_cols:      // "sub-select returns 2 columns - expected 1"
        bl      px_err_start
        lit     x1, x2, "sub-select returns "
        bl      sq_append
        mov     x22, x0
        mov     x0, x21
        mov     x1, x22
        bl      u64_to_dec
        add     x0, x22, x0
        lit     x1, x2, " columns - expected 1"
        bl      sq_append
        bl      px_err_end

// qs_rowvalue(x0 left, x1 right): before a comparison's operands are resolved, a (SELECT ...)
// among them with other than one result column is sqlite3's "row value misused"
fn qs_rowvalue
        save    x19, x20
        mov     x19, x1
        bl      qs_vector
        mov     x0, x19
        bl      qs_vector
        restore x19, x20
        ret_fn

fn qs_vector
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_SUBQ
        b.ne    9f
        ldr     x9, [x0, #EX_a]
        ldr     x10, [x9, #ST_star]     // SELECT * is one column until it is expanded
        cbnz    x10, 9f
        ldr     x10, [x9, #ST_ncol]
        cmp     x10, #1
        b.eq    9f
        lit     x0, x1, "row value misused"
        bl      qx_fail
9:      ret_fn

// qs_outer_name(x0 name node) -> x0 = 1 if, inside a subquery of an UPDATE or DELETE, no SELECT
// has the name but the table written does: the node reads that table's row (ex_row from 0, as
// the single-table path loads it), or it is excluded.column in a DO UPDATE (at UP_XBASE); and
// every SELECT out to the statement is correlated
fn qs_outer_name
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, qs_otb
        ldr     x21, [x9]
        cbz     x21, 8f
        ldr     x9, [x19, #EX_c]
        cbz     x9, 1f
        ldp     x0, x1, [x19, #EX_c]
        la      x9, qs_oqual
        ldp     x2, x3, [x9]
        bl      memieq
        cbz     x0, 8f
1:      ldp     x0, x1, [x19, #EX_a]
        mov     x2, x21
        bl      rs_slot
        tbnz    x0, #63, 8f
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
        la      x9, qx_curq
        ldr     x9, [x9]
        mov     x10, #1
3:      cbz     x9, 4f
        str     x10, [x9, #QX_corr]
        ldr     x9, [x9, #QX_up]
        b       3b
4:      mov     x0, #1
        b       9f
8:      mov     x0, x19                 // excluded.column, in DO UPDATE (Upsert.s)
        bl      up_excluded
        cbz     x0, 9f
        la      x9, qx_curq
        ldr     x9, [x9]
        mov     x10, #1
        b       3b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running
// ---------------------------------------------------------------------------------------------

// qs_eval(x0 node, x1 out): the subquery's answer, for qx_eval_node. A value: the first row's
// first column, or NULL. EXISTS: 1 if there is a row. IN: 1 if a row's value equals the left
// one; else NULL if one was NULL, or the left one is and there are rows; else 0. NOT IN swaps 1
// and 0.
fn qs_eval
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #96             // a value and a consumer's context; qs_enter's marks
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_INSUB
        b.eq    .Lqe_in
        ldr     x21, [x19, #EX_a]
        ldr     x21, [x21, #ST_q]
        ldr     x22, [x21, #QX_corr]
        cbnz    x22, 2f
        ldr     x9, [x21, #QX_cgen]     // kept from earlier in this execution
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.ne    3f
        add     x9, x21, #QX_cval
        svcopy  x20, x9
        b       .Lqe_done
2:      add     x0, sp, #64
        mov     x1, x21
        bl      qs_enter
3:      svnull  sp
        str     xzr, [sp, #32]          // a row came
        mov     x0, x21
        la      x1, qs_first
        mov     x2, sp
        bl      qx_run
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_EXISTS
        b.ne    4f
        ldr     x0, [sp, #32]
        mov     x9, #SV_INT
        stp     x9, x0, [sp]
        stp     xzr, xzr, [sp, #16]
4:      cbz     x22, 5f
        add     x0, sp, #64             // the arena back, unless the value's bytes are in it
        ldr     x1, [sp, #SV_type]
        cmp     x1, #SV_TEXT
        cset    x1, lo
        bl      qs_leave
        svcopy  x20, sp
        b       .Lqe_done
5:      mov     x0, sp                  // kept for the rest of the execution
        bl      qx_own
        add     x9, x21, #QX_cval
        svcopy  x9, sp
        la      x10, ex_gen
        ldr     x10, [x10]
        str     x10, [x21, #QX_cgen]
        bl      qs_kept
        svcopy  x20, sp
        b       .Lqe_done

.Lqe_in:
        ldr     x0, [x19, #EX_a]        // the left operand
        mov     x1, x20
        bl      ex_eval
        ldr     x21, [x19, #EX_b]
        ldr     x21, [x21, #ST_q]
        ldr     x9, [x21, #QX_corr]
        cbnz    x9, .Lqe_incorr
        ldr     x9, [x21, #QX_cgen]
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    1f
        mov     x0, x19                 // the first time: every value, sorted
        bl      qs_collect_all
1:      ldr     x9, [x20, #SV_type]
        cbnz    x9, 2f
        ldr     x9, [x21, #QX_cany]
        cbnz    x9, .Lqe_null
        b       .Lqe_no
2:      mov     x0, x20
        ldr     x1, [x19, #EX_e]
        bl      qs_aff
        mov     x0, x21
        mov     x1, x20
        ldr     x2, [x19, #EX_e]
        lsr     x2, x2, #8
        bl      qs_search
        cbnz    x0, .Lqe_yes
        ldr     x9, [x21, #QX_cnull]
        cbnz    x9, .Lqe_null
        b       .Lqe_no

.Lqe_incorr:    // run it for this row: until a value matches
        add     x0, sp, #64
        mov     x1, x21
        bl      qs_enter
        ldr     x9, [x20, #SV_type]
        cbnz    x9, 1f
        str     xzr, [sp, #32]          // NULL IN (...): whether there is a row at all
        mov     x0, x21
        la      x1, qs_first
        mov     x2, sp
        bl      qx_run
        add     x0, sp, #64
        mov     x1, #1
        bl      qs_leave
        ldr     x9, [sp, #32]
        cbnz    x9, .Lqe_null
        b       .Lqe_no
1:      mov     x0, x20
        ldr     x1, [x19, #EX_e]
        bl      qs_aff
        svcopy  sp, x20                 // context: the value, the node, found, saw a NULL
        str     x19, [sp, #32]
        stp     xzr, xzr, [sp, #40]
        mov     x0, x21
        la      x1, qs_match
        mov     x2, sp
        bl      qx_run
        add     x0, sp, #64
        mov     x1, #1
        bl      qs_leave
        ldr     x9, [sp, #40]
        cbnz    x9, .Lqe_yes
        ldr     x9, [sp, #48]
        cbnz    x9, .Lqe_null
        b       .Lqe_no

.Lqe_yes:
        ldr     x0, [x19, #EX_d]
        eor     x0, x0, #1
        b       .Lqe_int
.Lqe_no:
        ldr     x0, [x19, #EX_d]
.Lqe_int:
        mov     x9, #SV_INT
        stp     x9, x0, [x20]
        stp     xzr, xzr, [x20, #16]
        b       .Lqe_done
.Lqe_null:
        svnull  x20
.Lqe_done:
        add     sp, sp, #96
        restore x21, x22
        restore x19, x20
        ret_fn

// qs_enter(x0 marks, x1 SELECT): where the arena, its floor and qx_ncache stand before a
// correlated run. In an UPDATE or DELETE the run's cursors read their pages again: rows may have
// been written since the last run, and sqlite3's subquery would see them.
fn qs_enter
        stp     x0, x1, [sp, #-16]!
        la      x9, ex_stmt
        ldr     x9, [x9]
        ldr     x9, [x9, #ST_kind]
        cmp     x9, #SK_SELECT
        b.eq    1f
        mov     x0, x1
        bl      qs_forget
1:      ldr     x0, [sp]
        bl      arena_top
        ldp     x1, x2, [sp], #16
        str     x0, [x1]
        la      x9, qx_floor
        ldr     x9, [x9]
        str     x9, [x1, #8]
        la      x9, qx_ncache
        ldr     x9, [x9]
        str     x9, [x1, #16]
        ret_fn

// qs_forget(x0 SELECT): its items' cursors, if made, read every page again
fn qs_forget
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
        ldr     x9, [x19, #QX_stmt]
        ldr     x9, [x9, #ST_outer]
        cbz     x9, 1f
        bl      cq_forget               // a compound's SELECTs
        b       9f
1:      ldr     x9, [x19, #QX_nfrom]
        cmp     x20, x9
        b.hs    9f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x20, x10, x9
        add     x20, x20, #1
        ldr     x9, [x21, #FI_table]
        cbz     x9, 1b
        ldr     x9, [x21, #FI_gen]
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.ne    1b
        ldr     x0, [x21, #FI_cur]
        bl      qc_forget
        ldr     x9, [x21, #FI_access]
        cmp     x9, #AX_INDEX
        b.ne    1b
        ldr     x0, [x21, #FI_icur]
        bl      qc_forget
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qs_leave(x0 marks, x1 1 if the answer needs nothing in the arena): after a correlated run that
// made nothing meant to last, the floor goes back where it was, and the arena too if it can
fn qs_leave
        la      x9, qx_ncache
        ldr     x9, [x9]
        ldr     x10, [x0, #16]
        cmp     x9, x10
        b.ne    9f
        ldr     x10, [x0, #8]
        la      x9, qx_floor
        str     x10, [x9]
        cbz     x1, 9f
        ldr     x0, [x0]
        bl      arena_rewind
9:      ret_fn

// qs_first(x0 context, x1 values, x2 count, x3 SELECT) -> x0 = 1: the first row's first value
// into the context, and a row came
fn qs_first
        svcopy  x0, x1
        mov     x9, #1
        str     x9, [x0, #32]
        mov     x0, #1
        ret_fn

// qs_match(x0 context, x1 values, x2 count, x3 SELECT) -> x0 = 1 to stop: whether the row's value
// equals the context's (correlated IN)
fn qs_match
        save    x19, x20
        sub     sp, sp, #32
        mov     x19, x0
        svcopy  sp, x1
        ldr     x9, [sp, #SV_type]
        cbnz    x9, 1f
        mov     x9, #1                  // NULL
        str     x9, [x19, #48]
        mov     x0, #0
        b       9f
1:      mov     x0, sp
        ldr     x9, [x19, #32]
        ldr     x1, [x9, #EX_e]
        bl      qs_aff
        mov     x0, x19
        mov     x1, sp
        ldr     x9, [x19, #32]
        ldr     x2, [x9, #EX_e]
        lsr     x2, x2, #8
        bl      sv_cmp_coll
        cbnz    x0, 8f
        mov     x9, #1
        str     x9, [x19, #40]
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      add     sp, sp, #32
        restore x19, x20
        ret_fn

// qs_collect_all(x0 IN node): run the subquery once, its values kept sorted in QX_cset (QX_cval:
// how many, room for how many), QX_cnull if one was NULL, QX_cany if there was a row
fn qs_collect_all
        save    x19, x20
        mov     x19, x0
        ldr     x20, [x19, #EX_b]
        ldr     x20, [x20, #ST_q]
        str     xzr, [x20, #QX_cset]
        str     xzr, [x20, #QX_cnull]
        str     xzr, [x20, #QX_cany]
        stp     xzr, xzr, [x20, #QX_cval]
        mov     x0, x20
        la      x1, qs_collect
        mov     x2, x19
        bl      qx_run
        ldr     x0, [x20, #QX_cset]
        ldr     x1, [x20, #QX_cval]
        la      x2, qs_vcmp
        ldr     x3, [x19, #EX_e]
        lsr     x3, x3, #8
        bl      qx_msort
        str     x0, [x20, #QX_cset]
        la      x10, ex_gen
        ldr     x10, [x10]
        str     x10, [x20, #QX_cgen]
        bl      qs_kept
        restore x19, x20
        ret_fn

// qs_collect(x0 IN node, x1 values, x2 count, x3 SELECT) -> x0 = 0: the row's value, with the
// comparison's affinity, onto QX_cset
fn qs_collect
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x3
        mov     x9, #1
        str     x9, [x21, #QX_cany]
        ldr     x9, [x20, #SV_type]
        cbnz    x9, 1f
        mov     x9, #1
        str     x9, [x21, #QX_cnull]
        b       8f
1:      mov     x0, #32
        bl      qx_keep_alloc
        mov     x22, x0
        svcopy  x22, x20
        mov     x0, x22
        ldr     x1, [x19, #EX_e]
        bl      qs_aff
        mov     x0, x22
        bl      qx_own
        ldr     x0, [x21, #QX_cset]
        ldp     x1, x2, [x21, #QX_cval]
        bl      qx_grow
        str     x0, [x21, #QX_cset]
        str     x1, [x21, #(QX_cval + 8)]
        ldr     x9, [x21, #QX_cval]
        str     x22, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x21, #QX_cval]
8:      mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// qs_vcmp(x0 collation, x1 a, x2 b) -> x0: qx_msort's order of kept values
fn qs_vcmp
        mov     x9, x0
        mov     x0, x1
        mov     x1, x2
        mov     x2, x9
        bl      sv_cmp_coll
        ret_fn

// qs_search(x0 SELECT, x1 value, x2 collation) -> x0 = 1 if the value is among its kept ones
fn qs_search
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x1
        mov     x20, x2
        ldr     x21, [x0, #QX_cset]
        mov     x22, #0
        ldr     x23, [x0, #QX_cval]
1:      cmp     x22, x23
        b.hs    8f
        add     x24, x22, x23
        lsr     x24, x24, #1
        mov     x0, x19
        ldr     x1, [x21, x24, lsl #3]
        mov     x2, x20
        bl      sv_cmp_coll
        cbz     x0, 7f
        tbnz    x0, #63, 2f
        add     x22, x24, #1
        b       1b
2:      mov     x23, x24
        b       1b
7:      mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qs_aff(x0 value, x1 affinity in the low byte): the affinity sqlite3 applies to a value it looks
// up in, or puts into, an IN's index: numeric turns text that looks like a number into one,
// TEXT turns a number into text
fn qs_aff
        and     x1, x1, #0xff
        ldr     x9, [x0, #SV_type]
        cmp     x1, #AFF_NUMERIC
        b.lo    2f
        cmp     x9, #SV_TEXT
        b.ne    9f
        bl      sv_affinity_cmp
        b       9f
2:      cmp     x1, #AFF_TEXT
        b.ne    9f
        sub     x9, x9, #SV_INT
        cmp     x9, #1
        b.hi    9f
        bl      sv_textify
9:      ret_fn

// ---------------------------------------------------------------------------------------------
// IN (SELECT ...) as a list of seeks (Access.s)
// ---------------------------------------------------------------------------------------------

// qs_inest(x0 IN or IN (SELECT ...) term) -> x0 = how many values it has, as a LogEst: the
// list's length, or sqlite3's guess of 25 for a subquery
fn qs_inest
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_INSUB
        b.eq    1f
        ldr     x0, [x0, #EX_c]
        bl      qx_le
        ret_fn
1:      mov     x0, #46
        ret_fn

// qs_incount(x0 term) -> x0 = how many values it has: the list's, or the subquery's, which runs
// now if it has not in this execution
fn qs_incount
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_INSUB
        b.eq    1f
        ldr     x0, [x19, #EX_c]
        b       9f
1:      ldr     x20, [x19, #EX_b]
        ldr     x20, [x20, #ST_q]
        ldr     x9, [x20, #QX_cgen]
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    2f
        mov     x0, x19
        bl      qs_collect_all
2:      ldr     x0, [x20, #QX_cval]
9:      restore x19, x20
        ret_fn

// qs_inval(x0 term, x1 i, x2 out): its i-th value (qs_incount first)
fn qs_inval
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_INSUB
        b.eq    1f
        ldr     x9, [x0, #EX_b]
        ldr     x0, [x9, x1, lsl #3]
        mov     x1, x2
        bl      ex_eval
        ret_fn
1:      ldr     x9, [x0, #EX_b]
        ldr     x9, [x9, #ST_q]
        ldr     x9, [x9, #QX_cset]
        ldr     x9, [x9, x1, lsl #3]
        svcopy  x2, x9
        ret_fn

// ---------------------------------------------------------------------------------------------
// (SELECT ...) in FROM: its rows, made once per execution (each time, if it is correlated)
// ---------------------------------------------------------------------------------------------

// qs_sub_open(x0 item) -> x0 = 1 if it has a first row. FI_pv: the rows (FI_ncols values
// each), FI_pn how many, FI_pi the current one.
fn qs_sub_open
        save    x19, x20
        mov     x19, x0
        ldr     x20, [x19, #FI_sub]
        ldr     x20, [x20, #ST_q]
        la      x10, ex_gen
        ldr     x10, [x10]
        ldr     x9, [x20, #QX_corr]
        cbnz    x9, 1f
        ldr     x9, [x19, #FI_gen]
        cmp     x9, x10
        b.eq    2f
1:      str     x10, [x19, #FI_gen]
        str     xzr, [x19, #FI_pv]
        str     xzr, [x19, #FI_pn]
        str     xzr, [x19, #FI_pi]      // room, while the rows are made
        mov     x0, x20
        la      x1, qs_sub_row
        mov     x2, x19
        bl      qx_run
        bl      qs_kept
2:      str     xzr, [x19, #FI_pi]
        ldr     x9, [x19, #FI_pn]
        cmp     x9, #0
        cset    x0, ne
        restore x19, x20
        ret_fn

// qs_sub_row(x0 item, x1 values, x2 count, x3 SELECT) -> x0 = 0: a copy of the row, kept
fn qs_sub_row
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x0, x21, #5
        add     x0, x0, #32
        bl      qx_keep_alloc
        mov     x22, x0
        lsl     x2, x21, #5
        mov     x1, x20
        bl      memcpy
1:      cbz     x21, 2f
        sub     x21, x21, #1
        add     x0, x22, x21, lsl #5
        bl      qx_own
        b       1b
2:      ldr     x0, [x19, #FI_pv]
        ldr     x1, [x19, #FI_pn]
        ldr     x2, [x19, #FI_pi]
        bl      qx_grow
        str     x0, [x19, #FI_pv]
        str     x1, [x19, #FI_pi]
        ldr     x9, [x19, #FI_pn]
        str     x22, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x19, #FI_pn]
        mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// qs_sub_next(x0 item) -> x0 = 1 if it has another row
fn qs_sub_next
        ldr     x9, [x0, #FI_pi]
        add     x9, x9, #1
        str     x9, [x0, #FI_pi]
        ldr     x10, [x0, #FI_pn]
        cmp     x9, x10
        cset    x0, lo
        ret_fn

// qs_sub_load(x0 item): the current row into its slots; the slot past them (a table's rowid) NULL
fn qs_sub_load
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #FI_pv]
        ldr     x10, [x19, #FI_pi]
        ldr     x1, [x9, x10, lsl #3]
        ldr     x20, [x19, #FI_ncols]
        la      x9, ex_row
        ldr     x10, [x19, #FI_base]
        add     x0, x9, x10, lsl #5
        lsl     x2, x20, #5
        bl      memcpy
        add     x0, x0, x20, lsl #5
        svnull  x0
        restore x19, x20
        ret_fn
