// framework/src/Database/SQLite/Access.s
//
// How the general executor finds each FROM item's rows. Query.s plans the access once it has
// placed the terms; Select.s opens and steps it.
//
//   AX_SCAN   every row, in rowid order
//   AX_ROWID  rowid = x, rowid IN (...) or a rowid range: a seek per value, or one for the range.
//             IN (SELECT ...) is a list too, made once per execution (Subquery.s)
//   AX_SUB    a subquery's rows, made when the item is first opened (Subquery.s)
//   AX_INDEX  an index whose leading columns = or IN fix, then a range on the next column (the
//             rowid after the last): a seek per combination of values, each row by its rowid
//
// A term drives a seek when it compares a column of the item with an expression of the items
// before it (or of none), with an affinity and a collation the b-tree's order agrees with. A seek
// only narrows the rows: every term is still tested on every row. The way that costs least by
// SQLite's own estimates (where.c, without sqlite_stat1) wins, so rows come out in the order
// sqlite3 gives them; when that order is ORDER BY's already, there is no sort.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

// What the terms say about one column of the item being planned
        .set CI_eq, 0                   // = : the term, and the side the column is on
        .set CI_eqside, 8
        .set CI_in, 16                  // IN (list): the term
        .set CI_lo, 24                  // > or >=: the term, and FI_loinc's flags
        .set CI_loinc, 32
        .set CI_hi, 40                  // < or <=
        .set CI_hiinc, 48
        .set CI_SIZE, 64

        .section .rodata
le_frac:        .byte 0, 2, 3, 5, 6, 7, 8, 9
le_add:         .byte 10, 10, 9, 9, 8, 8, 7, 7, 7, 6, 6, 6, 5, 5, 5, 4
                .byte 4, 4, 4, 3, 3, 3, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2
le_rows:        .byte 33, 32, 30, 28, 26        // rows per key of an index's first 1-5 columns

        .bss
        .balign 8
ac_q:           .skip 8                 // the SELECT being planned
ac_i:           .skip 8                 // which of its items
ac_fi:          .skip 8                 // that item
ac_ci:          .skip 8                 // CI_* per column of its table, the rowid's last
ac_apply:       .skip 8                 // 1: the plan is kept (statement memory), 0: estimated
ac_nout:        .skip 8                 // qx_adjust: the rows, and the most an = term cuts them
ac_reduce:      .skip 8
od_best:        .skip 8                 // qx_order: the cheapest order so far, and its cost
od_bestord:     .skip 8
od_brows:       .skip 8                 // its rows, and the cost it carried
od_bcarry:      .skip 8
od_sort:        .skip 8                 // 1: the outermost loop does not give ORDER BY's order
od_mask:        .skip 8                 // the items placed

        .text

// ---------------------------------------------------------------------------------------------
// Estimates, as LogEst: 10 * log2(n)
// ---------------------------------------------------------------------------------------------

// qx_le(x0 n) -> x0 = n as a LogEst (sqlite3LogEst)
leaf qx_le
        cmp     x0, #8
        b.hs    2f
        cmp     x0, #2
        b.lo    8f
        mov     x9, #40
1:      sub     x9, x9, #10
        lsl     x0, x0, #1
        cmp     x0, #8
        b.lo    1b
        b       3f
2:      clz     x10, x0
        mov     x11, #60
        sub     x11, x11, x10
        mov     x12, #10
        mul     x12, x11, x12
        add     x9, x12, #40
        lsr     x0, x0, x11
3:      and     x0, x0, #7
        la      x10, le_frac
        ldrb    w0, [x10, x0]
        add     x0, x0, x9
        sub     x0, x0, #10
        ret
8:      mov     x0, #0
        ret

// qx_leadd(x0 a, x1 b) -> x0 = a + b, as LogEsts (sqlite3LogEstAdd)
leaf qx_leadd
        cmp     x0, x1
        b.ge    1f
        mov     x9, x0
        mov     x0, x1
        mov     x1, x9
1:      sub     x9, x0, x1
        cmp     x9, #49
        b.gt    9f
        cmp     x9, #31
        b.gt    2f
        la      x10, le_add
        ldrb    w9, [x10, x9]
        add     x0, x0, x9
        ret
2:      add     x0, x0, #1
9:      ret

// ---------------------------------------------------------------------------------------------
// Planning
// ---------------------------------------------------------------------------------------------

// qx_access(x0 SELECT, x1 item, x2 1 to keep the plan, 0 to estimate it) -> x0 = what a pass
// over the item costs, x1 = the rows it gives (LogEsts). The terms are WHERE's and the inner
// joins' ON terms, and the item's own ON terms for LEFT JOIN; a term helps when what it compares
// the column with reads only items whose loops run outside this one (FI_pos).
fn qx_access
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        sub     sp, sp, #48             // the best so far: cost, way (0 scan, 1 rowid, 2 index),
        mov     x19, x0                 // index, key columns, range column, rows
        mov     x20, x1
        la      x9, ac_apply
        str     x2, [x9]
        la      x9, ac_q
        str     x19, [x9]
        la      x9, ac_i
        str     x20, [x9]
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x20, x10, x9
        la      x9, ac_fi
        str     x21, [x9]
        str     xzr, [x21, #FI_access]
        str     xzr, [x21, #FI_nkeys]
        str     xzr, [x21, #FI_lo]
        str     xzr, [x21, #FI_hi]
        mov     x9, #216                // a full scan: N rows, three times over
        stp     x9, xzr, [sp]
        mov     x9, #200
        str     x9, [sp, #40]
        ldr     x22, [x21, #FI_table]
        cbz     x22, 89f
        ldr     x23, [x21, #FI_ncols]
        add     x0, x23, #1
        lsl     x0, x0, #6
        mov     x26, x0
        bl      arena_alloc
        mov     x24, x0
        mov     w1, #0
        mov     x2, x26
        bl      memset
        la      x9, ac_ci
        str     x24, [x9]
        mov     x26, #0
1:      ldr     x9, [x19, #QX_nterms]
        cmp     x26, x9
        b.hs    11f
        ldr     x9, [x19, #QX_terms]
        ldr     x0, [x9, x26, lsl #3]
        bl      qx_gather
        add     x26, x26, #1
        b       1b
11:     ldr     x9, [x21, #FI_join]
        tst     x9, #JT_LEFT
        b.eq    12f
        ldr     x0, [x21, #FI_on]
        bl      qx_gather
12:     add     x25, x24, x23, lsl #6   // the rowid
        ldr     x9, [x25, #CI_eq]
        cbz     x9, 2f
        mov     x27, #0                 // one row
        mov     x0, #43                 // one seek
        mov     x1, #16
        bl      qx_leadd
        b       4f
2:      ldr     x9, [x25, #CI_in]
        cbz     x9, 3f
        mov     x0, x9
        bl      qs_inest
        mov     x27, x0
        add     x1, x27, #16
        mov     x0, #43
        bl      qx_leadd
        add     x0, x0, x27
        b       4f
3:      mov     x0, #200
        mov     x1, x25
        bl      qx_range_est
        cbz     x1, 5f
        mov     x27, x0
        add     x1, x0, #16
        mov     x0, #43
        bl      qx_leadd
4:      ldr     x9, [sp]
        cmp     x0, x9
        b.ge    5f
        mov     x9, #1
        stp     x0, x9, [sp]
        str     x27, [sp, #40]
5:      ldr     x26, [x22, #TB_index]
6:      cbz     x26, 20f
        mov     x0, x26
        bl      qx_ixcost
        tbnz    x0, #63, 7f
        ldr     x9, [sp]
        cmp     x0, x9
        b.gt    7f
        b.lt    61f
        ldr     x9, [sp, #8]            // a tie: the later index wins, as in sqlite3's list
        cmp     x9, #2
        b.ne    7f
61:     mov     x9, #2
        stp     x0, x9, [sp]
        str     x26, [sp, #16]
        stp     x1, x2, [sp, #24]
        str     x3, [sp, #40]
7:      ldr     x26, [x26, #IX_next]
        b       6b
20:     ldr     x9, [sp, #8]
        cbz     x9, 80f
        cmp     x9, #1
        b.ne    30f
        mov     x9, #AX_ROWID
        str     x9, [x21, #FI_access]
        ldp     x26, x27, [x25, #CI_eq]
        cbnz    x26, 21f
        ldr     x26, [x25, #CI_in]
        mov     x27, #2
        cbz     x26, 23f
21:     mov     x0, #16
        bl      qx_aalloc
        stp     x26, x27, [x0]
        str     x0, [x21, #FI_keys]
        mov     x9, #1
        str     x9, [x21, #FI_nkeys]
        b       80f
23:     mov     x0, x25
        bl      qx_set_range
        b       80f
30:     mov     x9, #AX_INDEX
        str     x9, [x21, #FI_access]
        ldr     x26, [sp, #16]
        str     x26, [x21, #FI_index]
        ldr     x27, [sp, #24]
        str     x27, [x21, #FI_nkeys]
        cbz     x27, 32f
        lsl     x0, x27, #4
        bl      qx_aalloc
        str     x0, [x21, #FI_keys]
        mov     x28, #0
31:     cmp     x28, x27
        b.hs    32f
        add     x9, x26, #IX_cols
        ldr     x9, [x9, x28, lsl #3]
        add     x9, x24, x9, lsl #6
        ldp     x10, x11, [x9, #CI_eq]
        cbnz    x10, 311f
        ldr     x10, [x9, #CI_in]
        mov     x11, #2
311:    ldr     x12, [x21, #FI_keys]
        add     x12, x12, x28, lsl #4
        stp     x10, x11, [x12]
        add     x28, x28, #1
        b       31b
32:     ldr     x9, [sp, #32]
        tbnz    x9, #63, 80f
        add     x0, x24, x9, lsl #6
        bl      qx_set_range
80:     ldr     x0, [sp, #40]           // the terms the access leaves to test cut the rows
        bl      qx_adjust
        str     x0, [sp, #40]
        b       90f
89:     mov     x9, #AX_SUB             // a subquery's rows (Subquery.s)
        str     x9, [x21, #FI_access]
90:     ldr     x0, [sp]
        ldr     x1, [sp, #40]
        add     sp, sp, #48
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_aalloc(x0 bytes) -> x0: statement memory for a plan kept, the arena's for an estimate
fn qx_aalloc
        la      x9, ac_apply
        ldr     x9, [x9]
        cbz     x9, 1f
        bl      px_alloc
        ret_fn
1:      bl      arena_alloc
        ret_fn

// qx_adjust(x0 rows) -> x0 = the rows the item gives once the terms its access does not use
// are tested too (whereLoopOutputAdjust): one less for each, and for an = term at most the
// table's rows over 4 (over 2 for = -1, 0 or 1)
fn qx_adjust
        save    x19, x20
        la      x9, ac_nout
        str     x0, [x9]
        la      x9, ac_reduce
        str     xzr, [x9]
        mov     x19, #0
1:      la      x9, ac_q
        ldr     x9, [x9]
        ldr     x10, [x9, #QX_nterms]
        cmp     x19, x10
        b.hs    2f
        ldr     x9, [x9, #QX_terms]
        ldr     x0, [x9, x19, lsl #3]
        bl      qx_adj1
        add     x19, x19, #1
        b       1b
2:      la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x10, [x9, #FI_join]
        tst     x10, #JT_LEFT
        b.eq    3f
        ldr     x0, [x9, #FI_on]
        bl      qx_adj1
3:      la      x9, ac_nout
        ldr     x0, [x9]
        la      x9, ac_reduce
        ldr     x9, [x9]
        mov     x10, #200
        sub     x10, x10, x9
        cmp     x0, x10
        csel    x0, x0, x10, lt
        restore x19, x20
        ret_fn

// qx_adj1(x0 node): qx_adjust, for each AND-ed term of the node
fn qx_adj1
        save    x19, x20
        mov     x19, x0
        cbz     x19, 9f
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x0, [x19, #EX_a]
        bl      qx_adj1
        ldr     x0, [x19, #EX_b]
        bl      qx_adj1
        b       9f
1:      la      x9, ac_q                // only terms tested at this item
        ldr     x0, [x9]
        mov     x1, x19
        bl      qx_level
        la      x9, ac_i
        ldr     x9, [x9]
        cmp     x0, x9
        b.ne    9f
        la      x9, ac_fi               // that its access does not use already
        ldr     x9, [x9]
        ldr     x10, [x9, #FI_lo]
        cmp     x10, x19
        b.eq    9f
        ldr     x10, [x9, #FI_hi]
        cmp     x10, x19
        b.eq    9f
        ldr     x10, [x9, #FI_access]
        cbz     x10, 3f
        ldr     x10, [x9, #FI_nkeys]
        ldr     x11, [x9, #FI_keys]
2:      cbz     x10, 3f
        ldr     x12, [x11], #16
        cmp     x12, x19
        b.eq    9f
        sub     x10, x10, #1
        b       2b
3:      la      x9, ac_nout
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_CMP
        b.eq    4f
        cmp     x9, #EK_IS
        b.ne    9f
4:      ldr     x9, [x19, #EX_c]
        cbnz    x9, 9f
        mov     x20, #20
        ldr     x9, [x19, #EX_b]
        ldr     x10, [x9, #EX_op]
        cmp     x10, #EK_LIT
        b.ne    5f
        ldr     x9, [x9, #EX_a]
        ldr     x10, [x9, #SV_type]
        cmp     x10, #SV_INT
        b.ne    5f
        ldr     x10, [x9, #SV_i]
        add     x10, x10, #1
        cmp     x10, #2
        b.hi    5f
        mov     x20, #10
5:      la      x9, ac_reduce
        ldr     x10, [x9]
        cmp     x20, x10
        csel    x10, x20, x10, gt
        str     x10, [x9]
9:      restore x19, x20
        ret_fn

// qx_order(x0 SELECT): the order of its loops, QX_ord, and each item's FI_pos: of the orders
// that keep a LEFT or CROSS JOIN's item after every item before it in FROM, the one that costs
// least (wherePathSolver), FROM's own on a tie, with the cost of a sort when the outermost item
// does not give ORDER BY's order. Up to six items; past that, FROM's order.
fn qx_order
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #QX_nfrom]
        cmp     x20, #2
        b.lo    9f
        cmp     x20, #6
        b.hi    9f
        mov     x21, #1                 // nothing to choose when every item after the first
1:      cmp     x21, x20                // is a LEFT or CROSS JOIN's
        b.hs    9f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x9, x21, x10, x9
        ldr     x9, [x9, #FI_join]
        add     x21, x21, #1
        tst     x9, #(JT_LEFT | JT_CROSS)
        b.ne    1b
        la      x9, ac_q
        str     x19, [x9]
        bl      arena_top
        mov     x22, x0
        mov     x9, #0x7fffffff
        la      x10, od_best
        str     x9, [x10]
        la      x10, od_brows
        str     x9, [x10]
        la      x10, od_bcarry
        str     x9, [x10]
        lsl     x0, x20, #3
        bl      arena_alloc
        la      x9, od_bestord
        str     x0, [x9]
        la      x9, od_mask
        str     xzr, [x9]
        mov     x21, #0                 // none placed yet
2:      cmp     x21, x20
        b.hs    3f
        ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x9, x21, x10, x9
        mov     x10, #1000
        str     x10, [x9, #FI_pos]
        add     x21, x21, #1
        b       2b
3:      mov     x0, #0
        mov     x1, #0
        mov     x2, #0
        bl      qx_odfs
        la      x9, od_bestord          // the winner
        ldr     x9, [x9]
        ldr     x10, [x19, #QX_ord]
        mov     x21, #0
4:      cmp     x21, x20
        b.hs    5f
        ldr     x11, [x9, x21, lsl #3]
        str     x11, [x10, x21, lsl #3]
        ldr     x12, [x19, #QX_from]
        mov     x13, #FI_SIZE
        madd    x12, x11, x13, x12
        str     x21, [x12, #FI_pos]
        add     x21, x21, #1
        b       4b
5:      mov     x0, x22
        bl      arena_rewind
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_odfs(x0 loops placed, x1 rows they give, x2 their cost as the next loop sees it):
// qx_order's search, each item that may come next in turn. As in wherePathSolver, a path that
// needs no sort carries its cost less 2 to the next loop, and paths compare by cost, then rows,
// then that carried cost; the first found wins a tie.
fn qx_odfs
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x9, ac_q
        ldr     x22, [x9]
        mov     x23, #0                 // the item
1:      ldr     x9, [x22, #QX_nfrom]
        cmp     x23, x9
        b.hs    9f
        la      x9, od_mask
        ldr     x10, [x9]
        lsr     x11, x10, x23
        tbnz    x11, #0, 8f             // placed
        ldr     x9, [x22, #QX_from]
        mov     x11, #FI_SIZE
        madd    x24, x23, x11, x9
        ldr     x9, [x24, #FI_join]
        tst     x9, #(JT_LEFT | JT_CROSS)
        b.eq    2f
        mov     x11, #1                 // only after every item before it
        lsl     x11, x11, x23
        sub     x11, x11, #1
        and     x12, x10, x11
        cmp     x12, x11
        b.ne    8f
2:      mov     x11, #1
        lsl     x11, x11, x23
        orr     x10, x10, x11
        la      x9, od_mask
        str     x10, [x9]
        str     x19, [x24, #FI_pos]
        ldr     x9, [x22, #QX_ord]
        str     x23, [x9, x19, lsl #3]
        bl      arena_top
        mov     x25, x0
        mov     x0, x22
        mov     x1, x23
        mov     x2, #0
        bl      qx_access
        mov     x27, x1                 // its rows
        add     x0, x0, x20             // this loop, once per row of the loops outside it
        mov     x1, x21
        bl      qx_leadd
        mov     x26, x0
        add     x27, x20, x27           // the rows of the path
        cbnz    x19, 21f
        mov     x0, x24                 // the outermost loop: whether ORDER BY needs a sort
        bl      qx_odsort
21:     ldr     x9, [x22, #QX_nfrom]
        sub     x9, x9, #1
        cmp     x19, x9
        b.eq    3f
        la      x9, od_best             // costs only grow as loops are added
        ldr     x9, [x9]
        cmp     x26, x9
        b.gt    7f
        la      x9, od_sort
        ldr     x9, [x9]
        cbnz    x9, 22f
        sub     x26, x26, #2
22:     add     x0, x19, #1
        mov     x1, x27
        mov     x2, x26
        bl      qx_odfs
        b       7f
3:      mov     x28, x26                // all of them: the sort, if ORDER BY wants one
        la      x9, od_sort
        ldr     x9, [x9]
        cbnz    x9, 4f
        sub     x26, x26, #2
        b       5f
4:      mov     x0, x27
        bl      qx_sortcost
        mov     x1, x0
        mov     x0, x28
        bl      qx_leadd
        add     x28, x0, #3
5:      la      x9, od_best
        ldr     x10, [x9]
        cmp     x28, x10
        b.lt    6f
        b.gt    7f
        la      x9, od_brows
        ldr     x10, [x9]
        cmp     x27, x10
        b.lt    6f
        b.gt    7f
        la      x9, od_bcarry
        ldr     x10, [x9]
        cmp     x26, x10
        b.ge    7f
6:      la      x9, od_best
        str     x28, [x9]
        la      x9, od_brows
        str     x27, [x9]
        la      x9, od_bcarry
        str     x26, [x9]
        la      x9, od_bestord
        ldr     x0, [x9]
        ldr     x1, [x22, #QX_ord]
        ldr     x2, [x22, #QX_nfrom]
        lsl     x2, x2, #3
        bl      memcpy
7:      mov     x0, x25
        bl      arena_rewind
        la      x9, od_mask
        ldr     x10, [x9]
        mov     x11, #1
        lsl     x11, x11, x23
        bic     x10, x10, x11
        str     x10, [x9]
        mov     x9, #1000
        str     x9, [x24, #FI_pos]
8:      add     x23, x23, #1
        b       1b
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_odsort(x0 the outermost loop's item, as planned): od_sort = 1 if ORDER BY needs a sort
fn qx_odsort
        la      x9, od_sort
        str     xzr, [x9]
        la      x9, ac_q
        ldr     x1, [x9]
        ldr     x9, [x1, #QX_stmt]
        ldr     x9, [x9, #ST_norder]
        cbz     x9, 9f
        ldr     x9, [x1, #QX_isagg]
        cbnz    x9, 9f
        la      x9, ac_fi
        str     x0, [x9]
        mov     x0, x1
        bl      qx_sorted
        eor     x0, x0, #1
        la      x9, od_sort
        str     x0, [x9]
9:      ret_fn

// qx_sortcost(x0 rows) -> x0 = what sorting them costs (whereSortingCost)
fn qx_sortcost
        save    x19, x20
        mov     x19, x0
        la      x9, ac_q
        ldr     x9, [x9]
        ldr     x9, [x9, #QX_stmt]
        ldr     x0, [x9, #ST_ncol]
        add     x0, x0, #59
        mov     x9, #30
        udiv    x0, x0, x9
        bl      qx_le
        add     x20, x19, x0
        mov     x0, #0
        cmp     x19, #10
        b.le    1f
        mov     x0, x19
        bl      qx_le
        sub     x0, x0, #33
1:      add     x0, x20, x0
        restore x19, x20
        ret_fn

// qx_range_est(x0 rows, x1 column's CI) -> x0 = the rows its bounds leave, x1 = how many bounds:
// a quarter for each, and a quarter again for both
leaf qx_range_est
        ldr     x9, [x1, #CI_lo]
        ldr     x10, [x1, #CI_hi]
        mov     x11, #0
        cbz     x9, 1f
        sub     x0, x0, #20
        add     x11, x11, #1
1:      cbz     x10, 2f
        sub     x0, x0, #20
        add     x11, x11, #1
2:      cmp     x11, #2
        b.ne    3f
        sub     x0, x0, #20
3:      mov     x1, x11
        ret

// qx_set_range(x0 column's CI): its bounds become the item's
leaf qx_set_range
        la      x9, ac_fi
        ldr     x9, [x9]
        ldp     x10, x11, [x0, #CI_lo]
        stp     x10, x11, [x9, #FI_lo]
        ldp     x10, x11, [x0, #CI_hi]
        stp     x10, x11, [x9, #FI_hi]
        ret

// qx_ixcost(x0 index) -> x0 = the cost of reading the item by it, or -1 when no term helps;
// x1 = the leading columns = or IN fix, x2 = the column a range is on after them, or -1,
// x3 = the rows it gives
fn qx_ixcost
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        ldr     x9, [x19, #IX_flags]
        cbnz    x9, 98f
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x21, [x9, #FI_ncols]
        ldr     x22, [x19, #IX_ncols]
        mov     x23, #0                 // key columns
        mov     x24, #0                 // their IN lists' sizes, summed as LogEsts
1:      cmp     x23, x22
        b.hs    3f
        add     x9, x19, #IX_cols
        ldr     x0, [x9, x23, lsl #3]
        bl      qx_ixcol
        cbz     x0, 3f
        ldr     x9, [x0, #CI_eq]
        cbnz    x9, 2f
        ldr     x9, [x0, #CI_in]
        cbz     x9, 3f
        mov     x0, x9
        bl      qs_inest
        add     x24, x24, x0
2:      add     x23, x23, #1
        b       1b
3:      mov     x25, x21                // the next column: past the last, the rowid
        cmp     x23, x22
        b.hs    4f
        mov     x25, #-1
        add     x9, x19, #IX_cols
        ldr     x0, [x9, x23, lsl #3]
        mov     x26, x0
        bl      qx_ixcol
        cbz     x0, 4f
        mov     x25, x26
4:      mov     x26, #200               // the rows it reads
        cbz     x23, 6f
        ldr     x9, [x19, #IX_unique]
        cbz     x9, 5f
        cmp     x23, x22
        b.ne    5f
        mov     x26, #0
        b       6f
5:      mov     x26, #23
        cmp     x23, #5
        b.hi    6f
        sub     x9, x23, #1
        la      x10, le_rows
        ldrb    w26, [x10, x9]
6:      add     x26, x26, x24
        mov     x9, #0
        tbnz    x25, #63, 7f
        mov     x0, x25
        bl      qx_ci
        mov     x1, x0
        mov     x0, x26
        bl      qx_range_est
        mov     x26, x0
        mov     x9, x1
7:      cbnz    x9, 71f
        mov     x25, #-1
        cbnz    x23, 71f
        mov     x0, x19                 // no key, no range: a scan of every entry, when the
        bl      qx_covers               // index holds every column wanted and is narrower than
        cbz     x0, 98f                 // the table
        mov     x0, x19
        bl      qx_ixfactor
        cmp     x0, #15
        b.hs    98f
        add     x0, x0, #201
        mov     x1, #0
        mov     x2, #-1
        mov     x3, #200
        b       99f
71:     mov     x0, x19                 // the entries: rows + 1 + 15 * its width over the
        bl      qx_ixfactor             // table's, after a seek
        add     x1, x26, #1
        add     x1, x1, x0
        mov     x0, #43
        bl      qx_leadd
        add     x20, x0, x24
        mov     x0, x19
        bl      qx_covers
        cbnz    x0, 72f
        mov     x0, x20                 // then each row from the table
        add     x1, x26, #16
        bl      qx_leadd
        mov     x20, x0
72:     mov     x0, x20
        mov     x1, x23
        mov     x2, x25
        mov     x3, x26
        b       99f
98:     mov     x0, #-1
99:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_covers(x0 index) -> x0 = 1 if the index holds every column the statement reads of the
// item (the rowid it always holds)
fn qx_covers
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x20, [x9, #FI_base]
        ldr     x21, [x9, #FI_ncols]
        ldr     x22, [x9, #FI_table]
        ldr     x22, [x22, #TB_ipk]
        mov     x10, #0
1:      cmp     x10, x21
        b.hs    8f
        la      x9, qx_used
        add     x11, x20, x10
        ldrb    w9, [x9, x11]
        tbz     w9, #1, 4f
        cmp     x10, x22
        b.eq    4f
        ldr     x12, [x19, #IX_ncols]
        add     x13, x19, #IX_cols
2:      cbz     x12, 9f
        ldr     x14, [x13], #8
        cmp     x14, x10
        b.eq    4f
        sub     x12, x12, #1
        b       2b
4:      add     x10, x10, #1
        b       1b
8:      mov     x0, #1
        b       10f
9:      mov     x0, #0
10:     restore x21, x22
        restore x19, x20
        ret_fn

// qx_ixfactor(x0 index) -> x0 = 15 * its entries' width over the item's rows' width (LogEsts
// of estimateIndexWidth and estimateTableWidth): what reading an entry costs, a row's being 15
fn qx_ixfactor
        save    x19, x20
        mov     x19, x0
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x9, [x9, #FI_table]
        ldr     x10, [x9, #TB_cols]
        mov     x0, #1                  // the rowid
        ldr     x11, [x19, #IX_ncols]
        add     x12, x19, #IX_cols
1:      cbz     x11, 2f
        ldr     x13, [x12], #8
        mov     x14, #CO_SIZE
        madd    x13, x13, x14, x10
        ldr     x13, [x13, #CO_szest]
        cmp     x13, #1
        csinc   x13, x13, xzr, hs
        add     x0, x0, x13
        sub     x11, x11, #1
        b       1b
2:      lsl     x0, x0, #2
        bl      qx_le
        mov     x20, x0
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x9, [x9, #FI_table]
        ldr     x10, [x9, #TB_cols]
        ldr     x11, [x9, #TB_ncols]
        ldr     x12, [x9, #TB_ipk]
        lsr     x0, x12, #63            // the rowid, when no column is it
3:      cbz     x11, 4f
        ldr     x13, [x10, #CO_szest]
        cmp     x13, #1
        csinc   x13, x13, xzr, hs
        add     x0, x0, x13
        add     x10, x10, #CO_SIZE
        sub     x11, x11, #1
        b       3b
4:      lsl     x0, x0, #2
        bl      qx_le
        mov     x9, #15
        mul     x10, x20, x9
        cmp     x0, #1
        csinc   x0, x0, xzr, hs
        udiv    x0, x10, x0
        restore x19, x20
        ret_fn

// qx_ixcol(x0 column) -> x0 = its CI when an index on it can serve a seek, else 0: not the
// INTEGER PRIMARY KEY (an index holds the rowid for it), and the BINARY collation
fn qx_ixcol
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x10, [x9, #FI_table]
        ldr     x11, [x10, #TB_ipk]
        cmp     x0, x11
        b.eq    8f
        ldr     x11, [x10, #TB_cols]
        mov     x12, #CO_SIZE
        madd    x11, x0, x12, x11
        ldr     x11, [x11, #CO_coll]
        cbnz    x11, 8f
        bl      qx_ci
        ret_fn
8:      mov     x0, #0
        ret_fn

// qx_ci(x0 column) -> x0 = its CI
leaf qx_ci
        la      x9, ac_ci
        ldr     x9, [x9]
        add     x0, x9, x0, lsl #6
        ret

// qx_acol(x0 node) -> x0 = the column of the item (ac_fi) the node is, the rowid (and the
// INTEGER PRIMARY KEY) as the column after the last; -1 when it is no column of the item
leaf qx_acol
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COL
        b.ne    8f
        la      x10, ac_fi
        ldr     x10, [x10]
        ldr     x11, [x0, #EX_a]
        ldr     x12, [x10, #FI_base]
        subs    x11, x11, x12
        b.lt    8f
        ldr     x12, [x10, #FI_ncols]
        cmp     x11, x12
        b.gt    8f
        mov     x0, x11
        ldr     x13, [x10, #FI_table]
        cbz     x13, 9f                 // a subquery's: no rowid
        ldr     x13, [x13, #TB_ipk]
        cmp     x11, x13
        csel    x0, x12, x11, eq
9:      ret
8:      mov     x0, #-1
        ret

// qx_affok(x0 comparison affinity, x1 column affinity) -> x0 = 1 if the comparison leaves the
// column's values as they are stored, so the b-tree's order is the comparison's
leaf qx_affok
        cmp     x0, #AFF_TEXT
        b.lo    7f
        b.ne    1f
        cmp     x1, #AFF_TEXT
        cset    x0, eq
        ret
1:      cmp     x1, #AFF_NUMERIC
        cset    x0, hs
        ret
7:      mov     x0, #1
        ret

// qx_before(x0 node) -> x0 = 1 if the expression reads only items whose loops run outside the
// one being planned
fn qx_before
        mov     x1, x0
        la      x9, ac_q
        ldr     x0, [x9]
        bl      qx_level
        tbnz    x0, #63, 1f
        la      x9, ac_q
        ldr     x9, [x9]
        ldr     x9, [x9, #QX_from]
        mov     x10, #FI_SIZE
        madd    x9, x0, x10, x9
        ldr     x9, [x9, #FI_pos]
        la      x10, ac_fi
        ldr     x10, [x10]
        ldr     x10, [x10, #FI_pos]
        cmp     x9, x10
        cset    x0, lt
        ret_fn
1:      mov     x0, #1
        ret_fn

// qx_gather(x0 node): each AND-ed term that could drive a seek, into the columns' CIs
fn qx_gather
        save    x19, x20
        mov     x19, x0
        cbz     x19, 9f
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x0, [x19, #EX_a]
        bl      qx_gather
        ldr     x0, [x19, #EX_b]
        bl      qx_gather
        b       9f
1:      cmp     x9, #EK_CMP
        b.ne    2f
        ldr     x9, [x19, #EX_c]
        cmp     x9, #CMP_NE
        b.eq    9f
        mov     x0, x19
        mov     x1, #0
        bl      qx_acmp
        mov     x0, x19
        mov     x1, #1
        bl      qx_acmp
        b       9f
2:      cmp     x9, #EK_IN
        b.ne    3f
        mov     x0, x19
        bl      qx_ain
        b       9f
3:      cmp     x9, #EK_INSUB
        b.ne    9f
        mov     x0, x19
        bl      qx_ainsub
9:      restore x19, x20
        ret_fn

// qx_acmp(x0 comparison, x1 0 for the column on the left, 1 on the right)
fn qx_acmp
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #0
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x19, #EX_b]
        csel    x0, x9, x10, eq
        csel    x22, x10, x9, eq
        bl      qx_acol
        tbnz    x0, #63, 9f
        mov     x21, x0
        mov     x0, x22
        bl      qx_before
        cbz     x0, 9f
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x10, [x9, #FI_ncols]
        mov     x1, #AFF_INTEGER
        cmp     x21, x10
        b.eq    1f                      // the rowid: an integer, whatever the collation
        ldr     x11, [x19, #EX_e]
        cbnz    x11, 9f
        ldr     x9, [x9, #FI_table]
        ldr     x9, [x9, #TB_cols]
        mov     x11, #CO_SIZE
        madd    x9, x21, x11, x9
        ldr     x1, [x9, #CO_aff]
1:      ldr     x0, [x19, #EX_d]
        bl      qx_affok
        cbz     x0, 9f
        mov     x0, x21
        bl      qx_ci
        mov     x21, x0
        ldr     x9, [x19, #EX_c]
        cbz     x20, 2f
        cmp     x9, #CMP_LT             // x < col is col > x
        b.lo    2f
        eor     x9, x9, #6
2:      cmp     x9, #CMP_EQ
        b.ne    3f
        ldr     x10, [x21, #CI_eq]
        cbnz    x10, 9f
        stp     x19, x20, [x21, #CI_eq]
        b       9f
3:      lsl     x11, x20, #1
        cmp     x9, #CMP_GT
        b.lo    4f
        cinc    x11, x11, ne            // GE: inclusive
        ldr     x10, [x21, #CI_lo]
        cbnz    x10, 9f
        stp     x19, x11, [x21, #CI_lo]
        b       9f
4:      cmp     x9, #CMP_LE
        cinc    x11, x11, eq
        ldr     x10, [x21, #CI_hi]
        cbnz    x10, 9f
        stp     x19, x11, [x21, #CI_hi]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_ain(x0 IN term): column IN (values of the items before)
fn qx_ain
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #EX_d]        // NOT IN
        cbnz    x9, 9f
        ldr     x20, [x19, #EX_c]
        cbz     x20, 9f
        ldr     x0, [x19, #EX_a]
        bl      qx_acol
        tbnz    x0, #63, 9f
        mov     x21, x0
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x9, [x9, #FI_ncols]
        cmp     x21, x9
        b.eq    1f
        ldr     x9, [x19, #EX_e]        // affinity | collation << 8
        lsr     x9, x9, #8
        cbnz    x9, 9f
1:      mov     x22, #0
2:      cmp     x22, x20
        b.hs    3f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x22, lsl #3]
        bl      qx_before
        cbz     x0, 9f
        add     x22, x22, #1
        b       2b
3:      mov     x0, x21
        bl      qx_ci
        ldr     x9, [x0, #CI_in]
        cbnz    x9, 9f
        str     x19, [x0, #CI_in]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_ainsub(x0 IN (SELECT ...) term): column IN (a subquery that reads no outer row), compared
// with an affinity and a collation the b-tree's order agrees with
fn qx_ainsub
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #EX_d]        // NOT IN
        cbnz    x9, 9f
        ldr     x9, [x19, #EX_b]
        ldr     x9, [x9, #ST_q]
        ldr     x9, [x9, #QX_corr]
        cbnz    x9, 9f
        ldr     x0, [x19, #EX_a]
        bl      qx_acol
        tbnz    x0, #63, 9f
        mov     x21, x0
        la      x9, ac_fi
        ldr     x9, [x9]
        ldr     x10, [x9, #FI_ncols]
        mov     x1, #AFF_INTEGER
        cmp     x21, x10
        b.eq    1f                      // the rowid: an integer, whatever the collation
        ldr     x11, [x19, #EX_e]       // affinity | collation << 8
        lsr     x11, x11, #8
        cbnz    x11, 9f
        ldr     x9, [x9, #FI_table]
        ldr     x9, [x9, #TB_cols]
        mov     x11, #CO_SIZE
        madd    x9, x21, x11, x9
        ldr     x1, [x9, #CO_aff]
1:      ldr     x0, [x19, #EX_e]
        and     x0, x0, #0xff
        bl      qx_affok
        cbz     x0, 9f
        mov     x0, x21
        bl      qx_ci
        ldr     x9, [x0, #CI_in]
        cbnz    x9, 9f
        str     x19, [x0, #CI_in]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_aorder(x0 SELECT): QX_needsort. No sort when the outermost item's rows come in ORDER BY's
// order; a full scan reads by an index whose order it is instead, as sqlite3 does.
fn qx_aorder
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x9, [x20, #ST_norder]
        cbz     x9, 8f
        ldr     x9, [x19, #QX_isagg]
        cbnz    x9, 7f
        ldr     x9, [x19, #QX_nfrom]
        cbz     x9, 7f
        ldr     x9, [x19, #QX_ord]      // the outermost loop's item
        ldr     x9, [x9]
        ldr     x21, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x9, x10, x21
        la      x9, ac_fi
        str     x21, [x9]
        mov     x0, x19
        bl      qx_sorted
        cbnz    x0, 8f
        ldr     x9, [x21, #FI_access]
        cbnz    x9, 7f
        ldr     x22, [x21, #FI_table]
        ldr     x22, [x22, #TB_index]
1:      cbz     x22, 6f
        ldr     x9, [x22, #IX_flags]
        cbnz    x9, 2f
        mov     x9, #AX_INDEX
        str     x9, [x21, #FI_access]
        str     x22, [x21, #FI_index]
        mov     x0, x19
        bl      qx_sorted
        cbnz    x0, 8f
2:      ldr     x22, [x22, #IX_next]
        b       1b
6:      str     xzr, [x21, #FI_access]
        str     xzr, [x21, #FI_index]
7:      mov     x9, #1
        b       9f
8:      mov     x9, #0
9:      str     x9, [x19, #QX_needsort]
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_sorted(x0 SELECT) -> x0 = 1 if its outermost loop's item (ac_fi), read as planned, gives
// rows in ORDER BY's order: the index's columns then the rowid (or the rowid alone), with the columns
// an = fixes left out, all ascending, BINARY
fn qx_sorted
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        la      x21, ac_fi
        ldr     x21, [x21]
        ldr     x22, [x21, #FI_ncols]   // the rowid
        mov     x23, #0                 // the index, or 0
        mov     x24, #0                 // its key columns
        ldr     x9, [x21, #FI_access]
        cmp     x9, #AX_INDEX
        b.ne    1f
        ldr     x23, [x21, #FI_index]
        ldr     x24, [x21, #FI_nkeys]
        ldr     x9, [x23, #IX_unique]
        cbz     x9, 2f
        ldr     x9, [x23, #IX_ncols]
        cmp     x24, x9
        b.ne    2f
        mov     x9, #0                  // all of a UNIQUE index's columns = : one row
11:     cmp     x9, x24
        b.hs    .Lso_one
        ldr     x10, [x21, #FI_keys]
        add     x10, x10, x9, lsl #4
        ldr     x10, [x10, #8]
        cmp     x10, #2
        b.eq    2f
        add     x9, x9, #1
        b       11b
1:      cmp     x9, #AX_ROWID
        b.ne    2f
        ldr     x9, [x21, #FI_nkeys]
        cbz     x9, 2f
        ldr     x9, [x21, #FI_keys]
        ldr     x9, [x9, #8]
        cmp     x9, #2
        b.ne    .Lso_one                // rowid = x: one row
2:      mov     x25, #0                 // ORDER BY term
        mov     x26, #0                 // position in the order the rows come in
        mov     x27, #0                 // 1: past the rowid, so each row is its own
3:      ldr     x9, [x20, #ST_norder]
        cmp     x25, x9
        b.hs    .Lso_yes
        ldr     x9, [x20, #ST_order]
        add     x9, x9, x25, lsl #4
        ldr     x0, [x9]
        ldr     x28, [x9, #8]
        bl      qx_acol
        tbnz    x0, #63, .Lso_no
        cbnz    x27, 8f
        mov     x10, x0
        mov     x9, #0                  // a column an = fixes is the same on every row
4:      cmp     x9, x24
        b.hs    5f
        add     x11, x23, #IX_cols
        ldr     x11, [x11, x9, lsl #3]
        ldr     x12, [x21, #FI_keys]
        add     x12, x12, x9, lsl #4
        ldr     x12, [x12, #8]
        add     x9, x9, #1
        cmp     x11, x10
        b.ne    4b
        cmp     x12, #2
        b.ne    8f
        b       4b
5:      cbnz    x28, .Lso_no            // DESC
        ldr     x9, [x19, #QX_ocoll]
        ldr     x9, [x9, x25, lsl #3]
        cbnz    x9, .Lso_no
6:      mov     x11, x22                // the column at this position
        cbz     x23, 61f
        ldr     x9, [x23, #IX_ncols]
        cmp     x26, x9
        b.hi    .Lso_no
        b.eq    61f
        add     x11, x23, #IX_cols
        ldr     x11, [x11, x26, lsl #3]
        ldr     x12, [x21, #FI_table]
        ldr     x12, [x12, #TB_cols]
        mov     x13, #CO_SIZE
        madd    x12, x11, x13, x12
        ldr     x12, [x12, #CO_coll]
        cbnz    x12, .Lso_no
        cmp     x26, x24                // skip the columns = fixes
        b.hs    61f
        ldr     x12, [x21, #FI_keys]
        add     x12, x12, x26, lsl #4
        ldr     x12, [x12, #8]
        cmp     x12, #2
        b.eq    61f
        add     x26, x26, #1
        b       6b
61:     cbnz    x23, 62f
        cbnz    x26, .Lso_no
62:     cmp     x11, x10
        b.ne    .Lso_no
        add     x26, x26, #1
        cmp     x10, x22
        cset    x27, eq
8:      add     x25, x25, #1
        b       3b
.Lso_one:       // one row: any order of its own columns
        mov     x25, #0
1:      ldr     x9, [x20, #ST_norder]
        cmp     x25, x9
        b.hs    .Lso_yes
        ldr     x9, [x20, #ST_order]
        add     x9, x9, x25, lsl #4
        ldr     x0, [x9]
        bl      qx_acol
        tbnz    x0, #63, .Lso_no
        add     x25, x25, #1
        b       1b
.Lso_yes:
        mov     x0, #1
        b       9f
.Lso_no:
        mov     x0, #0
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_wants(x0 SELECT) -> x0 = 1 if a one-table SELECT should still come to the general
// executor: ORDER BY, or a WHERE term with IN (list) or a range, which only it reads by index
fn qx_wants
        ldr     x9, [x0, #ST_norder]
        cbnz    x9, 1f
        ldr     x0, [x0, #ST_where]
        bl      qx_wants_term
        ret_fn
1:      mov     x0, #1
        ret_fn

// qx_wants_term(x0 node) -> x0 = 1 if one of its AND-ed terms is IN (list) or a range
fn qx_wants_term
        save    x19, x20
        mov     x19, x0
        mov     x0, #0
        cbz     x19, 9f
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_AND
        b.ne    1f
        ldr     x0, [x19, #EX_a]
        bl      qx_wants_term
        cbnz    x0, 9f
        ldr     x0, [x19, #EX_b]
        bl      qx_wants_term
        b       9f
1:      cmp     x9, #EK_IN
        b.ne    2f
        ldr     x10, [x19, #EX_d]
        cmp     x10, #0
        cset    x0, eq
        b       9f
2:      cmp     x9, #EK_CMP
        b.ne    9f
        ldr     x10, [x19, #EX_c]
        cmp     x10, #CMP_LT
        cset    x0, hs
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running
// ---------------------------------------------------------------------------------------------

// qx_cursor(x0 item): its cursors, made once per execution of the statement
fn qx_cursor
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #FI_gen]
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    9f
        str     x10, [x19, #FI_gen]
        ldr     x9, [x19, #FI_table]
        ldr     x0, [x9, #TB_root]
        bl      qc_new
        str     x0, [x19, #FI_cur]
        ldr     x9, [x19, #FI_access]
        cmp     x9, #AX_INDEX
        b.ne    9f
        ldr     x9, [x19, #FI_index]
        ldr     x0, [x9, #IX_root]
        bl      qc_new
        str     x0, [x19, #FI_icur]
9:      restore x19, x20
        ret_fn

// qx_open(x0 item) -> x0 = 1 if the item has a first row, its table cursor on it
fn qx_open
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #FI_access]
        cmp     x9, #AX_SUB
        b.ne    0f
        bl      qs_sub_open
        b       9f
0:      bl      qx_cursor
        ldr     x9, [x19, #FI_access]
        cmp     x9, #AX_ROWID
        b.eq    1f
        cmp     x9, #AX_INDEX
        b.eq    2f
        ldr     x0, [x19, #FI_cur]
        bl      qc_tfirst
        b       9f
1:      mov     x0, x19
        bl      qx_rprobes
        mov     x0, x19
        bl      qx_rseek
        b       9f
2:      mov     x0, x19
        bl      qx_iprobes
        mov     x0, x19
        bl      qx_iseek
9:      restore x19, x20
        ret_fn

// qx_next(x0 item) -> x0 = 1 if the item has another row, its table cursor on it
fn qx_next
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #FI_access]
        cmp     x9, #AX_SUB
        b.ne    0f
        bl      qs_sub_next
        b       9f
0:      cmp     x9, #AX_ROWID
        b.eq    1f
        cmp     x9, #AX_INDEX
        b.eq    2f
        ldr     x0, [x19, #FI_cur]
        bl      qc_tnext
        b       9f
1:      ldr     x0, [x19, #FI_cur]
        bl      qc_tnext
        cbz     x0, 11f
        mov     x0, x19
        bl      qx_rin
        cbnz    x0, 9f
11:     mov     x0, x19
        bl      qx_rseek
        b       9f
2:      ldr     x0, [x19, #FI_icur]
        bl      qc_inext
        cbz     x0, 21f
        mov     x0, x19
        bl      qx_ihere
        cbnz    x0, 9f
21:     mov     x0, x19
        bl      qx_iseek
9:      restore x19, x20
        ret_fn

// qx_rin(x0 item) -> x0 = 1 if its table cursor's rowid is within the current seek's range
fn qx_rin
        save    x19, x20
        mov     x19, x0
        ldr     x0, [x19, #FI_cur]
        bl      qc_trowid
        ldr     x9, [x19, #FI_pv]
        ldr     x10, [x19, #FI_pi]
        add     x9, x9, x10, lsl #4
        ldr     x9, [x9, #8]
        cmp     x0, x9
        cset    x0, le
        restore x19, x20
        ret_fn

// qx_rseek(x0 item) -> x0 = 1 on a row: the next rowid seek that finds one
fn qx_rseek
        save    x19, x20
        mov     x19, x0
1:      ldr     x9, [x19, #FI_pi]
        add     x9, x9, #1
        str     x9, [x19, #FI_pi]
        ldr     x10, [x19, #FI_pn]
        cmp     x9, x10
        b.ge    8f
        ldr     x10, [x19, #FI_pv]
        lsl     x9, x9, #4
        ldr     x1, [x10, x9]
        ldr     x0, [x19, #FI_cur]
        bl      qc_tseek
        cbz     x0, 8f                  // past the last row, and so are the seeks after
        mov     x0, x19
        bl      qx_rin
        cbz     x0, 1b
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// qx_iseek(x0 item) -> x0 = 1 on a row: the next index seek that finds one
fn qx_iseek
        save    x19, x20
        mov     x19, x0
1:      ldr     x9, [x19, #FI_pi]
        add     x9, x9, #1
        str     x9, [x19, #FI_pi]
        ldr     x10, [x19, #FI_pn]
        cmp     x9, x10
        b.ge    8f
        ldr     x10, [x19, #FI_pv]
        add     x10, x10, x9, lsl #5
        ldp     x1, x2, [x10]           // the start key
        ldr     x0, [x19, #FI_icur]
        cbz     x1, 2f
        ldr     x3, [x19, #FI_sfields]
        ldr     x4, [x19, #FI_stie]
        bl      qc_iseek
        b       3f
2:      bl      qc_ifirst
3:      cbz     x0, 8f                  // past the last entry, and so are the seeks after
        mov     x0, x19
        bl      qx_ihere
        cbz     x0, 1b
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// qx_ihere(x0 item) -> x0 = 1 if the index entry is not past the current seek's end key, the
// table cursor then on its row
fn qx_ihere
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x0, [x19, #FI_icur]
        bl      qc_ientry
        mov     x20, x0
        mov     x21, x1
        ldr     x9, [x19, #FI_pv]
        ldr     x10, [x19, #FI_pi]
        add     x9, x9, x10, lsl #5
        ldp     x2, x3, [x9, #16]       // the end key
        cbz     x2, 1f
        mov     x0, x20
        mov     x1, x21
        ldr     x4, [x19, #FI_efields]
        mov     x5, #0
        bl      rec_cmp
        cmp     x0, #0
        b.lt    1f
        b.gt    8f
        ldr     x9, [x19, #FI_eincl]
        cbz     x9, 8f
1:      mov     x0, x20
        mov     x1, x21
        bl      ix_key_rowid
        mov     x1, x0
        ldr     x0, [x19, #FI_cur]
        bl      qc_tseek
        cbz     x1, .Lac_corrupt        // an index entry without its row
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lac_corrupt:
        bl      sq_corrupt

// qx_rprobes(x0 item): the rowid seeks for this pass over the item, (first, last) pairs in
// ascending order
fn qx_rprobes
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        sub     sp, sp, #32
        mov     x19, x0
        mov     x9, #-1
        str     x9, [x19, #FI_pi]
        str     xzr, [x19, #FI_pn]
        ldr     x9, [x19, #FI_nkeys]
        cbz     x9, .Lrp_range
        ldr     x9, [x19, #FI_keys]
        ldp     x20, x21, [x9]          // the term, the column's side
        cmp     x21, #2
        b.eq    .Lrp_in
        cmp     x21, #0
        ldr     x9, [x20, #EX_a]
        ldr     x10, [x20, #EX_b]
        csel    x0, x10, x9, eq
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        bl      qx_rowval
        cbz     x0, .Lrp_done
        mov     x22, x1
        mov     x0, #16
        bl      arena_alloc
        stp     x22, x22, [x0]
        mov     x9, #1
        b       .Lrp_set
.Lrp_in:
        mov     x0, x20
        bl      qs_incount
        mov     x22, x0
        lsl     x0, x22, #3
        bl      arena_alloc
        mov     x23, x0
        mov     x24, #0
        mov     x25, #0
1:      cmp     x24, x22
        b.hs    2f
        mov     x0, x20
        mov     x1, x24
        mov     x2, sp
        bl      qs_inval
        mov     x0, sp
        bl      qx_rowval
        add     x24, x24, #1
        cbz     x0, 1b
        str     x1, [x23, x25, lsl #3]
        add     x25, x25, #1
        b       1b
2:      cbz     x25, .Lrp_done
        mov     x0, x23
        mov     x1, x25
        la      x2, qx_cmp_i64
        mov     x3, #0
        bl      qx_msort_tmp
        mov     x23, x0
        lsl     x0, x25, #4
        bl      arena_alloc
        mov     x26, x0
        mov     x24, #0                 // read
        mov     x9, #0                  // kept
3:      cmp     x24, x25
        b.hs    5f
        ldr     x10, [x23, x24, lsl #3]
        add     x24, x24, #1
        cbz     x9, 4f
        add     x11, x26, x9, lsl #4
        ldur    x12, [x11, #-16]
        cmp     x12, x10
        b.eq    3b
4:      add     x11, x26, x9, lsl #4
        stp     x10, x10, [x11]
        add     x9, x9, #1
        b       3b
5:      mov     x0, x26
        b       .Lrp_set
.Lrp_range:
        mov     x22, #1
        lsl     x22, x22, #63           // INT64_MIN
        mvn     x23, x22                // INT64_MAX
        ldr     x20, [x19, #FI_lo]
        cbz     x20, 6f
        ldr     x21, [x19, #FI_loinc]
        tst     x21, #2
        ldr     x9, [x20, #EX_a]
        ldr     x10, [x20, #EX_b]
        csel    x0, x9, x10, ne
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        mov     x1, #1
        and     x2, x21, #1
        bl      qx_rowbound
        cbz     x0, .Lrp_done
        mov     x22, x1
6:      ldr     x20, [x19, #FI_hi]
        cbz     x20, 7f
        ldr     x21, [x19, #FI_hiinc]
        tst     x21, #2
        ldr     x9, [x20, #EX_a]
        ldr     x10, [x20, #EX_b]
        csel    x0, x9, x10, ne
        mov     x1, sp
        bl      ex_eval
        mov     x0, sp
        mov     x1, #0
        and     x2, x21, #1
        bl      qx_rowbound
        cbz     x0, .Lrp_done
        mov     x23, x1
7:      cmp     x22, x23
        b.gt    .Lrp_done
        mov     x0, #16
        bl      arena_alloc
        stp     x22, x23, [x0]
        mov     x9, #1
.Lrp_set:
        str     x0, [x19, #FI_pv]
        str     x9, [x19, #FI_pn]
.Lrp_done:
        add     sp, sp, #32
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_rowval(x0 value) -> x0 = 1 and x1 = the rowid it equals, or x0 = 0 when it equals none
fn qx_rowval
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cbz     x9, 8f
        mov     x1, #AFF_INTEGER
        bl      sv_affinity_cmp
        mov     x0, x19
        bl      sv_real_to_int
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.ne    8f
        mov     x0, #1
        ldr     x1, [x19, #SV_i]
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// qx_rowbound(x0 value, x1 1 for a lower bound, 0 for an upper, x2 1 if inclusive) -> x0 = 0
// when no rowid can be within it, else x1 = the bound as a rowid, inclusive. A REAL rounds
// outwards: the terms decide the rows at the edge.
fn qx_rowbound
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x19, #SV_type]
        cbz     x9, 8f
        mov     x1, #AFF_INTEGER
        bl      sv_affinity_cmp
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.eq    1f
        cmp     x9, #SV_REAL
        b.eq    4f
        cbnz    x20, 8f                 // TEXT and BLOB sort after every number
        mov     x1, #-1
        lsr     x1, x1, #1
        b       7f
1:      ldr     x1, [x19, #SV_i]
        cbnz    x21, 7f
        cbz     x20, 2f
        mov     x9, #-1
        lsr     x9, x9, #1
        cmp     x1, x9
        b.eq    8f
        add     x1, x1, #1
        b       7f
2:      mov     x9, #1
        lsl     x9, x9, #63
        cmp     x1, x9
        b.eq    8f
        sub     x1, x1, #1
        b       7f
4:      ldr     d0, [x19, #SV_i]
        cbz     x20, 5f
        fcvtms  x1, d0
        b       7f
5:      fcvtps  x1, d0
7:      mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_iprobes(x0 item): the index seeks for this pass over the item: a start key and an end key
// for each combination of the key columns' values, in index order
fn qx_iprobes
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x9, #-1
        str     x9, [x19, #FI_pi]
        str     xzr, [x19, #FI_pn]
        ldr     x20, [x19, #FI_nkeys]
        lsl     x0, x20, #4
        add     x0, x0, #16
        bl      arena_alloc
        mov     x21, x0                 // each key column's values: (array, count)
        mov     x22, #0
1:      cmp     x22, x20
        b.hs    2f
        ldr     x9, [x19, #FI_keys]
        add     x9, x9, x22, lsl #4
        ldp     x0, x1, [x9]
        bl      qx_ivals
        cbz     x1, .Lip_done
        add     x9, x21, x22, lsl #4
        stp     x0, x1, [x9]
        add     x22, x22, #1
        b       1b
2:      mov     x23, #0                 // the lower bound, or 0
        ldr     x0, [x19, #FI_lo]
        cbz     x0, 3f
        ldr     x1, [x19, #FI_loinc]
        bl      qx_ibound
        cbz     x0, .Lip_done
        mov     x23, x0
3:      mov     x24, #0                 // the upper bound, or 0
        ldr     x0, [x19, #FI_hi]
        cbz     x0, 4f
        ldr     x1, [x19, #FI_hiinc]
        bl      qx_ibound
        cbz     x0, .Lip_done
        mov     x24, x0
4:      add     x9, x20, #1             // start keys: the bound (or NULL, to pass the NULLs
        orr     x10, x23, x24           // when there is only an upper one) after the columns
        cmp     x10, #0
        csel    x9, x9, x20, ne
        str     x9, [x19, #FI_sfields]
        mov     x9, #-1
        cbz     x23, 41f
        ldr     x10, [x19, #FI_loinc]
        mov     x11, #1
        tst     x10, #1
        csel    x9, x9, x11, ne
        b       42f
41:     cbz     x24, 42f
        mov     x9, #1
42:     str     x9, [x19, #FI_stie]
        add     x9, x20, #1             // end keys: the upper bound after the columns
        cmp     x24, #0
        csel    x9, x9, x20, ne
        str     x9, [x19, #FI_efields]
        mov     x9, #1
        cbz     x24, 43f
        ldr     x9, [x19, #FI_hiinc]
        and     x9, x9, #1
43:     str     x9, [x19, #FI_eincl]
        mov     x25, #1                 // how many combinations
        mov     x22, #0
5:      cmp     x22, x20
        b.hs    6f
        add     x9, x21, x22, lsl #4
        ldr     x9, [x9, #8]
        mul     x25, x25, x9
        add     x22, x22, #1
        b       5b
6:      lsl     x0, x25, #5
        bl      arena_alloc
        mov     x26, x0                 // (start, bytes, end, bytes) per seek
        add     x0, x20, #1
        lsl     x0, x0, #5
        bl      arena_alloc
        mov     x27, x0                 // a key's values
        add     x0, x20, #1
        lsl     x0, x0, #3
        bl      arena_alloc
        mov     x28, x0                 // which value each column is on
        mov     w1, #0
        add     x2, x20, #1
        lsl     x2, x2, #3
        bl      memset
        mov     x22, #0
7:      cmp     x22, x25
        b.hs    20f
        mov     x9, #0
8:      cmp     x9, x20
        b.hs    9f
        add     x10, x21, x9, lsl #4
        ldr     x10, [x10]
        ldr     x11, [x28, x9, lsl #3]
        ldr     x10, [x10, x11, lsl #3]
        add     x11, x27, x9, lsl #5
        svcopy  x11, x10
        add     x9, x9, #1
        b       8b
9:      add     x9, x27, x20, lsl #5
        mov     x1, x20
        cbz     x23, 10f
        svcopy  x9, x23
        add     x1, x20, #1
        b       12f
10:     cbz     x24, 11f
        svnull  x9
        add     x1, x20, #1
        b       12f
11:     mov     x0, #0
        cbz     x20, 13f
12:     mov     x0, x27
        bl      qx_ikey
13:     add     x9, x26, x22, lsl #5
        stp     x0, x1, [x9]
        add     x9, x27, x20, lsl #5
        mov     x1, x20
        cbz     x24, 14f
        svcopy  x9, x24
        add     x1, x20, #1
        b       15f
14:     mov     x0, #0
        cbz     x20, 16f
15:     mov     x0, x27
        bl      qx_ikey
16:     add     x9, x26, x22, lsl #5
        stp     x0, x1, [x9, #16]
        sub     x9, x20, #1             // the next combination: the last column turns fastest
17:     tbnz    x9, #63, 19f
        ldr     x10, [x28, x9, lsl #3]
        add     x10, x10, #1
        add     x11, x21, x9, lsl #4
        ldr     x11, [x11, #8]
        cmp     x10, x11
        b.lo    18f
        str     xzr, [x28, x9, lsl #3]
        sub     x9, x9, #1
        b       17b
18:     str     x10, [x28, x9, lsl #3]
19:     add     x22, x22, #1
        b       7b
20:     str     x26, [x19, #FI_pv]
        str     x25, [x19, #FI_pn]
.Lip_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_ikey(x0 values, x1 count) -> x0 = them as an index key, x1 = its bytes
fn qx_ikey
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      rec_size
        bl      arena_alloc
        mov     x22, x0
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      rec_encode
        mov     x1, x0
        mov     x0, x22
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_ivals(x0 term, x1 side: 0, 1, or 2 for IN) -> x0 = pointers to the key column's values,
// sorted, each once, x1 = how many (0: none, so no row)
fn qx_ivals
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        cmp     x1, #2
        b.eq    .Liv_in
        cmp     x1, #0
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x19, #EX_b]
        csel    x21, x10, x9, eq
        mov     x0, #48
        bl      arena_alloc
        mov     x22, x0
        mov     x0, x21
        mov     x1, x22
        bl      ex_eval
        ldr     x9, [x22, #SV_type]
        cbz     x9, 8f
        mov     x0, x22
        ldr     x1, [x19, #EX_d]
        bl      qx_keyval
        add     x0, x22, #32
        str     x22, [x0]
        mov     x1, #1
        b       9f
.Liv_in:
        mov     x0, x19
        bl      qs_incount
        mov     x21, x0
        lsl     x0, x21, #3
        bl      arena_alloc
        mov     x22, x0                 // pointers
        lsl     x0, x21, #5
        bl      arena_alloc
        mov     x23, x0                 // values
        mov     x24, #0
        mov     x25, #0
1:      cmp     x24, x21
        b.hs    2f
        add     x26, x23, x25, lsl #5
        mov     x0, x19
        mov     x1, x24
        mov     x2, x26
        bl      qs_inval
        add     x24, x24, #1
        ldr     x9, [x26, #SV_type]
        cbz     x9, 1b                  // NULL equals nothing
        mov     x0, x26
        ldr     x1, [x19, #EX_e]
        and     x1, x1, #0xff
        bl      qx_keyval
        str     x26, [x22, x25, lsl #3]
        add     x25, x25, #1
        b       1b
2:      cbz     x25, 8f
        mov     x0, x22
        mov     x1, x25
        la      x2, qx_cmp_sv
        mov     x3, #0
        bl      qx_msort_tmp
        mov     x22, x0
        mov     x24, #0                 // read
        mov     x26, #0                 // kept
3:      cmp     x24, x25
        b.hs    5f
        ldr     x23, [x22, x24, lsl #3]
        add     x24, x24, #1
        cbz     x26, 4f
        sub     x9, x26, #1
        ldr     x0, [x22, x9, lsl #3]
        mov     x1, x23
        bl      sv_cmp
        cbz     x0, 3b
4:      str     x23, [x22, x26, lsl #3]
        add     x26, x26, #1
        b       3b
5:      mov     x0, x22
        mov     x1, x26
        b       9f
8:      mov     x1, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_ibound(x0 term, x1 FI_loinc's flags) -> x0 = the bound's value, as the b-tree compares
// it, or 0 when it is NULL (no row is within it)
fn qx_ibound
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        tst     x1, #2
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x19, #EX_b]
        csel    x20, x9, x10, ne
        mov     x0, #32
        bl      arena_alloc
        mov     x21, x0
        mov     x0, x20
        mov     x1, x21
        bl      ex_eval
        ldr     x9, [x21, #SV_type]
        mov     x0, #0
        cbz     x9, 9f
        mov     x0, x21
        ldr     x1, [x19, #EX_d]
        bl      qx_keyval
        mov     x0, x21
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_keyval(x0 value, x1 comparison affinity): the value as the comparison sees it (ex_compare)
fn qx_keyval
        cmp     x1, #AFF_TEXT
        b.lo    9f
        bl      sv_affinity_cmp
9:      ret_fn

// qx_cmp_sv(x0 context, x1 value, x2 value) -> x0 = sv_cmp, for qx_msort
fn qx_cmp_sv
        mov     x0, x1
        mov     x1, x2
        bl      sv_cmp
        ret_fn

// qx_cmp_i64(x0 context, x1 a, x2 b) -> x0 = -1, 0 or 1
leaf qx_cmp_i64
        cmp     x1, x2
        cset    x0, gt
        csinv   x0, x0, xzr, ge
        ret
