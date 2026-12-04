// framework/src/Database/SQLite/Parser.s
//
// SQL text to statements: a tokenizer (tokenize.c's rules) and a recursive-descent parser with
// SQLite's operator precedence (lang_expr.html), lowest first:
//
//   OR
//   AND
//   NOT
//   =  ==  !=  <>  IS [NOT]  [NOT] IN  [NOT] LIKE  [NOT] BETWEEN  ISNULL  NOTNULL  NOT NULL
//   <  <=  >  >=
//   unary -  +
//
// The statements are SELECT, INSERT, UPDATE, DELETE, CREATE TABLE, CREATE [UNIQUE] INDEX,
// DROP TABLE and DROP INDEX. Names are left as names here: Exec.s resolves them against the
// schema. Everything a statement points at is allocated from a pool (pd_stmt for statements,
// pd_schema for the schema's CREATE statements), the statement's text included, so a prepared
// statement stays valid for as long as its pool is not reset.
//
// The schema loader parses in lenient mode: an error does not abort the request but returns to
// the loader (px_try), which marks the table or index as one this driver cannot use.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set TK_EOF, 0
        .set TK_ID, 1                   // a bare word: an identifier or a keyword
        .set TK_QID, 2                  // "quoted", `quoted` or [quoted]
        .set TK_STR, 3                  // 'string'
        .set TK_INT, 4
        .set TK_FLOAT, 5
        .set TK_PARAM, 6                // ? or ?NNN (ival: NNN, or 0)
        .set TK_OP, 7                   // ival: OP_* or the character
        .set TK_BLOB, 8                 // x'hex'
        .set TK_HEX, 9                  // 0xhex (ival: the value)

        .set OP_LP, 0x28
        .set OP_RP, 0x29
        .set OP_STAR, 0x2a
        .set OP_PLUS, 0x2b
        .set OP_COMMA, 0x2c
        .set OP_MINUS, 0x2d
        .set OP_DOT, 0x2e
        .set OP_SEMI, 0x3b
        .set OP_LT, 0x3c
        .set OP_EQ, 0x3d
        .set OP_GT, 0x3e
        .set OP_NE, 0x101               // != <>
        .set OP_LE, 0x102
        .set OP_GE, 0x103
        .set OP_CONCAT, 0x104
        .set OP_LSHIFT, 0x105
        .set OP_RSHIFT, 0x106

// The current token
        .set TKF_type, 0
        .set TKF_ptr, 8                 // as written
        .set TKF_len, 16
        .set TKF_sptr, 24               // a string's or a quoted name's text, unquoted
        .set TKF_slen, 32
        .set TKF_ival, 40
        .set TKF_pos, 48                // where the next token starts looking
        .set TKF_prev, 56               // the end of the token before this one
        .set TKF_SIZE, 64

// A pool: base, bytes used, capacity
        .set PD_base, 0
        .set PD_used, 8
        .set PD_cap, 16

        .set ST_POOL, 0x200000
        .set SC_POOL, 0x100000
        .set PX_MAXUQ, 64

        .data
        .balign 8
        .global pd_stmt, pd_schema
pd_stmt:        .quad st_pool, 0, ST_POOL
pd_schema:      .quad sc_pool, 0, SC_POOL
px_pd:          .quad pd_stmt

        .bss
        .balign 16
        .global tk
tk:             .skip TKF_SIZE
tk_saved:       .skip TKF_SIZE
px_src:         .skip 8
px_send:        .skip 8
        .global px_nparam
px_nparam:      .skip 8
        .global px_lenient
px_lenient:     .skip 8
        .global px_jmp
px_jmp:         .skip 8 * 14
        .global px_cols
px_ncols:       .skip 8
px_nuq:         .skip 8
px_ipk:         .skip 8
px_tflags:      .skip 8
px_whyv:        .skip 16
px_pk:          .skip 8                 // a PRIMARY KEY was declared
        .balign 16
px_cols:        .skip CO_SIZE * SQ_MAXCOL
px_uqs:         .skip UQ_SIZE * PX_MAXUQ
        .global px_msg
px_msg:         .skip 1024
        .balign 16
st_pool:        .skip ST_POOL
sc_pool:        .skip SC_POOL

        .section .rodata
m_general:      .ascii "SQLSTATE[HY000]: General error: 1 "
        .set m_general_len, . - m_general
m_near:         .ascii "near \""
        .set m_near_len, . - m_near
m_syntax:       .ascii "\": syntax error"
        .set m_syntax_len, . - m_syntax
m_unrec:        .ascii "unrecognized token: \""
        .set m_unrec_len, . - m_unrec
m_quote:        .ascii "\""
px_opchars:     .ascii "(),;*.+-/%&~"
        .set px_opchars_len, . - px_opchars
// Words that end an expression or a name: they are never read as an alias or a column
px_reserved_words:
        .byte 3
        .ascii "ALL"
        .byte 3
        .ascii "AND"
        .byte 2
        .ascii "AS"
        .byte 3
        .ascii "ASC"
        .byte 7
        .ascii "BETWEEN"
        .byte 2
        .ascii "BY"
        .byte 4
        .ascii "CASE"
        .byte 7
        .ascii "COLLATE"
        .byte 6
        .ascii "CREATE"
        .byte 5
        .ascii "CROSS"
        .byte 6
        .ascii "DELETE"
        .byte 4
        .ascii "DESC"
        .byte 8
        .ascii "DISTINCT"
        .byte 4
        .ascii "DROP"
        .byte 4
        .ascii "ELSE"
        .byte 3
        .ascii "END"
        .byte 6
        .ascii "ESCAPE"
        .byte 6
        .ascii "EXCEPT"
        .byte 6
        .ascii "EXISTS"
        .byte 4
        .ascii "FROM"
        .byte 4
        .ascii "FULL"
        .byte 4
        .ascii "GLOB"
        .byte 5
        .ascii "GROUP"
        .byte 6
        .ascii "HAVING"
        .byte 2
        .ascii "IN"
        .byte 5
        .ascii "INDEX"
        .byte 5
        .ascii "INNER"
        .byte 6
        .ascii "INSERT"
        .byte 9
        .ascii "INTERSECT"
        .byte 4
        .ascii "INTO"
        .byte 2
        .ascii "IS"
        .byte 6
        .ascii "ISNULL"
        .byte 4
        .ascii "JOIN"
        .byte 4
        .ascii "LEFT"
        .byte 4
        .ascii "LIKE"
        .byte 5
        .ascii "LIMIT"
        .byte 7
        .ascii "NATURAL"
        .byte 3
        .ascii "NOT"
        .byte 7
        .ascii "NOTNULL"
        .byte 4
        .ascii "NULL"
        .byte 6
        .ascii "OFFSET"
        .byte 2
        .ascii "ON"
        .byte 2
        .ascii "OR"
        .byte 5
        .ascii "ORDER"
        .byte 5
        .ascii "OUTER"
        .byte 6
        .ascii "REGEXP"
        .byte 9
        .ascii "RETURNING"
        .byte 5
        .ascii "RIGHT"
        .byte 6
        .ascii "SELECT"
        .byte 3
        .ascii "SET"
        .byte 5
        .ascii "TABLE"
        .byte 4
        .ascii "THEN"
        .byte 5
        .ascii "UNION"
        .byte 6
        .ascii "UPDATE"
        .byte 5
        .ascii "USING"
        .byte 6
        .ascii "VALUES"
        .byte 4
        .ascii "WHEN"
        .byte 5
        .ascii "WHERE"
        .byte 0

        .text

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

// ---------------------------------------------------------------------------------------------
// Pools
// ---------------------------------------------------------------------------------------------

// px_pool_set(x0 pool): allocations come from it from now on
fn px_pool_set
        la      x9, px_pd
        str     x0, [x9]
        ret_fn

// px_alloc_raw(x0 n) -> x0 = n bytes, 8-byte aligned, from the current pool
fn px_alloc_raw
        la      x9, px_pd
        ldr     x9, [x9]
        ldp     x10, x11, [x9]          // base, used
        ldr     x12, [x9, #PD_cap]
        add     x13, x11, x0
        add     x13, x13, #7
        and     x13, x13, #~7
        cmp     x13, x12
        b.hi    1f
        str     x13, [x9, #PD_used]
        add     x0, x10, x11
        ret_fn
1:      sq_error "SQLSTATE[HY000]: General error: 18 string or blob too big"

// px_alloc(x0 n) -> x0 = n zeroed bytes from the current pool
fn px_alloc
        save    x19, x20
        mov     x19, x0
        bl      px_alloc_raw
        mov     x20, x0
        mov     w1, #0
        mov     x2, x19
        bl      memset
        mov     x0, x20
        restore x19, x20
        ret_fn

// px_dup(x0 src, x1 n) -> x0 = a copy in the pool, x1 = n
fn px_dup
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, x1
        bl      px_alloc_raw
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        mov     x1, x20
        restore x19, x20
        ret_fn

// px_vec(x0 array, x1 count, x2 capacity, x3 element size) -> x0 = array, x1 = capacity: room
// for one more element, doubling into a new array when it is full (the old one stays behind)
fn px_vec
        save    x19, x20
        save    x21, x22
        cmp     x1, x2
        b.lo    9f
        mov     x19, x0
        mov     x20, x1
        mov     x22, x3
        lsl     x21, x2, #1
        cmp     x21, #8
        mov     x9, #8
        csel    x21, x9, x21, lo
        mul     x0, x21, x22
        bl      px_alloc
        cbz     x20, 1f
        mov     x1, x19
        mul     x2, x20, x22
        bl      memcpy
1:      mov     x1, x21
        restore x21, x22
        restore x19, x20
        ret_fn
9:      mov     x1, x2
        restore x21, x22
        restore x19, x20
        ret_fn

// px_node(x0 kind) -> x0 = a zeroed expression node of that kind
fn px_node
        save    x19, x20
        mov     x19, x0
        mov     x0, #EX_SIZE
        bl      px_alloc
        str     x19, [x0, #EX_op]
        restore x19, x20
        ret_fn

// px_node2(x0 kind, x1 a, x2 b) -> x0 = the node
fn px_node2
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        mov     x21, x2
        bl      px_node
        stp     x20, x21, [x0, #EX_a]
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------------------------

// px_setjmp(x0 buf) -> x0 = 0 now, and the px_longjmp value when one lands here
leaf px_setjmp
        stp     x19, x20, [x0]
        stp     x21, x22, [x0, #16]
        stp     x23, x24, [x0, #32]
        stp     x25, x26, [x0, #48]
        stp     x27, x28, [x0, #64]
        stp     x29, x30, [x0, #80]
        mov     x9, sp
        str     x9, [x0, #96]
        mov     x0, #0
        ret

// px_longjmp(x0 buf, x1 value): back to where px_setjmp(buf) returned, returning value
leaf px_longjmp
        ldp     x19, x20, [x0]
        ldp     x21, x22, [x0, #16]
        ldp     x23, x24, [x0, #32]
        ldp     x25, x26, [x0, #48]
        ldp     x27, x28, [x0, #64]
        ldp     x29, x30, [x0, #80]
        ldr     x9, [x0, #96]
        mov     sp, x9
        mov     x0, x1
        ret

// px_raise(x0 message, x1 len): the error. In lenient mode, back to the schema loader.
fn px_raise
        la      x9, px_lenient
        ldr     x9, [x9]
        cbz     x9, 1f
        la      x0, px_jmp
        mov     x1, #1
        bl      px_longjmp
1:      bl      sq_fail

// px_err_start() -> x0 = px_msg after "SQLSTATE[HY000]: General error: 1 "
fn px_err_start
        la      x0, px_msg
        la      x1, m_general
        mov     x2, #m_general_len
        bl      sq_append
        ret_fn

// px_err_end(x0 cursor): raise what px_msg holds up to the cursor
fn px_err_end
        la      x9, px_msg
        sub     x1, x0, x9
        mov     x0, x9
        bl      px_raise

// px_fail_name(x0 text, x1 len, x2 name, x3 nlen): "<text><name>"
fn px_fail_name
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        bl      px_err_start
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        mov     x1, x21
        mov     x2, x22
        bl      sq_append
        bl      px_err_end

// px_fail(x0 text, x1 len): "SQLSTATE[HY000]: General error: 1 <text>"
fn px_fail
        mov     x2, #0
        mov     x3, #0
        bl      px_fail_name

// px_syntax(): near "token": syntax error, or incomplete input at the end
fn px_syntax
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cbnz    x10, 1f
        lit     x0, x1, "incomplete input"
        bl      px_fail
1:      bl      px_err_start
        la      x1, m_near
        mov     x2, #m_near_len
        bl      sq_append
        la      x9, tk
        ldp     x1, x2, [x9, #TKF_ptr]
        cmp     x2, #200
        mov     x9, #200
        csel    x2, x9, x2, hi
        bl      sq_append
        la      x1, m_syntax
        mov     x2, #m_syntax_len
        bl      sq_append
        bl      px_err_end

// px_unrecognized(x0 p, x1 n): unrecognized token: "text"
fn px_unrecognized
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      px_err_start
        la      x1, m_unrec
        mov     x2, #m_unrec_len
        bl      sq_append
        mov     x1, x19
        cmp     x20, #200
        mov     x9, #200
        csel    x2, x9, x20, hi
        bl      sq_append
        la      x1, m_quote
        mov     x2, #1
        bl      sq_append
        bl      px_err_end

// ---------------------------------------------------------------------------------------------
// The tokenizer
// ---------------------------------------------------------------------------------------------

// px_idchar(w0 c) -> x0 = 1 for a byte that continues an identifier: letters, digits, _, $ and
// anything not ASCII
leaf px_idchar
        cmp     w0, #0x80
        b.hs    1f
        cmp     w0, #'_'
        b.eq    1f
        cmp     w0, #0x24
        b.eq    1f
        sub     w9, w0, #'0'
        cmp     w9, #9
        b.ls    1f
        orr     w9, w0, #0x20
        sub     w9, w9, #'a'
        cmp     w9, #25
        b.ls    1f
        mov     x0, #0
        ret
1:      mov     x0, #1
        ret

// px_begin(x0 text, x1 len): a copy of the text in the pool, and its first token
fn px_begin
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, x19
        mov     x1, x20
        bl      px_dup
        la      x9, px_src
        str     x0, [x9]
        add     x10, x0, x20
        la      x9, px_send
        str     x10, [x9]
        la      x9, tk
        str     xzr, [x9, #TKF_type]
        str     x0, [x9, #TKF_ptr]
        str     xzr, [x9, #TKF_len]
        str     x0, [x9, #TKF_pos]
        la      x9, px_nparam
        str     xzr, [x9]
        bl      px_with_reset
        bl      px_next
        restore x19, x20
        ret_fn

// px_save() and px_restore(): one token of backtracking
fn px_save
        la      x0, tk_saved
        la      x1, tk
        mov     x2, #TKF_SIZE
        bl      memcpy
        ret_fn

fn px_restore
        la      x0, tk
        la      x1, tk_saved
        mov     x2, #TKF_SIZE
        bl      memcpy
        ret_fn

// px_unquote(x0 p, x1 n, w2 quote) -> x0, x1: the text with every doubled quote made single,
// copied into the pool only when there is one
fn px_unquote
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     w21, w2
        mov     x9, #0
1:      cmp     x9, x20
        b.hs    8f
        ldrb    w10, [x19, x9]
        add     x9, x9, #1
        cmp     w10, w21
        b.ne    1b
        mov     x0, x20                 // a doubled quote: copy
        bl      px_alloc_raw
        mov     x22, x0
        mov     x9, #0
        mov     x11, #0
2:      cmp     x9, x20
        b.hs    3f
        ldrb    w10, [x19, x9]
        strb    w10, [x22, x11]
        add     x11, x11, #1
        add     x9, x9, #1
        cmp     w10, w21
        b.ne    2b
        add     x9, x9, #1              // skip the second of the pair
        b       2b
3:      mov     x0, x22
        mov     x1, x11
        b       9f
8:      mov     x0, x19
        mov     x1, x20
9:      restore x21, x22
        restore x19, x20
        ret_fn

// px_next(): the next token into tk
fn px_next
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x24, tk
        ldp     x9, x10, [x24, #TKF_ptr]
        add     x9, x9, x10
        str     x9, [x24, #TKF_prev]
        ldr     x19, [x24, #TKF_pos]
        la      x9, px_send
        ldr     x20, [x9]
.Lnx_skip:
        cmp     x19, x20
        b.hs    .Lnx_eof
        ldrb    w21, [x19]
        cmp     w21, #' '
        b.eq    1f
        sub     w9, w21, #9
        cmp     w9, #4
        b.ls    1f
        add     x22, x19, #1            // the byte after, or 0 past the end
        mov     w23, #0
        cmp     x22, x20
        b.hs    2f
        ldrb    w23, [x22]
2:      cmp     w21, #'-'
        b.ne    3f
        cmp     w23, #'-'
        b.ne    3f
21:     cmp     x19, x20                // -- to the end of the line
        b.hs    .Lnx_skip
        ldrb    w9, [x19]
        add     x19, x19, #1
        cmp     w9, #10
        b.ne    21b
        b       .Lnx_skip
3:      cmp     w21, #'/'
        b.ne    .Lnx_token
        cmp     w23, #'*'
        b.ne    .Lnx_token
        add     x19, x19, #2            // /* to */, or to the end
31:     add     x9, x19, #1
        cmp     x9, x20
        b.hs    32f
        ldrb    w10, [x19]
        ldrb    w11, [x9]
        cmp     w10, #'*'
        b.ne    33f
        cmp     w11, #'/'
        b.ne    33f
        add     x19, x19, #2
        b       .Lnx_skip
33:     add     x19, x19, #1
        b       31b
32:     mov     x19, x20
        b       .Lnx_skip
1:      add     x19, x19, #1
        b       .Lnx_skip

.Lnx_eof:
        str     xzr, [x24, #TKF_type]
        stp     x20, xzr, [x24, #TKF_ptr]
        str     x20, [x24, #TKF_pos]
        b       .Lnx_done

.Lnx_token:
        str     x19, [x24, #TKF_ptr]
        orr     w9, w21, #0x20          // x'...' is a blob
        cmp     w9, #'x'
        b.ne    1f
        cmp     w23, #0x27
        b.eq    .Lnx_blob
1:      mov     w0, w21
        sub     w9, w21, #'0'
        cmp     w9, #9
        b.ls    .Lnx_number
        cmp     w21, #'.'
        b.ne    2f
        sub     w9, w23, #'0'
        cmp     w9, #9
        b.ls    .Lnx_number
2:      cmp     w21, #0x24              // $ continues a name but does not start one
        b.eq    3f
        bl      px_idchar
        cbnz    x0, .Lnx_ident
3:      cmp     w21, #0x27
        b.eq    .Lnx_string
        cmp     w21, #0x22
        b.eq    .Lnx_quoted
        cmp     w21, #0x60
        b.eq    .Lnx_quoted
        cmp     w21, #0x5b
        b.eq    .Lnx_bracket
        cmp     w21, #0x3f
        b.eq    .Lnx_param
        b       .Lnx_op

.Lnx_ident:
        add     x22, x19, #1
1:      cmp     x22, x20
        b.hs    2f
        ldrb    w0, [x22]
        bl      px_idchar
        cbz     x0, 2f
        add     x22, x22, #1
        b       1b
2:      mov     x9, #TK_ID
        sub     x10, x22, x19
        str     x9, [x24, #TKF_type]
        str     x10, [x24, #TKF_len]
        stp     x19, x10, [x24, #TKF_sptr]
        str     x22, [x24, #TKF_pos]
        b       .Lnx_done

.Lnx_number:
        cmp     w21, #'0'               // 0x: a hexadecimal integer (Grammar.s)
        b.ne    0f
        orr     w9, w23, #0x20
        cmp     w9, #'x'
        b.ne    0f
        mov     x0, x19
        mov     x1, x20
        bl      px_lex_hex
        mov     x22, x0
        str     x1, [x24, #TKF_ival]
        mov     x23, #TK_HEX
        b       6f
0:      mov     x22, x19
        mov     x23, #TK_INT
1:      cmp     x22, x20                // digits
        b.hs    5f
        ldrb    w9, [x22]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    2f
        add     x22, x22, #1
        b       1b
2:      ldrb    w9, [x22]
        cmp     w9, #'.'
        b.ne    3f
        cmp     x23, #TK_FLOAT          // a second point ends the number
        b.eq    5f
        mov     x23, #TK_FLOAT
        add     x22, x22, #1
        b       1b
3:      orr     w9, w9, #0x20
        cmp     w9, #'e'
        b.ne    5f
        add     x10, x22, #1
        cmp     x10, x20
        b.hs    5f
        ldrb    w9, [x10]
        cmp     w9, #'+'
        b.eq    31f
        cmp     w9, #'-'
        b.ne    32f
31:     add     x10, x10, #1
        cmp     x10, x20
        b.hs    5f
        ldrb    w9, [x10]
32:     sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    5f
        mov     x23, #TK_FLOAT
        mov     x22, x10
4:      cmp     x22, x20
        b.hs    5f
        ldrb    w9, [x22]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    5f
        add     x22, x22, #1
        b       4b
5:      cmp     x22, x20                // 12abc is not a number
        b.hs    6f
        ldrb    w0, [x22]
        bl      px_idchar
        cbz     x0, 6f
1:      add     x22, x22, #1
        cmp     x22, x20
        b.hs    2f
        ldrb    w0, [x22]
        bl      px_idchar
        cbnz    x0, 1b
2:      mov     x0, x19
        sub     x1, x22, x19
        bl      px_unrecognized
6:      str     x23, [x24, #TKF_type]
        sub     x10, x22, x19
        str     x10, [x24, #TKF_len]
        stp     x19, x10, [x24, #TKF_sptr]
        str     x22, [x24, #TKF_pos]
        b       .Lnx_done

.Lnx_string:
        mov     w21, #0x27
        mov     x23, #TK_STR
        b       .Lnx_delimited
.Lnx_quoted:
        mov     x23, #TK_QID
.Lnx_delimited:
        add     x22, x19, #1
1:      cmp     x22, x20
        b.hs    .Lnx_unterminated
        ldrb    w9, [x22]
        add     x22, x22, #1
        cmp     w9, w21
        b.ne    1b
        cmp     x22, x20                // a doubled quote is one quote
        b.hs    2f
        ldrb    w9, [x22]
        cmp     w9, w21
        b.ne    2f
        add     x22, x22, #1
        b       1b
2:      str     x23, [x24, #TKF_type]
        sub     x10, x22, x19
        str     x10, [x24, #TKF_len]
        str     x22, [x24, #TKF_pos]
        add     x0, x19, #1
        sub     x1, x10, #2
        mov     w2, w21
        bl      px_unquote
        stp     x0, x1, [x24, #TKF_sptr]
        b       .Lnx_done
.Lnx_unterminated:
        mov     x0, x19
        sub     x1, x20, x19
        bl      px_unrecognized

.Lnx_bracket:
        add     x22, x19, #1
1:      cmp     x22, x20
        b.hs    .Lnx_unterminated
        ldrb    w9, [x22]
        add     x22, x22, #1
        cmp     w9, #0x5d
        b.ne    1b
        mov     x9, #TK_QID
        str     x9, [x24, #TKF_type]
        sub     x10, x22, x19
        str     x10, [x24, #TKF_len]
        str     x22, [x24, #TKF_pos]
        add     x9, x19, #1
        sub     x10, x10, #2
        stp     x9, x10, [x24, #TKF_sptr]
        b       .Lnx_done

.Lnx_blob:
        add     x22, x19, #2
1:      cmp     x22, x20
        b.hs    .Lnx_unterminated
        ldrb    w9, [x22]
        add     x22, x22, #1
        cmp     w9, #0x27
        b.ne    1b
        sub     x10, x22, x19           // x' + digits + '
        sub     x23, x10, #3            // hex digits
        tbnz    x23, #0, 8f
        mov     x9, #TK_BLOB
        str     x9, [x24, #TKF_type]
        str     x10, [x24, #TKF_len]
        str     x22, [x24, #TKF_pos]
        lsr     x0, x23, #1
        bl      px_alloc_raw
        stp     x0, xzr, [x24, #TKF_sptr]
        lsr     x9, x23, #1
        str     x9, [x24, #TKF_slen]
        add     x10, x19, #2            // the digits
        mov     x11, #0
2:      cmp     x11, x23
        b.hs    .Lnx_done
        ldrb    w12, [x10, x11]
        add     x11, x11, #1
        ldrb    w13, [x10, x11]
        add     x11, x11, #1
        mov     w14, w12
        bl      .Lhex
        cbz     x15, 8f
        mov     w12, w14
        mov     w14, w13
        bl      .Lhex
        cbz     x15, 8f
        orr     w12, w14, w12, lsl #4
        sub     x9, x11, #2
        lsr     x9, x9, #1
        strb    w12, [x0, x9]
        b       2b
8:      mov     x0, x19
        sub     x1, x22, x19
        bl      px_unrecognized
.Lhex:  // w14: a hex digit in, its value out; x15 = 0 if it was not one. Clobbers w16.
        mov     x15, #1
        sub     w16, w14, #'0'
        cmp     w16, #9
        b.ls    1f
        orr     w16, w14, #0x20
        sub     w16, w16, #'a'
        cmp     w16, #5
        b.hi    2f
        add     w16, w16, #10
1:      mov     w14, w16
        ret
2:      mov     x15, #0
        ret

.Lnx_param:
        add     x22, x19, #1
        mov     x23, #0
        mov     x10, #10
1:      cmp     x22, x20
        b.hs    2f
        ldrb    w9, [x22]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    2f
        madd    x23, x23, x10, x9
        add     x22, x22, #1
        mov     x9, #32766
        cmp     x23, x9
        b.ls    1b
        mov     x0, x19
        sub     x1, x22, x19
        bl      px_unrecognized
2:      mov     x9, #TK_PARAM
        str     x9, [x24, #TKF_type]
        sub     x10, x22, x19
        str     x10, [x24, #TKF_len]
        str     x23, [x24, #TKF_ival]
        str     x22, [x24, #TKF_pos]
        b       .Lnx_done

.Lnx_op:
        mov     x9, #TK_OP
        str     x9, [x24, #TKF_type]
        mov     x10, #1                 // its length
        mov     x11, x21                // its code
        cmp     w21, #OP_EQ
        b.ne    1f
        cmp     w23, #OP_EQ
        cinc    x10, x10, eq
        b       .Lnx_opdone
1:      cmp     w21, #OP_LT
        b.ne    2f
        cmp     w23, #OP_EQ
        b.ne    11f
        mov     x10, #2
        mov     x11, #OP_LE
        b       .Lnx_opdone
11:     cmp     w23, #OP_GT
        b.ne    12f
        mov     x10, #2
        mov     x11, #OP_NE
        b       .Lnx_opdone
12:     cmp     w23, #OP_LT
        b.ne    .Lnx_opdone
        mov     x10, #2
        mov     x11, #OP_LSHIFT
        b       .Lnx_opdone
2:      cmp     w21, #OP_GT
        b.ne    3f
        cmp     w23, #OP_EQ
        b.ne    21f
        mov     x10, #2
        mov     x11, #OP_GE
        b       .Lnx_opdone
21:     cmp     w23, #OP_GT
        b.ne    .Lnx_opdone
        mov     x10, #2
        mov     x11, #OP_RSHIFT
        b       .Lnx_opdone
3:      cmp     w21, #0x21
        b.ne    4f
        cmp     w23, #OP_EQ
        b.ne    .Lnx_illegal
        mov     x10, #2
        mov     x11, #OP_NE
        b       .Lnx_opdone
4:      cmp     w21, #0x7c
        b.ne    5f
        cmp     w23, #0x7c
        b.ne    .Lnx_opdone
        mov     x10, #2
        mov     x11, #OP_CONCAT
        b       .Lnx_opdone
5:      la      x0, px_opchars
        mov     x1, #px_opchars_len
        mov     w2, w21
        bl      memchr
        tbnz    x0, #63, .Lnx_illegal
        mov     x10, #1                 // memchr used x10
        mov     x11, x21
.Lnx_opdone:
        str     x10, [x24, #TKF_len]
        str     x11, [x24, #TKF_ival]
        add     x9, x19, x10
        str     x9, [x24, #TKF_pos]
        b       .Lnx_done
.Lnx_illegal:
        mov     x0, x19
        mov     x1, #1
        bl      px_unrecognized

.Lnx_done:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Matching tokens
// ---------------------------------------------------------------------------------------------

// px_kw(x0 word, x1 len) -> x0 = 1 if the current token is that keyword (any case)
fn px_kw
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_ID
        b.ne    1f
        mov     x2, x0
        mov     x3, x1
        ldp     x0, x1, [x9, #TKF_ptr]
        bl      memieq
        ret_fn
1:      mov     x0, #0
        ret_fn

// px_accept(x0 word, x1 len) -> x0 = 1 if it was the keyword, and then it is consumed
fn px_accept
        bl      px_kw
        cbz     x0, 1f
        bl      px_next
        mov     x0, #1
1:      ret_fn

// px_expect(x0 word, x1 len): the keyword, or a syntax error
fn px_expect
        bl      px_accept
        cbz     x0, 1f
        ret_fn
1:      bl      px_syntax

// px_isop(x0 code) -> x0 = 1 if the current token is that operator
fn px_isop
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_OP
        b.ne    1f
        ldr     x10, [x9, #TKF_ival]
        cmp     x10, x0
        cset    x0, eq
        ret_fn
1:      mov     x0, #0
        ret_fn

fn px_acceptop
        bl      px_isop
        cbz     x0, 1f
        bl      px_next
        mov     x0, #1
1:      ret_fn

fn px_expectop
        bl      px_acceptop
        cbz     x0, 1f
        ret_fn
1:      bl      px_syntax

// px_reserved() -> x0 = 1 if the current token is a word that cannot be a name
fn px_reserved
        save    x19, x20
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_ID
        b.ne    8f
        la      x19, px_reserved_words
1:      ldrb    w20, [x19], #1
        cbz     w20, 8f
        mov     x0, x19
        mov     x1, x20
        bl      px_kw
        cbnz    x0, 9f
        add     x19, x19, x20
        b       1b
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// px_isname() -> x0 = 1 if the current token can be a name
fn px_isname
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_QID
        b.eq    1f
        cmp     x10, #TK_ID
        b.ne    2f
        bl      px_reserved
        eor     x0, x0, #1
        ret_fn
1:      mov     x0, #1
        ret_fn
2:      mov     x0, #0
        ret_fn

// px_name() -> x0, x1 = a name (unquoted), consumed. A 'string' is a name here too, as SQLite
// allows.
fn px_name
        save    x19, x20
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_STR
        b.eq    1f
        bl      px_isname
        cbz     x0, 2f
1:      la      x9, tk
        ldp     x19, x20, [x9, #TKF_sptr]
        bl      px_next
        mov     x0, x19
        mov     x1, x20
        restore x19, x20
        ret_fn
2:      bl      px_syntax

// px_alias() -> x0, x1 = [AS] name, or x0 = 0 when there is none
fn px_alias
        accept  "AS"
        cbz     x0, 1f
        bl      px_name
        ret_fn
1:      la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_STR
        b.eq    2f
        bl      px_isname
        cbz     x0, 3f
2:      bl      px_name
        ret_fn
3:      mov     x0, #0
        mov     x1, #0
        ret_fn

// px_end(): an optional semicolon, then the end of the text
fn px_end
        acceptop OP_SEMI
        la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cbnz    x10, 1f
        ret_fn
1:      bl      px_syntax

// px_skip_group(): the current token is "(": skip to past its ")"
fn px_skip_group
        save    x19, x20
        mov     x19, #0
1:      la      x9, tk
        ldr     x10, [x9, #TKF_type]
        cbz     x10, 9f
        isop    OP_LP
        cbz     x0, 2f
        add     x19, x19, #1
        b       3f
2:      isop    OP_RP
        cbz     x0, 3f
        sub     x19, x19, #1
        cbnz    x19, 3f
        bl      px_next
        restore x19, x20
        ret_fn
3:      bl      px_next
        b       1b
9:      bl      px_syntax

// ---------------------------------------------------------------------------------------------
// Expressions
// ---------------------------------------------------------------------------------------------

// px_lit(x0 type, x1 i, x2 n) -> x0 = a literal node holding that value
fn px_lit
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, #SV_SIZE
        bl      px_alloc
        str     x19, [x0, #SV_type]
        stp     x20, x21, [x0, #SV_i]
        mov     x1, x0
        mov     x0, #EK_LIT
        mov     x2, #0
        bl      px_node2
        restore x21, x22
        restore x19, x20
        ret_fn

// px_expr() -> x0 = the expression at the current token
fn px_expr
        bl      px_or
        ret_fn

fn px_or
        save    x19, x20
        bl      px_and
        mov     x19, x0
1:      accept  "OR"
        cbz     x0, 9f
        bl      px_and
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_OR
        bl      px_node2
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

fn px_and
        save    x19, x20
        bl      px_not
        mov     x19, x0
1:      accept  "AND"
        cbz     x0, 9f
        bl      px_not
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_AND
        bl      px_node2
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

fn px_not
        accept  "NOT"
        cbz     x0, 1f
        bl      px_not
        mov     x1, x0
        mov     x0, #EK_NOT
        mov     x2, #0
        bl      px_node2
        ret_fn
1:      bl      px_eq
        ret_fn

// px_cmp(x0 CMP_*, x1 left, x2 right) -> x0 = the comparison node
fn px_cmp
        save    x19, x20
        mov     x19, x0
        mov     x0, #EK_CMP
        bl      px_node2
        str     x19, [x0, #EX_c]
        restore x19, x20
        ret_fn

// px_isnull(x0 operand, x1 1 for NOT NULL) -> x0 = the node
fn px_isnull
        save    x19, x20
        mov     x19, x1
        mov     x1, x0
        mov     x0, #EK_ISNULL
        mov     x2, #0
        bl      px_node2
        str     x19, [x0, #EX_c]
        restore x19, x20
        ret_fn

fn px_eq
        save    x19, x20
        save    x21, x22
        bl      px_rel
        mov     x19, x0
.Leq_loop:
        mov     x20, #CMP_EQ
        isop    OP_EQ
        cbnz    x0, 1f
        mov     x20, #CMP_NE
        isop    OP_NE
        cbz     x0, 2f
1:      bl      px_next
        bl      px_rel
        mov     x2, x0
        mov     x1, x19
        mov     x0, x20
        bl      px_cmp
        mov     x19, x0
        b       .Leq_loop
2:      accept  "IS"
        cbz     x0, 3f
        accept  "NOT"
        mov     x20, x0
        accept  "NULL"
        cbz     x0, 21f
        mov     x0, x19
        mov     x1, x20
        bl      px_isnull
        mov     x19, x0
        b       .Leq_loop
21:     bl      px_rel
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_IS
        bl      px_node2
        str     x20, [x0, #EX_c]
        mov     x19, x0
        b       .Leq_loop
3:      accept  "ISNULL"
        cbz     x0, 4f
        mov     x0, x19
        mov     x1, #0
        bl      px_isnull
        mov     x19, x0
        b       .Leq_loop
4:      accept  "NOTNULL"
        cbz     x0, 5f
        mov     x0, x19
        mov     x1, #1
        bl      px_isnull
        mov     x19, x0
        b       .Leq_loop
5:      mov     x20, #0                 // NOT
        kw      "NOT"
        cbz     x0, 6f
        bl      px_save
        bl      px_next
        mov     x20, #1
        accept  "NULL"
        cbz     x0, 6f
        mov     x0, x19
        mov     x1, #1
        bl      px_isnull
        mov     x19, x0
        b       .Leq_loop
6:      accept  "IN"
        cbz     x0, 7f
        mov     x0, x19
        mov     x1, x20
        bl      px_in
        mov     x19, x0
        b       .Leq_loop
7:      accept  "LIKE"
        cbz     x0, 8f
        bl      px_rel
        mov     x2, x0
        mov     x1, x19
        mov     x0, #EK_LIKE
        bl      px_node2
        mov     x19, x0
        str     x20, [x19, #EX_c]
        accept  "ESCAPE"
        cbz     x0, .Leq_loop
        bl      px_rel
        str     x0, [x19, #EX_d]
        b       .Leq_loop
8:      accept  "BETWEEN"
        cbz     x0, 10f
        bl      px_rel
        mov     x2, x0
        mov     x1, x19
        mov     x0, #CMP_GE
        bl      px_cmp
        mov     x21, x0
        expect  "AND"
        bl      px_rel
        mov     x2, x0
        mov     x1, x19
        mov     x0, #CMP_LE
        bl      px_cmp
        mov     x2, x0
        mov     x1, x21
        mov     x0, #EK_AND
        bl      px_node2
        mov     x19, x0
        cbz     x20, .Leq_loop
        mov     x1, x19
        mov     x0, #EK_NOT
        mov     x2, #0
        bl      px_node2
        mov     x19, x0
        b       .Leq_loop
10:     cbz     x20, 11f                // NOT and then none of these: it was not ours
        bl      px_restore
11:     mov     x0, x19
        restore x21, x22
        restore x19, x20
        ret_fn

// px_in(x0 left, x1 not) -> x0 = left [NOT] IN (list)
fn px_in
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        expectop OP_LP
        mov     x21, #0                 // the list
        mov     x22, #0                 // its length
        mov     x23, #0                 // capacity
        acceptop OP_RP
        cbnz    x0, 3f
        bl      px_kw_select
        cbz     x0, 1f
        mov     x0, x19                 // IN (SELECT ...): Grammar.s
        mov     x1, x20
        bl      px_insub
        b       4f
1:      bl      px_expr
        mov     x24, x0
        mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        mov     x3, #8
        bl      px_vec
        mov     x21, x0
        mov     x23, x1
        str     x24, [x21, x22, lsl #3]
        add     x22, x22, #1
        acceptop OP_COMMA
        cbnz    x0, 1b
        expectop OP_RP
3:      mov     x0, #EK_IN
        mov     x1, x19
        mov     x2, x21
        bl      px_node2
        str     x22, [x0, #EX_c]
        str     x20, [x0, #EX_d]
4:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

fn px_rel
        save    x19, x20
        bl      px_bitop
        mov     x19, x0
1:      mov     x20, #CMP_LT
        isop    OP_LT
        cbnz    x0, 2f
        mov     x20, #CMP_LE
        isop    OP_LE
        cbnz    x0, 2f
        mov     x20, #CMP_GT
        isop    OP_GT
        cbnz    x0, 2f
        mov     x20, #CMP_GE
        isop    OP_GE
        cbz     x0, 9f
2:      bl      px_next
        bl      px_bitop
        mov     x2, x0
        mov     x1, x19
        mov     x0, x20
        bl      px_cmp
        mov     x19, x0
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// px_unary(): - and + in front; a minus in front of a number makes a negative literal
fn px_unary
        save    x19, x20
        acceptop OP_PLUS
        cbz     x0, 1f
        bl      px_unary
        b       9f
1:      acceptop OP_MINUS
        cbz     x0, 2f
        bl      px_intmin               // -9223372036854775808 (Grammar.s)
        cbnz    x0, 9f
        bl      px_unary
        mov     x19, x0
        ldr     x9, [x19, #EX_op]
        cmp     x9, #EK_LIT
        b.ne    5f
        ldr     x10, [x19, #EX_a]
        ldr     x9, [x10, #SV_type]
        cmp     x9, #SV_INT
        b.ne    3f
        ldr     x11, [x10, #SV_i]
        negs    x11, x11
        b.vs    5f                      // -(-2^63) is not an INTEGER
        str     x11, [x10, #SV_i]
        mov     x0, x19
        b       9f
3:      cmp     x9, #SV_REAL
        b.ne    5f
        ldr     d0, [x10, #SV_i]
        fneg    d0, d0
        str     d0, [x10, #SV_i]
        mov     x0, x19
        b       9f
5:      mov     x1, x19
        mov     x0, #EK_NEG
        mov     x2, #0
        bl      px_node2
        b       9f
2:      acceptop 0x7e                   // ~
        cbz     x0, 6f
        bl      px_unary
        mov     x1, x0
        mov     x0, #EK_BITNOT
        mov     x2, #0
        bl      px_node2
        b       9f
6:      bl      px_primary
9:      restore x19, x20
        ret_fn

fn px_primary
        save    x19, x20
        save    x21, x22
        la      x19, tk
        ldr     x20, [x19, #TKF_type]
        cmp     x20, #TK_INT
        b.eq    .Lpr_number
        cmp     x20, #TK_FLOAT
        b.eq    .Lpr_number
        cmp     x20, #TK_STR
        b.eq    .Lpr_string
        cmp     x20, #TK_BLOB
        b.eq    .Lpr_blob
        cmp     x20, #TK_PARAM
        b.eq    .Lpr_param
        isop    OP_LP
        cbnz    x0, .Lpr_group
        accept  "NULL"
        cbnz    x0, .Lpr_null
        bl      px_isname
        cbnz    x0, .Lpr_name
        bl      px_keyword_expr         // CASE, EXISTS (Grammar.s), or a syntax error
        b       .Lpr_done

.Lpr_number:
        ldp     x0, x1, [x19, #TKF_ptr]
        mov     x2, #1
        bl      sv_parse_num
        cbnz    x0, 1f
        bl      px_syntax
1:      mov     x2, #0
        bl      px_lit
        mov     x20, x0
        bl      px_next
        mov     x0, x20
        b       .Lpr_done
.Lpr_string:
        mov     x0, #SV_TEXT
        b       1f
.Lpr_blob:
        mov     x0, #SV_BLOB
1:      ldp     x1, x2, [x19, #TKF_sptr]
        bl      px_lit
        mov     x20, x0
        bl      px_next
        mov     x0, x20
        b       .Lpr_done
.Lpr_null:
        mov     x0, #SV_NULL
        mov     x1, #0
        mov     x2, #0
        bl      px_lit
        b       .Lpr_done
.Lpr_param:
        ldr     x20, [x19, #TKF_ival]   // ?NNN, or the next number after the largest so far
        la      x9, px_nparam
        ldr     x10, [x9]
        cbnz    x20, 1f
        add     x20, x10, #1
1:      cmp     x20, x10
        csel    x10, x20, x10, hi
        str     x10, [x9]
        bl      px_next
        mov     x0, #EK_PARAM
        sub     x1, x20, #1
        mov     x2, #0
        bl      px_node2
        b       .Lpr_done
.Lpr_group:
        bl      px_next
        bl      px_kw_select
        cbz     x0, 1f
        bl      px_subquery             // (SELECT ...): Grammar.s
        b       .Lpr_done
1:      bl      px_expr
        mov     x20, x0
        expectop OP_RP
        mov     x0, x20
        b       .Lpr_done
.Lpr_name:
        ldp     x20, x21, [x19, #TKF_sptr]
        ldr     x22, [x19, #TKF_type]   // a bare word may be a function
        bl      px_next
        isop    OP_LP
        cbz     x0, 2f
        cmp     x22, #TK_ID
        b.ne    2f
        mov     x0, x20                 // a function call (Grammar.s)
        mov     x1, x21
        bl      px_call
        b       .Lpr_done
2:      cmp     x22, #TK_ID             // CURRENT_TIMESTAMP and the like
        b.ne    3f
        mov     x0, x20
        mov     x1, x21
        bl      px_current
        cbnz    x0, .Lpr_done
3:      mov     x0, #EK_NAME
        mov     x1, x20
        mov     x2, x21
        bl      px_node2
        mov     x22, x0
        acceptop OP_DOT
        cbz     x0, 4f
        bl      px_name                 // table.column: the first was the qualifier
        stp     x0, x1, [x22, #EX_a]
        stp     x20, x21, [x22, #EX_c]
4:      mov     x0, x22
.Lpr_done:
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Statements
// ---------------------------------------------------------------------------------------------

// px_statement(x0 text, x1 len) -> x0 = the statement, parsed but not resolved
fn px_statement
        save    x19, x20
        bl      px_begin
        mov     x0, #ST_SIZE
        bl      px_alloc
        mov     x19, x0
        accept  "WITH"                  // Grammar.s
        cbz     x0, 0f
        bl      px_with_statement
0:      accept  "SELECT"
        cbz     x0, 1f
        mov     x0, x19
        bl      px_select
        b       8f
1:      accept  "INSERT"
        cbz     x0, 2f
        mov     x0, x19
        bl      px_insert
        b       8f
2:      accept  "UPDATE"
        cbz     x0, 3f
        mov     x0, x19
        bl      px_update
        b       8f
3:      accept  "DELETE"
        cbz     x0, 4f
        mov     x0, x19
        bl      px_delete
        b       8f
4:      accept  "CREATE"
        cbz     x0, 5f
        accept  "UNIQUE"
        str     x0, [x19, #ST_unique]
        accept  "TABLE"
        cbz     x0, 41f
        ldr     x9, [x19, #ST_unique]
        cbnz    x9, 7f
        mov     x0, x19
        bl      px_create_table
        b       8f
41:     expect  "INDEX"
        mov     x0, x19
        bl      px_create_index
        b       8f
5:      accept  "DROP"
        cbz     x0, 6f
        mov     x9, #SK_DROP_TABLE
        accept  "TABLE"
        cbnz    x0, 51f
        expect  "INDEX"
        mov     x9, #SK_DROP_INDEX
        b       52f
51:     mov     x9, #SK_DROP_TABLE
52:     str     x9, [x19, #ST_kind]
        accept  "IF"
        cbz     x0, 53f
        expect  "EXISTS"
        mov     x9, #1
        str     x9, [x19, #ST_ifx]
53:     mov     x0, x19
        bl      px_table
        b       8f
6:      mov     x0, x19                 // BEGIN, COMMIT, ROLLBACK, SAVEPOINT, RELEASE, PRAGMA, ALTER
        bl      px_statement_more
        cbnz    x0, 8f
7:      bl      px_syntax
8:      bl      px_end
        la      x9, px_nparam
        ldr     x9, [x9]
        str     x9, [x19, #ST_nparam]
        mov     x0, x19
        restore x19, x20
        ret_fn

// px_where(x0 stmt): [WHERE expr]
fn px_where
        save    x19, x20
        mov     x19, x0
        accept  "WHERE"
        cbz     x0, 9f
        bl      px_expr
        str     x0, [x19, #ST_where]
9:      restore x19, x20
        ret_fn

// px_table(x0 stmt): the table's name and an optional alias
fn px_table
        save    x19, x20
        mov     x19, x0
        bl      px_name
        stp     x0, x1, [x19, #ST_name]
        acceptop OP_DOT                    // main.users
        cbz     x0, 1f
        ldp     x0, x1, [x19, #ST_name]
        lit     x2, x3, "main"
        bl      memieq
        cbnz    x0, 2f
        lit     x0, x1, "unknown database "
        ldp     x2, x3, [x19, #ST_name]
        bl      px_fail_name
2:      bl      px_name
        stp     x0, x1, [x19, #ST_name]
1:      restore x19, x20
        ret_fn

// px_oneselect(x0 stmt): one SELECT, after the keyword (px_select: a compound of them)
// SELECT [ALL] (* | result [[AS] alias], ...) [FROM table [[AS] alias]] [WHERE expr]
//        [ORDER BY expr [ASC|DESC], ...] [LIMIT expr [(OFFSET | ,) expr]]
fn px_oneselect
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        bl      px_select_begin         // Grammar.s: what needs the general executor
        stp     x0, x1, [sp, #-16]!
        mov     x9, #SK_SELECT
        str     x9, [x19, #ST_kind]
        accept  "ALL"
        accept  "DISTINCT"
        str     x0, [x19, #ST_distinct]
        cbz     x0, 1f
        bl      px_cplx_note
1:      bl      px_star_alone
        cbz     x0, 2f
        mov     x9, #1
        str     x9, [x19, #ST_star]
        b       .Lsel_from
2:      mov     x20, #0                 // result columns
        mov     x21, #0
        mov     x22, #0
3:      bl      px_star                 // * or t.* among others
        mov     x24, x0
        cbnz    x24, 31f
        la      x9, tk
        ldr     x23, [x9, #TKF_ptr]     // where the expression's text starts
        bl      px_expr
        mov     x24, x0
31:     mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, #RC_SIZE
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        mov     x9, #RC_SIZE
        madd    x25, x21, x9, x20
        str     x24, [x25, #RC_expr]
        ldr     x9, [x24, #EX_op]
        cmp     x9, #EK_STAR
        b.eq    4f
        la      x9, tk
        ldr     x10, [x9, #TKF_prev]
        sub     x10, x10, x23
        stp     x23, x10, [x25, #RC_name]
        bl      px_alias
        cbz     x0, 4f
        stp     x0, x1, [x25, #RC_name]
        mov     x9, #1
        str     x9, [x25, #RC_alias]
4:      add     x21, x21, #1
        acceptop OP_COMMA
        cbnz    x0, 3b
        stp     x21, x20, [x19, #ST_ncol]
        ldr     x9, [x20, #RC_expr]     // count(*) alone
        ldr     x10, [x9, #EX_op]
        cmp     x10, #EK_COUNT
        b.ne    .Lsel_from
        cmp     x21, #1
        b.ne    .Lsel_from
        mov     x9, #1
        str     x9, [x19, #ST_count]
.Lsel_from:
        accept  "FROM"
        cbz     x0, 5f
        mov     x0, x19
        bl      px_from                 // Grammar.s
5:      mov     x0, x19
        bl      px_where
        mov     x0, x19
        bl      px_group                // Grammar.s
6:      accept  "ORDER"
        cbz     x0, .Lsel_limit
        expect  "BY"
        mov     x20, #0
        mov     x21, #0
        mov     x22, #0
7:      bl      px_expr
        mov     x24, x0
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, #16
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        add     x25, x20, x21, lsl #4
        str     x24, [x25]
        accept  "DESC"
        str     x0, [x25, #8]
        cbnz    x0, 8f
        accept  "ASC"
8:      add     x21, x21, #1
        acceptop OP_COMMA
        cbnz    x0, 7b
        stp     x21, x20, [x19, #ST_norder]
.Lsel_limit:
        accept  "LIMIT"
        cbz     x0, 9f
        bl      px_expr
        str     x0, [x19, #ST_limit]
        accept  "OFFSET"
        cbz     x0, 81f
        bl      px_expr
        str     x0, [x19, #ST_offset]
        b       9f
81:     acceptop OP_COMMA                    // LIMIT offset, count
        cbz     x0, 9f
        ldr     x9, [x19, #ST_limit]
        str     x9, [x19, #ST_offset]
        bl      px_expr
        str     x0, [x19, #ST_limit]
9:      ldp     x1, x2, [sp], #16
        mov     x0, x19
        bl      px_select_end
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// px_names(x0 &array, x1 &count): ( name, ... ) as (pointer, length) pairs
fn px_names
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x23, x0
        mov     x24, x1
        expectop OP_LP
        mov     x19, #0
        mov     x20, #0
        mov     x21, #0
1:      mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, #16
        bl      px_vec
        mov     x19, x0
        mov     x21, x1
        bl      px_name
        add     x9, x19, x20, lsl #4
        stp     x0, x1, [x9]
        add     x20, x20, #1
        acceptop OP_COMMA
        cbnz    x0, 1b
        expectop OP_RP
        str     x19, [x23]
        str     x20, [x24]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// INSERT [OR action] INTO table [AS alias] [(column, ...)] VALUES (expr, ...), ... and the
// other sources and clauses Upsert.s reads
fn px_insert
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x9, #SK_INSERT
        str     x9, [x19, #ST_kind]
        mov     x0, x19
        bl      px_insert_head          // [OR action] INTO table [AS alias] (Upsert.s)
        isop    OP_LP
        cbz     x0, 1f
        add     x0, x19, #ST_cols
        add     x1, x19, #ST_ncol
        bl      px_names
1:      mov     x0, x19
        bl      px_insert_source        // SELECT ..., DEFAULT VALUES (Upsert.s)
        cbnz    x0, 8f
        expect  "VALUES"
        mov     x20, #0                 // rows
        mov     x21, #0
        mov     x22, #0
        mov     x26, #-1                // values per row
2:      expectop OP_LP
        mov     x23, #0                 // this row's values
        mov     x24, #0
        mov     x25, #0
3:      bl      px_expr
        str     x0, [sp, #-16]!
        mov     x0, x23
        mov     x1, x24
        mov     x2, x25
        mov     x3, #8
        bl      px_vec
        mov     x23, x0
        mov     x25, x1
        ldr     x9, [sp], #16
        str     x9, [x23, x24, lsl #3]
        add     x24, x24, #1
        acceptop OP_COMMA
        cbnz    x0, 3b
        expectop OP_RP
        tbnz    x26, #63, 4f
        cmp     x24, x26
        b.eq    4f
        lit     x0, x1, "all VALUES must have the same number of terms"
        bl      px_fail
4:      mov     x26, x24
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
        cbnz    x0, 2b
        stp     x21, x20, [x19, #ST_nrows]
        str     x26, [x19, #ST_nvals]
8:      mov     x0, x19
        bl      px_insert_tail          // ON CONFLICT ... (Upsert.s)
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// UPDATE table SET column = expr, ... [WHERE expr]
fn px_update
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x9, #SK_UPDATE
        str     x9, [x19, #ST_kind]
        mov     x0, x19
        bl      px_table
        bl      px_alias
        stp     x0, x1, [x19, #ST_alias]
        expect  "SET"
        mov     x20, #0
        mov     x21, #0
        mov     x22, #0
1:      mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, #AS_SIZE
        bl      px_vec
        mov     x20, x0
        mov     x22, x1
        add     x23, x20, x21, lsl #5
        bl      px_name
        stp     x0, x1, [x23, #AS_name]
        expectop OP_EQ
        bl      px_expr
        str     x0, [x23, #AS_expr]
        add     x21, x21, #1
        acceptop OP_COMMA
        cbnz    x0, 1b
        stp     x21, x20, [x19, #ST_ncol]
        mov     x0, x19
        bl      px_where
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// DELETE FROM table [WHERE expr]
fn px_delete
        save    x19, x20
        mov     x19, x0
        mov     x9, #SK_DELETE
        str     x9, [x19, #ST_kind]
        expect  "FROM"
        mov     x0, x19
        bl      px_table
        bl      px_alias
        stp     x0, x1, [x19, #ST_alias]
        mov     x0, x19
        bl      px_where
        restore x19, x20
        ret_fn

// px_ifnx(x0 stmt): [IF NOT EXISTS]
fn px_ifnx
        save    x19, x20
        mov     x19, x0
        accept  "IF"
        cbz     x0, 9f
        expect  "NOT"
        expect  "EXISTS"
        mov     x9, #1
        str     x9, [x19, #ST_ifx]
9:      restore x19, x20
        ret_fn

// px_text_end(x0 stmt): ST_tlen runs from ST_text to the end of the last token
fn px_text_end
        la      x9, tk
        ldr     x10, [x9, #TKF_prev]
        ldr     x11, [x0, #ST_text]
        sub     x10, x10, x11
        str     x10, [x0, #ST_tlen]
        ret_fn

// px_why(x0 flag, x1 text, x2 len): the table is restricted, and this is the first reason
fn px_why
        la      x9, px_tflags
        ldr     x10, [x9]
        orr     x10, x10, x0
        str     x10, [x9]
        la      x9, px_whyv
        ldr     x10, [x9]
        cbnz    x10, 1f
        stp     x1, x2, [x9]
1:      ret_fn

// px_affinity(x0 type, x1 len) -> x0 = AFF_*: datatype3.html, 3.1
fn px_affinity
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, #AFF_BLOB
        cbz     x20, 9f
        lit     x2, x3, "INT"
        bl      .Lcontains
        mov     x9, #AFF_INTEGER
        cbnz    x0, 8f
        lit     x2, x3, "CHAR"
        bl      .Lcontains
        cbnz    x0, 1f
        lit     x2, x3, "CLOB"
        bl      .Lcontains
        cbnz    x0, 1f
        lit     x2, x3, "TEXT"
        bl      .Lcontains
        cbz     x0, 2f
1:      mov     x9, #AFF_TEXT
        b       8f
2:      lit     x2, x3, "BLOB"
        bl      .Lcontains
        mov     x9, #AFF_BLOB
        cbnz    x0, 8f
        lit     x2, x3, "REAL"
        bl      .Lcontains
        cbnz    x0, 3f
        lit     x2, x3, "FLOA"
        bl      .Lcontains
        cbnz    x0, 3f
        lit     x2, x3, "DOUB"
        bl      .Lcontains
        mov     x9, #AFF_NUMERIC
        cbz     x0, 8f
3:      mov     x9, #AFF_REAL
8:      mov     x0, x9
9:      restore x19, x20
        ret_fn
.Lcontains:     // x19, x20 the type; x2, x3 an upper-case word -> x0 = 1 if the type contains it
        mov     x10, #0
1:      add     x11, x10, x3
        cmp     x11, x20
        b.hi    4f
        mov     x12, #0
2:      cmp     x12, x3
        b.hs    5f
        add     x13, x10, x12
        ldrb    w14, [x19, x13]
        sub     w15, w14, #'a'
        cmp     w15, #25
        b.hi    3f
        sub     w14, w14, #32
3:      ldrb    w15, [x2, x12]
        cmp     w14, w15
        b.ne    6f
        add     x12, x12, #1
        b       2b
6:      add     x10, x10, #1
        b       1b
4:      mov     x0, #0
        ret
5:      mov     x0, #1
        ret

// px_szest(x0 type, x1 len, x2 affinity) -> x0 = the column's width as sqlite3's planner
// guesses it (sqlite3AffinityType's szEst), an integer's being 1: k / 4 + 1 for CHAR(k) and
// BLOB(k), 5 for other text and blobs, 1 for the rest and for no type at all
fn px_szest
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x0, #1
        cbz     x20, 9f
        cmp     x2, #AFF_NUMERIC
        b.hs    9f
        mov     x21, x2
        lit     x2, x3, "CHAR"          // the size follows the last CHAR
        bl      .Lafter
        mov     x22, x0
        tbz     x22, #63, 3f
        cmp     x21, #AFF_BLOB          // or BLOB(
        b.ne    2f
        lit     x2, x3, "BLOB"
        bl      .Lafter
        tbnz    x0, #63, 2f
        cmp     x0, x20
        b.hs    2f
        ldrb    w9, [x19, x0]
        cmp     w9, #'('
        b.ne    2f
        mov     x22, x0
        b       3f
2:      mov     x0, #5
        b       9f
3:      mov     x0, #0                  // its first number, if any
4:      cmp     x22, x20
        b.hs    7f
        ldrb    w9, [x19, x22]
        add     x22, x22, #1
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    4b
5:      mov     x10, #10
        madd    x0, x0, x10, x9
        mov     x10, #1024
        cmp     x0, x10
        csel    x0, x0, x10, lo
        cmp     x22, x20
        b.hs    7f
        ldrb    w9, [x19, x22]
        add     x22, x22, #1
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.ls    5b
7:      lsr     x0, x0, #2
        add     x0, x0, #1
        cmp     x0, #255
        mov     x9, #255
        csel    x0, x0, x9, ls
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lafter:        // x19, x20 the type; x2, x3 an upper-case word -> x0 = where its last occurrence
        mov     x0, #-1                 // ends, or -1
        mov     x10, #0
1:      add     x11, x10, x3
        cmp     x11, x20
        b.hi    4f
        mov     x12, #0
2:      cmp     x12, x3
        b.hs    5f
        add     x13, x10, x12
        ldrb    w14, [x19, x13]
        sub     w15, w14, #'a'
        cmp     w15, #25
        b.hi    3f
        sub     w14, w14, #32
3:      ldrb    w15, [x2, x12]
        cmp     w14, w15
        b.ne    6f
        add     x12, x12, #1
        b       2b
5:      add     x0, x10, x3
6:      add     x10, x10, #1
        b       1b
4:      ret

// px_conflict(): [ON CONFLICT ROLLBACK|ABORT|FAIL|IGNORE|REPLACE]. Only ABORT is what this
// driver does.
fn px_conflict
        accept  "ON"
        cbz     x0, 9f
        expect  "CONFLICT"
        accept  "ABORT"
        cbnz    x0, 9f
        bl      px_next
        mov     x0, #TBF_READONLY
        lit     x1, x2, "an ON CONFLICT clause"
        bl      px_why
9:      ret_fn

// px_add_uq(x0 count, x1 columns): a UNIQUE or PRIMARY KEY constraint (an autoindex)
fn px_add_uq
        la      x9, px_nuq
        ldr     x10, [x9]
        cmp     x10, #PX_MAXUQ
        b.hs    1f
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, px_uqs
        mov     x11, #UQ_SIZE
        madd    x9, x10, x11, x9
        str     x0, [x9]
        lsl     x2, x0, #3
        add     x0, x9, #8
        bl      memcpy
        ret_fn
1:      lit     x0, x1, "too many UNIQUE constraints"
        bl      px_fail

// px_find_col(x0 name, x1 len) -> x0 = the column among those parsed so far, or -1
fn px_find_col
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
1:      la      x9, px_ncols
        ldr     x9, [x9]
        cmp     x21, x9
        b.hs    8f
        la      x9, px_cols
        mov     x10, #CO_SIZE
        madd    x9, x21, x10, x9
        ldp     x0, x1, [x9, #CO_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 9f
        add     x21, x21, #1
        b       1b
8:      mov     x21, #-1
9:      mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// px_skip_references(): REFERENCES table [(columns)] and its ON/MATCH/DEFERRABLE clauses
fn px_skip_references
        bl      px_name
        isop    OP_LP
        cbz     x0, 1f
        bl      px_skip_group
1:      accept  "ON"
        cbz     x0, 3f
        bl      px_next                 // DELETE or UPDATE
        accept  "SET"
        cbz     x0, 2f
        bl      px_next                 // NULL or DEFAULT
        b       1b
2:      accept  "NO"
        cbz     x0, 21f
        bl      px_next                 // ACTION
        b       1b
21:     bl      px_next                 // CASCADE or RESTRICT
        b       1b
3:      accept  "MATCH"
        cbz     x0, 4f
        bl      px_next
        b       1b
4:      bl      px_save
        accept  "NOT"
        kw      "DEFERRABLE"
        cbnz    x0, 5f
        bl      px_restore
        b       9f
5:      bl      px_next
        accept  "INITIALLY"
        cbz     x0, 1b
        bl      px_next                 // DEFERRED or IMMEDIATE
        b       1b
9:      ret_fn

// px_default(x0 column): DEFAULT value
fn px_default
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x9, #1
        str     x9, [x19, #CO_dkind]
        la      x9, tk                  // its text, as PRAGMA table_info shows it
        ldr     x9, [x9, #TKF_ptr]
        str     x9, [x19, #CO_dtext]
        isop    OP_LP
        cbz     x0, 1f
        bl      px_soft_group           // (expr), or 0 when the expression parser cannot read it
        stp     x1, x2, [x19, #CO_dtext]
        mov     x20, x0
        cbnz    x0, 3f
        str     xzr, [x19, #CO_dkind]
        mov     x0, #TBF_READONLY
        lit     x1, x2, "a DEFAULT expression this driver cannot evaluate"
        bl      px_why
        b       9f
1:      kw      "CURRENT_TIMESTAMP"
        mov     x21, #2
        cbnz    x0, 2f
        kw      "CURRENT_DATE"
        mov     x21, #3
        cbnz    x0, 2f
        kw      "CURRENT_TIME"
        mov     x21, #4
        cbnz    x0, 2f
        kw      "TRUE"
        mov     x22, #1
        cbnz    x0, 11f
        kw      "FALSE"
        mov     x22, #0
        cbnz    x0, 11f
        la      x9, tk                  // DEFAULT word: the word, as text
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_ID
        b.ne    12f
        bl      px_reserved
        cbnz    x0, 12f
        la      x9, tk
        ldp     x1, x2, [x9, #TKF_sptr]
        mov     x0, #SV_TEXT
        bl      px_lit
        mov     x20, x0
        bl      px_next
        bl      .Ldf_text
        b       3f
11:     bl      px_next
        bl      .Ldf_text
        mov     x0, #SV_INT
        mov     x1, x22
        mov     x2, #0
        bl      px_lit
        mov     x20, x0
        b       3f
12:     bl      px_unary                // a literal, maybe signed
        mov     x20, x0
        bl      .Ldf_text
        b       3f
2:      str     x21, [x19, #CO_dkind]
        bl      px_next
        bl      .Ldf_text
        b       9f
3:      ldr     x9, [x20, #EX_op]
        cmp     x9, #EK_LIT
        b.eq    4f
        mov     x9, #DK_EXPR            // evaluated for each row that takes it
        str     x9, [x19, #CO_dkind]
        str     x20, [x19, #CO_dval + SV_i]
        b       9f
4:      ldr     x1, [x20, #EX_a]
        ldr     x9, [x1, #SV_type]
        cbnz    x9, 5f
        str     xzr, [x19, #CO_dkind]   // DEFAULT NULL
        b       9f
5:      add     x0, x19, #CO_dval
        mov     x2, #SV_SIZE
        bl      memcpy
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Ldf_text:      // x19 the column: its DEFAULT text ends where the last token did
        la      x9, tk
        ldr     x9, [x9, #TKF_prev]
        ldr     x10, [x19, #CO_dtext]
        sub     x9, x9, x10
        str     x9, [x19, #CO_dtlen]
        ret

// px_mark(x0 buf) and px_back(x0 buf): the tokenizer's place, kept and gone back to
// (Constraint.s reads a CHECK that the expression parser may not know, and skips it then)
fn px_mark
        la      x1, tk
        mov     x2, #TKF_SIZE
        bl      memcpy
        ret_fn

fn px_back
        mov     x1, x0
        la      x0, tk
        mov     x2, #TKF_SIZE
        bl      memcpy
        ret_fn

// px_coldef(): name [type] [constraint ...]
fn px_coldef
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, px_ncols
        ldr     x20, [x9]               // its number
        cmp     x20, #SQ_MAXCOL
        b.lo    1f
        lit     x0, x1, "too many columns"
        bl      px_fail
1:      la      x9, px_cols
        mov     x10, #CO_SIZE
        madd    x19, x20, x10, x9
        mov     x0, x19
        mov     w1, #0
        mov     x2, #CO_SIZE
        bl      memset
        bl      px_name
        mov     x21, x0
        mov     x22, x1
        bl      px_find_col
        tbnz    x0, #63, 2f
        lit     x0, x1, "duplicate column name: "
        mov     x2, x21
        mov     x3, x22
        bl      px_fail_name
2:      stp     x21, x22, [x19, #CO_name]
        add     x9, x20, #1
        la      x10, px_ncols
        str     x9, [x10]
        mov     x23, #0                 // the type: start and end
        mov     x24, #0
3:      la      x9, tk                  // type words, then (size [, size])
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_ID
        b.eq    31f
        cmp     x10, #TK_QID
        b.ne    5f
        b       32f
31:     lit     x0, x1, "CONSTRAINT"
        bl      .Lstopword
        cbnz    x0, 5f
32:     la      x9, tk
        ldp     x10, x11, [x9, #TKF_ptr]
        cbnz    x23, 33f
        mov     x23, x10
33:     add     x24, x10, x11
        bl      px_next
        isop    OP_LP
        cbz     x0, 3b
        bl      px_skip_group
        la      x9, tk
        ldr     x24, [x9, #TKF_prev]
5:      sub     x1, x24, x23
        stp     x23, x1, [x19, #CO_type]
        mov     x0, x23
        stp     x23, x1, [sp, #-16]!
        bl      px_affinity
        str     x0, [x19, #CO_aff]
        mov     x2, x0
        ldp     x0, x1, [sp]
        bl      px_szest
        str     x0, [x19, #CO_szest]
        ldp     x0, x1, [sp], #16
        lit     x2, x3, "INTEGER"
        bl      memieq
        str     x0, [x19, #CO_isint]
6:      accept  "CONSTRAINT"
        cbz     x0, 7f
        bl      px_name
        bl      px_cname_set
        b       6b
7:      accept  "PRIMARY"
        cbz     x0, 8f
        expect  "KEY"
        accept  "DESC"
        mov     x21, x0
        cbnz    x0, 71f
        accept  "ASC"
71:     bl      px_conflict
        accept  "AUTOINCREMENT"
        mov     x22, x0
        la      x9, px_pk
        ldr     x10, [x9]
        cbz     x10, 72f
        lit     x0, x1, "table has more than one primary key"
        bl      px_fail
72:     mov     x10, #1
        str     x10, [x9]
        str     x20, [sp, #-16]!
        mov     x0, #1
        mov     x1, sp
        bl      px_note_pk
        add     sp, sp, #16
        cbnz    x21, 74f                // INTEGER PRIMARY KEY: the rowid, unless DESC
        ldr     x9, [x19, #CO_isint]
        cbz     x9, 74f
        la      x9, px_ipk
        str     x20, [x9]
        cbz     x22, 6b
        la      x9, px_tflags
        ldr     x10, [x9]
        orr     x10, x10, #TBF_AUTOINC
        str     x10, [x9]
        b       6b
74:     cbz     x22, 75f
        lit     x0, x1, "AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY"
        bl      px_fail
75:     str     x20, [sp, #-16]!
        mov     x0, #1
        mov     x1, sp
        bl      px_add_uq
        add     sp, sp, #16
        b       6b
8:      accept  "NOT"
        cbz     x0, 9f
        expect  "NULL"
        mov     x9, #1
        str     x9, [x19, #CO_notnull]
        bl      px_conflict
        b       6b
9:      accept  "NULL"
        cbnz    x0, 6b
        accept  "UNIQUE"
        cbz     x0, 10f
        bl      px_conflict
        str     x20, [sp, #-16]!
        mov     x0, #1
        mov     x1, sp
        bl      px_add_uq
        add     sp, sp, #16
        b       6b
10:     kw      "CHECK"
        cbz     x0, 11f
        bl      px_check
        b       6b
11:     accept  "DEFAULT"
        cbz     x0, 12f
        mov     x0, x19
        bl      px_default
        b       6b
12:     accept  "COLLATE"
        cbz     x0, 13f
        bl      px_name
        bl      px_collkind
        cbz     x0, 6b
        str     x0, [x19, #CO_coll]     // COLL_*: comparisons use it
        mov     x0, #TBF_READONLY
        lit     x1, x2, "a column with a collation other than BINARY"
        bl      px_why
        b       6b
13:     accept  "REFERENCES"
        cbz     x0, 14f
        str     x20, [sp, #-16]!
        mov     x0, #1
        mov     x1, sp
        bl      px_references
        add     sp, sp, #16
        b       6b
14:     accept  "GENERATED"
        cbz     x0, 15f
        expect  "ALWAYS"
        kw      "AS"
15:     accept  "AS"
        cbz     x0, 99f
        bl      px_skip_group
        accept  "STORED"
        cbnz    x0, 16f
        accept  "VIRTUAL"
16:     mov     x0, #TBF_UNUSABLE
        lit     x1, x2, "a generated column"
        bl      px_why
        b       6b
99:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lstopword:     // -> x0 = 1 if the current word starts a column constraint
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "PRIMARY"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "NOT"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "NULL"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "UNIQUE"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "CHECK"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "DEFAULT"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "COLLATE"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "REFERENCES"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "GENERATED"
        bl      px_kw
        cbnz    x0, 1f
        lit     x0, x1, "AS"
        bl      px_kw
1:      ldp     x29, x30, [sp], #16
        ret

// px_keycols(x0 columns) -> x0 = how many: ( name [COLLATE c] [ASC|DESC], ... ) against the
// columns parsed so far. x1 = 1 if any was DESC or had another collation.
fn px_keycols
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
        mov     x21, #0
        expectop OP_LP
1:      bl      px_name
        mov     x22, x1
        str     x0, [sp, #-16]!
        bl      px_find_col
        ldr     x2, [sp], #16
        tbz     x0, #63, 2f
        lit     x0, x1, "no such column: "
        mov     x3, x22
        bl      px_fail_name
2:      cmp     x20, #SQ_MAXIDXCOL
        b.lo    3f
        lit     x0, x1, "too many columns in a key"
        bl      px_fail
3:      str     x0, [x19, x20, lsl #3]
        add     x20, x20, #1
        accept  "COLLATE"
        cbz     x0, 4f
        bl      px_name
        lit     x2, x3, "BINARY"
        bl      memieq
        cbnz    x0, 4f
        mov     x21, #1
4:      accept  "DESC"
        orr     x21, x21, x0
        cbnz    x0, 5f
        accept  "ASC"
5:      acceptop OP_COMMA
        cbnz    x0, 1b
        expectop OP_RP
        mov     x0, x20
        mov     x1, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// px_column_alone() -> x0 = a table whose one column is the definition at the current token
// (ALTER TABLE ADD COLUMN, Alter.s)
fn px_column_alone
        la      x9, px_ncols
        str     xzr, [x9]
        la      x9, px_nuq
        str     xzr, [x9]
        la      x9, px_tflags
        str     xzr, [x9]
        la      x9, px_whyv
        stp     xzr, xzr, [x9]
        la      x9, px_pk
        str     xzr, [x9]
        bl      px_cons_reset
        mov     x9, #-1
        la      x10, px_ipk
        str     x9, [x10]
        bl      px_coldef
        bl      px_make_table
        ret_fn

// CREATE TABLE [IF NOT EXISTS] name (column-def, ..., table-constraint, ...) [WITHOUT ROWID]
// [STRICT]
fn px_create_table
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #(8 * SQ_MAXIDXCOL)
        mov     x19, x0
        mov     x9, #SK_CREATE_TABLE
        str     x9, [x19, #ST_kind]
        mov     x0, x19
        bl      px_ifnx
        la      x9, tk
        ldr     x9, [x9, #TKF_ptr]
        str     x9, [x19, #ST_text]
        mov     x0, x19
        bl      px_table
        la      x9, px_ncols
        str     xzr, [x9]
        la      x9, px_nuq
        str     xzr, [x9]
        la      x9, px_tflags
        str     xzr, [x9]
        la      x9, px_whyv
        stp     xzr, xzr, [x9]
        la      x9, px_pk
        str     xzr, [x9]
        bl      px_cons_reset           // foreign keys, CHECKs, the PRIMARY KEY (Constraint.s)
        mov     x9, #-1
        la      x10, px_ipk
        str     x9, [x10]
        kw      "AS"
        cbz     x0, 1f
        bl      px_syntax
1:      expectop OP_LP
2:      kw      "CONSTRAINT"            // the columns, until the table constraints
        cbnz    x0, 3f
        kw      "PRIMARY"
        cbnz    x0, 3f
        kw      "UNIQUE"
        cbnz    x0, 3f
        kw      "CHECK"
        cbnz    x0, 3f
        kw      "FOREIGN"
        cbnz    x0, 3f
        bl      px_coldef
        acceptop OP_COMMA
        cbnz    x0, 2b
        b       .Lct_close
3:      accept  "CONSTRAINT"            // the table constraints
        cbz     x0, 4f
        bl      px_name
        bl      px_cname_set
        b       3b
4:      accept  "PRIMARY"
        cbz     x0, 5f
        expect  "KEY"
        mov     x0, sp
        bl      px_keycols
        mov     x20, x0
        mov     x21, x1
        bl      px_conflict
        accept  "AUTOINCREMENT"
        mov     x22, x0
        la      x9, px_pk
        ldr     x10, [x9]
        cbz     x10, 41f
        lit     x0, x1, "table has more than one primary key"
        bl      px_fail
41:     mov     x10, #1
        str     x10, [x9]
        mov     x0, x20
        mov     x1, sp
        bl      px_note_pk
        cmp     x20, #1                 // PRIMARY KEY(column): the rowid if it is INTEGER
        b.ne    43f
        cbnz    x21, 43f
        ldr     x9, [sp]
        la      x10, px_cols
        mov     x11, #CO_SIZE
        madd    x10, x9, x11, x10
        ldr     x10, [x10, #CO_isint]
        cbz     x10, 43f
        la      x10, px_ipk
        str     x9, [x10]
        cbz     x22, 6f
        la      x9, px_tflags
        ldr     x10, [x9]
        orr     x10, x10, #TBF_AUTOINC
        str     x10, [x9]
        b       6f
43:     cbz     x22, 44f
        lit     x0, x1, "AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY"
        bl      px_fail
44:     mov     x0, x20
        mov     x1, sp
        bl      px_add_uq
        b       6f
5:      accept  "UNIQUE"
        cbz     x0, 51f
        mov     x0, sp
        bl      px_keycols
        mov     x20, x0
        bl      px_conflict
        mov     x0, x20
        mov     x1, sp
        bl      px_add_uq
        b       6f
51:     kw      "CHECK"
        cbz     x0, 52f
        bl      px_check
        b       6f
52:     expect  "FOREIGN"
        expect  "KEY"
        bl      px_foreign_key
6:      acceptop OP_COMMA
        cbnz    x0, 3b
        kw      "CONSTRAINT"            // the comma between constraints is optional
        cbnz    x0, 3b
        kw      "PRIMARY"
        cbnz    x0, 3b
        kw      "UNIQUE"
        cbnz    x0, 3b
        kw      "CHECK"
        cbnz    x0, 3b
        kw      "FOREIGN"
        cbnz    x0, 3b
.Lct_close:
        expectop OP_RP
        mov     x0, x19
        bl      px_text_end
7:      accept  "WITHOUT"
        cbz     x0, 8f
        expect  "ROWID"
        mov     x0, #TBF_UNUSABLE
        lit     x1, x2, "WITHOUT ROWID"
        bl      px_why
        b       9f
8:      accept  "STRICT"
        cbz     x0, 10f
        mov     x0, #TBF_READONLY
        lit     x1, x2, "STRICT"
        bl      px_why
9:      mov     x0, x19
        bl      px_text_end
        acceptop OP_COMMA
        cbnz    x0, 7b
10:     bl      px_make_table
        str     x0, [x19, #ST_def]
        ldp     x9, x10, [x19, #ST_name]
        stp     x9, x10, [x0, #TB_name]
        add     sp, sp, #(8 * SQ_MAXIDXCOL)
        restore x21, x22
        restore x19, x20
        ret_fn
// px_make_table() -> x0 = the table, from px_cols, px_uqs and the flags; ST_name is its name
// (the caller sets TB_name)
fn px_make_table
        save    x19, x20
        save    x21, x22
        mov     x0, #TB_SIZE
        bl      px_alloc
        mov     x19, x0
        la      x9, px_ncols
        ldr     x20, [x9]
        str     x20, [x19, #TB_ncols]
        mov     x9, #CO_SIZE
        mul     x0, x20, x9
        bl      px_alloc_raw
        str     x0, [x19, #TB_cols]
        la      x1, px_cols
        mov     x9, #CO_SIZE
        mul     x2, x20, x9
        bl      memcpy
        la      x9, px_ipk
        ldr     x9, [x9]
        str     x9, [x19, #TB_ipk]
        la      x9, px_tflags
        ldr     x9, [x9]
        str     x9, [x19, #TB_flags]
        la      x9, px_whyv
        ldp     x10, x11, [x9]
        stp     x10, x11, [x19, #TB_why]
        la      x9, px_nuq
        ldr     x20, [x9]
        str     x20, [x19, #TB_nuq]
        cbz     x20, 9f
        mov     x9, #UQ_SIZE
        mul     x0, x20, x9
        bl      px_alloc_raw
        str     x0, [x19, #TB_uq]
        la      x1, px_uqs
        mov     x9, #UQ_SIZE
        mul     x2, x20, x9
        bl      memcpy
9:      mov     x0, x19
        bl      px_cons_store
        mov     x0, x19
        restore x21, x22
        restore x19, x20
        ret_fn

// CREATE [UNIQUE] INDEX [IF NOT EXISTS] name ON table (column [COLLATE c] [ASC|DESC], ...)
// [WHERE expr]. The columns stay names (ST_cols, ST_ncol) until Exec.s finds the table.
fn px_create_index
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x9, #SK_CREATE_INDEX
        str     x9, [x19, #ST_kind]
        mov     x0, x19
        bl      px_ifnx
        la      x9, tk
        ldr     x9, [x9, #TKF_ptr]
        str     x9, [x19, #ST_text]
        mov     x0, x19
        bl      px_table
        mov     x0, #IX_SIZE
        bl      px_alloc
        mov     x20, x0
        str     x20, [x19, #ST_def]
        ldp     x9, x10, [x19, #ST_name]
        stp     x9, x10, [x20, #IX_name]
        ldr     x9, [x19, #ST_unique]
        str     x9, [x20, #IX_unique]
        expect  "ON"
        bl      px_name
        stp     x0, x1, [x19, #ST_onname]
        expectop OP_LP
        mov     x21, #0                 // names
        mov     x22, #0
        mov     x23, #0
1:      bl      px_save                 // a column: a name, then , ) COLLATE ASC or DESC
        bl      px_isname
        cbz     x0, 2f
        bl      px_next
        isop    OP_COMMA
        cbnz    x0, 3f
        isop    OP_RP
        cbnz    x0, 3f
        kw      "COLLATE"
        cbnz    x0, 3f
        kw      "ASC"
        cbnz    x0, 3f
        kw      "DESC"
        cbnz    x0, 3f
2:      bl      px_restore              // an expression
        ldr     x9, [x20, #IX_flags]
        orr     x9, x9, #IXF_EXPR
        str     x9, [x20, #IX_flags]
        la      x9, px_lenient
        ldr     x9, [x9]
        cbnz    x9, 21f
        bl      px_syntax
21:     bl      px_expr
        mov     x0, #0
        mov     x1, #0
        b       4f
3:      bl      px_restore
        bl      px_name
4:      mov     x24, x1
        str     x0, [sp, #-16]!
        mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        mov     x3, #16
        bl      px_vec
        mov     x21, x0
        mov     x23, x1
        ldr     x9, [sp], #16
        add     x10, x21, x22, lsl #4
        stp     x9, x24, [x10]
        add     x22, x22, #1
        accept  "COLLATE"
        cbz     x0, 5f
        bl      px_name
        lit     x2, x3, "BINARY"
        bl      memieq
        cbnz    x0, 5f
        ldr     x9, [x20, #IX_flags]
        orr     x9, x9, #IXF_COLLATE
        str     x9, [x20, #IX_flags]
5:      accept  "DESC"
        cbz     x0, 6f
        ldr     x9, [x20, #IX_flags]
        orr     x9, x9, #IXF_DESC
        str     x9, [x20, #IX_flags]
        b       7f
6:      accept  "ASC"
7:      acceptop OP_COMMA
        cbnz    x0, 1b
        expectop OP_RP
        stp     x22, x21, [x19, #ST_ncol]
        mov     x0, x19
        bl      px_text_end
        kw      "WHERE"
        cbz     x0, 9f
        ldr     x9, [x20, #IX_flags]
        orr     x9, x9, #IXF_PARTIAL
        str     x9, [x20, #IX_flags]
        la      x9, px_lenient
        ldr     x9, [x9]
        cbnz    x9, 8f
        bl      px_syntax
8:      la      x9, tk                  // skip to the end
        ldr     x10, [x9, #TKF_type]
        cbz     x10, 81f
        bl      px_next
        b       8b
81:     mov     x0, x19
        bl      px_text_end
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
