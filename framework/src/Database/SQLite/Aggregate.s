// framework/src/Database/SQLite/Aggregate.s
//
// GROUP BY and the aggregate functions, as func.c and select.c have them:
//
//   count(*), count(x)     rows; rows where x is not NULL
//   sum(x)                 INTEGER while every value is one and the total fits, else REAL by
//                          Kahan-Babuska-Neumaier summation; "integer overflow" if it overflowed
//                          on INTEGERs alone; NULL when no value was not NULL
//   total(x), avg(x)       REAL, from the same sum; total of nothing is 0.0, avg NULL
//   min(x), max(x)         by the argument's collation; NULLs only count when nothing else does
//   group_concat(x[, sep]) the values as text, sep (',' by default) between each two
//
// A group is found by its GROUP BY values encoded into a key, as the collation of each term
// sees them: 1 and 1.0 are one group, and so are 'a' and 'A' under NOCASE. Groups come out in
// the order of their GROUP BY values, as sqlite3's sorter delivers them. A bare column in an
// aggregate query reads the group's first row, or the row the last min() or max() took its
// value from (SQLITE_FUNC_MINMAX).

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"
        .include "framework/include/query.inc"

        .text

// ---------------------------------------------------------------------------------------------
// Keys and hash sets
// ---------------------------------------------------------------------------------------------

// qx_encode(x0 values, x1 count, x2 collations (a quadword each) or 0) -> x0 = a key equal for
// values equal under the collations, x1 = its bytes. It lives until the row is done.
fn qx_encode
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0
        mov     x23, #0
1:      cmp     x23, x20
        b.hs    3f
        add     x9, x19, x23, lsl #5
        ldr     x10, [x9, #SV_type]
        add     x22, x22, #1
        cbz     x10, 2f
        add     x22, x22, #8
        cmp     x10, #SV_TEXT
        b.lo    2f
        ldr     x11, [x9, #SV_n]
        add     x22, x22, x11
2:      add     x23, x23, #1
        b       1b
3:      mov     x0, x22
        bl      arena_alloc
        mov     x24, x0
        mov     x25, x0
        mov     x23, #0
4:      cmp     x23, x20
        b.hs    9f
        add     x26, x19, x23, lsl #5
        ldr     x10, [x26, #SV_type]
        cbnz    x10, 5f
        strb    wzr, [x25], #1          // NULL
        b       8f
5:      cmp     x10, #SV_INT
        b.ne    6f
        ldr     x11, [x26, #SV_i]
51:     mov     w12, #SV_INT
        strb    w12, [x25], #1
        str     x11, [x25], #8
        b       8f
6:      cmp     x10, #SV_REAL
        b.ne    7f
        ldr     d0, [x26, #SV_i]        // a whole number in range is the INTEGER it equals
        frintz  d1, d0
        fcmp    d1, d0
        b.ne    61f
        mov     x9, #0xc3e0000000000000
        fmov    d2, x9
        fcmp    d0, d2
        b.lt    61f
        mov     x9, #0x43e0000000000000
        fmov    d2, x9
        fcmp    d0, d2
        b.ge    61f
        fcvtzs  x11, d0
        b       51b
61:     mov     w12, #SV_REAL
        strb    w12, [x25], #1
        fmov    x11, d0
        str     x11, [x25], #8
        b       8f
7:      strb    w10, [x25], #1          // TEXT or BLOB
        ldp     x1, x2, [x26, #SV_i]
        mov     x9, #COLL_BINARY
        cmp     x10, #SV_TEXT
        b.ne    71f
        cbz     x21, 71f
        ldr     x9, [x21, x23, lsl #3]
71:     cmp     x9, #COLL_RTRIM
        b.ne    73f
72:     cbz     x2, 73f                 // RTRIM: trailing spaces do not count
        sub     x10, x2, #1
        ldrb    w11, [x1, x10]
        cmp     w11, #' '
        b.ne    73f
        mov     x2, x10
        b       72b
73:     str     x2, [x25], #8
        cmp     x9, #COLL_NOCASE
        b.ne    76f
        mov     x10, #0                 // NOCASE: ASCII letters folded
74:     cmp     x10, x2
        b.hs    75f
        ldrb    w11, [x1, x10]
        sub     w12, w11, #'A'
        cmp     w12, #25
        b.hi    741f
        orr     w11, w11, #0x20
741:    strb    w11, [x25, x10]
        add     x10, x10, #1
        b       74b
75:     add     x25, x25, x2
        b       8f
76:     mov     x22, x2
        mov     x0, x25
        bl      memcpy
        add     x25, x25, x22
8:      add     x23, x23, #1
        b       4b
9:      mov     x0, x24
        sub     x1, x25, x24
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_hs_new() -> x0 = an empty hash set, for the rest of the execution
fn qx_hs_new
        save    x19, x20
        mov     x0, #HS_SIZE
        bl      qx_keep_alloc
        mov     x19, x0
        mov     x0, #(16 * 8)
        bl      qx_keep_alloc
        mov     x20, x0
        mov     w1, #0
        mov     x2, #(16 * 8)
        bl      memset
        str     x20, [x19, #HS_buckets]
        mov     x9, #16
        str     x9, [x19, #HS_cap]
        str     xzr, [x19, #HS_n]
        mov     x0, x19
        restore x19, x20
        ret_fn

// qx_hs_add(x0 set, x1 key, x2 bytes) -> x0 = the key's entry, x1 = 1 if it was added now
fn qx_hs_add
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x20
        mov     x1, x21
        bl      st_hash
        mov     x22, x0
        ldr     x9, [x19, #HS_cap]
        sub     x9, x9, #1
        and     x10, x22, x9
        ldr     x11, [x19, #HS_buckets]
        ldr     x23, [x11, x10, lsl #3]
1:      cbz     x23, 5f
        ldr     x9, [x23, #EN_hash]
        cmp     x9, x22
        b.ne    2f
        ldr     x9, [x23, #EN_len]
        cmp     x9, x21
        b.ne    2f
        add     x0, x23, #EN_key
        mov     x1, x21
        mov     x2, x20
        mov     x3, x21
        bl      memeq
        cbnz    x0, 4f
2:      ldr     x23, [x23, #EN_next]
        b       1b
4:      mov     x0, x23
        mov     x1, #0
        b       9f
5:      ldr     x9, [x19, #HS_n]
        ldr     x10, [x19, #HS_cap]
        cmp     x9, x10
        b.lo    6f
        mov     x0, x19
        bl      qx_hs_grow
6:      add     x0, x21, #EN_key
        bl      qx_keep_alloc
        mov     x23, x0
        str     x22, [x23, #EN_hash]
        str     x21, [x23, #EN_len]
        str     xzr, [x23, #EN_user]
        add     x0, x23, #EN_key
        mov     x1, x20
        mov     x2, x21
        bl      memcpy
        ldr     x9, [x19, #HS_cap]
        sub     x9, x9, #1
        and     x10, x22, x9
        ldr     x11, [x19, #HS_buckets]
        ldr     x12, [x11, x10, lsl #3]
        str     x12, [x23, #EN_next]
        str     x23, [x11, x10, lsl #3]
        ldr     x9, [x19, #HS_n]
        add     x9, x9, #1
        str     x9, [x19, #HS_n]
        mov     x0, x23
        mov     x1, #1
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_hs_grow(x0 set): twice the buckets, every entry moved over
fn qx_hs_grow
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #HS_cap]
        lsl     x21, x20, #1
        lsl     x0, x21, #3
        bl      qx_keep_alloc
        mov     x22, x0
        mov     w1, #0
        lsl     x2, x21, #3
        bl      memset
        ldr     x23, [x19, #HS_buckets]
        sub     x12, x21, #1
        mov     x24, #0
1:      cmp     x24, x20
        b.hs    4f
        ldr     x9, [x23, x24, lsl #3]
2:      cbz     x9, 3f
        ldr     x10, [x9, #EN_next]
        ldr     x11, [x9, #EN_hash]
        and     x11, x11, x12
        ldr     x13, [x22, x11, lsl #3]
        str     x13, [x9, #EN_next]
        str     x9, [x22, x11, lsl #3]
        mov     x9, x10
        b       2b
3:      add     x24, x24, #1
        b       1b
4:      str     x22, [x19, #HS_buckets]
        str     x21, [x19, #HS_cap]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_keepval(x0 kept value (SN_*), x1 value): a copy that outlives the row, in a buffer of its
// own that the next copy reuses when it fits
fn qx_keepval
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        svcopy  x19, x20
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    9f
        ldr     x21, [x19, #SV_n]
        cbz     x21, 9f
        ldr     x9, [x19, #SN_cap]
        cmp     x21, x9
        b.ls    2f
        lsl     x22, x9, #1
        cmp     x22, x21
        csel    x22, x22, x21, hs
        cmp     x22, #32
        mov     x9, #32
        csel    x22, x22, x9, hs
        mov     x0, x22
        bl      qx_keep_alloc
        str     x0, [x19, #SN_buf]
        str     x22, [x19, #SN_cap]
2:      ldr     x0, [x19, #SN_buf]
        ldr     x1, [x20, #SV_i]
        mov     x2, x21
        bl      memcpy
        ldr     x9, [x19, #SN_buf]
        str     x9, [x19, #SV_i]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Groups
// ---------------------------------------------------------------------------------------------

// qx_group_new(x0 SELECT, x1 its GROUP BY values, or 0) -> x0 = a new group, every aggregate
// at its start
fn qx_group_new
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x19, #QX_stmt]
        ldr     x22, [x21, #ST_ngroup]
        lsl     x0, x22, #5
        ldr     x9, [x19, #QX_nsnap]
        mov     x10, #SN_SIZE
        madd    x0, x9, x10, x0
        ldr     x9, [x19, #QX_naggs]
        mov     x10, #AG_SIZE
        madd    x0, x9, x10, x0
        add     x0, x0, #GR_SIZE
        mov     x23, x0
        bl      qx_keep_alloc
        mov     x24, x0
        mov     w1, #0
        mov     x2, x23
        bl      memset
        add     x9, x24, #GR_SIZE
        str     x9, [x24, #GR_keys]
        add     x9, x9, x22, lsl #5
        str     x9, [x24, #GR_snap]
        ldr     x10, [x19, #QX_nsnap]
        mov     x11, #SN_SIZE
        madd    x9, x10, x11, x9
        str     x9, [x24, #GR_aggs]
        cbz     x20, 9f
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    9f
        ldr     x9, [x24, #GR_keys]
        add     x0, x9, x23, lsl #5
        add     x1, x20, x23, lsl #5
        svcopy  x0, x1
        bl      qx_own
        add     x23, x23, #1
        b       1b
9:      mov     x0, x24
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_agg_row(x0 SELECT): the row in ex_row into its group's aggregates
fn qx_agg_row
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x21, [x20, #ST_ngroup]
        mov     x23, #0                 // the group is new
        cbnz    x21, 2f
        ldr     x22, [x19, #QX_single]
        cbnz    x22, 5f
        mov     x0, x19
        mov     x1, #0
        bl      qx_group_new
        mov     x22, x0
        str     x22, [x19, #QX_single]
        mov     x23, #1
        b       5f
2:      lsl     x0, x21, #5
        bl      arena_alloc
        mov     x24, x0                 // the row's GROUP BY values
        mov     x25, #0
3:      cmp     x25, x21
        b.hs    4f
        ldr     x9, [x20, #ST_group]
        ldr     x0, [x9, x25, lsl #3]
        add     x1, x24, x25, lsl #5
        bl      ex_eval
        add     x25, x25, #1
        b       3b
4:      mov     x0, x24
        mov     x1, x21
        ldr     x2, [x19, #QX_gcoll]
        bl      qx_encode
        mov     x25, x0
        mov     x26, x1
        ldr     x0, [x19, #QX_groups]
        cbnz    x0, 41f
        bl      qx_hs_new
        str     x0, [x19, #QX_groups]
41:     mov     x1, x25
        mov     x2, x26
        bl      qx_hs_add
        mov     x25, x0
        cbz     x1, 42f
        mov     x0, x19
        mov     x1, x24
        bl      qx_group_new
        mov     x22, x0
        str     x22, [x25, #EN_user]
        ldr     x0, [x19, #QX_glist]
        ldr     x1, [x19, #QX_gn]
        ldr     x2, [x19, #QX_gcap]
        bl      qx_grow
        str     x0, [x19, #QX_glist]
        str     x1, [x19, #QX_gcap]
        ldr     x9, [x19, #QX_gn]
        str     x22, [x0, x9, lsl #3]
        add     x9, x9, #1
        str     x9, [x19, #QX_gn]
        mov     x23, #1
        b       5f
42:     ldr     x22, [x25, #EN_user]
5:      mov     x0, x19
        mov     x1, x22
        bl      qx_agg_step
        ldr     x9, [x19, #QX_mm]       // whose row the bare columns read
        tbnz    x9, #63, 6f
        cbz     x0, 9f
        b       7f
6:      cbz     x23, 9f
7:      mov     x0, x19
        mov     x1, x22
        bl      qx_snapshot
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_snapshot(x0 SELECT, x1 group): the bare columns of the row in ex_row, kept for the group
fn qx_snapshot
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x9, #1
        str     x9, [x20, #GR_hassnap]
        mov     x21, #0
1:      ldr     x9, [x19, #QX_nsnap]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x19, #QX_snap]
        ldr     x10, [x9, x21, lsl #3]
        la      x11, ex_row
        add     x1, x11, x10, lsl #5
        ldr     x9, [x20, #GR_snap]
        mov     x10, #SN_SIZE
        madd    x0, x21, x10, x9
        bl      qx_keepval
        add     x21, x21, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_agg_step(x0 SELECT, x1 group) -> x0 = 1 if the designated min() or max() took this row's
// value (or saw its first NULL)
fn qx_agg_step
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        sub     sp, sp, #64             // the argument, the separator
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
        mov     x22, #0
1:      ldr     x9, [x19, #QX_naggs]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x19, #QX_aggs]
        ldr     x23, [x9, x21, lsl #3]
        ldr     x9, [x19, #QX_akind]
        ldr     x24, [x9, x21, lsl #3]
        ldr     x9, [x20, #GR_aggs]
        mov     x10, #AG_SIZE
        madd    x25, x21, x10, x9
        cmp     x24, #AGK_COUNTSTAR
        b.ne    2f
        ldr     x9, [x25, #AG_cnt]
        add     x9, x9, #1
        str     x9, [x25, #AG_cnt]
        b       8f
2:      ldr     x9, [x23, #EX_b]
        ldr     x0, [x9]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [x23, #EX_d]        // DISTINCT: a value seen before does not count again
        cbz     x9, 3f
        ldr     x9, [sp, #SV_type]
        cbz     x9, 8f
        mov     x0, sp
        mov     x1, #1
        ldr     x9, [x19, #QX_acoll]
        add     x2, x9, x21, lsl #3
        bl      qx_encode
        mov     x26, x0
        mov     x27, x1
        ldr     x0, [x25, #AG_dset]
        cbnz    x0, 21f
        bl      qx_hs_new
        str     x0, [x25, #AG_dset]
21:     mov     x1, x26
        mov     x2, x27
        bl      qx_hs_add
        cbz     x1, 8f
3:      cmp     x24, #AGK_COUNT
        b.ne    4f
        ldr     x9, [sp, #SV_type]
        cbz     x9, 8f
        ldr     x9, [x25, #AG_cnt]
        add     x9, x9, #1
        str     x9, [x25, #AG_cnt]
        b       8f
4:      cmp     x24, #AGK_MIN
        b.lo    41f
        cmp     x24, #AGK_MAX
        b.hi    5f
        mov     x0, x25
        mov     x1, sp
        ldr     x9, [x19, #QX_acoll]
        ldr     x2, [x9, x21, lsl #3]
        cmp     x24, #AGK_MAX
        cset    x3, eq
        bl      qx_minmax_step
        ldr     x9, [x19, #QX_mm]
        cmp     x9, x21
        b.ne    8f
        mov     x22, x0
        b       8f
41:     mov     x0, x25                 // sum, total, avg
        mov     x1, sp
        bl      qx_sum_step
        b       8f
5:      mov     x2, #0                  // group_concat
        ldr     x9, [x23, #EX_c]
        cmp     x9, #2
        b.lo    51f
        ldr     x9, [x23, #EX_b]
        ldr     x0, [x9, #8]
        add     x1, sp, #32
        bl      ex_eval
        add     x2, sp, #32
51:     mov     x0, x25
        mov     x1, sp
        bl      qx_gconcat_step
8:      add     x21, x21, #1
        b       1b
9:      mov     x0, x22
        add     sp, sp, #64
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_kbn_step(x0 state, d0 r): kahanBabuskaNeumaierStep
leaf qx_kbn_step
        ldr     d1, [x0, #AG_rsum]
        fadd    d2, d1, d0
        fabs    d3, d1
        fabs    d4, d0
        fcmp    d3, d4
        b.le    1f
        fsub    d5, d1, d2
        fadd    d5, d5, d0
        b       2f
1:      fsub    d5, d0, d2
        fadd    d5, d5, d1
2:      ldr     d6, [x0, #AG_rerr]
        fadd    d6, d6, d5
        str     d6, [x0, #AG_rerr]
        str     d2, [x0, #AG_rsum]
        ret

// qx_kbn_init(x0 state, x1 integer): kahanBabuskaNeumaierInit
leaf qx_kbn_init
        mov     x9, #0x10000000000000   // 2^52: beyond it a double loses the low bits
        cmp     x1, x9
        b.ge    1f
        neg     x10, x9
        cmp     x1, x10
        b.le    1f
        scvtf   d0, x1
        str     d0, [x0, #AG_rsum]
        str     xzr, [x0, #AG_rerr]
        ret
1:      mov     x10, #16384
        sdiv    x11, x1, x10
        msub    x12, x11, x10, x1
        sub     x13, x1, x12
        scvtf   d0, x13
        str     d0, [x0, #AG_rsum]
        scvtf   d1, x12
        str     d1, [x0, #AG_rerr]
        ret

// qx_kbn_int(x0 state, x1 integer): kahanBabuskaNeumaierStepInt64
fn qx_kbn_int
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x9, #0x10000000000000
        cmp     x20, x9
        b.ge    1f
        neg     x10, x9
        cmp     x20, x10
        b.le    1f
        scvtf   d0, x20
        bl      qx_kbn_step
        b       9f
1:      mov     x10, #16384
        sdiv    x11, x20, x10
        msub    x20, x11, x10, x20      // the small part
        sub     x13, x1, x20
        scvtf   d0, x13
        bl      qx_kbn_step
        scvtf   d0, x20
        mov     x0, x19
        bl      qx_kbn_step
9:      restore x19, x20
        ret_fn

// qx_sum_step(x0 state, x1 value): sumStep, for sum(), total() and avg()
fn qx_sum_step
        save    x19, x20
        sub     sp, sp, #32
        mov     x19, x0
        svcopy  sp, x1
        ldr     x9, [sp, #SV_type]      // sqlite3_value_numeric_type
        cmp     x9, #SV_TEXT
        b.ne    1f
        mov     x0, sp
        mov     x1, #1
        bl      sv_numeric
1:      ldr     x9, [sp, #SV_type]
        cbz     x9, 9f
        ldr     x10, [x19, #AG_cnt]
        add     x10, x10, #1
        str     x10, [x19, #AG_cnt]
        ldr     x10, [x19, #AG_flags]
        tbnz    x10, #0, 5f             // approximate already
        cmp     x9, #SV_INT
        b.eq    3f
        orr     x10, x10, #AGF_APPROX   // the first value that is not an INTEGER
        str     x10, [x19, #AG_flags]
        mov     x0, x19
        ldr     x1, [x19, #AG_isum]
        bl      qx_kbn_init
        mov     x0, sp
        bl      fx_realval
        mov     x0, x19
        bl      qx_kbn_step
        b       9f
3:      ldr     x11, [x19, #AG_isum]
        ldr     x12, [sp, #SV_i]
        adds    x13, x11, x12
        b.vs    4f
        str     x13, [x19, #AG_isum]
        b       9f
4:      orr     x10, x10, #(AGF_APPROX | AGF_OVRFL)
        str     x10, [x19, #AG_flags]
        mov     x0, x19
        mov     x1, x11
        bl      qx_kbn_init
        mov     x0, x19
        ldr     x1, [sp, #SV_i]
        bl      qx_kbn_int
        b       9f
5:      cmp     x9, #SV_INT
        b.ne    6f
        mov     x0, x19
        ldr     x1, [sp, #SV_i]
        bl      qx_kbn_int
        b       9f
6:      bic     x10, x10, #AGF_OVRFL
        str     x10, [x19, #AG_flags]
        mov     x0, sp
        bl      fx_realval
        mov     x0, x19
        bl      qx_kbn_step
9:      add     sp, sp, #32
        restore x19, x20
        ret_fn

// qx_minmax_step(x0 state, x1 value, x2 collation, x3 1 for max) -> x0 = 1 if the row counts as
// the one the value came from: a better value, or a NULL while there is nothing yet (minmaxStep)
fn qx_minmax_step
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ldr     x9, [x20, #SV_type]
        ldr     x10, [x19, #AG_flags]
        cbnz    x9, 2f
        tst     x10, #AGF_HAS
        cset    x0, eq
        b       9f
2:      tst     x10, #AGF_HAS
        b.eq    4f
        add     x0, x19, #AG_val
        mov     x1, x20
        mov     x2, x21
        bl      sv_cmp_coll
        cbz     x22, 3f
        tbnz    x0, #63, 4f             // max: the best so far is smaller
        mov     x0, #0
        b       9f
3:      cmp     x0, #0                  // min: the best so far is larger
        b.gt    4f
        mov     x0, #0
        b       9f
4:      add     x0, x19, #AG_val
        mov     x1, x20
        bl      qx_keepval
        ldr     x10, [x19, #AG_flags]
        orr     x10, x10, #AGF_HAS
        str     x10, [x19, #AG_flags]
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_gc_append(x0 state, x1 bytes, x2 count): onto group_concat's text
fn qx_gc_append
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #(AG_val + SV_n)]
        add     x23, x22, x21
        ldr     x9, [x19, #(AG_val + SN_cap)]
        ldr     x10, [x19, #(AG_val + SN_buf)]
        cbz     x10, 0f
        cmp     x23, x9
        b.ls    1f
0:        lsl     x24, x9, #1             // a bigger buffer
        cmp     x24, x23
        csel    x24, x24, x23, hs
        cmp     x24, #64
        mov     x9, #64
        csel    x24, x24, x9, hs
        mov     x0, x24
        bl      qx_keep_alloc
        ldr     x1, [x19, #(AG_val + SN_buf)]
        str     x0, [x19, #(AG_val + SN_buf)]
        str     x24, [x19, #(AG_val + SN_cap)]
        mov     x2, x22
        cbz     x1, 1f
        bl      memcpy
1:      ldr     x0, [x19, #(AG_val + SN_buf)]
        add     x0, x0, x22
        mov     x1, x20
        mov     x2, x21
        bl      memcpy
        ldr     x9, [x19, #(AG_val + SN_buf)]
        str     x9, [x19, #(AG_val + SV_i)]
        str     x23, [x19, #(AG_val + SV_n)]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_gconcat_step(x0 state, x1 value, x2 separator or 0): groupConcatStep
fn qx_gconcat_step
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #32
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x20, #SV_type]
        cbz     x9, 9f
        ldr     x10, [x19, #AG_flags]
        tst     x10, #AGF_HAS
        b.ne    1f
        orr     x10, x10, #AGF_HAS      // the first value: TEXT, empty so far
        str     x10, [x19, #AG_flags]
        mov     x9, #SV_TEXT
        str     x9, [x19, #(AG_val + SV_type)]
        str     xzr, [x19, #(AG_val + SV_n)]
        mov     x0, x19
        mov     x1, x19
        mov     x2, #0
        bl      qx_gc_append
        b       3f
1:      cbnz    x21, 2f
        mov     x0, x19
        lit     x1, x2, ","
        bl      qx_gc_append
        b       3f
2:      ldr     x9, [x21, #SV_type]
        cbz     x9, 3f
        mov     x0, x21
        bl      sv_textify
        mov     x0, x19
        ldp     x1, x2, [x21, #SV_i]
        bl      qx_gc_append
3:      svcopy  sp, x20
        mov     x0, sp
        bl      sv_textify
        mov     x0, x19
        ldp     x1, x2, [sp, #SV_i]
        bl      qx_gc_append
9:      add     sp, sp, #32
        restore x21, x22
        restore x19, x20
        ret_fn

// qx_sum_real(x0 state) -> d0 = the sum as a REAL, the error term added when it is finite
fn qx_sum_real
        ldr     x9, [x0, #AG_flags]
        tbnz    x9, #0, 1f
        ldr     x10, [x0, #AG_isum]
        scvtf   d0, x10
        ret_fn
1:      ldr     d0, [x0, #AG_rsum]
        ldr     x10, [x0, #AG_rerr]
        ubfx    x11, x10, #52, #11
        cmp     x11, #0x7ff             // inf or NaN: sqlite3IsOverflow
        b.eq    9f
        fmov    d1, x10
        fadd    d0, d0, d1
9:      ret_fn

// qx_agg_final(x0 SELECT, x1 aggregate, x2 state, x3 out): the aggregate's result
fn qx_agg_final
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ldr     x9, [x19, #QX_akind]
        ldr     x9, [x9, x20, lsl #3]
        cmp     x9, #AGK_COUNT
        b.hi    1f
        mov     x0, x22
        ldr     x1, [x21, #AG_cnt]
        bl      fx_int
        b       9f
1:      cmp     x9, #AGK_SUM
        b.ne    3f
        ldr     x10, [x21, #AG_cnt]
        cbz     x10, 8f
        ldr     x10, [x21, #AG_flags]
        tbnz    x10, #0, 2f
        mov     x0, x22
        ldr     x1, [x21, #AG_isum]
        bl      fx_int
        b       9f
2:      tbnz    x10, #1, .Laf_overflow
        mov     x0, x21
        bl      qx_sum_real
        mov     x0, x22
        bl      fx_real
        b       9f
3:      cmp     x9, #AGK_TOTAL
        b.ne    4f
        mov     x0, x21
        bl      qx_sum_real
        mov     x0, x22
        bl      fx_real
        b       9f
4:      cmp     x9, #AGK_AVG
        b.ne    5f
        ldr     x10, [x21, #AG_cnt]
        cbz     x10, 8f
        mov     x0, x21
        bl      qx_sum_real
        ldr     x10, [x21, #AG_cnt]
        scvtf   d1, x10
        fdiv    d0, d0, d1
        mov     x0, x22
        bl      fx_real
        b       9f
5:      ldr     x10, [x21, #AG_flags]   // min, max, group_concat: the value, if there is one
        tst     x10, #AGF_HAS
        b.eq    8f
        add     x9, x21, #AG_val
        svcopy  x22, x9
        b       9f
8:      mov     x0, x22
        bl      fx_null
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Laf_overflow:
        lit     x0, x1, "integer overflow"
        bl      qx_fail

// qx_group_load(x0 SELECT, x1 group): the group's bare columns and aggregate results into
// ex_row, for the result columns, HAVING and ORDER BY
fn qx_group_load
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
1:      ldr     x9, [x19, #QX_nsnap]
        cmp     x21, x9
        b.hs    3f
        ldr     x9, [x19, #QX_snap]
        ldr     x10, [x9, x21, lsl #3]
        la      x11, ex_row
        add     x0, x11, x10, lsl #5
        ldr     x9, [x20, #GR_hassnap]
        cbz     x9, 2f
        ldr     x9, [x20, #GR_snap]
        mov     x10, #SN_SIZE
        madd    x1, x21, x10, x9
        svcopy  x0, x1
        b       21f
2:      svnull  x0                      // no row at all: NULL
21:     add     x21, x21, #1
        b       1b
3:      mov     x21, #0
4:      ldr     x9, [x19, #QX_naggs]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x19, #QX_aggs]
        ldr     x9, [x9, x21, lsl #3]
        ldr     x9, [x9, #EX_e]
        la      x10, ex_row
        add     x3, x10, x9, lsl #5
        ldr     x9, [x20, #GR_aggs]
        mov     x10, #AG_SIZE
        madd    x2, x21, x10, x9
        mov     x0, x19
        mov     x1, x21
        bl      qx_agg_final
        add     x21, x21, #1
        b       4b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qx_groupcmp(x0 SELECT, x1 group a, x2 group b) -> x0 < 0, 0 or > 0 by the GROUP BY values.
// When ORDER BY has as many terms, each GROUP BY term sorts in its direction, as select.c sets
// the GROUP BY's sort flags from the ORDER BY's.
fn qx_groupcmp
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x1, #GR_keys]
        ldr     x21, [x2, #GR_keys]
        ldr     x24, [x19, #QX_stmt]
        ldr     x22, [x24, #ST_ngroup]
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    8f
        add     x0, x20, x23, lsl #5
        add     x1, x21, x23, lsl #5
        ldr     x9, [x19, #QX_gcoll]
        ldr     x2, [x9, x23, lsl #3]
        bl      sv_cmp_coll
        ldr     x9, [x24, #ST_norder]
        cmp     x9, x22
        b.ne    2f
        ldr     x9, [x24, #ST_order]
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

// qx_groups_out(x0 SELECT): each group, in GROUP BY order, through HAVING to the result
// columns. Without GROUP BY there is one group, rows or not.
fn qx_groups_out
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #QX_stmt]
        ldr     x9, [x20, #ST_ngroup]
        cbnz    x9, 2f
        ldr     x21, [x19, #QX_single]
        cbnz    x21, 1f
        mov     x0, x19
        mov     x1, #0
        bl      qx_group_new
        str     x0, [x19, #QX_single]
1:      add     x21, x19, #QX_single    // a list of one
        mov     x22, #1
        b       3f
2:      ldr     x0, [x19, #QX_glist]
        ldr     x1, [x19, #QX_gn]
        la      x2, qx_groupcmp
        mov     x3, x19
        bl      qx_msort
        mov     x21, x0
        ldr     x22, [x19, #QX_gn]
3:      mov     x23, #0
4:      cmp     x23, x22
        b.hs    9f
        ldr     x9, [x19, #QX_stop]
        cbnz    x9, 9f
        bl      arena_top
        mov     x24, x0
        mov     x0, x19
        ldr     x1, [x21, x23, lsl #3]
        bl      qx_group_load
        ldr     x0, [x20, #ST_having]
        cbz     x0, 5f
        bl      ex_true
        cbz     x0, 6f
5:      mov     x0, x19
        bl      qx_out_row
6:      mov     x0, x24
        bl      qx_rewind
        add     x23, x23, #1
        b       4b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
