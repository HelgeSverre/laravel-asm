// framework/src/Database/SQLite/Compound.s
//
// Compound SELECTs: UNION, UNION ALL, INTERSECT and EXCEPT. The parser (px_select) leaves the
// statement holding the compound's ORDER BY, LIMIT and OFFSET, its SELECTs chained from
// ST_outer by ST_compound. Each SELECT is resolved, planned and run as one of its own (Query.s,
// Select.s); the operators apply left to right, all with the same precedence.
//
// As in sqlite3, UNION, INTERSECT and EXCEPT give their rows sorted by every column under that
// column's collation (the first SELECT's whose column brings one), duplicates gone; of equal
// rows UNION keeps the last and INTERSECT and EXCEPT the left side's. UNION ALL appends.
// ORDER BY then sorts by result columns: named by number, by alias, or by the column a result
// column is. A compound of UNION ALL alone without ORDER BY streams its rows; any other is
// gathered first.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

        .text

// ---------------------------------------------------------------------------------------------
// Resolving
// ---------------------------------------------------------------------------------------------

// cq_resolve(x0 compound, x1 the enclosing SELECT or 0) -> x0 = its plan, for
// qx_resolve_select. Its SELECTs resolve right to left, as sqlite3's do, each nested in the
// enclosing SELECT as if it stood alone there; then the column counts, the collations, ORDER BY.
fn cq_resolve
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x21, x1
        mov     x0, #QX_SIZE
        bl      px_alloc
        mov     x20, x0
        str     x19, [x20, #QX_stmt]
        str     x21, [x20, #QX_up]
        mov     x9, #-1
        str     x9, [x20, #QX_refmax]
        str     x9, [x20, #QX_mm]
        str     x20, [x19, #ST_q]
        mov     x22, #0                 // how many SELECTs
        ldr     x9, [x19, #ST_outer]
1:      cbz     x9, 2f
        add     x22, x22, #1
        ldr     x9, [x9, #ST_compound]
        b       1b
2:      lsl     x0, x22, #3
        bl      px_alloc
        mov     x23, x0                 // them, in order
        ldr     x9, [x19, #ST_outer]
        mov     x10, #0
3:      cbz     x9, 4f
        str     x9, [x23, x10, lsl #3]
        add     x10, x10, #1
        ldr     x9, [x9, #ST_compound]
        b       3b
4:      sub     x24, x22, #1
5:      tbnz    x24, #63, 7f
        ldr     x0, [x23, x24, lsl #3]
        mov     x1, x21
        bl      qx_resolve_select
        ldr     x10, [x0, #QX_corr]     // it reads what any of them reads
        ldr     x9, [x20, #QX_corr]
        orr     x9, x9, x10
        str     x9, [x20, #QX_corr]
        ldr     x10, [x0, #QX_refmax]
        ldr     x9, [x20, #QX_refmax]
        cmp     x9, x10
        csel    x9, x9, x10, gt
        str     x9, [x20, #QX_refmax]
        add     x9, x24, #1             // as many columns as the SELECT after it
        cmp     x9, x22
        b.hs    6f
        ldr     x10, [x23, x9, lsl #3]
        ldr     x11, [x23, x24, lsl #3]
        ldr     x12, [x10, #ST_ncol]
        ldr     x13, [x11, #ST_ncol]
        cmp     x12, x13
        b.ne    .Lcr_ncol
6:      sub     x24, x24, #1
        b       5b
7:      ldr     x9, [x23]               // the first SELECT's columns, names and all
        ldp     x10, x11, [x9, #ST_ncol]
        stp     x10, x11, [x19, #ST_ncol]
        ldr     x10, [x9, #ST_star]
        str     x10, [x19, #ST_star]
        mov     x0, x20
        mov     x1, x23
        mov     x2, x22
        bl      cq_types
        mov     x0, x20
        mov     x1, x23
        mov     x2, x22
        bl      cq_order
        mov     x0, x19
        bl      qx_limits
        mov     x0, x20
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lcr_ncol:      // "SELECTs to the left and right of UNION do not have the same number of ..."
        ldr     x0, [x10, #ST_cop]
        bl      px_compound_name
        mov     x19, x0
        mov     x20, x1
        bl      px_err_start
        lit     x1, x2, "SELECTs to the left and right of "
        bl      sq_append
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        lit     x1, x2, " do not have the same number of result columns"
        bl      sq_append
        bl      px_err_end

// cq_types(x0 plan, x1 SELECTs, x2 how many): for each column the collation its rows are
// compared and sorted by (QX_rcoll) and its affinity as a subquery's in FROM (QX_caff): the
// first SELECT's, made BLOB when the others' kinds of value disagree with it
// (sqlite3SubqueryColumnTypes)
fn cq_types
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #QX_stmt]
        ldr     x22, [x22, #ST_ncol]
        lsl     x0, x22, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_rcoll]
        lsl     x0, x22, #3
        add     x0, x0, #8
        bl      px_alloc
        str     x0, [x19, #QX_caff]
        mov     x23, #0                 // the column
1:      cmp     x23, x22
        b.hs    9f
        mov     x24, #0                 // the SELECT whose column brings a collation
2:      cmp     x24, x21
        b.hs    4f
        mov     x0, x24
        mov     x1, x23
        mov     x2, x20
        bl      cq_expr
        mov     x25, x0
        bl      rs_coll
        add     x24, x24, #1
        tbnz    x0, #63, 2b
        cmp     x0, #COLL_OTHER
        b.ne    5f
        mov     x0, x25                 // refused, as in a comparison
        mov     x1, x25
        bl      rs_cmpcoll
4:      mov     x0, #COLL_BINARY
5:      ldr     x9, [x19, #QX_rcoll]
        str     x0, [x9, x23, lsl #3]
        mov     x0, #0
        mov     x1, x23
        mov     x2, x20
        bl      cq_expr
        bl      rs_aff
        mov     x25, x0
        cmp     x25, #AFF_TEXT
        b.lo    8f
        mov     x26, #0                 // the kinds of value the other SELECTs give
        mov     x24, #1
6:      cmp     x24, x21
        b.hs    7f
        mov     x0, x24
        mov     x1, x23
        mov     x2, x20
        bl      cq_expr
        bl      cq_datatype
        orr     x26, x26, x0
        add     x24, x24, #1
        b       6b
7:      mov     x9, #AFF_BLOB
        cmp     x25, #AFF_TEXT
        b.ne    71f
        tst     x26, #1                 // TEXT, and some give numbers
        csel    x25, x9, x25, ne
        b       8f
71:     tst     x26, #2                 // numeric, and some give text
        csel    x25, x9, x25, ne
8:      ldr     x9, [x19, #QX_caff]
        str     x25, [x9, x23, lsl #3]
        add     x23, x23, #1
        b       1b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_expr(x0 i, x1 column, x2 SELECTs) -> x0 = the i-th SELECT's result column's expression
leaf cq_expr
        ldr     x9, [x2, x0, lsl #3]
        ldr     x9, [x9, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x1, x10, x9
        ldr     x0, [x9, #RC_expr]
        ret

// cq_datatype(x0 node) -> x0 = the kinds of value it can give (sqlite3ExprDataType): 1 numbers,
// 2 text, 4 blobs, none for NULL
fn cq_datatype
        save    x19, x20
        save    x21, x22
        mov     x19, x0
1:      ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_COLLATE
        b.ne    2f
        ldr     x19, [x19, #EX_a]
        b       1b
2:      cmp     x9, #EK_LIT
        b.ne    3f
        ldr     x9, [x19, #EX_a]
        ldr     x9, [x9, #SV_type]
        mov     x0, #0
        cmp     x9, #SV_NULL
        b.eq    9f
        mov     x0, #2
        cmp     x9, #SV_TEXT
        b.eq    9f
        mov     x0, #4
        cmp     x9, #SV_BLOB
        b.eq    9f
        mov     x0, #1
        b       9f
3:      mov     x0, #6
        cmp     x9, #EK_CONCAT
        b.eq    9f
        mov     x0, #7
        cmp     x9, #EK_PARAM
        b.eq    9f
        cmp     x9, #EK_FUNC
        b.eq    9f
        cmp     x9, #EK_AGG
        b.eq    9f
        cmp     x9, #EK_COUNT
        b.eq    9f
        cmp     x9, #EK_COL
        b.eq    4f
        cmp     x9, #EK_SUBQ
        b.eq    4f
        cmp     x9, #EK_CAST
        b.eq    4f
        cmp     x9, #EK_CASE
        b.eq    5f
        mov     x0, #1
        b       9f
4:      mov     x0, x19                 // by its affinity
        bl      rs_aff
        mov     x9, x0
        mov     x0, #5
        cmp     x9, #AFF_NUMERIC
        b.hs    9f
        mov     x0, #6
        cmp     x9, #AFF_TEXT
        b.eq    9f
        mov     x0, #7
        b       9f
5:      mov     x20, #0                 // CASE: each THEN and the ELSE
        mov     x21, #0
6:      ldr     x9, [x19, #EX_c]
        cmp     x21, x9
        b.hs    7f
        ldr     x9, [x19, #EX_b]
        add     x9, x9, x21, lsl #4
        ldr     x0, [x9, #8]
        bl      cq_datatype
        orr     x20, x20, x0
        add     x21, x21, #1
        b       6b
7:      ldr     x0, [x19, #EX_d]
        cbz     x0, 8f
        bl      cq_datatype
        orr     x20, x20, x0
8:      mov     x0, x20
9:      restore x21, x22
        restore x19, x20
        ret_fn

// cq_order(x0 plan, x1 SELECTs, x2 how many): what each ORDER BY term sorts by (QX_cord) and
// under which collation (QX_ocoll). A number is out of range before any name fails to match
// (resolveCompoundOrderBy).
fn cq_order
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x21, x1
        mov     x22, x2
        ldr     x20, [x19, #QX_stmt]
        ldr     x23, [x20, #ST_norder]
        cbz     x23, 9f
        lsl     x0, x23, #3
        bl      px_alloc
        str     x0, [x19, #QX_cord]
        lsl     x0, x23, #3
        bl      px_alloc
        str     x0, [x19, #QX_ocoll]
        mov     x24, #0                 // numbers
1:      cmp     x24, x23
        b.hs    3f
        mov     x0, x20
        mov     x1, x24
        bl      cq_term
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_LIT
        b.ne    2f
        ldr     x9, [x0, #EX_a]
        ldr     x10, [x9, #SV_type]
        cmp     x10, #SV_INT
        b.ne    2f
        ldr     x25, [x9, #SV_i]
        sub     x25, x25, #1
        ldr     x9, [x20, #ST_ncol]
        cmp     x25, x9
        b.hs    .Lco_range
        ldr     x9, [x19, #QX_cord]
        str     x25, [x9, x24, lsl #3]
2:      add     x24, x24, #1
        b       1b
3:      mov     x24, #0                 // names; anything else matches nothing
4:      cmp     x24, x23
        b.hs    6f
        mov     x0, x20
        mov     x1, x24
        bl      cq_term
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_LIT
        b.ne    41f
        ldr     x10, [x0, #EX_a]
        ldr     x10, [x10, #SV_type]
        cmp     x10, #SV_INT
        b.eq    5f
41:     cmp     x9, #EK_NAME
        b.ne    .Lco_nomatch
        mov     x1, x0
        mov     x0, x21
        mov     x2, x22
        bl      cq_byname
        tbnz    x0, #63, .Lco_nomatch
        ldr     x9, [x19, #QX_cord]
        str     x0, [x9, x24, lsl #3]
5:      add     x24, x24, #1
        b       4b
6:      mov     x24, #0                 // collations: COLLATE's, else the column's
7:      cmp     x24, x23
        b.hs    9f
        ldr     x9, [x20, #ST_order]
        lsl     x10, x24, #4
        ldr     x0, [x9, x10]
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COLLATE
        b.ne    71f
        ldr     x0, [x0, #EX_b]
        b       72f
71:     ldr     x9, [x19, #QX_cord]
        ldr     x9, [x9, x24, lsl #3]
        ldr     x10, [x19, #QX_rcoll]
        ldr     x0, [x10, x9, lsl #3]
72:     ldr     x9, [x19, #QX_ocoll]
        str     x0, [x9, x24, lsl #3]
        add     x24, x24, #1
        b       7b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lco_range:
        mov     x0, x24
        lit     x1, x2, "ORDER"
        ldr     x3, [x20, #ST_ncol]
        bl      qx_range_error
.Lco_nomatch:   // "1st ORDER BY term does not match any column in the result set"
        bl      px_err_start
        mov     x1, x0
        mov     x0, x24
        bl      qx_ordinal
        lit     x1, x2, " ORDER BY term does not match any column in the result set"
        bl      sq_append
        bl      px_err_end

// cq_term(x0 compound, x1 i) -> x0 = the i-th ORDER BY term, past a COLLATE
fn cq_term
        ldr     x9, [x0, #ST_order]
        lsl     x10, x1, #4
        ldr     x0, [x9, x10]
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COLLATE
        b.ne    9f
        ldr     x0, [x0, #EX_a]
9:      ret_fn

// cq_byname(x0 SELECTs, x1 name node, x2 how many) -> x0 = the result column the name stands
// for, or -1. From the first SELECT on: an alias (when unqualified), then a result column that
// is the column the name means among that SELECT's FROM items.
fn cq_byname
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x21, x1
        mov     x20, x2
        mov     x22, #0                 // the SELECT
1:      cmp     x22, x20
        b.hs    8f
        ldr     x23, [x19, x22, lsl #3]
        ldr     x9, [x21, #EX_c]
        cbnz    x9, 3f
        mov     x24, #0                 // an alias
2:      ldr     x9, [x23, #ST_ncol]
        cmp     x24, x9
        b.hs    3f
        ldr     x9, [x23, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x25, x24, x10, x9
        ldr     x9, [x25, #RC_alias]
        cbz     x9, 21f
        ldp     x0, x1, [x25, #RC_name]
        ldp     x2, x3, [x21, #EX_a]
        bl      memieq
        cbz     x0, 21f
        mov     x0, x24
        b       9f
21:     add     x24, x24, #1
        b       2b
3:      ldr     x23, [x23, #ST_q]       // a column of one of its FROM items
        mov     x24, #0
4:      ldr     x9, [x23, #QX_nfrom]
        cmp     x24, x9
        b.hs    7f
        ldr     x9, [x23, #QX_from]
        mov     x10, #FI_SIZE
        madd    x25, x24, x10, x9
        add     x24, x24, #1
        ldp     x1, x2, [x21, #EX_c]
        cbz     x1, 5f
        mov     x0, x25
        bl      qx_fi_named
        cbz     x0, 4b
5:      mov     x0, x25
        ldp     x1, x2, [x21, #EX_a]
        bl      qx_fi_column
        tbnz    x0, #63, 4b
        ldr     x9, [x25, #FI_base]
        add     x26, x9, x0             // its slot
        ldr     x9, [x19, x22, lsl #3]
        ldr     x10, [x9, #ST_ncol]
        ldr     x11, [x9, #ST_cols]
        mov     x0, #0
6:      cmp     x0, x10
        b.hs    4b
        mov     x12, #RC_SIZE
        madd    x12, x0, x12, x11
        ldr     x12, [x12, #RC_expr]
        ldr     x13, [x12, #EX_op]
        cmp     x13, #EK_COL
        b.ne    61f
        ldr     x13, [x12, #EX_a]
        cmp     x13, x26
        b.eq    9f
61:     add     x0, x0, #1
        b       6b
7:      add     x22, x22, #1
        b       1b
8:      mov     x0, #-1
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_coltype(x0 compound, x1 column) -> x0 = the column's affinity, x1 = its collation, as a
// subquery's in FROM: qx_fi_type for a compound
fn cq_coltype
        save    x19, x20
        ldr     x9, [x0, #ST_q]
        ldr     x9, [x9, #QX_caff]
        ldr     x19, [x9, x1, lsl #3]
        ldr     x9, [x0, #ST_outer]
        ldr     x9, [x9, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x1, x10, x9
        ldr     x0, [x9, #RC_expr]
        bl      qx_coll
        mov     x1, x0
        mov     x0, x19
        restore x19, x20
        ret_fn

// cq_last(x0 SELECT) -> x0 = a compound's last SELECT, whose first column an IN or a comparison
// takes its affinity and collation from (sqlite3's x.pSelect); any other SELECT itself
leaf cq_last
        ldr     x9, [x0, #ST_outer]
        cbz     x9, 9f
1:      mov     x0, x9
        ldr     x9, [x0, #ST_compound]
        cbnz    x9, 1b
9:      ret

// cq_forget(x0 plan): qs_forget for each of a compound's SELECTs
fn cq_forget
        save    x19, x20
        ldr     x19, [x0, #QX_stmt]
        ldr     x19, [x19, #ST_outer]
1:      cbz     x19, 9f
        ldr     x0, [x19, #ST_q]
        bl      qs_forget
        ldr     x19, [x19, #ST_compound]
        b       1b
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running
// ---------------------------------------------------------------------------------------------

// cq_run(x0 plan): qx_run for a compound, once LIMIT and OFFSET are known: its rows to its
// consumer
fn cq_run
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #48             // the rows so far and the next SELECT's: (vector,
        mov     x19, x0                 // count, capacity) each
        ldr     x20, [x19, #QX_stmt]
        ldr     x21, [x20, #ST_outer]
        ldr     x9, [x20, #ST_norder]
        cbnz    x9, 2f
        ldr     x9, [x21, #ST_compound] // UNION ALL alone: straight through
1:      cbz     x9, .Lcq_stream
        ldr     x10, [x9, #ST_cop]
        cmp     x10, #CP_ALL
        b.ne    2f
        ldr     x9, [x9, #ST_compound]
        b       1b
.Lcq_stream:
        ldr     x9, [x19, #QX_stop]
        cbnz    x9, 9f
        ldr     x0, [x21, #ST_q]
        la      x1, cq_pass
        mov     x2, x19
        bl      qx_run
        ldr     x21, [x21, #ST_compound]
        cbnz    x21, .Lcq_stream
        b       9f
2:      stp     xzr, xzr, [sp]
        str     xzr, [sp, #16]
        mov     x0, x21
        mov     x1, sp
        bl      cq_gather
3:      ldr     x21, [x21, #ST_compound]
        cbz     x21, 6f
        ldr     x22, [x21, #ST_cop]
        cmp     x22, #CP_ALL
        b.eq    4f
        cmp     x22, #CP_UNION
        b.ne    5f
        mov     x0, x21
        mov     x1, sp
        bl      cq_gather
        mov     x0, x19
        mov     x1, sp
        bl      cq_distinct
        b       3b
4:      mov     x0, x21
        mov     x1, sp
        bl      cq_gather
        b       3b
5:      stp     xzr, xzr, [sp, #24]     // INTERSECT, EXCEPT
        str     xzr, [sp, #40]
        mov     x0, x21
        add     x1, sp, #24
        bl      cq_gather
        mov     x0, x19
        mov     x1, sp
        bl      cq_distinct
        mov     x0, x19
        add     x1, sp, #24
        bl      cq_sort
        mov     x0, x19
        mov     x1, sp
        add     x2, sp, #24
        cmp     x22, #CP_INTERSECT
        cset    x3, eq
        bl      cq_filter
        b       3b
6:      ldr     x9, [x20, #ST_norder]
        cbz     x9, 7f
        ldp     x0, x1, [sp]
        la      x2, cq_ordcmp
        mov     x3, x19
        bl      qx_msort
        str     x0, [sp]
7:      mov     x22, #0
8:      ldr     x9, [sp, #8]
        cmp     x22, x9
        b.hs    9f
        ldr     x9, [x19, #QX_stop]
        cbnz    x9, 9f
        ldr     x9, [sp]
        ldr     x1, [x9, x22, lsl #3]
        mov     x0, x19
        bl      qx_emit
        add     x22, x22, #1
        b       8b
9:      add     sp, sp, #48
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_pass(x0 plan, x1 values, x2 count, x3 SELECT) -> x0 = 1 to stop: a SELECT's row on to the
// compound's consumer
fn cq_pass
        save    x19, x20
        mov     x19, x0
        bl      qx_emit
        ldr     x0, [x19, #QX_stop]
        restore x19, x20
        ret_fn

// cq_gather(x0 SELECT, x1 rows): its rows appended to the vector
fn cq_gather
        mov     x2, x1
        ldr     x0, [x0, #ST_q]
        la      x1, cq_keep
        bl      qx_run
        ret_fn

// cq_keep(x0 rows, x1 values, x2 count, x3 SELECT) -> x0 = 0: a copy of the row, kept for the
// rest of the execution, onto the vector
fn cq_keep
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x0, x21, #5
        bl      qx_keep_alloc
        mov     x22, x0
        mov     x1, x20
        lsl     x2, x21, #5
        bl      memcpy
        mov     x20, #0
1:      cmp     x20, x21
        b.hs    2f
        add     x0, x22, x20, lsl #5
        bl      qx_own
        add     x20, x20, #1
        b       1b
2:      ldp     x0, x1, [x19]
        ldr     x2, [x19, #16]
        bl      qx_grow
        str     x0, [x19]
        str     x1, [x19, #16]
        ldr     x9, [x19, #8]
        str     x22, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x19, #8]
        mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_sort(x0 plan, x1 rows): the rows in key order, ties as they came
fn cq_sort
        save    x19, x20
        mov     x19, x1
        mov     x3, x0
        ldp     x0, x1, [x19]
        la      x2, cq_keycmp
        bl      qx_msort
        str     x0, [x19]
        ldr     x9, [x19, #8]           // the sorted array is only as long as the rows
        str     x9, [x19, #16]
        restore x19, x20
        ret_fn

// cq_distinct(x0 plan, x1 rows): sorted, and of each run of equal rows only the last
fn cq_distinct
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        bl      cq_sort
        ldp     x21, x22, [x20]
        mov     x23, #0                 // read
        mov     x24, #0                 // written
1:      cmp     x23, x22
        b.hs    9f
        add     x9, x23, #1
        cmp     x9, x22
        b.hs    2f
        mov     x0, x19
        ldr     x1, [x21, x23, lsl #3]
        ldr     x2, [x21, x9, lsl #3]
        bl      cq_keycmp
        cbz     x0, 3f                  // a later one equals it
2:      ldr     x9, [x21, x23, lsl #3]
        str     x9, [x21, x24, lsl #3]
        add     x24, x24, #1
3:      add     x23, x23, #1
        b       1b
9:      str     x24, [x20, #8]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_filter(x0 plan, x1 rows, x2 other rows, x3 1 to keep those found, 0 those not): both in
// key order, the first without duplicates; the first keeps the rows the other has, or has not
fn cq_filter
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0                 // read
        mov     x24, #0                 // in the other
        mov     x25, #0                 // written
1:      ldr     x9, [x20, #8]
        cmp     x23, x9
        b.hs    9f
        mov     x26, #0                 // found
2:      ldr     x9, [x21, #8]
        cmp     x24, x9
        b.hs    4f
        mov     x0, x19
        ldr     x9, [x20]
        ldr     x1, [x9, x23, lsl #3]
        ldr     x9, [x21]
        ldr     x2, [x9, x24, lsl #3]
        bl      cq_keycmp
        cmp     x0, #0
        b.le    3f
        add     x24, x24, #1
        b       2b
3:      cset    x26, eq
4:      cmp     x26, x22
        b.ne    5f
        ldr     x9, [x20]
        ldr     x10, [x9, x23, lsl #3]
        str     x10, [x9, x25, lsl #3]
        add     x25, x25, #1
5:      add     x23, x23, #1
        b       1b
9:      str     x25, [x20, #8]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_keycmp(x0 plan, x1 row a, x2 row b) -> x0 < 0, 0 or > 0: column by column, each under its
// collation
fn cq_keycmp
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #QX_stmt]
        ldr     x22, [x22, #ST_ncol]
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    8f
        add     x0, x20, x23, lsl #5
        add     x1, x21, x23, lsl #5
        ldr     x9, [x19, #QX_rcoll]
        ldr     x2, [x9, x23, lsl #3]
        bl      sv_cmp_coll
        cbnz    x0, 9f
        add     x23, x23, #1
        b       1b
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// cq_ordcmp(x0 plan, x1 row a, x2 row b) -> x0 < 0, 0 or > 0 by the ORDER BY terms
fn cq_ordcmp
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #QX_stmt]
        mov     x23, #0
1:      ldr     x9, [x22, #ST_norder]
        cmp     x23, x9
        b.hs    8f
        ldr     x9, [x19, #QX_cord]
        ldr     x9, [x9, x23, lsl #3]
        add     x0, x20, x9, lsl #5
        add     x1, x21, x9, lsl #5
        ldr     x9, [x19, #QX_ocoll]
        ldr     x2, [x9, x23, lsl #3]
        bl      sv_cmp_coll
        ldr     x9, [x22, #ST_order]
        add     x9, x9, x23, lsl #4
        ldr     x9, [x9, #8]
        cbz     x9, 2f
        neg     x0, x0
2:      cbnz    x0, 9f
        add     x23, x23, #1
        b       1b
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
