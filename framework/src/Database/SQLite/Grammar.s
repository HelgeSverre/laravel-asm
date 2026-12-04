// framework/src/Database/SQLite/Grammar.s
//
// The grammar past the first subset, called from Parser.s: the operators between the
// comparisons and unary minus, function calls, CASE and CAST. With Parser.s's levels the
// precedence is SQLite's (lang_expr.html), lowest first:
//
//   OR, AND, NOT, = IS IN LIKE BETWEEN, < <= > >=
//   &  |  <<  >>
//   +  -
//   *  /  %
//   ||
//   COLLATE
//   unary -  +  ~
//
// A function call becomes an EK_FUNC or EK_AGG node whose function Func.s looks up by name and
// number of arguments, raising SQLite's errors for an unknown name or a wrong count.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        // as in Parser.s
        .set TK_EOF, 0
        .set TK_ID, 1
        .set TK_QID, 2
        .set TK_STR, 3
        .set TK_INT, 4
        .set TK_FLOAT, 5
        .set TK_PARAM, 6
        .set TK_OP, 7
        .set TK_HEX, 9
        .set TKF_type, 0
        .set TKF_ptr, 8
        .set TKF_len, 16
        .set TKF_sptr, 24
        .set TKF_slen, 32
        .set TKF_ival, 40
        .set TKF_pos, 48
        .set TKF_prev, 56
        .set OP_LP, 0x28
        .set OP_RP, 0x29
        .set OP_STAR, 0x2a
        .set OP_PLUS, 0x2b
        .set OP_COMMA, 0x2c
        .set OP_MINUS, 0x2d
        .set OP_SLASH, 0x2f
        .set OP_REM, 0x25
        .set OP_AMP, 0x26
        .set OP_BAR, 0x7c
        .set OP_CONCAT, 0x104
        .set OP_LSHIFT, 0x105
        .set OP_RSHIFT, 0x106

        .macro  kw text
        lit     x0, x1, "\text"
        bl      px_kw
        .endm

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

        .text

// px_binop(x0 kind, x1 sub-op, x2 left, x3 right) -> x0 = the node
fn px_binop
        save    x19, x20
        mov     x19, x1
        mov     x1, x2
        mov     x2, x3
        bl      px_node2
        str     x19, [x0, #EX_c]
        restore x19, x20
        ret_fn

// & | << >>
fn px_bitop
        save    x19, x20
        bl      px_add
        mov     x19, x0
1:      mov     x20, #BIT_AND
        isop    OP_AMP
        cbnz    x0, 2f
        mov     x20, #BIT_OR
        isop    OP_BAR
        cbnz    x0, 2f
        mov     x20, #BIT_SHL
        isop    OP_LSHIFT
        cbnz    x0, 2f
        mov     x20, #BIT_SHR
        isop    OP_RSHIFT
        cbz     x0, 9f
2:      bl      px_next
        bl      px_add
        mov     x3, x0
        mov     x2, x19
        mov     x1, x20
        mov     x0, #EK_BITOP
        bl      px_binop
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// + -
fn px_add
        save    x19, x20
        bl      px_mul
        mov     x19, x0
1:      mov     x20, #AR_ADD
        isop    OP_PLUS
        cbnz    x0, 2f
        mov     x20, #AR_SUB
        isop    OP_MINUS
        cbz     x0, 9f
2:      bl      px_next
        bl      px_mul
        mov     x3, x0
        mov     x2, x19
        mov     x1, x20
        mov     x0, #EK_ARITH
        bl      px_binop
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// * / %
fn px_mul
        save    x19, x20
        bl      px_concat
        mov     x19, x0
1:      mov     x20, #AR_MUL
        isop    OP_STAR
        cbnz    x0, 2f
        mov     x20, #AR_DIV
        isop    OP_SLASH
        cbnz    x0, 2f
        mov     x20, #AR_MOD
        isop    OP_REM
        cbz     x0, 9f
2:      bl      px_next
        bl      px_concat
        mov     x3, x0
        mov     x2, x19
        mov     x1, x20
        mov     x0, #EK_ARITH
        bl      px_binop
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// ||
fn px_concat
        save    x19, x20
        bl      px_collate
        mov     x19, x0
1:      isop    OP_CONCAT
        cbz     x0, 9f
        bl      px_next
        bl      px_collate
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_CONCAT
        bl      px_node2
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// x COLLATE name, after unary operators
fn px_collate
        save    x19, x20
        bl      px_unary
        mov     x19, x0
1:      accept  "COLLATE"
        cbz     x0, 9f
        bl      px_name
        bl      px_collation
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_COLLATE
        bl      px_node2
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// px_collkind(x0 name, x1 len) -> x0 = COLL_*, COLL_OTHER for a collation this driver does not
// have (a column's: the table stays readable)
fn px_collkind
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "BINARY"
        bl      memieq
        mov     x9, #COLL_BINARY
        cbnz    x0, 8f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "NOCASE"
        bl      memieq
        mov     x9, #COLL_NOCASE
        cbnz    x0, 8f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "RTRIM"
        bl      memieq
        mov     x9, #COLL_RTRIM
        cbnz    x0, 8f
        mov     x9, #COLL_OTHER
8:      mov     x0, x9
        restore x19, x20
        ret_fn

// px_collation(x0 name, x1 len) -> x0 = COLL_*, or "no such collation sequence: x"
fn px_collation
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "BINARY"
        bl      memieq
        mov     x9, #COLL_BINARY
        cbnz    x0, 8f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "NOCASE"
        bl      memieq
        mov     x9, #COLL_NOCASE
        cbnz    x0, 8f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "RTRIM"
        bl      memieq
        mov     x9, #COLL_RTRIM
        cbnz    x0, 8f
        lit     x0, x1, "no such collation sequence: "
        mov     x2, x19
        mov     x3, x20
        bl      px_fail_name
8:      mov     x0, x9
        restore x19, x20
        ret_fn

// px_typename() -> x0, x1 = a type name as written: words, then an optional (n [, m])
fn px_typename
        save    x19, x20
        mov     x19, #0                 // start
        mov     x20, #0                 // end
1:      la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_ID
        b.eq    2f
        cmp     x10, #TK_QID
        b.ne    3f
2:      ldp     x10, x11, [x9, #TKF_ptr]
        cbnz    x19, 21f
        mov     x19, x10
21:     add     x20, x10, x11
        bl      px_next
        b       1b
3:      cbnz    x19, 4f
        bl      px_syntax
4:      isop    OP_LP
        cbz     x0, 5f
        bl      px_skip_group
        la      x9, tk
        ldr     x20, [x9, #TKF_prev]
5:      mov     x0, x19
        sub     x1, x20, x19
        restore x19, x20
        ret_fn

// px_call(x0 name, x1 len): the current token is the "(" after a function's name. -> x0 = the
// call: CAST(x AS type), count(*), or name([DISTINCT] arg, ...)
fn px_call
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        bl      px_next
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "CAST"
        bl      memieq
        cbnz    x0, .Lcall_cast
        mov     x21, #0                 // DISTINCT
        accept  "DISTINCT"
        cbz     x0, 1f
        mov     x21, #1
        b       2f
1:      accept  "ALL"
2:      mov     x22, #0                 // arguments
        mov     x23, #0                 // how many
        mov     x24, #0                 // capacity
        isop    OP_STAR
        cbz     x0, 3f
        cbnz    x21, 31f
        bl      px_next
        expectop OP_RP
        mov     x23, #-1                // name(*)
        b       5f
31:     bl      px_syntax
3:      acceptop OP_RP
        cbnz    x0, 5f
4:      bl      px_expr
        mov     x25, x0
        mov     x0, x22
        mov     x1, x23
        mov     x2, x24
        mov     x3, #8
        bl      px_vec
        mov     x22, x0
        mov     x24, x1
        str     x25, [x22, x23, lsl #3]
        add     x23, x23, #1
        acceptop OP_COMMA
        cbnz    x0, 4b
        expectop OP_RP
5:      mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        mov     x3, x23
        mov     x4, x21
        bl      fx_lookup
        b       9f
.Lcall_cast:
        bl      px_expr
        mov     x21, x0
        expect  "AS"
        bl      px_typename
        bl      px_affinity
        mov     x22, x0
        expectop OP_RP
        mov     x0, #EK_CAST
        mov     x1, x21
        mov     x2, x22
        bl      px_node2
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// px_current(x0 word, x1 len) -> x0 = CURRENT_TIMESTAMP, CURRENT_DATE or CURRENT_TIME as a call
// to datetime(), date() or time(), consumed; or 0 when the word is none of them (the word is
// already consumed either way: the caller goes on with it as a name)
fn px_current
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "CURRENT_TIMESTAMP"
        bl      memieq
        cbz     x0, 1f
        lit     x0, x1, "datetime"
        b       5f
1:      mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "CURRENT_DATE"
        bl      memieq
        cbz     x0, 2f
        lit     x0, x1, "date"
        b       5f
2:      mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "CURRENT_TIME"
        bl      memieq
        cbz     x0, 8f
        lit     x0, x1, "time"
5:      mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        bl      fx_lookup
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// px_keyword_expr() -> x0: an expression that starts with a reserved word: CASE, or EXISTS
// (SELECT ...). Anything else is a syntax error.
fn px_keyword_expr
        save    x19, x20
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_HEX
        b.ne    0f
        ldr     x1, [x9, #TKF_ival]
        mov     x0, #SV_INT
        mov     x2, #0
        bl      px_lit
        mov     x19, x0
        bl      px_next
        mov     x0, x19
        b       9f
0:      accept  "CASE"
        cbz     x0, 1f
        bl      px_case
        b       9f
1:      kw      "EXISTS"
        cbz     x0, 2f
        bl      px_next
        bl      px_exists
        b       9f
2:      bl      px_syntax
9:      restore x19, x20
        ret_fn

// CASE [base] WHEN x THEN y ... [ELSE z] END, after CASE
fn px_case
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, #0                 // the base
        kw      "WHEN"
        cbnz    x0, 1f
        bl      px_expr
        mov     x19, x0
1:      mov     x20, #0                 // pairs
        mov     x21, #0
        mov     x22, #0
2:      expect  "WHEN"
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, #16
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        bl      px_expr
        add     x9, x20, x21, lsl #4
        str     x0, [x9]
        expect  "THEN"
        bl      px_expr
        add     x9, x20, x21, lsl #4
        str     x0, [x9, #8]
        add     x21, x21, #1
        kw      "WHEN"
        cbnz    x0, 2b
        mov     x23, #0
        accept  "ELSE"
        cbz     x0, 3f
        bl      px_expr
        mov     x23, x0
3:      expect  "END"
        mov     x0, #EK_CASE
        mov     x1, x19
        mov     x2, x20
        bl      px_node2
        stp     x21, x23, [x0, #EX_c]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// px_exists(): the current token is the "(" after EXISTS
fn px_exists
        bl      px_syntax

// px_intmin() -> x0 = an INTEGER literal for -9223372036854775808 when the token after a minus
// is the integer 9223372036854775808, which is too large to be an INTEGER on its own; else 0
fn px_intmin
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_INT
        b.ne    8f
        ldp     x0, x1, [x9, #TKF_ptr]
        lit     x2, x3, "9223372036854775808"
        bl      memeq
        cbz     x0, 8f
        bl      px_next
        mov     x0, #SV_INT
        mov     x1, #0x8000000000000000
        mov     x2, #0
        bl      px_lit
        ret_fn
8:      mov     x0, #0
        ret_fn

// px_lex_hex(x0 start, x1 end) -> x0 = the end of the token 0x... at start, x1 = its value: up
// to sixteen hexadecimal digits, two's complement past 0x7fffffffffffffff, as SQLite reads them.
// The token ends at the first character that is not a digit, so 0x1g is 0x1 AS g, as there.
fn px_lex_hex
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        add     x21, x19, #2            // the cursor
        mov     x22, #0                 // the value
        mov     x23, #0                 // significant digits
1:      cmp     x21, x20
        b.hs    3f
        ldrb    w9, [x21]
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    2f
        orr     w9, w9, #0x20
        sub     w10, w9, #'a'
        cmp     w10, #5
        b.hi    3f
        add     w10, w10, #10
2:      orr     x11, x22, x10
        cbz     x11, 21f                // leading zeros do not count
        add     x23, x23, #1
21:     lsl     x22, x22, #4
        orr     x22, x22, x10
        add     x21, x21, #1
        b       1b
3:      add     x9, x19, #2
        cmp     x21, x9
        b.eq    5f                      // 0x and no digits; after digits, a name may follow
        cmp     x23, #16
        b.hi    6f
        mov     x0, x21
        mov     x1, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
5:      cmp     x21, x20                // the whole word is not a token
        b.hs    51f
        ldrb    w0, [x21]
        bl      px_idchar
        cbz     x0, 51f
        add     x21, x21, #1
        b       5b
51:     mov     x0, x19
        sub     x1, x21, x19
        bl      px_unrecognized
6:      bl      px_err_start
        lit     x1, x2, "hex literal too big: "
        bl      sq_append
        mov     x1, x19
        sub     x2, x21, x19
        bl      sq_append
        bl      px_err_end
