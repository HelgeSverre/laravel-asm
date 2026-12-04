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
        .set OP_DOT, 0x2e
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

        // A WITH table: its body is parsed again wherever the name is used in FROM
        .set CT_prev, 0                 // the one in scope before it, or 0
        .set CT_name, 8
        .set CT_nlen, 16
        .set CT_cols, 24                // (name, length) pairs given after its name, or 0
        .set CT_ncols, 32
        .set CT_tk, 40                  // the tokenizer at its body's first token
        .set CT_nparam, 48              // and px_nparam there
        .set CT_scope, 56               // the tables its body sees: every one of its WITH's
        .set CT_busy, 64                // 1 while its body is parsed again: a use now is circular
        .set CT_rec, 72                 // 1 if its WITH is RECURSIVE
        .set CT_SIZE, 80
        .set TKF_SIZE, 64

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

        .bss
        .balign 8
px_ncplx:       .skip 8                 // things parsed that need the general executor
px_ncount:      .skip 8                 // count(*) and count() parsed
px_cte:         .skip 8                 // the WITH tables in scope: the latest (CT_*), or 0
px_cte_chk:     .skip 8                 // > 0 while a body is checked: no WITH table is used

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

// ---------------------------------------------------------------------------------------------
// SELECT past one table (the general executor, Query.s, runs what these produce)
// ---------------------------------------------------------------------------------------------

// px_cplx_note(): what is being parsed needs the general executor
leaf px_cplx_note
        la      x9, px_ncplx
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        ret

// px_count_note(): a count(*) or count() was parsed
leaf px_count_note
        la      x9, px_ncount
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        ret

// px_select_begin() -> x0, x1 = the counters px_select_end compares with
leaf px_select_begin
        la      x9, px_ncplx
        ldr     x0, [x9]
        la      x9, px_ncount
        ldr     x1, [x9]
        ret

// px_select_end(x0 stmt, x1 px_ncplx, x2 px_ncount at the start): ST_complex when something
// since needs the general executor. count(*) alone as the only result column does not.
fn px_select_end
        la      x9, px_ncplx
        ldr     x10, [x9]
        cmp     x10, x1
        b.ne    1f
        la      x9, px_ncount
        ldr     x10, [x9]
        sub     x10, x10, x2
        ldr     x11, [x0, #ST_count]
        cmp     x10, x11
        b.ls    9f
1:      mov     x9, #1
        str     x9, [x0, #ST_complex]
        bl      px_cplx_note            // and so does the statement around it
9:      ret_fn

// px_subselect() -> x0 = a SELECT, parsed from the current token
fn px_subselect
        save    x19, x20
        la      x9, px_cte              // its WITH tables are its own
        ldr     x20, [x9]
        accept  "WITH"
        cbz     x0, 1f
        bl      px_with
1:      expect  "SELECT"
        mov     x0, #ST_SIZE
        bl      px_alloc
        mov     x19, x0
        bl      px_select
        mov     x9, #1                  // a subquery always runs in the general executor
        str     x9, [x19, #ST_complex]
        bl      px_cplx_note
        la      x9, px_cte
        str     x20, [x9]
        mov     x0, x19
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// WITH
// ---------------------------------------------------------------------------------------------

// px_with_reset(): px_begin, before a statement: no WITH tables
fn px_with_reset
        la      x9, px_cte
        str     xzr, [x9]
        la      x9, px_cte_chk
        str     xzr, [x9]
        ret_fn

// px_kw_select() -> x0 = 1 if a SELECT starts at the current token: SELECT or WITH
fn px_kw_select
        kw      "SELECT"
        cbnz    x0, 9f
        kw      "WITH"
9:      ret_fn

// px_select_with(x0 stmt): [WITH ...] SELECT ... into the statement, as INSERT ... SELECT reads
// it; its WITH tables are its own
fn px_select_with
        save    x19, x20
        mov     x19, x0
        la      x9, px_cte
        ldr     x20, [x9]
        accept  "WITH"
        cbz     x0, 1f
        bl      px_with
1:      expect  "SELECT"
        mov     x0, x19
        bl      px_select
        la      x9, px_cte
        str     x20, [x9]
        restore x19, x20
        ret_fn

// px_with_statement(): a statement's WITH, after the keyword. SELECT, INSERT, REPLACE, UPDATE or
// DELETE must follow.
fn px_with_statement
        bl      px_with
        kw      "SELECT"
        cbnz    x0, 9f
        kw      "INSERT"
        cbnz    x0, 9f
        kw      "REPLACE"
        cbnz    x0, 9f
        kw      "UPDATE"
        cbnz    x0, 9f
        kw      "DELETE"
        cbnz    x0, 9f
        bl      px_syntax
9:      ret_fn

// px_with(): [RECURSIVE] name [(column, ...)] AS [[NOT] MATERIALIZED] (SELECT ...), ... after
// WITH. Each body is parsed once here, to check it and count its parameters, without using any
// WITH table. As in sqlite3, a body may use any table of its WITH, before it or after, and an
// error waits until a table is used: one whose body comes back to it is recursive, which this
// driver does not run, or circular without RECURSIVE.
fn px_with
        save    x19, x20
        save    x21, x22
        save    x23, x24
        accept  "RECURSIVE"
        mov     x22, x0
        la      x9, px_cte              // the scope around this WITH
        ldr     x23, [x9]
1:      mov     x0, #CT_SIZE
        bl      px_alloc
        mov     x19, x0
        bl      px_name
        stp     x0, x1, [x19, #CT_name]
        str     x22, [x19, #CT_rec]
        la      x9, px_cte              // a name used twice in this WITH
        ldr     x20, [x9]
2:      cmp     x20, x23
        b.eq    3f
        ldp     x0, x1, [x20, #CT_name]
        ldp     x2, x3, [x19, #CT_name]
        bl      memieq
        cbnz    x0, .Lpw_dup
        ldr     x20, [x20, #CT_prev]
        b       2b
3:      isop    OP_LP
        cbz     x0, 4f
        add     x0, x19, #CT_cols
        add     x1, x19, #CT_ncols
        bl      px_names
4:      expect  "AS"
        accept  "NOT"
        cbz     x0, 5f
        expect  "MATERIALIZED"
        b       6f
5:      accept  "MATERIALIZED"
6:      expectop OP_LP
        mov     x0, #TKF_SIZE
        bl      px_alloc
        str     x0, [x19, #CT_tk]
        la      x1, tk
        mov     x2, #TKF_SIZE
        bl      memcpy
        la      x9, px_nparam
        ldr     x9, [x9]
        str     x9, [x19, #CT_nparam]
        la      x9, px_cte_chk
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        bl      px_subselect
        la      x9, px_cte_chk
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        expectop OP_RP
        la      x9, px_cte
        ldr     x10, [x9]
        str     x10, [x19, #CT_prev]
        str     x19, [x9]
        str     x19, [x19, #CT_scope]
        acceptop OP_COMMA
        cbnz    x0, 1b
        la      x9, px_cte              // each sees them all
        ldr     x10, [x9]
        mov     x11, x10
7:      cmp     x11, x23
        b.eq    8f
        str     x10, [x11, #CT_scope]
        ldr     x11, [x11, #CT_prev]
        b       7b
8:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpw_dup:
        lit     x0, x1, "duplicate WITH table name: "
        ldp     x2, x3, [x19, #CT_name]
        bl      px_fail_name

// px_cte_find(x0 name, x1 len) -> x0 = the WITH table in scope with the name, or 0
fn px_cte_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, px_cte
        ldr     x21, [x9]
1:      cbz     x21, 2f
        ldp     x0, x1, [x21, #CT_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 3f
        ldr     x21, [x21, #CT_prev]
        b       1b
3:      ldr     x9, [x21, #CT_busy]     // its body is what uses it
        cbz     x9, 8f
        ldr     x9, [x21, #CT_rec]
        cbnz    x9, .Lcf_rec
        lit     x0, x1, "circular reference: "
        mov     x2, x19
        mov     x3, x20
        bl      px_fail_name
2:
8:      mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn
.Lcf_rec:
        lit     x0, x1, "this driver does not run recursive WITH queries"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_refuse3

// px_cte_at() -> x0 = 1 if the current token names a WITH table in scope, and one is not
// being checked
fn px_cte_at
        la      x9, px_cte_chk
        ldr     x9, [x9]
        cbnz    x9, 9f
        bl      px_isname
        cbz     x0, 9f
        la      x9, tk
        ldp     x0, x1, [x9, #TKF_sptr]
        bl      px_cte_find
        cmp     x0, #0
        cset    x0, ne
        ret_fn
9:      mov     x0, #0
        ret_fn

// px_cte_use(x0 name, x1 len) -> x0 = the WITH table's SELECT, parsed again from its body with
// the scope and parameter numbers it had there, or 0 when no WITH table has the name
fn px_cte_use
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #TKF_SIZE
        la      x9, px_cte_chk          // a body being checked uses none
        ldr     x9, [x9]
        mov     x10, x0
        mov     x0, #0
        cbnz    x9, 9f
        mov     x0, x10
        bl      px_cte_find
        cbz     x0, 9f
        mov     x19, x0
        mov     x0, sp                  // the tokenizer, back here afterwards
        la      x1, tk
        mov     x2, #TKF_SIZE
        bl      memcpy
        la      x9, px_nparam
        ldr     x20, [x9]
        ldr     x10, [x19, #CT_nparam]
        str     x10, [x9]
        la      x9, px_cte
        ldr     x21, [x9]
        ldr     x10, [x19, #CT_scope]
        str     x10, [x9]
        la      x0, tk
        ldr     x1, [x19, #CT_tk]
        mov     x2, #TKF_SIZE
        bl      memcpy
        mov     x9, #1
        str     x9, [x19, #CT_busy]
        bl      px_subselect
        str     xzr, [x19, #CT_busy]
        mov     x22, x0
        str     x19, [x22, #ST_cte]
        la      x0, tk
        mov     x1, sp
        mov     x2, #TKF_SIZE
        bl      memcpy
        la      x9, px_nparam
        str     x20, [x9]
        la      x9, px_cte
        str     x21, [x9]
        mov     x0, x22
9:      add     sp, sp, #TKF_SIZE
        restore x21, x22
        restore x19, x20
        ret_fn

// px_cte_columns(x0 SELECT): once a WITH table's SELECT is resolved where it is used, the column
// names given after the table's name replace its own
fn px_cte_columns
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #ST_cte]
        cbz     x20, 9f
        ldr     x21, [x20, #CT_ncols]
        cbz     x21, 9f
        ldr     x9, [x19, #ST_ncol]
        cmp     x9, x21
        b.ne    .Lpc_count
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        ldr     x9, [x20, #CT_cols]
        add     x9, x9, x22, lsl #4
        ldp     x10, x11, [x9]
        ldr     x9, [x19, #ST_cols]
        mov     x12, #RC_SIZE
        madd    x9, x22, x12, x9
        stp     x10, x11, [x9, #RC_name]
        mov     x10, #1
        str     x10, [x9, #RC_alias]
        add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lpc_count:     // "table x has 1 values for 2 columns"
        bl      px_err_start
        lit     x1, x2, "table "
        bl      sq_append
        ldp     x1, x2, [x20, #CT_name]
        bl      sq_append
        lit     x1, x2, " has "
        bl      sq_append
        mov     x22, x0
        ldr     x0, [x19, #ST_ncol]
        mov     x1, x22
        bl      u64_to_dec
        add     x0, x22, x0
        lit     x1, x2, " values for "
        bl      sq_append
        mov     x22, x0
        mov     x0, x21
        mov     x1, x22
        bl      u64_to_dec
        add     x0, x22, x0
        lit     x1, x2, " columns"
        bl      sq_append
        bl      px_err_end

// px_select(x0 stmt): a SELECT, after the keyword, or a compound: SELECT ... (UNION [ALL] |
// INTERSECT | EXCEPT) SELECT ... [ORDER BY ...] [LIMIT ...]. The statement becomes the compound
// (ST_outer: its first SELECT, the rest chained by ST_compound) and takes the last SELECT's
// ORDER BY and LIMIT, which are the whole compound's.
fn px_select
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        bl      px_oneselect
        bl      px_compound_op
        cbz     x0, 9f
        mov     x21, x0
        mov     x0, #ST_SIZE            // the first SELECT moves out of the statement
        bl      px_alloc
        mov     x20, x0
        mov     x1, x19
        mov     x2, #ST_SIZE
        bl      memcpy
        mov     x0, x19
        mov     w1, #0
        mov     x2, #ST_SIZE
        bl      memset
        mov     x9, #SK_SELECT
        str     x9, [x19, #ST_kind]
        mov     x9, #1
        str     x9, [x19, #ST_complex]
        str     x20, [x19, #ST_outer]
        ldr     x9, [x20, #ST_star]     // its result columns, until they are resolved
        str     x9, [x19, #ST_star]
        ldp     x9, x10, [x20, #ST_ncol]
        stp     x9, x10, [x19, #ST_ncol]
        bl      px_cplx_note
1:      ldr     x9, [x20, #ST_norder]   // only the last SELECT may have them
        cbnz    x9, .Lps_order
        ldr     x9, [x20, #ST_limit]
        cbnz    x9, .Lps_limit
        expect  "SELECT"
        mov     x0, #ST_SIZE
        bl      px_alloc
        str     x0, [x20, #ST_compound]
        mov     x20, x0
        str     x21, [x20, #ST_cop]
        bl      px_oneselect
        bl      px_compound_op
        mov     x21, x0
        cbnz    x21, 1b
        ldp     x9, x10, [x20, #ST_norder]
        stp     x9, x10, [x19, #ST_norder]
        stp     xzr, xzr, [x20, #ST_norder]
        ldp     x9, x10, [x20, #ST_limit]
        stp     x9, x10, [x19, #ST_limit]
        stp     xzr, xzr, [x20, #ST_limit]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lps_order:     // "ORDER BY clause should come after UNION not before"
        lit     x22, x23, "ORDER BY"
        b       1f
.Lps_limit:
        lit     x22, x23, "LIMIT"
1:      bl      px_err_start
        mov     x1, x22
        mov     x2, x23
        bl      sq_append
        lit     x1, x2, " clause should come after "
        bl      sq_append
        mov     x22, x0
        mov     x0, x21
        bl      px_compound_name
        mov     x2, x1
        mov     x1, x0
        mov     x0, x22
        bl      sq_append
        lit     x1, x2, " not before"
        bl      sq_append
        bl      px_err_end

// px_compound_op() -> x0 = CP_* for the operator at the cursor, consumed, or 0
fn px_compound_op
        accept  "UNION"
        cbz     x0, 1f
        accept  "ALL"
        cmp     x0, #0
        mov     x9, #CP_UNION
        mov     x10, #CP_ALL
        csel    x0, x10, x9, ne
        ret_fn
1:      accept  "INTERSECT"
        cbz     x0, 2f
        mov     x0, #CP_INTERSECT
        ret_fn
2:      accept  "EXCEPT"
        cbz     x0, 9f
        mov     x0, #CP_EXCEPT
9:      ret_fn

// px_compound_name(x0 CP_*) -> x0, x1 = the operator as sqlite3 names it in messages
fn px_compound_name
        cmp     x0, #CP_ALL
        b.ne    1f
        lit     x0, x1, "UNION ALL"
        ret_fn
1:      cmp     x0, #CP_INTERSECT
        b.ne    2f
        lit     x0, x1, "INTERSECT"
        ret_fn
2:      cmp     x0, #CP_EXCEPT
        b.ne    3f
        lit     x0, x1, "EXCEPT"
        ret_fn
3:      lit     x0, x1, "UNION"
        ret_fn

// px_subquery() -> x0 = (SELECT ...) as a scalar subquery, after the "("
fn px_subquery
        save    x19, x20
        bl      px_subselect
        mov     x1, x0
        mov     x0, #EK_SUBQ
        mov     x2, #0
        bl      px_node2
        mov     x19, x0
        expectop OP_RP
        mov     x0, x19
        restore x19, x20
        ret_fn

// px_insub(x0 left, x1 1 for NOT) -> x0 = left [NOT] IN (SELECT ...), after the "("
fn px_insub
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      px_subselect
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_INSUB
        bl      px_node2
        str     x20, [x0, #EX_d]
        mov     x21, x0
        expectop OP_RP
        mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// px_exists(): EXISTS (SELECT ...), the current token being the "("
fn px_exists
        save    x19, x20
        expectop OP_LP
        bl      px_subselect
        mov     x1, x0
        mov     x0, #EK_EXISTS
        mov     x2, #0
        bl      px_node2
        mov     x19, x0
        expectop OP_RP
        mov     x0, x19
        restore x19, x20
        ret_fn

// px_star_alone() -> x0 = 1 if the result columns are * and nothing else; the * is consumed
fn px_star_alone
        isop    OP_STAR
        cbz     x0, 9f
        bl      px_save
        bl      px_next
        isop    OP_COMMA
        cbz     x0, 1f
        bl      px_restore
        mov     x0, #0
        ret_fn
1:      mov     x0, #1
9:      ret_fn

// px_star() -> x0 = an EK_STAR node for * or t.* among other result columns, or 0 with nothing
// consumed
fn px_star
        save    x19, x20
        acceptop OP_STAR
        cbz     x0, 1f
        mov     x0, #EK_STAR
        mov     x1, #0
        mov     x2, #0
        bl      px_node2
        b       8f
1:      bl      px_isname
        cbz     x0, 7f
        bl      px_save
        bl      px_name
        mov     x19, x0
        mov     x20, x1
        acceptop OP_DOT
        cbz     x0, 6f
        acceptop OP_STAR
        cbz     x0, 6f
        mov     x0, #EK_STAR
        mov     x1, x19
        mov     x2, x20
        bl      px_node2
        b       8f
6:      bl      px_restore
7:      mov     x0, #0
        restore x19, x20
        ret_fn
8:      mov     x19, x0
        bl      px_cplx_note
        mov     x0, x19
        restore x19, x20
        ret_fn

// px_from_item(x0 item): table [[AS] alias] or (SELECT ...) [[AS] alias] into a FROM item
fn px_from_item
        save    x19, x20
        mov     x19, x0
        acceptop OP_LP
        cbz     x0, 1f
        bl      px_subselect
        str     x0, [x19, #FI_sub]
        expectop OP_RP
        b       2f
1:      bl      px_name
        stp     x0, x1, [x19, #FI_name]
        acceptop OP_DOT                 // main.t
        cbnz    x0, 10f
        ldp     x0, x1, [x19, #FI_name] // a WITH table: its SELECT, under its name
        bl      px_cte_use
        str     x0, [x19, #FI_sub]
        b       2f
10:
        ldp     x0, x1, [x19, #FI_name]
        lit     x2, x3, "main"
        bl      memieq
        cbnz    x0, 11f
        lit     x0, x1, "unknown database "
        ldp     x2, x3, [x19, #FI_name]
        bl      px_fail_name
11:     bl      px_name
        stp     x0, x1, [x19, #FI_name]
2:      bl      px_alias
        stp     x0, x1, [x19, #FI_alias]
        restore x19, x20
        ret_fn

// px_join() -> x0 = JT_* for the join operator at the cursor, consumed, or -1 when there is none
fn px_join
        save    x19, x20
        mov     x19, #0                 // NATURAL
        acceptop OP_COMMA
        cbz     x0, 1f
        mov     x0, #JT_INNER
        b       9f
1:      accept  "NATURAL"
        cbz     x0, 2f
        mov     x19, #JT_NATURAL
2:      accept  "LEFT"
        cbz     x0, 3f
        accept  "OUTER"
        mov     x20, #JT_LEFT
        b       6f
3:      accept  "INNER"
        cbz     x0, 4f
        mov     x20, #JT_INNER
        b       6f
4:      accept  "CROSS"
        cbz     x0, 5f
        mov     x20, #JT_CROSS
        b       6f
5:      kw      "RIGHT"
        cbnz    x0, 8f
        kw      "FULL"
        cbnz    x0, 8f
        mov     x20, #JT_INNER
        kw      "JOIN"
        cbnz    x0, 6f
        cbnz    x19, 6f                 // NATURAL alone: JOIN must follow
        mov     x0, #-1
        b       9f
6:      expect  "JOIN"
        orr     x0, x20, x19
9:      restore x19, x20
        ret_fn
8:      lit     x0, x1, "this driver joins with INNER, LEFT and CROSS JOIN only"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_refuse3

// px_from(x0 stmt): what follows FROM. One table fills ST_name and ST_alias as before; anything
// more (a join, a comma, a subquery) becomes ST_from, FROM items from the first on.
fn px_from
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        isop    OP_LP
        cbnz    x0, 1f
        bl      px_cte_at               // a WITH table is a subquery too
        cbnz    x0, 1f
        mov     x0, x19                 // a table
        bl      px_table
        bl      px_alias
        stp     x0, x1, [x19, #ST_alias]
        bl      px_join
        tbnz    x0, #63, 9f             // one table: the single-table path's form
        mov     x23, x0
        mov     x0, #FI_SIZE
        bl      px_alloc
        mov     x20, x0                 // the items
        ldp     x9, x10, [x19, #ST_name]
        stp     x9, x10, [x20, #FI_name]
        ldp     x9, x10, [x19, #ST_alias]
        stp     x9, x10, [x20, #FI_alias]
        mov     x21, #1                 // how many
        mov     x22, #1                 // room
        b       3f
1:      mov     x0, #FI_SIZE            // a subquery first
        bl      px_alloc
        mov     x20, x0
        bl      px_from_item
        mov     x21, #1
        mov     x22, #1
        bl      px_join
        mov     x23, x0
        tbnz    x23, #63, 8f
3:      mov     x0, x20                 // the next item, joined by x23
        mov     x1, x21
        mov     x2, x22
        mov     x3, #FI_SIZE
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        mov     x9, #FI_SIZE
        madd    x24, x21, x9, x20
        add     x21, x21, #1
        str     x23, [x24, #FI_join]
        mov     x0, x24
        bl      px_from_item
        accept  "ON"
        cbz     x0, 4f
        bl      px_expr
        str     x0, [x24, #FI_on]
        b       5f
4:      accept  "USING"
        cbz     x0, 5f
        add     x0, x24, #FI_using
        add     x1, x24, #FI_nusing
        bl      px_names
5:      bl      px_join
        mov     x23, x0
        tbz     x23, #63, 3b
8:      stp     x21, x20, [x19, #ST_nfrom]
        bl      px_cplx_note
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// px_group(x0 stmt): [GROUP BY expr, ...] [HAVING expr]
fn px_group
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        accept  "GROUP"
        cbz     x0, 5f
        expect  "BY"
        mov     x20, #0
        mov     x21, #0
        mov     x22, #0
1:      bl      px_expr
        mov     x23, x0
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, #8
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        str     x23, [x20, x21, lsl #3]
        add     x21, x21, #1
        acceptop OP_COMMA
        cbnz    x0, 1b
        stp     x21, x20, [x19, #ST_ngroup]
        bl      px_cplx_note
5:      accept  "HAVING"
        cbz     x0, 9f
        bl      px_expr
        str     x0, [x19, #ST_having]
        bl      px_cplx_note
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
