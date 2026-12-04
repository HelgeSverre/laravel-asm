// framework/src/Database/SQLite/Select.s
//
// Running a SELECT that Query.s planned: nested loops over the FROM items, the first outermost.
// Each item's rows come from its own cursor (Cursor.s); a term is tested as soon as every table
// it reads has a row in ex_row. LEFT JOIN gives an item a row of NULLs when no row matched its
// ON terms.
//
// Each row that gets through goes on to aggregation (Aggregate.s) or straight to the result
// columns, then DISTINCT, then the sorter or the consumer. A consumer is db_statement's sink for
// the statement itself, or the collector of a subquery.
//
// The arena takes whatever a row needs (overflow payloads, text that functions make) and gives
// it back when the row is done, unless something kept since has to outlive it (qx_floor).

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

        .text

// qx_select(x0 stmt) -> x0 = rows delivered: ex_select hands a statement Query.s planned here
fn qx_select
        ldr     x0, [x0, #ST_q]
        la      x1, qx_top_sink
        mov     x2, #0
        bl      qx_run
        ret_fn

// qx_top_sink(x0 context, x1 values, x2 count, x3 SELECT) -> x0 = 1 to stop: db_statement's sink
fn qx_top_sink
        la      x9, ex_sink
        ldp     x10, x0, [x9]
        cbz     x10, 9f
        ldr     x3, [x3, #QX_stmt]
        blr     x10
        ret_fn
9:      mov     x0, #0
        ret_fn

// qx_run(x0 SELECT, x1 consumer, x2 context) -> x0 = rows delivered
fn qx_run
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        stp     x1, x2, [x19, #QX_consumer]
        str     xzr, [x19, #QX_stop]
        str     xzr, [x19, #QX_nout]
        mov     x9, #-1
        str     x9, [x19, #QX_limit]
        str     xzr, [x19, #QX_offset]
        ldr     x0, [x20, #ST_limit]
        cbz     x0, 1f
        bl      ex_intexpr
        mov     x9, #-1                 // a negative LIMIT is none
        cmp     x0, #0
        csel    x0, x9, x0, lt
        str     x0, [x19, #QX_limit]
        cbz     x0, 9f
        ldr     x0, [x20, #ST_offset]
        cbz     x0, 1f
        bl      ex_intexpr
        cmp     x0, #0
        csel    x0, x0, xzr, gt
        str     x0, [x19, #QX_offset]
1:      str     xzr, [x19, #QX_groups]
        str     xzr, [x19, #QX_glist]
        str     xzr, [x19, #QX_gn]
        str     xzr, [x19, #QX_gcap]
        str     xzr, [x19, #QX_single]
        str     xzr, [x19, #QX_dist]
        str     xzr, [x19, #QX_svec]
        str     xzr, [x19, #QX_sn]
        str     xzr, [x19, #QX_scap]
        ldr     x9, [x19, #QX_gen]      // a result row, once per execution of the statement
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    2f
        str     x10, [x19, #QX_gen]
        ldr     x0, [x20, #ST_ncol]
        add     x0, x0, #1
        lsl     x0, x0, #5
        bl      qx_keep_alloc
        str     x0, [x19, #QX_obuf]
2:      ldr     x0, [x19, #QX_pre]
        cbz     x0, 3f
        bl      ex_true
        cbz     x0, 4f
3:      mov     x0, x19
        mov     x1, #0
        bl      qx_loop
4:      ldr     x9, [x19, #QX_isagg]
        cbz     x9, 5f
        mov     x0, x19
        bl      qx_groups_out
5:      ldr     x9, [x19, #QX_needsort]
        cbz     x9, 9f
        mov     x0, x19
        bl      qx_sort_out
9:      ldr     x0, [x19, #QX_nout]
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_loop(x0 SELECT, x1 level): every row of FROM item `level` the terms placed there accept,
// and for each the loops inside it
fn qx_loop
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #QX_nfrom]
        cmp     x20, x9
        b.lo    1f
        mov     x0, x19
        bl      qx_row
        b       9f
1:      ldr     x9, [x19, #QX_from]
        mov     x10, #FI_SIZE
        madd    x21, x20, x10, x9
        mov     x22, #0                 // LEFT JOIN: a row matched
        mov     x0, x21
        bl      qx_open
        mov     x24, x0
2:      cbz     x24, 6f
        bl      arena_top
        mov     x23, x0
        mov     x0, x21
        bl      qx_load
        ldr     x9, [x21, #FI_join]
        tst     x9, #JT_LEFT
        b.eq    3f
        ldr     x0, [x21, #FI_on]
        cbz     x0, 3f
        bl      ex_true
        cbz     x0, 5f
3:      mov     x22, #1
        ldr     x0, [x21, #FI_filt]
        cbz     x0, 4f
        bl      ex_true
        cbz     x0, 5f
4:      mov     x0, x19
        add     x1, x20, #1
        bl      qx_loop
5:      mov     x0, x23
        bl      qx_rewind
        ldr     x9, [x19, #QX_stop]
        cbnz    x9, 9f
        mov     x0, x21
        bl      qx_next
        mov     x24, x0
        b       2b
6:      cbnz    x22, 9f
        ldr     x9, [x21, #FI_join]
        tst     x9, #JT_LEFT
        b.eq    9f
        mov     x0, x21                 // no row matched: one of NULLs
        bl      qx_nullrow
        ldr     x0, [x21, #FI_filt]
        cbz     x0, 7f
        bl      ex_true
        cbz     x0, 9f
7:      mov     x0, x19
        add     x1, x20, #1
        bl      qx_loop
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_cursor(x0 item) -> x0 = its cursor, made once per execution of the statement
fn qx_cursor
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #FI_gen]
        la      x10, ex_gen
        ldr     x10, [x10]
        cmp     x9, x10
        b.eq    1f
        str     x10, [x19, #FI_gen]
        ldr     x9, [x19, #FI_table]
        ldr     x0, [x9, #TB_root]
        bl      qc_new
        str     x0, [x19, #FI_cur]
1:      ldr     x0, [x19, #FI_cur]
        restore x19, x20
        ret_fn

// qx_open(x0 item) -> x0 = 1 if the item has a first row, the cursor on it
fn qx_open
        save    x19, x20
        mov     x19, x0
        bl      qx_cursor
        bl      qc_tfirst
        restore x19, x20
        ret_fn

// qx_next(x0 item) -> x0 = 1 if the item has another row, the cursor on it
fn qx_next
        ldr     x0, [x0, #FI_cur]
        bl      qc_tnext
        ret_fn

// qx_load(x0 item): its cursor's row into its slots
fn qx_load
        save    x19, x20
        mov     x19, x0
        ldr     x0, [x19, #FI_cur]
        bl      qc_trow
        ldr     x3, [x19, #FI_table]
        ldr     x4, [x19, #FI_base]
        bl      qx_loadrow
        restore x19, x20
        ret_fn

// qx_loadrow(x0 payload, x1 bytes, x2 rowid, x3 table, x4 first slot): as ex_load, into the
// item's slots: columns the record lacks take their DEFAULT, REAL columns hand out REALs, the
// INTEGER PRIMARY KEY and the slot after the last column are the rowid
fn qx_loadrow
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x2
        mov     x20, x3
        la      x9, ex_row
        add     x25, x9, x4, lsl #5
        ldr     x21, [x20, #TB_ncols]
        mov     x2, x25
        mov     x3, x21
        bl      rec_decode
        mov     x22, x0
        ldr     x23, [x20, #TB_cols]
        mov     x24, x22
1:      cmp     x24, x21
        b.hs    3f
        add     x0, x25, x24, lsl #5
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
3:      mov     x24, #0
4:      cmp     x24, x22
        b.hs    5f
        mov     x10, #CO_SIZE
        madd    x11, x24, x10, x23
        ldr     x12, [x11, #CO_aff]
        cmp     x12, #AFF_REAL
        b.ne    41f
        add     x0, x25, x24, lsl #5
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
5:      mov     x10, #SV_INT
        add     x11, x25, x21, lsl #5
        stp     x10, x19, [x11]
        stp     xzr, xzr, [x11, #16]
        ldr     x12, [x20, #TB_ipk]
        tbnz    x12, #63, 9f
        add     x11, x25, x12, lsl #5
        stp     x10, x19, [x11]
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_nullrow(x0 item): NULL in each of its slots
fn qx_nullrow
        ldr     x9, [x0, #FI_base]
        ldr     x2, [x0, #FI_ncols]
        add     x2, x2, #1
        lsl     x2, x2, #5
        la      x0, ex_row
        add     x0, x0, x9, lsl #5
        mov     w1, #0
        bl      memset
        ret_fn

// qx_row(x0 SELECT): a row every term accepted
fn qx_row
        ldr     x9, [x0, #QX_isagg]
        cbz     x9, 1f
        bl      qx_agg_row
        ret_fn
1:      bl      qx_out_row
        ret_fn

// qx_out_row(x0 SELECT): the result columns for the row in ex_row, through DISTINCT to the
// sorter or the consumer
fn qx_out_row
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x9, [x20, #ST_distinct]
        ldr     x10, [x19, #QX_needsort]
        orr     x9, x9, x10
        cbnz    x9, 1f
        ldr     x10, [x19, #QX_offset]  // OFFSET skips it: no need to evaluate it
        cbz     x10, 1f
        sub     x10, x10, #1
        str     x10, [x19, #QX_offset]
        b       9f
1:      ldr     x21, [x19, #QX_obuf]
        ldp     x22, x23, [x20, #ST_ncol]
        mov     x24, #0
2:      cmp     x24, x22
        b.hs    3f
        mov     x9, #RC_SIZE
        madd    x9, x24, x9, x23
        ldr     x0, [x9, #RC_expr]
        add     x1, x21, x24, lsl #5
        bl      ex_eval
        add     x24, x24, #1
        b       2b
3:      ldr     x9, [x20, #ST_distinct]
        cbz     x9, 4f
        mov     x0, x19
        mov     x1, x21
        bl      qx_distinct
        cbz     x0, 9f
4:      ldr     x9, [x19, #QX_needsort]
        cbz     x9, 5f
        mov     x0, x19
        mov     x1, x21
        bl      qx_sort_push
        b       9f
5:      mov     x0, x19
        mov     x1, x21
        bl      qx_emit
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_emit(x0 SELECT, x1 values): a result row to the consumer, past OFFSET and up to LIMIT
fn qx_emit
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #QX_offset]
        cbz     x9, 1f
        sub     x9, x9, #1
        str     x9, [x19, #QX_offset]
        b       9f
1:      ldp     x9, x0, [x19, #QX_consumer]
        mov     x1, x20
        ldr     x2, [x19, #QX_stmt]
        ldr     x2, [x2, #ST_ncol]
        mov     x3, x19
        blr     x9
        mov     x20, x0
        bl      qx_settle               // whatever the consumer kept stays
        ldr     x9, [x19, #QX_nout]
        add     x9, x9, #1
        str     x9, [x19, #QX_nout]
        cbz     x20, 2f
        mov     x9, #1
        str     x9, [x19, #QX_stop]
2:      ldr     x9, [x19, #QX_limit]
        tbnz    x9, #63, 9f
        sub     x9, x9, #1
        str     x9, [x19, #QX_limit]
        cbnz    x9, 9f
        mov     x9, #1
        str     x9, [x19, #QX_stop]
9:      restore x19, x20
        ret_fn

// qx_own(x0 value): TEXT or BLOB bytes copied into memory that lasts the execution
fn qx_own
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    9f
        ldp     x1, x20, [x19, #SV_i]
        cbz     x20, 9f
        str     x1, [sp, #-16]!
        mov     x0, x20
        bl      qx_keep_alloc
        ldr     x1, [sp], #16
        str     x0, [x19, #SV_i]
        mov     x2, x20
        bl      memcpy
9:      restore x19, x20
        ret_fn

// qx_grow(x0 array, x1 count, x2 capacity) -> x0 = array, x1 = capacity: room for one more
// pointer, doubling into memory that lasts the execution
fn qx_grow
        cmp     x1, x2
        b.lo    9f
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        lsl     x21, x2, #1
        cmp     x21, #16
        mov     x9, #16
        csel    x21, x21, x9, hs
        lsl     x0, x21, #3
        bl      qx_keep_alloc
        mov     x22, x0
        mov     x1, x19
        lsl     x2, x20, #3
        bl      memcpy
        mov     x0, x22
        mov     x1, x21
        restore x21, x22
        restore x19, x20
        ret_fn
9:      mov     x1, x2
        ret_fn

// qx_sort_push(x0 SELECT, x1 values): the result row and its ORDER BY keys, kept for the sort
fn qx_sort_push
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x19, #QX_stmt]
        ldr     x22, [x21, #ST_ncol]
        ldr     x9, [x21, #ST_norder]
        add     x0, x22, x9
        lsl     x0, x0, #5
        bl      qx_keep_alloc
        mov     x23, x0
        mov     x1, x20
        lsl     x2, x22, #5
        bl      memcpy
        mov     x24, #0
1:      ldr     x9, [x21, #ST_norder]
        cmp     x24, x9
        b.hs    2f
        ldr     x9, [x21, #ST_order]
        lsl     x10, x24, #4
        ldr     x0, [x9, x10]
        add     x10, x22, x24
        add     x1, x23, x10, lsl #5
        bl      ex_eval
        add     x24, x24, #1
        b       1b
2:      ldr     x9, [x21, #ST_norder]
        add     x20, x22, x9
        mov     x24, #0
3:      cmp     x24, x20
        b.hs    4f
        add     x0, x23, x24, lsl #5
        bl      qx_own
        add     x24, x24, #1
        b       3b
4:      ldr     x0, [x19, #QX_svec]
        ldr     x1, [x19, #QX_sn]
        ldr     x2, [x19, #QX_scap]
        bl      qx_grow
        str     x0, [x19, #QX_svec]
        str     x1, [x19, #QX_scap]
        ldr     x9, [x19, #QX_sn]
        str     x23, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x19, #QX_sn]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_sortcmp(x0 SELECT, x1 row a, x2 row b) -> x0 < 0, 0 or > 0 by the ORDER BY terms
fn qx_sortcmp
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
        ldr     x9, [x22, #ST_ncol]
        add     x24, x9, x23
        add     x0, x20, x24, lsl #5
        add     x1, x21, x24, lsl #5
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

// qx_msort(x0 array, x1 count, x2 cmp, x3 context) -> x0 = the array sorted by cmp(x0 context,
// x1 a, x2 b): a bottom-up merge sort, stable, so ties keep the order they came in
fn qx_msort
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        sub     sp, sp, #16
        mov     x19, x0
        mov     x20, x1
        stp     x2, x3, [sp]
        cmp     x20, #2
        b.lo    8f
        lsl     x0, x20, #3
        bl      qx_keep_alloc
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
        mov     x26, x23
        mov     x27, x24
        mov     x28, x23
3:      cmp     x26, x24
        b.hs    5f
        cmp     x27, x25
        b.hs    5f
        ldp     x9, x0, [sp]
        ldr     x1, [x19, x27, lsl #3]
        ldr     x2, [x19, x26, lsl #3]
        blr     x9
        tbnz    x0, #63, 4f
        ldr     x9, [x19, x26, lsl #3]  // the left one first on a tie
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
8:      mov     x0, x19
        add     sp, sp, #16
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_sort_out(x0 SELECT): the sorter's rows, in ORDER BY order, to the consumer
fn qx_sort_out
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x0, [x19, #QX_svec]
        ldr     x1, [x19, #QX_sn]
        la      x2, qx_sortcmp
        mov     x3, x19
        bl      qx_msort
        mov     x20, x0
        mov     x21, #0
1:      ldr     x9, [x19, #QX_sn]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x19, #QX_stop]
        cbnz    x9, 9f
        mov     x0, x19
        ldr     x1, [x20, x21, lsl #3]
        bl      qx_emit
        add     x21, x21, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_distinct(x0 SELECT, x1 values) -> x0 = 1 if no earlier result row was the same, by each
// column's collation
fn qx_distinct
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #QX_dist]
        cbnz    x9, 1f
        bl      qx_hs_new
        str     x0, [x19, #QX_dist]
1:      mov     x0, x20
        ldr     x1, [x19, #QX_stmt]
        ldr     x1, [x1, #ST_ncol]
        ldr     x2, [x19, #QX_rcoll]
        bl      qx_encode
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x19, #QX_dist]
        bl      qx_hs_add
        mov     x0, x1
        restore x19, x20
        ret_fn
