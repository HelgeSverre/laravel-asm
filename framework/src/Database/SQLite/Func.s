// framework/src/Database/SQLite/Func.s
//
// Expressions past the first subset, and the scalar functions (func.c, lang_corefunc.html):
//
//   arithmetic  + - * / % on INTEGERs stays INTEGER until it would overflow, then it is REAL;
//               / and % by zero are NULL; TEXT counts by its numeric prefix ('12abc' is 12)
//   ||          both sides as text; NULL if either is NULL
//   & | << >> ~ on the integer values; a negative shift shifts the other way
//   CASE        [x] WHEN ... THEN ... [ELSE ...] END, a WHEN against x compared as = compares
//   CAST        to a type's affinity, by sqlite3VdbeMemCast's rules
//   COLLATE     BINARY, NOCASE or RTRIM, for the comparison or the ORDER BY term it is in
//
// A function is looked up by name and number of arguments when the statement is parsed, as
// sqlite3FindFunction does; the arguments are evaluated before the call, apart from those of
// coalesce(), ifnull() and iif(), which evaluate what they need. Date and time functions are in
// DateTime.s, aggregates in Query.s.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

// A function: name, its length, fewest and most arguments (-1: any), flags, implementation
        .set FN_name, 0
        .set FN_nlen, 8
        .set FN_min, 16
        .set FN_max, 24
        .set FN_flags, 32
        .set FN_fn, 40
        .set FN_SIZE, 48
        .set FX_AGG, 1                  // an aggregate (Query.s)
        .set FX_LAZY, 2                 // fn(x0 node, x1 out) evaluates its own arguments
        .set FX_STAR, 4                 // count(*) and count()

        .macro  fdef name, min, max, flags, impl
        .pushsection .rodata.fnames, "a"
.Lfn\@: .ascii  "\name"
.Lfne\@:
        .popsection
        .quad   .Lfn\@, .Lfne\@ - .Lfn\@, \min, \max, \flags, \impl
        .endm

        .section .rodata
        .balign 8
fx_table:
        fdef    "lower", 1, 1, 0, fn_lower
        fdef    "upper", 1, 1, 0, fn_upper
        fdef    "length", 1, 1, 0, fn_length
        fdef    "octet_length", 1, 1, 0, fn_octet_length
        fdef    "abs", 1, 1, 0, fn_abs
        fdef    "sign", 1, 1, 0, fn_sign
        fdef    "coalesce", 2, -1, FX_LAZY, fn_coalesce
        fdef    "ifnull", 2, 2, FX_LAZY, fn_coalesce
        fdef    "nullif", 2, 2, 0, fn_nullif
        fdef    "iif", 3, 3, FX_LAZY, fn_iif
        fdef    "substr", 2, 3, 0, fn_substr
        fdef    "substring", 2, 3, 0, fn_substr
        fdef    "trim", 1, 2, 0, fn_trim
        fdef    "ltrim", 1, 2, 0, fn_ltrim
        fdef    "rtrim", 1, 2, 0, fn_rtrim
        fdef    "replace", 3, 3, 0, fn_replace
        fdef    "instr", 2, 2, 0, fn_instr
        fdef    "round", 1, 2, 0, fn_round
        fdef    "typeof", 1, 1, 0, fn_typeof
        fdef    "hex", 1, 1, 0, fn_hex
        fdef    "quote", 1, 1, 0, fn_quote
        fdef    "concat", 1, -1, 0, fn_concat
        fdef    "concat_ws", 2, -1, 0, fn_concat_ws
        fdef    "char", 0, -1, 0, fn_char
        fdef    "unicode", 1, 1, 0, fn_unicode
        fdef    "random", 0, 0, 0, fn_random
        fdef    "last_insert_rowid", 0, 0, 0, fn_last_insert_rowid
        fdef    "changes", 0, 0, 0, fn_changes
        fdef    "total_changes", 0, 0, 0, fn_total_changes
        fdef    "date", 0, -1, 0, fn_date
        fdef    "time", 0, -1, 0, fn_time
        fdef    "datetime", 0, -1, 0, fn_datetime
        fdef    "julianday", 0, -1, 0, fn_julianday
        fdef    "unixepoch", 0, -1, 0, fn_unixepoch
        fdef    "strftime", 1, -1, 0, fn_strftime
        fdef    "min", 2, -1, 0, fn_min
        fdef    "max", 2, -1, 0, fn_max
        // aggregates: Query.s keeps their state, by the function's position in this table
        .global fx_agg_count, fx_agg_sum, fx_agg_total, fx_agg_avg, fx_agg_min, fx_agg_max
        .global fx_agg_gconcat
fx_agg_count:   fdef    "count", 0, 1, FX_AGG | FX_STAR, 0
fx_agg_sum:     fdef    "sum", 1, 1, FX_AGG, 0
fx_agg_total:   fdef    "total", 1, 1, FX_AGG, 0
fx_agg_avg:     fdef    "avg", 1, 1, FX_AGG, 0
fx_agg_min:     fdef    "min", 1, 1, FX_AGG, 0
fx_agg_max:     fdef    "max", 1, 1, FX_AGG, 0
fx_agg_gconcat: fdef    "group_concat", 1, 2, FX_AGG, 0
                fdef    "string_agg", 2, 2, FX_AGG, 0
fx_table_end:

s_null:         .ascii  "null"
s_integer:      .ascii  "integer"
s_real:         .ascii  "real"
s_text:         .ascii  "text"
s_blob:         .ascii  "blob"
s_hexdig:       .ascii  "0123456789ABCDEF"

        .bss
        .balign 8
        .global ex_changes, ex_total_changes
ex_changes:     .skip 8                 // rows the last INSERT, UPDATE or DELETE changed
ex_total_changes: .skip 8

        .text

// ---------------------------------------------------------------------------------------------
// Looking functions up
// ---------------------------------------------------------------------------------------------

// fx_lookup(x0 name, x1 len, x2 arguments, x3 count (-1 for name(*)), x4 1 for DISTINCT) ->
// x0 = the call's node. "no such function: x" when no function has the name, "wrong number of
// arguments to function x()" when none with the name takes that many.
fn fx_lookup
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x25, #0                 // a function had the name
        la      x24, fx_table
1:      la      x9, fx_table_end
        cmp     x24, x9
        b.hs    .Lfl_none
        ldp     x0, x1, [x24, #FN_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbz     x0, 4f
        mov     x25, #1
        ldr     x9, [x24, #FN_flags]
        tbnz    x22, #63, 3f            // (*): count only
        ldr     x10, [x24, #FN_min]
        cmp     x22, x10
        b.lt    4f
        ldr     x10, [x24, #FN_max]
        tbnz    x10, #63, 5f
        cmp     x22, x10
        b.gt    4f
        b       5f
3:      tst     x9, #FX_STAR
        b.ne    5f
4:      add     x24, x24, #FN_SIZE
        b       1b
5:      ldr     x9, [x24, #FN_flags]
        tst     x9, #FX_AGG
        b.eq    7f
        tst     x9, #FX_STAR            // count(*) and count(): EK_COUNT
        b.eq    6f
        cmp     x22, #0
        b.gt    6f
        bl      px_count_note           // Grammar.s
        mov     x0, #EK_COUNT
        bl      px_node
        b       9f
6:      cbz     x23, 61f
        cmp     x22, #1
        b.ne    .Lfl_distinct
61:     bl      px_cplx_note
        mov     x0, #EK_AGG
        mov     x1, x24
        mov     x2, x21
        bl      px_node2
        stp     x22, x23, [x0, #EX_c]
        b       9f
7:      mov     x0, #EK_FUNC
        mov     x1, x24
        mov     x2, x21
        bl      px_node2
        str     x22, [x0, #EX_c]
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfl_none:
        cbnz    x25, .Lfl_count
        lit     x0, x1, "no such function: "
        mov     x2, x19
        mov     x3, x20
        bl      px_fail_name
.Lfl_count:
        lit     x0, x1, "wrong number of arguments to function "
        mov     x2, x19
        mov     x3, x20
        lit     x4, x5, "()"
        bl      ex_fail3
.Lfl_distinct:
        lit     x0, x1, "DISTINCT aggregates must have exactly one argument"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// fx_name(x0 node) -> x0, x1 = the name of the function an EK_FUNC or EK_AGG node calls
fn fx_name
        ldr     x9, [x0, #EX_a]
        ldp     x0, x1, [x9, #FN_name]
        ret_fn

// ---------------------------------------------------------------------------------------------
// Resolving names inside the new kinds of node (rs_expr hands them here)
// ---------------------------------------------------------------------------------------------

// fx_resolve(x0 node)
fn fx_resolve
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_ARITH
        b.eq    .Lfr_two
        cmp     x9, #EK_CONCAT
        b.eq    .Lfr_two
        cmp     x9, #EK_BITOP
        b.eq    .Lfr_two
        cmp     x9, #EK_BITNOT
        b.eq    .Lfr_one
        cmp     x9, #EK_CAST
        b.eq    .Lfr_one
        cmp     x9, #EK_COLLATE
        b.eq    .Lfr_one
        cmp     x9, #EK_CASE
        b.eq    .Lfr_case
        cmp     x9, #EK_FUNC
        b.eq    .Lfr_args
        cmp     x9, #EK_AGG
        b.eq    .Lfr_agg
        mov     x0, x19                 // subqueries: Query.s
        bl      qx_resolve_node
        b       9f
.Lfr_two:
        ldr     x0, [x19, #EX_a]
        bl      rs_expr
        ldr     x0, [x19, #EX_b]
        bl      rs_expr
        b       9f
.Lfr_one:
        ldr     x0, [x19, #EX_a]
        bl      rs_expr
        b       9f
.Lfr_case:
        ldr     x0, [x19, #EX_a]
        cbz     x0, 1f
        bl      rs_expr
1:      mov     x20, #0
2:      ldr     x9, [x19, #EX_c]
        cmp     x20, x9
        b.hs    3f
        ldr     x9, [x19, #EX_b]
        add     x21, x9, x20, lsl #4
        ldr     x0, [x21]
        bl      rs_expr
        ldr     x0, [x21, #8]
        bl      rs_expr
        add     x20, x20, #1
        b       2b
3:      ldr     x0, [x19, #EX_d]
        cbz     x0, 9f
        bl      rs_expr
        b       9f
.Lfr_agg:
        mov     x0, x19
        bl      qx_resolve_agg
        b       9f
.Lfr_args:
        mov     x20, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x20, x9
        b.hs    9f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x20, lsl #3]
        bl      rs_expr
        add     x20, x20, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rs_coll(x0 node) -> x0 = the collation an operand brings to a comparison: a COLLATE clause's,
// a column's own, or -1 for none; x1 = 1 if it was an explicit COLLATE
leaf rs_coll
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_COLLATE
        b.ne    1f
        ldr     x0, [x0, #EX_b]
        mov     x1, #1
        ret
1:      cmp     x9, #EK_COL
        b.ne    2f
        ldr     x0, [x0, #EX_c]
        mov     x1, #0
        ret
2:      mov     x0, #-1
        mov     x1, #0
        ret

// rs_cmpcoll(x0 left, x1 right) -> x0 = the comparison's collation (sqlite3BinaryCompareCollSeq):
// an explicit COLLATE on the left, then on the right, then the left column's, then the right's
fn rs_cmpcoll
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        bl      rs_coll
        mov     x19, x0
        mov     x21, x1
        mov     x0, x20
        bl      rs_coll
        cbnz    x21, 1f                 // explicit on the left
        cbnz    x1, 2f                  // explicit on the right
        tbz     x19, #63, 1f
        tbz     x0, #63, 2f
        mov     x0, #COLL_BINARY
        b       9f
1:      mov     x0, x19
2:      cmp     x0, #COLL_OTHER
        b.ne    9f
        lit     x0, x1, "this driver compares with the BINARY, NOCASE and RTRIM collations only, and a column of "
        la      x9, rs_tb
        ldr     x9, [x9]
        mov     x2, #0
        mov     x3, #0
        cbz     x9, 3f
        ldp     x2, x3, [x9, #TB_name]
3:      lit     x4, x5, " has another"
        bl      ex_refuse3
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Comparing under a collation
// ---------------------------------------------------------------------------------------------

// sv_cmp_coll(x0 a, x1 b, x2 collation) -> x0 = -1, 0 or 1: sv_cmp, with two TEXTs compared by
// the collation
fn sv_cmp_coll
        cbz     x2, 8f
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    8f
        ldr     x9, [x1, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    8f
        mov     x9, x2
        ldp     x2, x3, [x1, #SV_i]
        ldp     x0, x1, [x0, #SV_i]
        cmp     x9, #COLL_NOCASE
        b.eq    5f
1:      cbz     x1, 2f                  // RTRIM: trailing spaces do not count
        sub     x10, x1, #1
        ldrb    w11, [x0, x10]
        cmp     w11, #' '
        b.ne    2f
        mov     x1, x10
        b       1b
2:      cbz     x3, 3f
        sub     x10, x3, #1
        ldrb    w11, [x2, x10]
        cmp     w11, #' '
        b.ne    3f
        mov     x3, x10
        b       2b
3:      bl      sv_memcmp
        ret_fn
5:      cmp     x1, x3                  // NOCASE: ASCII letters folded, then the shorter first
        csel    x9, x1, x3, ls
        mov     x10, #0
6:      cmp     x10, x9
        b.hs    7f
        ldrb    w11, [x0, x10]
        ldrb    w12, [x2, x10]
        sub     w13, w11, #'A'
        cmp     w13, #25
        b.hi    61f
        orr     w11, w11, #0x20
61:     sub     w13, w12, #'A'
        cmp     w13, #25
        b.hi    62f
        orr     w12, w12, #0x20
62:     cmp     w11, w12
        b.ne    71f
        add     x10, x10, #1
        b       6b
7:      cmp     x1, x3
71:     cset    x0, hi
        csinv   x0, x0, xzr, hs
        ret_fn
8:      bl      sv_cmp
        ret_fn

// ---------------------------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------------------------

// fx_atoi(x0 p, x1 n) -> x0: sqlite3Atoi64: spaces, a sign, digits, and nothing after them
// counts; past the range of an INTEGER it is the largest or the smallest
fn fx_atoi
        add     x1, x0, x1              // end
1:      cmp     x0, x1
        b.hs    8f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.eq    2f
        sub     w10, w9, #9
        cmp     w10, #4
        b.hi    3f
2:      add     x0, x0, #1
        b       1b
3:      mov     x11, #0                 // negative
        cmp     w9, #'-'
        b.ne    4f
        mov     x11, #1
        add     x0, x0, #1
        b       5f
4:      cmp     w9, #'+'
        b.ne    5f
        add     x0, x0, #1
5:      mov     x12, #0                 // magnitude, as unsigned
        mov     x13, #10
        mov     x14, #0                 // overflowed
6:      cmp     x0, x1
        b.hs    7f
        ldrb    w9, [x0]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    7f
        umulh   x15, x12, x13
        cbnz    x15, 61f
        mul     x15, x12, x13
        adds    x15, x15, x9
        b.cs    61f
        mov     x12, x15
        b       62f
61:     mov     x14, #1
62:     add     x0, x0, #1
        b       6b
7:      mov     x9, #0x7fffffffffffffff
        cbnz    x14, 72f
        cbnz    x11, 71f
        cmp     x12, x9
        b.hi    72f
        mov     x0, x12
        ret_fn
71:     add     x10, x9, #1             // 2^63
        cmp     x12, x10
        b.hi    73f
        neg     x0, x12
        ret_fn
72:     cbnz    x11, 73f
        mov     x0, x9
        ret_fn
73:     mov     x0, #0x8000000000000000
        ret_fn
8:      mov     x0, #0
        ret_fn

// fx_intval(x0 value) -> x0: sqlite3VdbeIntValue: a REAL truncated and clamped, TEXT and BLOB
// by their integer prefix, NULL 0
fn fx_intval
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x0, [x0, #SV_i]
        ret_fn
1:      cmp     x9, #SV_REAL
        b.ne    2f
        ldr     d0, [x0, #SV_i]
        fcvtzs  x0, d0                  // saturates, as doubleToInt64 clamps
        ret_fn
2:      cmp     x9, #SV_TEXT
        b.lo    3f
        ldp     x0, x1, [x0, #SV_i]
        bl      fx_atoi
        ret_fn
3:      mov     x0, #0
        ret_fn

// fx_realval(x0 value) -> d0: sqlite3VdbeRealValue: TEXT and BLOB by their numeric prefix
fn fx_realval
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_REAL
        b.ne    1f
        ldr     d0, [x0, #SV_i]
        ret_fn
1:      cmp     x9, #SV_INT
        b.ne    2f
        ldr     x10, [x0, #SV_i]
        scvtf   d0, x10
        ret_fn
2:      cmp     x9, #SV_TEXT
        b.lo    3f
        ldp     x0, x1, [x0, #SV_i]
        mov     x2, #0
        bl      sv_parse_num
        fmov    d0, x1
        cmp     x0, #SV_REAL
        b.eq    9f
        scvtf   d0, x1
9:      ret_fn
3:      movi    d0, #0
        ret_fn

// fx_num(x0 value): TEXT and BLOB become the number their prefix is (numericType); NULL stays
fn fx_num
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    9f
        mov     x1, #0
        bl      sv_numeric
9:      ret_fn

// fx_str(x0 value) -> x0, x1 = its text (numbers become text in place); x0 = 0 for NULL
fn fx_str
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cbz     x9, 8f
        bl      sv_textify
        ldp     x0, x1, [x19, #SV_i]
        cbnz    x0, 9f
        la      x0, s_null              // empty text with no pointer: any address will do
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// Results: fx_null(x0 out), fx_int(x0 out, x1 value), fx_real(x0 out, d0), fx_text(x0 out,
// x1 p, x2 n), fx_blob(x0 out, x1 p, x2 n)
leaf fx_null
        stp     xzr, xzr, [x0]
        stp     xzr, xzr, [x0, #16]
        ret

leaf fx_int
        mov     x9, #SV_INT
        stp     x9, x1, [x0]
        stp     xzr, xzr, [x0, #16]
        ret

leaf fx_real
        mov     x9, #SV_REAL
        str     x9, [x0]
        str     d0, [x0, #8]
        stp     xzr, xzr, [x0, #16]
        ret

leaf fx_text
        mov     x9, #SV_TEXT
        stp     x9, x1, [x0]
        stp     x2, xzr, [x0, #16]
        ret

leaf fx_blob
        mov     x9, #SV_BLOB
        stp     x9, x1, [x0]
        stp     x2, xzr, [x0, #16]
        ret

// ---------------------------------------------------------------------------------------------
// Evaluation (ex_eval hands every kind from 15 on here)
// ---------------------------------------------------------------------------------------------

// fx_eval(x0 node, x1 out)
fn fx_eval
        ldr     x9, [x0, #EX_op]
        cmp     x9, #EK_ARITH
        b.ne    1f
        bl      fx_arith
        ret_fn
1:      cmp     x9, #EK_FUNC
        b.ne    2f
        bl      fx_call
        ret_fn
2:      cmp     x9, #EK_CONCAT
        b.ne    3f
        bl      fx_concat
        ret_fn
3:      cmp     x9, #EK_CASE
        b.ne    4f
        bl      fx_case
        ret_fn
4:      cmp     x9, #EK_CAST
        b.ne    5f
        bl      fx_cast
        ret_fn
5:      cmp     x9, #EK_COLLATE
        b.ne    6f
        ldr     x0, [x0, #EX_a]
        bl      ex_eval
        ret_fn
6:      cmp     x9, #EK_BITOP
        b.ne    7f
        bl      fx_bitop
        ret_fn
7:      cmp     x9, #EK_BITNOT
        b.ne    8f
        bl      fx_bitnot
        ret_fn
8:      bl      qx_eval_node            // aggregates and subqueries: Query.s
        ret_fn

// fx_arith(x0 node, x1 out): OP_Add, OP_Subtract, OP_Multiply, OP_Divide, OP_Remainder
fn fx_arith
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #96             // the right operand; copies of both as they were
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        ldr     x21, [x19, #EX_c]
        ldr     x9, [x20, #SV_type]
        ldr     x10, [sp, #SV_type]
        cmp     x9, #SV_INT
        ccmp    x10, #SV_INT, #0, eq
        b.eq    .Lar_int
        cbz     x9, .Lar_null
        cbz     x10, .Lar_null
        add     x0, sp, #32
        svcopy  x0, x20
        add     x0, sp, #64
        svcopy  x0, sp
        mov     x0, x20
        bl      fx_num
        mov     x0, sp
        bl      fx_num
        ldr     x9, [x20, #SV_type]
        ldr     x10, [sp, #SV_type]
        cmp     x9, #SV_INT
        ccmp    x10, #SV_INT, #0, eq
        b.ne    .Lar_real
.Lar_int:
        ldr     x11, [x20, #SV_i]       // left
        ldr     x12, [sp, #SV_i]        // right
        cmp     x21, #AR_ADD
        b.ne    1f
        adds    x13, x11, x12
        b.vs    .Lar_real
        b       .Lar_iout
1:      cmp     x21, #AR_SUB
        b.ne    2f
        subs    x13, x11, x12
        b.vs    .Lar_real
        b       .Lar_iout
2:      cmp     x21, #AR_MUL
        b.ne    3f
        mul     x13, x11, x12
        smulh   x14, x11, x12
        cmp     x14, x13, asr #63
        b.ne    .Lar_real
        b       .Lar_iout
3:      cbz     x12, .Lar_null
        cmp     x21, #AR_DIV
        b.ne    4f
        cmn     x12, #1
        b.ne    31f
        mov     x9, #0x8000000000000000
        cmp     x11, x9
        b.eq    .Lar_real
31:     sdiv    x13, x11, x12
        b       .Lar_iout
4:      cmn     x12, #1
        b.ne    41f
        mov     x12, #1
41:     sdiv    x13, x11, x12
        msub    x13, x13, x12, x11
.Lar_iout:
        mov     x0, x20
        mov     x1, x13
        bl      fx_int
        b       .Lar_done
.Lar_real:
        cmp     x21, #AR_MOD
        b.eq    .Lar_rmod
        mov     x0, x20
        bl      fx_realval
        str     d0, [sp, #32]           // the originals are no longer needed
        mov     x0, sp
        bl      fx_realval
        ldr     d1, [sp, #32]           // d1 left, d0 right
        cmp     x21, #AR_ADD
        b.ne    1f
        fadd    d0, d1, d0
        b       5f
1:      cmp     x21, #AR_SUB
        b.ne    2f
        fsub    d0, d1, d0
        b       5f
2:      cmp     x21, #AR_MUL
        b.ne    3f
        fmul    d0, d1, d0
        b       5f
3:      fcmp    d0, #0.0
        b.eq    .Lar_null
        fdiv    d0, d1, d0
5:      fcmp    d0, d0
        b.vs    .Lar_null
        mov     x0, x20
        bl      fx_real
        b       .Lar_done
.Lar_rmod:      // integer values of the operands as they were, the remainder as a REAL
        ldr     x9, [x20, #SV_type]     // (an operand that was already a number has no copy)
        ldr     x10, [sp, #(32 + SV_type)]
        cmp     x10, #SV_TEXT
        b.lo    1f
        add     x0, sp, #32
        b       2f
1:      mov     x0, x20
2:      bl      fx_intval
        mov     x22, x0                 // left
        ldr     x10, [sp, #(64 + SV_type)]
        cmp     x10, #SV_TEXT
        b.lo    3f
        add     x0, sp, #64
        b       4f
3:      mov     x0, sp
4:      bl      fx_intval
        cbz     x0, .Lar_null
        cmn     x0, #1
        b.ne    5f
        mov     x0, #1
5:      sdiv    x9, x22, x0
        msub    x9, x9, x0, x22
        scvtf   d0, x9
        mov     x0, x20
        bl      fx_real
        b       .Lar_done
.Lar_null:
        mov     x0, x20
        bl      fx_null
.Lar_done:
        add     sp, sp, #96
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_concat(x0 node, x1 out): a || b
fn fx_concat
        save    x19, x20
        save    x21, x22
        save    x23, x24
        sub     sp, sp, #32
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        mov     x0, x20
        bl      fx_str
        cbz     x0, 8f
        mov     x21, x0
        mov     x22, x1
        mov     x0, sp
        bl      fx_str
        cbz     x0, 8f
        mov     x23, x0
        mov     x24, x1
        add     x0, x22, x24
        bl      arena_alloc
        mov     x19, x0
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        add     x0, x19, x22
        mov     x1, x23
        mov     x2, x24
        bl      memcpy
        mov     x0, x20
        mov     x1, x19
        add     x2, x22, x24
        bl      fx_text
        b       9f
8:      mov     x0, x20
        bl      fx_null
9:      add     sp, sp, #32
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_case(x0 node, x1 out)
fn fx_case
        save    x19, x20
        save    x21, x22
        save    x23, x24
        sub     sp, sp, #64             // the base; a WHEN
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        cbz     x0, 1f
        mov     x1, sp
        bl      ex_eval
1:      mov     x21, #0
2:      ldr     x9, [x19, #EX_c]
        cmp     x21, x9
        b.hs    .Lcs_else
        ldr     x9, [x19, #EX_b]
        add     x22, x9, x21, lsl #4
        ldr     x0, [x22]
        add     x1, sp, #32
        bl      ex_eval
        ldr     x9, [x19, #EX_a]
        cbz     x9, 4f
        ldr     x10, [sp, #SV_type]     // CASE x WHEN y: x = y, under their affinity
        cbz     x10, 5f
        ldr     x10, [sp, #(32 + SV_type)]
        cbz     x10, 5f
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x22]
        bl      rs_cmpaff
        mov     x23, x0
        ldr     x0, [x19, #EX_a]
        ldr     x1, [x22]
        bl      rs_cmpcoll
        mov     x3, x0
        mov     x2, x23
        mov     x0, sp
        add     x1, sp, #32
        bl      ex_compare
        cbz     x0, 6f
        b       5f
4:      add     x0, sp, #32             // CASE WHEN y: y is true
        bl      sv_truth
        cmp     x0, #1
        b.eq    6f
5:      add     x21, x21, #1
        b       2b
6:      ldr     x0, [x22, #8]
        mov     x1, x20
        bl      ex_eval
        b       9f
.Lcs_else:
        ldr     x0, [x19, #EX_d]
        cbz     x0, 7f
        mov     x1, x20
        bl      ex_eval
        b       9f
7:      mov     x0, x20
        bl      fx_null
9:      add     sp, sp, #64
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_cast(x0 node, x1 out)
fn fx_cast
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        bl      ex_eval
        mov     x0, x20
        ldr     x1, [x19, #EX_b]
        bl      sv_cast
        restore x19, x20
        ret_fn

// sv_cast(x0 value, x1 affinity): CAST(value AS a type of that affinity), in place
fn sv_cast
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #SV_type]
        cbz     x9, 9f
        cmp     x20, #AFF_TEXT
        b.ne    1f
        mov     x0, x19                 // TEXT: numbers as text, a BLOB's bytes as text
        bl      sv_textify
        b       9f
1:      cmp     x20, #AFF_BLOB
        b.hi    2f
        mov     x0, x19                 // BLOB (or none)
        bl      sv_textify
        mov     x9, #SV_BLOB
        str     x9, [x19, #SV_type]
        b       9f
2:      cmp     x20, #AFF_INTEGER
        b.ne    3f
        mov     x0, x19
        bl      fx_intval
        mov     x1, x0
        mov     x0, x19
        bl      fx_int
        b       9f
3:      cmp     x20, #AFF_REAL
        b.ne    4f
        mov     x0, x19
        bl      fx_realval
        mov     x0, x19
        bl      fx_real
        b       9f
4:      cmp     x9, #SV_TEXT            // NUMERIC: numbers stay as they are
        b.lo    9f
        ldp     x0, x1, [x19, #SV_i]    // an integer prefix is the INTEGER, else the REAL, unless
        mov     x2, #0                  // that REAL is a small whole number (MemNumerify)
        bl      sv_parse_num
        cmp     x0, #SV_INT
        b.ne    5f
        mov     x0, x19
        bl      fx_int
        b       9f
5:      fmov    d0, x1
        fcmp    d0, #0.0
        b.eq    7f
        fcvtzs  x21, d0
        scvtf   d1, x21
        fcmp    d0, d1
        b.ne    6f
        mov     x9, #-2251799813685248
        cmp     x21, x9
        b.lt    6f
        neg     x9, x9
        cmp     x21, x9
        b.ge    6f
        mov     x1, x21
        mov     x0, x19
        bl      fx_int
        b       9f
6:      mov     x0, x19
        bl      fx_real
        b       9f
7:      mov     x0, x19
        mov     x1, #0
        bl      fx_int
9:      restore x21, x22
        restore x19, x20
        ret_fn

// fx_bitop(x0 node, x1 out): & | << >>
fn fx_bitop
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #32
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        bl      ex_eval
        ldr     x0, [x19, #EX_b]
        mov     x1, sp
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbz     x9, 8f
        ldr     x9, [sp, #SV_type]
        cbz     x9, 8f
        mov     x0, x20
        bl      fx_intval
        mov     x21, x0                 // a
        mov     x0, sp
        bl      fx_intval
        mov     x22, x0                 // b
        ldr     x9, [x19, #EX_c]
        cmp     x9, #BIT_AND
        b.ne    1f
        and     x1, x21, x22
        b       7f
1:      cmp     x9, #BIT_OR
        b.ne    2f
        orr     x1, x21, x22
        b       7f
2:      mov     x1, x21
        cbz     x22, 7f
        tbz     x22, #63, 3f            // a negative shift goes the other way
        eor     x9, x9, #1              // BIT_SHL 2 <-> BIT_SHR 3
        neg     x22, x22
        cmn     x22, #0                 // -(-2^63) is still negative: as far as 64
        b.ge    3f
        mov     x22, #64
3:      cmp     x22, #64
        b.lo    4f
        mov     x1, #0
        cmp     x9, #BIT_SHL
        b.eq    7f
        asr     x1, x21, #63            // 0 or -1
        b       7f
4:      cmp     x9, #BIT_SHL
        b.ne    5f
        lsl     x1, x21, x22
        b       7f
5:      asr     x1, x21, x22
7:      mov     x0, x20
        bl      fx_int
        b       9f
8:      mov     x0, x20
        bl      fx_null
9:      add     sp, sp, #32
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_bitnot(x0 node, x1 out): ~a
fn fx_bitnot
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #EX_a]
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbz     x9, 9f
        mov     x0, x20
        bl      fx_intval
        mvn     x1, x0
        mov     x0, x20
        bl      fx_int
9:      restore x19, x20
        ret_fn

// fx_call(x0 node, x1 out): the arguments into a frame of their own, then the function as
// fn(x0 out, x1 arguments, x2 count, x3 node)
fn fx_call
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_a]
        ldr     x10, [x9, #FN_flags]
        tst     x10, #FX_LAZY
        b.eq    1f
        ldr     x9, [x9, #FN_fn]
        blr     x9
        b       9f
1:      ldr     x21, [x19, #EX_c]
        lsl     x22, x21, #5
        add     x22, x22, #15
        and     x22, x22, #~15
        sub     sp, sp, x22
        mov     x23, #0
2:      cmp     x23, x21
        b.hs    3f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x23, lsl #3]
        lsl     x1, x23, #5
        add     x1, sp, x1
        bl      ex_eval
        add     x23, x23, #1
        b       2b
3:      ldr     x9, [x19, #EX_a]
        ldr     x9, [x9, #FN_fn]
        mov     x0, x20
        mov     x1, sp
        mov     x2, x21
        mov     x3, x19
        blr     x9
        add     sp, sp, x22
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The functions: fn(x0 out, x1 arguments, x2 count, x3 node)
// ---------------------------------------------------------------------------------------------

// fx_case_map(x0 out, x1 value, x2 0 for lower / 1 for upper): ASCII letters only, as SQLite's
// built-in lower() and upper()
fn fx_case_map
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x20
        bl      fx_str
        cbz     x0, 8f
        mov     x22, x1
        str     x0, [sp, #-16]!
        mov     x0, x22
        bl      arena_alloc
        ldr     x1, [sp], #16
        mov     x9, #0
1:      cmp     x9, x22
        b.hs    5f
        ldrb    w10, [x1, x9]
        cbz     x21, 2f
        sub     w11, w10, #'a'
        cmp     w11, #25
        b.hi    3f
        eor     w10, w10, #0x20
        b       3f
2:      sub     w11, w10, #'A'
        cmp     w11, #25
        b.hi    3f
        orr     w10, w10, #0x20
3:      strb    w10, [x0, x9]
        add     x9, x9, #1
        b       1b
5:      mov     x1, x0
        mov     x0, x19
        mov     x2, x22
        bl      fx_text
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x21, x22
        restore x19, x20
        ret_fn

fn fn_lower
        mov     x2, #0
        bl      fx_case_map
        ret_fn

fn fn_upper
        mov     x2, #1
        bl      fx_case_map
        ret_fn

// length(x): characters of TEXT up to the first NUL, bytes of a BLOB, digits of a number
fn fn_length
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x1, #SV_type]
        cbz     x9, 8f
        cmp     x9, #SV_BLOB
        b.ne    1f
        ldr     x1, [x1, #SV_n]
        b       7f
1:      mov     x0, x1
        bl      fx_str
        add     x10, x0, x1             // end
        mov     x1, #0
2:      cmp     x0, x10
        b.hs    7f
        ldrb    w9, [x0]
        cbz     w9, 7f
        add     x1, x1, #1
        str     x1, [sp, #-16]!
        mov     x1, x10
        bl      utf8_step
        ldr     x1, [sp], #16
        b       2b
7:      mov     x0, x19
        bl      fx_int
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn

// octet_length(x): bytes of its text
fn fn_octet_length
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x1, #SV_type]
        cbz     x9, 8f
        cmp     x9, #SV_BLOB
        b.eq    1f
        mov     x0, x1
        bl      fx_str
        b       2f
1:      ldr     x1, [x1, #SV_n]
2:      mov     x0, x19
        bl      fx_int
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn

// abs(x): INTEGER stays INTEGER (and -2^63 is an error); anything else is a REAL
fn fn_abs
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x1, #SV_type]
        cbz     x9, 8f
        cmp     x9, #SV_INT
        b.ne    2f
        ldr     x1, [x1, #SV_i]
        cmp     x1, #0
        b.ge    1f
        negs    x1, x1
        b.vs    .Labs_overflow
1:      mov     x0, x19
        bl      fx_int
        b       9f
2:      mov     x0, x1
        bl      fx_realval
        fabs    d0, d0
        mov     x0, x19
        bl      fx_real
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn
.Labs_overflow:
        bl      fx_overflow

// fx_overflow(): "integer overflow", as abs(), sum() and the like report it
fn fx_overflow
        lit     x0, x1, "integer overflow"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// sign(x): -1, 0 or 1 for a number (or text that is one), NULL for anything else
fn fn_sign
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, x1
        mov     x1, #1
        bl      sv_numeric
        mov     x0, x20
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x10, [x0, #SV_i]
        cmp     x10, #0
        cset    x1, gt
        csinv   x1, x1, xzr, ge
        b       7f
1:      cmp     x9, #SV_REAL
        b.ne    8f
        ldr     d0, [x0, #SV_i]
        fcmp    d0, #0.0
        cset    x1, gt
        csinv   x1, x1, xzr, ge
        b.vs    8f
7:      mov     x0, x19
        bl      fx_int
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn

// coalesce(a, b, ...) and ifnull(a, b): the first that is not NULL. fn(x0 node, x1 out).
fn fn_coalesce
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
1:      ldr     x9, [x19, #EX_c]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9, x21, lsl #3]
        mov     x1, x20
        bl      ex_eval
        ldr     x9, [x20, #SV_type]
        cbnz    x9, 9f
        add     x21, x21, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// iif(c, a, b): a if c is true, else b. fn(x0 node, x1 out).
fn fn_iif
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #EX_b]
        ldr     x0, [x9]
        bl      ex_eval
        mov     x0, x20
        bl      sv_truth
        ldr     x9, [x19, #EX_b]
        ldr     x10, [x9, #16]
        cmp     x0, #1
        b.ne    1f
        ldr     x10, [x9, #8]
1:      mov     x0, x10
        mov     x1, x20
        bl      ex_eval
        restore x19, x20
        ret_fn

// nullif(a, b): a, or NULL when it equals b (no affinity: 1 and '1' differ)
fn fn_nullif
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x20, #SV_type]
        cbz     x9, 7f
        ldr     x9, [x20, #(32 + SV_type)]
        cbz     x9, 7f
        mov     x0, x20
        add     x1, x20, #32
        bl      sv_cmp
        cbz     x0, 8f
7:      svcopy  x19, x20
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn

// substr(x, y [, z]): characters of TEXT, bytes of a BLOB (substrFunc)
fn fn_substr
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x20, #(32 + SV_type)]
        cbz     x9, .Lsub_null
        cmp     x21, #3
        b.lo    1f
        ldr     x9, [x20, #(64 + SV_type)]
        cbz     x9, .Lsub_null
1:      ldr     x26, [x20, #SV_type]
        cbz     x26, .Lsub_null
        add     x0, x20, #32
        bl      fx_intval
        mov     x22, x0                 // p1
        ldr     x23, =1000000000        // p2: SQLITE_LIMIT_LENGTH when there is no z
        mov     x25, #0                 // z was negative
        cmp     x21, #3
        b.lo    2f
        add     x0, x20, #64
        bl      fx_intval
        mov     x23, x0
        tbz     x23, #63, 2f
        neg     x23, x23
        mov     x25, #1
2:      cmp     x26, #SV_BLOB
        b.ne    3f
        ldp     x27, x28, [x20, #SV_i]
        mov     x24, x28                // len: bytes
        b       5f
3:      mov     x0, x20
        bl      fx_str
        mov     x27, x0
        mov     x28, x1
        mov     x24, #0                 // len: characters, counted only for a negative start
        tbz     x22, #63, 5f
        add     x21, x27, x28
4:      cmp     x0, x21
        b.hs    5f
        ldrb    w9, [x0]
        cbz     w9, 5f
        add     x24, x24, #1
        mov     x1, x21
        bl      utf8_step
        b       4b
5:      tbz     x22, #63, 6f            // p1 < 0: from the end
        adds    x22, x22, x24
        b.pl    7f
        add     x23, x23, x22
        cmp     x23, #0
        csel    x23, x23, xzr, ge
        mov     x22, #0
        b       7f
6:      cbz     x22, 61f
        sub     x22, x22, #1
        b       7f
61:     cbz     x23, 7f                 // p1 == 0: one fewer
        sub     x23, x23, #1
7:      cbz     x25, 8f                 // a negative z ends where p1 was
        subs    x22, x22, x23
        b.pl    8f
        add     x23, x23, x22
        mov     x22, #0
8:      cmp     x26, #SV_BLOB
        b.ne    .Lsub_text
        add     x9, x22, x23
        cmp     x9, x24
        b.ls    81f
        subs    x23, x24, x22
        csel    x23, x23, xzr, ge
81:     cmp     x22, x24
        csel    x22, x22, x24, ls
        add     x1, x27, x22
        mov     x2, x23
        mov     x0, x19
        bl      fx_blob
        b       .Lsub_done
.Lsub_text:
        add     x21, x27, x28           // the end
        mov     x0, x27
1:      cbz     x22, 2f                 // past p1 characters
        cmp     x0, x21
        b.hs    2f
        ldrb    w9, [x0]
        cbz     w9, 2f
        mov     x1, x21
        bl      utf8_step
        sub     x22, x22, #1
        b       1b
2:      mov     x27, x0
3:      cbz     x23, 4f                 // then p2 of them
        cmp     x0, x21
        b.hs    4f
        ldrb    w9, [x0]
        cbz     w9, 4f
        mov     x1, x21
        bl      utf8_step
        sub     x23, x23, #1
        b       3b
4:      sub     x2, x0, x27
        mov     x1, x27
        mov     x0, x19
        bl      fx_text
        b       .Lsub_done
.Lsub_null:
        mov     x0, x19
        bl      fx_null
.Lsub_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_trim(x0 out, x1 arguments, x2 count, x3 1 to trim the left, x4 1 to trim the right):
// characters of the second argument (or spaces) off the ends of the first
fn fx_trim
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x25, x3
        mov     x26, x4
        lit     x23, x24, " "           // the set
        cmp     x2, #2
        b.lo    1f
        add     x0, x20, #32
        bl      fx_str
        cbz     x0, 8f
        mov     x23, x0
        mov     x24, x1
1:      mov     x0, x20
        bl      fx_str
        cbz     x0, 8f
        mov     x21, x0                 // start
        add     x22, x0, x1             // end
        cbz     x25, 4f
2:      cmp     x21, x22                // from the left: while the next character is in the set
        b.hs    4f
        mov     x0, x21
        mov     x1, x22
        bl      utf8_step
        mov     x27, x0
        mov     x0, x21
        sub     x1, x27, x21
        mov     x2, x23
        mov     x3, x24
        bl      fx_inset
        cbz     x0, 4f
        mov     x21, x27
        b       2b
4:      cbz     x26, 7f
5:      cmp     x22, x21                // from the right: the character that ends at x22
        b.ls    7f
        sub     x27, x22, #1
51:     cmp     x27, x21
        b.ls    52f
        ldrb    w9, [x27]
        and     w9, w9, #0xc0
        cmp     w9, #0x80
        b.ne    52f
        sub     x27, x27, #1
        b       51b
52:     mov     x0, x27
        sub     x1, x22, x27
        mov     x2, x23
        mov     x3, x24
        bl      fx_inset
        cbz     x0, 7f
        mov     x22, x27
        b       5b
7:      mov     x0, x19
        mov     x1, x21
        sub     x2, x22, x21
        bl      fx_text
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_inset(x0 char, x1 its bytes, x2 set, x3 set bytes) -> x0 = 1 if the set has the character
fn fx_inset
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        add     x22, x2, x3
1:      cmp     x21, x22
        b.hs    8f
        mov     x0, x21
        mov     x1, x22
        bl      utf8_step
        sub     x23, x0, x21
        cmp     x23, x20
        b.ne    3f
        mov     x9, #0
2:      cmp     x9, x20
        b.hs    9f
        ldrb    w10, [x19, x9]
        ldrb    w11, [x21, x9]
        cmp     w10, w11
        b.ne    3f
        add     x9, x9, #1
        b       2b
3:      add     x21, x21, x23
        b       1b
8:      mov     x0, #0
        b       10f
9:      mov     x0, #1
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

fn fn_trim
        mov     x3, #1
        mov     x4, #1
        bl      fx_trim
        ret_fn

fn fn_ltrim
        mov     x3, #1
        mov     x4, #0
        bl      fx_trim
        ret_fn

fn fn_rtrim
        mov     x3, #0
        mov     x4, #1
        bl      fx_trim
        ret_fn

// fx_find(x0 hay, x1 haylen, x2 at, x3 needle, x4 needlelen) -> x0 = 1 if the needle is at `at`
leaf fx_find
        add     x9, x2, x4
        cmp     x9, x1
        b.hi    8f
        mov     x10, #0
1:      cmp     x10, x4
        b.hs    9f
        add     x11, x2, x10
        ldrb    w12, [x0, x11]
        ldrb    w13, [x3, x10]
        cmp     w12, w13
        b.ne    8f
        add     x10, x10, #1
        b       1b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// replace(x, y, z): every y in x replaced by z, left to right; an empty y changes nothing
fn fn_replace
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        bl      fx_str
        cbz     x0, 8f
        mov     x21, x0                 // x
        mov     x22, x1
        add     x0, x20, #32
        bl      fx_str
        cbz     x0, 8f
        mov     x23, x0                 // y
        mov     x24, x1
        add     x0, x20, #64
        bl      fx_str
        cbz     x0, 8f
        mov     x25, x0                 // z
        mov     x26, x1
        cbz     x24, 7f
        mov     x27, #0                 // the result's bytes: count first
        mov     x28, #0                 // position
1:      cmp     x28, x22
        b.hs    3f
        mov     x0, x21
        mov     x1, x22
        mov     x2, x28
        mov     x3, x23
        mov     x4, x24
        bl      fx_find
        cbz     x0, 2f
        add     x27, x27, x26
        add     x28, x28, x24
        b       1b
2:      add     x27, x27, #1
        add     x28, x28, #1
        b       1b
3:      mov     x0, x27
        bl      arena_alloc
        mov     x20, x0                 // the arguments are done with
        mov     x28, #0                 // in
        mov     x27, #0                 // out
4:      cmp     x28, x22
        b.hs    6f
        mov     x0, x21
        mov     x1, x22
        mov     x2, x28
        mov     x3, x23
        mov     x4, x24
        bl      fx_find
        cbz     x0, 5f
        add     x0, x20, x27
        mov     x1, x25
        mov     x2, x26
        bl      memcpy
        add     x27, x27, x26
        add     x28, x28, x24
        b       4b
5:      ldrb    w9, [x21, x28]
        strb    w9, [x20, x27]
        add     x27, x27, #1
        add     x28, x28, #1
        b       4b
6:      mov     x0, x19
        mov     x1, x20
        mov     x2, x27
        bl      fx_text
        b       9f
7:      mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        bl      fx_text
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// instr(x, y): where y first occurs in x, from 1, in characters (bytes for two BLOBs); 0 if not
fn fn_instr
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x20, #SV_type]
        cbz     x9, 8f
        ldr     x10, [x20, #(32 + SV_type)]
        cbz     x10, 8f
        mov     x25, #1                 // text
        cmp     x9, #SV_BLOB
        ccmp    x10, #SV_BLOB, #0, eq
        b.ne    1f
        mov     x25, #0
        ldp     x21, x22, [x20, #SV_i]
        ldp     x23, x24, [x20, #(32 + SV_i)]
        b       2f
1:      mov     x0, x20
        bl      fx_str
        mov     x21, x0
        mov     x22, x1
        add     x0, x20, #32
        bl      fx_str
        mov     x23, x0
        mov     x24, x1
2:      mov     x26, #1                 // N
        cbz     x24, 7f
3:      cmp     x24, x22
        b.hi    6f
        mov     x0, x21
        mov     x1, x22
        mov     x2, #0
        mov     x3, x23
        mov     x4, x24
        bl      fx_find
        cbnz    x0, 7f
        add     x26, x26, #1
5:      add     x21, x21, #1            // one character on
        sub     x22, x22, #1
        cbz     x25, 3b
        cbz     x22, 3b
        ldrb    w9, [x21]
        and     w9, w9, #0xc0
        cmp     w9, #0x80
        b.eq    5b
        b       3b
6:      mov     x26, #0
7:      mov     x0, x19
        mov     x1, x26
        bl      fx_int
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// round(x [, n]): a REAL rounded half away from zero at n decimal places (0 to 30), as SQLite's
// printf("%.*f") rounds the exact binary value
fn fn_round
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // n
        cmp     x2, #2
        b.lo    1f
        ldr     x9, [x20, #(32 + SV_type)]
        cbz     x9, 8f
        add     x0, x20, #32
        bl      fx_intval
        cmp     x0, #30
        mov     x9, #30
        csel    x0, x9, x0, gt
        cmp     x0, #0
        csel    x21, x0, xzr, gt
1:      ldr     x9, [x20, #SV_type]
        cbz     x9, 8f
        mov     x0, x20
        bl      fx_realval
        mov     x9, #0x4330000000000000 // 2^52: nothing after the point to round
        fmov    d1, x9
        fabs    d2, d0
        fcmp    d2, d1
        b.gt    7f
        cbnz    x21, 3f
        fmov    d1, #0.5                // n == 0: (double)(i64)(r + 0.5 * sign)
        fcmp    d0, #0.0
        b.ge    2f
        fneg    d1, d1
2:      fadd    d0, d0, d1
        fcvtzs  x9, d0
        scvtf   d0, x9
        b       7f
3:      cmp     x21, #22                // past 10^22 no power of ten is exact, and a REAL has
        b.hi    7f                      // no digits that far out for rounding to change
        fmov    d3, d0                  // r
        mov     x0, x21
        bl      sv_pow10                // d0 = P = 10^n, exactly
        fmov    d4, d0
        fabs    d5, d3                  // |r|
        fmul    d6, d5, d4              // p = |r| * P, rounded
        fnmsub  d7, d5, d4, d6          // e = |r| * P - p, exactly (fma)
        mov     x9, #0x4340000000000000 // 2^53: |r| has no digits that far out
        fmov    d1, x9
        fcmp    d6, d1
        b.ge    6f
        frintz  d1, d6                  // k = trunc(p)
        fsub    d2, d6, d1              // p - k, exact
        fadd    d2, d2, d7              // the fraction
        fmov    d0, #0.5
        fcmp    d2, d0
        b.lt    4f
        fmov    d0, #1.0
        fadd    d1, d1, d0
        b       5f
4:      fcmp    d2, #0.0
        b.ge    5f
        fmov    d0, #1.0
        fsub    d1, d1, d0
5:      fdiv    d0, d1, d4
        fcmp    d3, #0.0
        b.ge    7f
        fneg    d0, d0
        b       7f
6:      fmov    d0, d3
7:      mov     x0, x19
        bl      fx_real
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x21, x22
        restore x19, x20
        ret_fn

// typeof(x)
fn fn_typeof
        ldr     x9, [x1, #SV_type]
        la      x1, s_null
        mov     x2, #4
        cbz     x9, 9f
        la      x1, s_integer
        mov     x2, #7
        cmp     x9, #SV_INT
        b.eq    9f
        la      x1, s_real
        mov     x2, #4
        cmp     x9, #SV_REAL
        b.eq    9f
        la      x1, s_text
        cmp     x9, #SV_TEXT
        b.eq    9f
        la      x1, s_blob
9:      bl      fx_text
        ret_fn

// fx_hexout(x0 dst, x1 src, x2 n): two upper-case hex digits per byte
leaf fx_hexout
        la      x12, s_hexdig
        mov     x9, #0
1:      cmp     x9, x2
        b.hs    2f
        ldrb    w10, [x1, x9]
        lsr     w11, w10, #4
        ldrb    w11, [x12, x11]
        strb    w11, [x0], #1
        and     w11, w10, #15
        ldrb    w11, [x12, x11]
        strb    w11, [x0], #1
        add     x9, x9, #1
        b       1b
2:      ret

// hex(x): the bytes of a BLOB or of the text, as upper-case hex digits; NULL is ''
fn fn_hex
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x20, #SV_type]
        mov     x21, #0
        mov     x22, #0
        cbz     x9, 1f
        cmp     x9, #SV_BLOB
        b.ne    2f
        ldp     x21, x22, [x20, #SV_i]
        b       1f
2:      mov     x0, x20
        bl      fx_str
        mov     x21, x0
        mov     x22, x1
1:      lsl     x0, x22, #1
        bl      arena_alloc
        mov     x23, x0
        mov     x1, x21
        mov     x2, x22
        bl      fx_hexout
        mov     x0, x19
        mov     x1, x23
        lsl     x2, x22, #1
        bl      fx_text
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// quote(x): x as an SQL literal
fn fn_quote
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x20, #SV_type]
        cbnz    x9, 1f
        lit     x1, x2, "NULL"
        mov     x0, x19
        bl      fx_text
        b       9f
1:      cmp     x9, #SV_TEXT
        b.lo    2f
        b.eq    3f
        ldp     x21, x22, [x20, #SV_i]  // X'hex'
        lsl     x0, x22, #1
        add     x0, x0, #3
        bl      arena_alloc
        mov     x23, x0
        mov     w9, #'X'
        strb    w9, [x23]
        mov     w9, #0x27
        strb    w9, [x23, #1]
        add     x0, x23, #2
        mov     x1, x21
        mov     x2, x22
        bl      fx_hexout
        mov     w9, #0x27
        strb    w9, [x0]
        mov     x0, x19
        mov     x1, x23
        lsl     x2, x22, #1
        add     x2, x2, #3
        bl      fx_text
        b       9f
2:      mov     x0, x20                 // a number: as text
        bl      fx_str
        mov     x2, x1
        mov     x1, x0
        mov     x0, x19
        bl      fx_text
        b       9f
3:      ldp     x21, x22, [x20, #SV_i]  // 'text', with every ' doubled
        lsl     x0, x22, #1
        add     x0, x0, #2
        bl      arena_alloc
        mov     x23, x0
        mov     w9, #0x27
        strb    w9, [x23]
        mov     x10, #1
        mov     x9, #0
31:     cmp     x9, x22
        b.hs    32f
        ldrb    w11, [x21, x9]
        strb    w11, [x23, x10]
        add     x10, x10, #1
        cmp     w11, #0x27
        b.ne    311f
        strb    w11, [x23, x10]
        add     x10, x10, #1
311:    add     x9, x9, #1
        b       31b
32:     mov     w11, #0x27
        strb    w11, [x23, x10]
        add     x2, x10, #1
        mov     x1, x23
        mov     x0, x19
        bl      fx_text
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fx_join(x0 out, x1 values, x2 count, x3 separator, x4 its bytes): the values that are not
// NULL, as text, with the separator between them
fn fx_join
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x23, x3
        mov     x24, x4
        mov     x22, #0                 // bytes
        mov     x25, #0
1:      cmp     x25, x21
        b.hs    2f
        add     x0, x20, x25, lsl #5
        bl      fx_str
        cbz     x0, 11f
        add     x22, x22, x1
        add     x22, x22, x24
11:     add     x25, x25, #1
        b       1b
2:      mov     x0, x22
        bl      arena_alloc
        mov     x26, x0
        mov     x22, #0                 // written
        mov     x25, #0
        mov     x27, #0                 // one written already
3:      cmp     x25, x21
        b.hs    5f
        add     x9, x20, x25, lsl #5
        ldr     x11, [x9, #SV_type]
        cbz     x11, 4f
        cbz     x27, 31f
        add     x0, x26, x22
        mov     x1, x23
        mov     x2, x24
        bl      memcpy
        add     x22, x22, x24
31:     add     x9, x20, x25, lsl #5
        ldp     x1, x2, [x9, #SV_i]
        add     x0, x26, x22
        add     x22, x22, x2
        bl      memcpy
        mov     x27, #1
4:      add     x25, x25, #1
        b       3b
5:      mov     x0, x19
        mov     x1, x26
        mov     x2, x22
        bl      fx_text
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// concat(x, ...): every argument that is not NULL, as text
fn fn_concat
        mov     x3, #0
        mov     x4, #0
        bl      fx_join
        ret_fn

// concat_ws(separator, x, ...): NULL when the separator is
fn fn_concat_ws
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x20
        bl      fx_str
        cbz     x0, 8f
        mov     x3, x0
        mov     x4, x1
        mov     x0, x19
        add     x1, x20, #32
        sub     x2, x21, #1
        bl      fx_join
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x21, x22
        restore x19, x20
        ret_fn

// fx_utf8(x0 dst, x1 code point) -> x0 = past its UTF-8 bytes
leaf fx_utf8
        cmp     x1, #0x80
        b.hs    2f
        strb    w1, [x0], #1
        ret
2:      cmp     x1, #0x800
        b.hs    3f
        lsr     x11, x1, #6
        orr     w11, w11, #0xc0
        strb    w11, [x0], #1
        b       9f
3:      cmp     x1, #0x10000
        b.hs    4f
        lsr     x11, x1, #12
        orr     w11, w11, #0xe0
        strb    w11, [x0], #1
        b       8f
4:      lsr     x11, x1, #18
        orr     w11, w11, #0xf0
        strb    w11, [x0], #1
        lsr     x11, x1, #12
        and     w11, w11, #0x3f
        orr     w11, w11, #0x80
        strb    w11, [x0], #1
8:      lsr     x11, x1, #6
        and     w11, w11, #0x3f
        orr     w11, w11, #0x80
        strb    w11, [x0], #1
9:      and     w11, w1, #0x3f
        orr     w11, w11, #0x80
        strb    w11, [x0], #1
        ret

// char(x, ...): the characters with those code points, as UTF-8
fn fn_char
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x0, x21, #2
        add     x0, x0, #1
        bl      arena_alloc
        mov     x22, x0
        mov     x23, x0                 // the cursor
        mov     x24, #0
1:      cmp     x24, x21
        b.hs    5f
        add     x0, x20, x24, lsl #5
        bl      fx_intval
        mov     x1, x0
        ldr     x9, =0x10ffff
        cmp     x1, #0
        b.lt    2f
        cmp     x1, x9
        b.ls    3f
2:      mov     x1, #0xfffd
3:      mov     x0, x23
        bl      fx_utf8
        mov     x23, x0
        add     x24, x24, #1
        b       1b
5:      mov     x0, x19
        mov     x1, x22
        sub     x2, x23, x22
        bl      fx_text
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// unicode(x): the code point of the first character
fn fn_unicode
        save    x19, x20
        mov     x19, x0
        mov     x0, x1
        bl      fx_str
        cbz     x0, 8f
        cbz     x1, 8f
        ldrb    w9, [x0]
        cmp     w9, #0xc0
        b.lo    7f
        mov     w10, #1                 // continuation bytes
        and     w11, w9, #0x1f
        cmp     w9, #0xe0
        b.lo    2f
        mov     w10, #2
        and     w11, w9, #0x0f
        cmp     w9, #0xf0
        b.lo    2f
        mov     w10, #3
        and     w11, w9, #0x07
2:      mov     x12, #1
3:      cmp     x12, x1
        b.hs    6f
        cbz     w10, 6f
        ldrb    w13, [x0, x12]
        and     w14, w13, #0xc0
        cmp     w14, #0x80
        b.ne    6f
        and     w13, w13, #0x3f
        orr     w11, w13, w11, lsl #6
        add     x12, x12, #1
        sub     w10, w10, #1
        b       3b
6:      mov     w9, w11
7:      mov     x1, x9
        mov     x0, x19
        bl      fx_int
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x19, x20
        ret_fn

// random(): a pseudo-random INTEGER
fn fn_random
        save    x19, x20
        mov     x19, x0
        sub     sp, sp, #16
        mov     x0, sp
        mov     x1, #8
        mov     x2, #0
        syscall SYS_getrandom
        ldr     x1, [sp]
        add     sp, sp, #16
        mov     x0, x19
        bl      fx_int
        restore x19, x20
        ret_fn

fn fn_last_insert_rowid
        la      x9, ex_last
        ldr     x1, [x9]
        bl      fx_int
        ret_fn

fn fn_changes
        la      x9, ex_changes
        ldr     x1, [x9]
        bl      fx_int
        ret_fn

fn fn_total_changes
        la      x9, ex_total_changes
        ldr     x1, [x9]
        bl      fx_int
        ret_fn

// fx_minmax(x0 out, x1 arguments, x2 count, x3 0 for min / 1 for max): NULL if any argument is;
// min() takes the last of equal values, max() the first (minmaxFunc)
fn fx_minmax
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0                 // the best
        mov     x24, #0
1:      cmp     x24, x21
        b.hs    5f
        add     x9, x20, x24, lsl #5
        ldr     x10, [x9, #SV_type]
        cbz     x10, 8f
        cbz     x24, 4f
        add     x0, x20, x23, lsl #5
        mov     x1, x9
        bl      sv_cmp
        cbnz    x22, 2f
        tbnz    x0, #63, 4f             // min: keep the best while it is smaller
        b       3f
2:      tbz     x0, #63, 4f             // max: take this one when the best is smaller
3:      mov     x23, x24
4:      add     x24, x24, #1
        b       1b
5:      add     x1, x20, x23, lsl #5
        svcopy  x19, x1
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

fn fn_min
        mov     x3, #0
        bl      fx_minmax
        ret_fn

fn fn_max
        mov     x3, #1
        bl      fx_minmax
        ret_fn
