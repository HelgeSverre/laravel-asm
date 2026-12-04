// framework/src/Database/SQLite/Value.s
//
// Values as SQLite's VDBE holds them (datatype3.html): NULL, INTEGER, REAL, TEXT or BLOB in a
// 32-byte cell (sqlite.inc: SV_*). TEXT and BLOB point at their bytes, which stay where they
// are: on a page, in a record buffer, in the statement or in the arena.
//
//   order      NULL < INTEGER and REAL, by value < TEXT, by memcmp (BINARY) < BLOB, by memcmp
//   affinity   what a column's type does to a value compared with it or stored in it
//   records    the serial-type format of table rows and index keys (fileformat2.html, 2.1)
//   LIKE       % and _, case-insensitive for ASCII letters, _ one UTF-8 character

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set RCMP_MAX, 40               // fields of an index key compared

        .bss
        .balign 16
        .global sv_tmp
sv_tmp:         .skip 64                // a number on its way to text
rc_va:          .skip SV_SIZE * RCMP_MAX
rc_vb:          .skip SV_SIZE * RCMP_MAX

        .section .rodata
        .balign 8
pow10_bin:      .double 1e1, 1e2, 1e4, 1e8, 1e16, 1e32, 1e64, 1e128, 1e256

        .text

// svclass rd, rt: the comparison class of type rt: NULL 0, INTEGER/REAL 1, TEXT 2, BLOB 3
        .macro  svclass rd, rt
        cmp     \rt, #0
        cset    \rd, ne
        cmp     \rt, #SV_REAL
        sub     x17, \rt, #1
        csel    \rd, x17, \rd, hi
        .endm

// ---------------------------------------------------------------------------------------------
// Comparison
// ---------------------------------------------------------------------------------------------

// sv_memcmp(x0 a, x1 alen, x2 b, x3 blen) -> x0 = -1, 0 or 1: memcmp, then the shorter first
leaf sv_memcmp
        cmp     x1, x3
        csel    x9, x1, x3, ls
        mov     x10, #0
1:      cmp     x10, x9
        b.hs    2f
        ldrb    w11, [x0, x10]
        ldrb    w12, [x2, x10]
        cmp     w11, w12
        b.ne    3f
        add     x10, x10, #1
        b       1b
2:      cmp     x1, x3
3:      cset    x0, hi
        csinv   x0, x0, xzr, hs
        ret

// sv_cmp_ir(x0 integer, d0 real) -> x0 = -1, 0 or 1, exactly (sqlite3IntFloatCompare)
leaf sv_cmp_ir
        fcmp    d0, d0
        b.vs    8f                      // NaN sorts below every number
        mov     x9, #0xc3e0000000000000 // -2^63
        fmov    d1, x9
        fcmp    d0, d1
        b.lt    8f
        mov     x9, #0x43e0000000000000 // 2^63
        fmov    d1, x9
        fcmp    d0, d1
        b.ge    7f
        fcvtzs  x9, d0
        cmp     x0, x9
        b.lt    7f
        b.gt    8f
        scvtf   d1, x0
        fcmp    d1, d0
        b.lt    7f
        b.gt    8f
        mov     x0, #0
        ret
7:      mov     x0, #-1
        ret
8:      mov     x0, #1
        ret

// sv_cmp(x0 a, x1 b) -> x0 = -1, 0 or 1 in SQLite's order, BINARY collation. Two NULLs are
// equal here; the operators deal with NULL before they get this far.
fn sv_cmp
        ldr     x9, [x0, #SV_type]
        ldr     x10, [x1, #SV_type]
        svclass x11, x9
        svclass x12, x10
        cmp     x11, x12
        b.ne    9f
        cbz     x11, 8f                 // NULL, NULL
        cmp     x11, #1
        b.ne    5f
        ldr     x13, [x0, #SV_i]
        ldr     x14, [x1, #SV_i]
        cmp     x9, #SV_INT
        b.ne    2f
        cmp     x10, #SV_INT
        b.ne    1f
        cmp     x13, x14                // INTEGER, INTEGER
        b       9f
1:      mov     x0, x13                 // INTEGER, REAL
        fmov    d0, x14
        bl      sv_cmp_ir
        ret_fn
2:      cmp     x10, #SV_INT
        b.ne    3f
        mov     x0, x14                 // REAL, INTEGER
        fmov    d0, x13
        bl      sv_cmp_ir
        neg     x0, x0
        ret_fn
3:      fmov    d0, x13                 // REAL, REAL
        fmov    d1, x14
        fcmp    d0, d1
        b.eq    8f
        b.lt    7f
        b       6f
5:      ldp     x2, x3, [x1, #SV_i]     // TEXT or BLOB: memcmp
        ldp     x0, x1, [x0, #SV_i]
        bl      sv_memcmp
        ret_fn
6:      mov     x0, #1
        ret_fn
7:      mov     x0, #-1
        ret_fn
8:      mov     x0, #0
        ret_fn
9:      cset    x0, gt
        csinv   x0, x0, xzr, ge
        ret_fn

// ---------------------------------------------------------------------------------------------
// Numbers in text
// ---------------------------------------------------------------------------------------------

// sv_pow10(x0 e >= 0) -> d0 = 10^e (inf beyond the range of a double)
leaf sv_pow10
        fmov    d0, #1.0
        la      x9, pow10_bin
        cmp     x0, #511
        b.ls    1f
        mov     x0, #511
1:      cbz     x0, 3f
        tbz     x0, #0, 2f
        ldr     d1, [x9]
        fmul    d0, d0, d1
2:      add     x9, x9, #8
        lsr     x0, x0, #1
        b       1b
3:      ret

// sv_isspace(w0 c) -> x0 = 1 for the six ASCII spaces
leaf sv_isspace
        cmp     w0, #' '
        b.eq    1f
        sub     w9, w0, #9              // \t \n \v \f \r
        cmp     w9, #4
        b.ls    1f
        mov     x0, #0
        ret
1:      mov     x0, #1
        ret

// sv_parse_num(x0 p, x1 n, x2 strict) -> x0 = SV_INT or SV_REAL, x1 = the value (a REAL's
// bits), or x0 = 0 when strict and the text is not entirely a number (spaces around it are
// allowed). Not strict: the longest numeric prefix, and INTEGER 0 when there is none.
fn sv_parse_num
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        add     x20, x0, x1             // end
        mov     x21, x2
1:      cmp     x19, x20                // leading spaces
        b.hs    2f
        ldrb    w0, [x19]
        bl      sv_isspace
        cbz     x0, 2f
        add     x19, x19, #1
        b       1b
2:      mov     x27, #0                 // negative
        cmp     x19, x20
        b.hs    3f
        ldrb    w9, [x19]
        cmp     w9, #'-'
        b.ne    21f
        mov     x27, #1
        add     x19, x19, #1
        b       3f
21:     cmp     w9, #'+'
        b.ne    3f
        add     x19, x19, #1
3:      mov     x22, #0                 // significand
        mov     x23, #0                 // its significant digits
        mov     x24, #0                 // decimal exponent
        mov     x25, #0                 // digits seen
        mov     x26, #0                 // REAL
        mov     x28, #10
4:      cmp     x19, x20                // the integer part
        b.hs    6f
        ldrb    w9, [x19]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    6f
        add     x19, x19, #1
        mov     x25, #1
        cmp     x23, #19
        b.hs    5f
        madd    x22, x22, x28, x9
        cbz     x22, 4b                 // leading zeros do not count
        add     x23, x23, #1
        b       4b
5:      add     x24, x24, #1            // past 19 digits: the exponent keeps count
        mov     x26, #1
        b       4b
6:      cmp     x19, x20
        b.hs    9f
        ldrb    w9, [x19]
        cmp     w9, #'.'
        b.ne    8f
        add     x19, x19, #1
        mov     x26, #1
7:      cmp     x19, x20                // the fraction
        b.hs    9f
        ldrb    w9, [x19]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    8f
        add     x19, x19, #1
        mov     x25, #1
        cmp     x23, #19
        b.hs    7b
        madd    x22, x22, x28, x9
        sub     x24, x24, #1
        cbz     x22, 7b
        add     x23, x23, #1
        b       7b
8:      cbz     x25, .Lpn_none
        cmp     x19, x20                // an exponent: e, a sign, at least one digit
        b.hs    9f
        ldrb    w9, [x19]
        orr     w9, w9, #0x20
        cmp     w9, #'e'
        b.ne    9f
        add     x10, x19, #1
        mov     x11, #0                 // negative exponent
        cmp     x10, x20
        b.hs    9f
        ldrb    w9, [x10]
        cmp     w9, #'-'
        b.ne    81f
        mov     x11, #1
        add     x10, x10, #1
        b       82f
81:     cmp     w9, #'+'
        b.ne    82f
        add     x10, x10, #1
82:     mov     x12, #0                 // the exponent
        mov     x13, #0                 // its digits
83:     cmp     x10, x20
        b.hs    84f
        ldrb    w9, [x10]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    84f
        add     x10, x10, #1
        add     x13, x13, #1
        cmp     x12, #2000
        b.hs    83b
        madd    x12, x12, x28, x9
        b       83b
84:     cbz     x13, 9f                 // "1e" is the number 1 and then something else
        mov     x19, x10
        mov     x26, #1
        cmp     x11, #0
        cneg    x12, x12, ne
        add     x24, x24, x12
9:      cbz     x25, .Lpn_none
        cbz     x21, 10f
91:     cmp     x19, x20                // strict: only spaces may follow
        b.hs    10f
        ldrb    w0, [x19]
        bl      sv_isspace
        cbz     x0, .Lpn_not
        add     x19, x19, #1
        b       91b
10:     cbnz    x26, 12f
        mov     x9, #0x8000000000000000 // an INTEGER, if it fits
        cmp     x22, x9
        b.lo    11f
        b.hi    12f
        cbz     x27, 12f                // 2^63 is too big; -2^63 is the smallest INTEGER
        mov     x1, x22
        mov     x0, #SV_INT
        b       .Lpn_done
11:     mov     x1, x22
        cmp     x27, #0
        cneg    x1, x1, ne
        mov     x0, #SV_INT
        b       .Lpn_done
12:     ucvtf   d2, x22                 // a REAL: significand times 10^exponent
        cmp     x24, #0
        b.lt    13f
        mov     x0, x24
        bl      sv_pow10
        fmul    d2, d2, d0
        b       14f
13:     neg     x0, x24
        cmp     x0, #300                // two steps, so that tiny numbers do not become 0
        b.ls    131f
        sub     x0, x0, #300
        bl      sv_pow10
        fdiv    d2, d2, d0
        mov     x0, #300
131:    bl      sv_pow10
        fdiv    d2, d2, d0
14:     cbz     x27, 15f
        fneg    d2, d2
15:     fmov    x1, d2
        mov     x0, #SV_REAL
        b       .Lpn_done
.Lpn_none:
        cbnz    x21, .Lpn_not
        mov     x0, #SV_INT             // no number at all: 0
        mov     x1, #0
        b       .Lpn_done
.Lpn_not:
        mov     x0, #0
        mov     x1, #0
.Lpn_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sv_fmt_int(x0 value, x1 dst) -> x0 = bytes: decimal, with a minus sign
fn sv_fmt_int
        save    x19, x20
        mov     x19, #0
        tbz     x0, #63, 1f
        mov     w9, #'-'
        strb    w9, [x1], #1
        mov     x19, #1
        neg     x0, x0
1:      bl      u64_to_dec
        add     x0, x0, x19
        restore x19, x20
        ret_fn

// sv_fmt_real(d0 value, x0 dst) -> x0 = bytes: SQLite's "%!.15g", so 1.0, 0.5, 1.0e+20
fn sv_fmt_real
        save    x19, x20
        save    x21, x22
        save    x23, x24
        str     d8, [sp, #-16]!
        mov     x19, x0                 // cursor
        mov     x20, x0                 // start
        fcmp    d0, d0
        b.vs    .Lfr_nan
        fcmp    d0, #0.0
        b.ne    1f
        mov     w9, #'0'
        strb    w9, [x19], #1
        mov     w9, #'.'
        strb    w9, [x19], #1
        mov     w9, #'0'
        strb    w9, [x19], #1
        b       .Lfr_done
1:      b.gt    2f
        mov     w9, #'-'
        strb    w9, [x19], #1
        fneg    d0, d0
2:      mov     x9, #0x7ff0000000000000
        fmov    d1, x9
        fcmp    d0, d1
        b.eq    .Lfr_inf
        fmov    d8, d0                  // the magnitude
        mov     x24, #0                 // a subnormal is scaled up first, by 10^bias
        fmov    x9, d0
        lsr     x9, x9, #52
        cbnz    x9, 22f
        mov     x0, #30
        bl      sv_pow10
        fmul    d8, d8, d0
        mov     x24, #30
22:     // the decimal exponent X: start from the binary one, then correct
        fmov    x9, d8
        lsr     x9, x9, #52
        sub     x9, x9, #1023           // floor(log2)
        mov     x10, #77                // log10(2) ~ 77/256
        mul     x9, x9, x10
        asr     x21, x9, #8             // X estimate
3:      mov     x0, x21                 // m = v / 10^X
        cmp     x0, #0
        b.lt    31f
        bl      sv_pow10
        fdiv    d1, d8, d0
        b       32f
31:     neg     x0, x0
        bl      sv_pow10
        fmul    d1, d8, d0
32:     fmov    d2, #10.0
        fcmp    d1, d2
        b.lt    33f
        add     x21, x21, #1
        b       3b
33:     fmov    d2, #1.0
        fcmp    d1, d2
        b.ge    34f
        sub     x21, x21, #1
        b       3b
34:     sub     x21, x21, x24
        fmov    d8, d1
        mov     x0, #14                 // fifteen significant digits, rounded
        bl      sv_pow10
        fmul    d1, d8, d0
        frinta  d1, d1
        fcvtzu  x22, d1
        ldr     x9, =1000000000000000
        cmp     x22, x9
        b.lo    35f
        ldr     x22, =100000000000000
        add     x21, x21, #1
35:     la      x23, sv_tmp + 32        // the fifteen digits, as text
        mov     x10, #15
        mov     x11, #10
36:     udiv    x12, x22, x11
        msub    x13, x12, x11, x22
        add     w13, w13, #'0'
        sub     x10, x10, #1
        strb    w13, [x23, x10]
        mov     x22, x12
        cbnz    x10, 36b
        mov     x24, #15                // significant digits once trailing zeros go
37:     cmp     x24, #1
        b.ls    38f
        sub     x9, x24, #1
        ldrb    w10, [x23, x9]
        cmp     w10, #'0'
        b.ne    38f
        sub     x24, x24, #1
        b       37b
38:     cmn     x21, #4                 // -4 <= X < 15: fixed notation
        b.lt    .Lfr_exp
        cmp     x21, #15
        b.ge    .Lfr_exp
        tbnz    x21, #63, 41f
        mov     x9, #0                  // X >= 0: X + 1 digits before the point
39:     cmp     x9, x21
        b.gt    40f
        mov     w10, #'0'
        cmp     x9, x24
        b.hs    391f
        ldrb    w10, [x23, x9]
391:    strb    w10, [x19], #1
        add     x9, x9, #1
        b       39b
40:     mov     w10, #'.'
        strb    w10, [x19], #1
        cmp     x9, x24
        b.lo    401f
        mov     w10, #'0'
        strb    w10, [x19], #1
        b       .Lfr_done
401:    ldrb    w10, [x23, x9]
        strb    w10, [x19], #1
        add     x9, x9, #1
        cmp     x9, x24
        b.lo    401b
        b       .Lfr_done
41:     mov     w10, #'0'               // X < 0: 0.000ddd
        strb    w10, [x19], #1
        mov     w10, #'.'
        strb    w10, [x19], #1
        mvn     x9, x21                 // -X - 1 zeros
42:     cbz     x9, 43f
        mov     w10, #'0'
        strb    w10, [x19], #1
        sub     x9, x9, #1
        b       42b
43:     mov     x9, #0
44:     ldrb    w10, [x23, x9]
        strb    w10, [x19], #1
        add     x9, x9, #1
        cmp     x9, x24
        b.lo    44b
        b       .Lfr_done
.Lfr_exp:
        ldrb    w10, [x23]
        strb    w10, [x19], #1
        mov     w10, #'.'
        strb    w10, [x19], #1
        mov     x9, #1
        cmp     x24, #1
        b.hi    45f
        mov     w10, #'0'
        strb    w10, [x19], #1
        b       46f
45:     ldrb    w10, [x23, x9]
        strb    w10, [x19], #1
        add     x9, x9, #1
        cmp     x9, x24
        b.lo    45b
46:     mov     w10, #'e'
        strb    w10, [x19], #1
        mov     w10, #'+'
        tbz     x21, #63, 47f
        mov     w10, #'-'
        neg     x21, x21
47:     strb    w10, [x19], #1
        cmp     x21, #10
        b.hs    48f
        mov     w10, #'0'
        strb    w10, [x19], #1
48:     mov     x0, x21
        mov     x1, x19
        bl      u64_to_dec
        add     x19, x19, x0
        b       .Lfr_done
.Lfr_inf:
        mov     w9, #'I'
        strb    w9, [x19], #1
        mov     w9, #'n'
        strb    w9, [x19], #1
        mov     w9, #'f'
        strb    w9, [x19], #1
        b       .Lfr_done
.Lfr_nan:
        mov     w9, #'N'
        strb    w9, [x19], #1
        mov     w9, #'a'
        strb    w9, [x19], #1
        mov     w9, #'N'
        strb    w9, [x19], #1
.Lfr_done:
        sub     x0, x19, x20
        ldr     d8, [sp], #16
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Conversions
// ---------------------------------------------------------------------------------------------

// sv_textify(x0 value): an INTEGER or REAL becomes TEXT (its digits in the arena); a BLOB is
// read as TEXT; NULL stays NULL
fn sv_textify
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_BLOB
        b.ne    1f
        mov     x9, #SV_TEXT
        str     x9, [x19, #SV_type]
        b       9f
1:      cmp     x9, #SV_INT
        b.eq    2f
        cmp     x9, #SV_REAL
        b.ne    9f
2:      mov     x0, #40
        bl      arena_alloc
        mov     x20, x0
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.ne    3f
        ldr     x0, [x19, #SV_i]
        mov     x1, x20
        bl      sv_fmt_int
        b       4f
3:      ldr     d0, [x19, #SV_i]
        mov     x0, x20
        bl      sv_fmt_real
4:      mov     x9, #SV_TEXT
        str     x9, [x19, #SV_type]
        stp     x20, x0, [x19, #SV_i]
9:      restore x19, x20
        ret_fn

// sv_numeric(x0 value, x1 strict): TEXT that is a number becomes that INTEGER or REAL. Strict
// (affinity): only text that is entirely a number. Not strict (arithmetic): its numeric prefix,
// so 'abc' is 0. A BLOB is treated as its bytes when not strict.
fn sv_numeric
        save    x19, x20
        mov     x19, x0
        mov     x2, x1
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_TEXT
        b.eq    1f
        cmp     x9, #SV_BLOB
        b.ne    9f
        cbnz    x2, 9f
1:      ldp     x0, x1, [x19, #SV_i]
        bl      sv_parse_num
        cbz     x0, 9f
        str     x0, [x19, #SV_type]
        str     x1, [x19, #SV_i]
        str     xzr, [x19, #SV_n]
9:      restore x19, x20
        ret_fn

// sv_real_to_int(x0 value): a REAL that is a whole number within range becomes an INTEGER
leaf sv_real_to_int
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_REAL
        b.ne    9f
        ldr     d0, [x0, #SV_i]
        mov     x9, #0xc3e0000000000000 // keep away from both ends, as sqlite3VdbeIntegerAffinity
        fmov    d1, x9
        fcmp    d0, d1
        b.le    9f
        mov     x9, #0x43e0000000000000
        fmov    d1, x9
        fcmp    d0, d1
        b.ge    9f
        fcvtzs  x10, d0
        scvtf   d1, x10
        fcmp    d0, d1
        b.ne    9f
        mov     x9, #SV_INT
        stp     x9, x10, [x0]
9:      ret

// sv_affinity_cmp(x0 value, x1 affinity): before a comparison. A numeric affinity turns numeric
// text into a number; TEXT turns a number into text.
fn sv_affinity_cmp
        cmp     x1, #AFF_NUMERIC
        b.lo    1f
        mov     x1, #1
        bl      sv_numeric
        ret_fn
1:      cmp     x1, #AFF_TEXT
        b.ne    9f
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_INT
        b.eq    2f
        cmp     x9, #SV_REAL
        b.ne    9f
2:      bl      sv_textify
9:      ret_fn

// sv_affinity_store(x0 value, x1 affinity): what a column does to a value stored in it.
// INTEGER and NUMERIC keep whole REALs as INTEGERs; REAL makes numbers REAL; TEXT makes text.
fn sv_affinity_store
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #AFF_TEXT
        b.ne    1f
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.eq    11f
        cmp     x9, #SV_REAL
        b.ne    9f
11:     mov     x0, x19
        bl      sv_textify
        b       9f
1:      cmp     x20, #AFF_NUMERIC
        b.lo    9f
        mov     x0, x19
        mov     x1, #1
        bl      sv_numeric
        cmp     x20, #AFF_REAL
        b.eq    2f
        mov     x0, x19
        bl      sv_real_to_int
        b       9f
2:      ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.ne    9f
        ldr     x10, [x19, #SV_i]
        scvtf   d0, x10
        mov     x9, #SV_REAL
        str     x9, [x19, #SV_type]
        str     d0, [x19, #SV_i]
9:      restore x19, x20
        ret_fn

// sv_to_int(x0 value) -> x0: as sqlite3VdbeIntValue: a REAL truncated (and clamped), text by its
// integer prefix, NULL and blobs 0
fn sv_to_int
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x0, [x0, #SV_i]
        ret_fn
1:      cmp     x9, #SV_REAL
        b.ne    2f
        ldr     d0, [x0, #SV_i]
        fcvtzs  x0, d0                  // saturates, and NaN is 0
        ret_fn
2:      cmp     x9, #SV_TEXT
        b.ne    8f
        ldp     x0, x1, [x0, #SV_i]
        mov     x2, #0
        bl      sv_parse_num
        cmp     x0, #SV_REAL
        b.ne    3f
        fmov    d0, x1
        fcvtzs  x1, d0
3:      mov     x0, x1
        ret_fn
8:      mov     x0, #0
        ret_fn

// sv_truth(x0 value) -> x0 = 1 true, 0 false, -1 NULL. Text counts by its numeric prefix.
fn sv_truth
        ldr     x9, [x0, #SV_type]
        cbz     x9, 7f
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x9, [x0, #SV_i]
        cmp     x9, #0
        cset    x0, ne
        ret_fn
1:      cmp     x9, #SV_REAL
        b.ne    2f
        ldr     d0, [x0, #SV_i]
        b       3f
2:      ldp     x0, x1, [x0, #SV_i]
        mov     x2, #0
        bl      sv_parse_num
        cmp     x0, #SV_INT
        b.ne    21f
        cmp     x1, #0
        cset    x0, ne
        ret_fn
21:     fmov    d0, x1
3:      fcmp    d0, #0.0
        cset    x0, ne
        ret_fn
7:      mov     x0, #-1
        ret_fn

// ---------------------------------------------------------------------------------------------
// LIKE
// ---------------------------------------------------------------------------------------------

// utf8_step(x0 p, x1 end) -> x0 = past one UTF-8 character
leaf utf8_step
        add     x0, x0, #1
1:      cmp     x0, x1
        b.hs    2f
        ldrb    w9, [x0]
        and     w9, w9, #0xc0
        cmp     w9, #0x80
        b.ne    2f
        add     x0, x0, #1
        b       1b
2:      ret

// lower(w0) -> w0: ASCII letters folded
        .macro  lower wr
        sub     w17, \wr, #'A'
        cmp     w17, #25
        b.hi    .+8
        orr     \wr, \wr, #0x20
        .endm

// sv_like(x0 text, x1 n, x2 pattern, x3 pn, x4 escape byte or -1) -> x0 = 1 if it matches
fn sv_like
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0                 // s
        add     x20, x0, x1             // s end
        mov     x21, x2                 // p
        add     x22, x2, x3             // p end
        mov     x23, x4
        mov     x24, #0                 // the pattern after the last %, or 0
        mov     x25, #0                 // where the text resumes for it
1:      cmp     x21, x22
        b.hs    5f
        ldrb    w9, [x21]
        cmp     w9, w23
        b.ne    2f
        tbnz    x23, #63, 2f
        add     x10, x21, #1            // an escaped character matches itself
        cmp     x10, x22
        b.hs    7f
        cmp     x19, x20
        b.hs    6f
        ldrb    w9, [x10]
        ldrb    w11, [x19]
        lower   w9
        lower   w11
        cmp     w9, w11
        b.ne    6f
        add     x21, x21, #2
        add     x19, x19, #1
        b       1b
2:      cmp     w9, #'%'
        b.ne    3f
        add     x21, x21, #1
        mov     x24, x21
        mov     x25, x19
        b       1b
3:      cmp     x19, x20
        b.hs    6f
        cmp     w9, #'_'
        b.ne    4f
        add     x21, x21, #1
        mov     x0, x19
        mov     x1, x20
        bl      utf8_step
        mov     x19, x0
        b       1b
4:      ldrb    w11, [x19]
        lower   w9
        lower   w11
        cmp     w9, w11
        b.ne    6f
        add     x21, x21, #1
        add     x19, x19, #1
        b       1b
5:      cmp     x19, x20                // the pattern is done: so must the text be
        b.hs    8f
6:      cbz     x24, 7f                 // a mismatch: let the last % take one more character
        cmp     x25, x20
        b.hs    7f
        mov     x0, x25
        mov     x1, x20
        bl      utf8_step
        mov     x25, x0
        mov     x19, x0
        mov     x21, x24
        b       1b
7:      mov     x0, #0
        b       9f
8:      mov     x0, #1
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Records
// ---------------------------------------------------------------------------------------------

// rec_decode(x0 payload, x1 bytes, x2 values, x3 most) -> x0 = columns the record has (up to
// most). TEXT and BLOB point into the payload.
fn rec_decode
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        cbz     x20, .Lrd_corrupt
        bl      sq_varint
        mov     x23, x0                 // header size
        mov     x24, x1                 // position in the header
        cmp     x23, x24
        b.lo    .Lrd_corrupt
        cmp     x23, x20
        b.hi    .Lrd_corrupt
        mov     x25, x23                // where the next value starts
        mov     x26, #0                 // column
1:      cmp     x24, x23
        b.hs    9f
        cmp     x26, x22
        b.hs    9f
        add     x0, x19, x24
        bl      sq_varint
        add     x24, x24, x1
        cmp     x24, x23
        b.hi    .Lrd_corrupt
        mov     x10, x0                 // serial type
        str     x10, [sp, #-16]!
        bl      serial_size
        ldr     x10, [sp], #16
        tbnz    x0, #63, .Lrd_corrupt
        mov     x11, x0                 // its bytes
        add     x9, x25, x11
        cmp     x9, x20
        b.hi    .Lrd_corrupt
        add     x12, x21, x26, lsl #5   // the value
        add     x13, x19, x25           // its bytes
        cbz     x10, 2f
        cmp     x10, #8
        b.eq    3f
        cmp     x10, #9
        b.eq    4f
        cmp     x10, #12
        b.hs    6f
        ldrsb   x14, [x13]              // 1-6 integers, 7 REAL: big-endian
        mov     x15, #1
5:      cmp     x15, x11
        b.hs    51f
        ldrb    w9, [x13, x15]
        orr     x14, x9, x14, lsl #8
        add     x15, x15, #1
        b       5b
51:     mov     x9, #SV_INT
        cmp     x10, #7
        b.ne    52f
        mov     x9, #SV_REAL
52:     stp     x9, x14, [x12]
        b       8f
2:      stp     xzr, xzr, [x12]         // NULL
        b       8f
3:      mov     x9, #SV_INT
        stp     x9, xzr, [x12]
        b       8f
4:      mov     x9, #SV_INT
        mov     x14, #1
        stp     x9, x14, [x12]
        b       8f
6:      mov     x9, #SV_BLOB
        tbz     x10, #0, 61f
        mov     x9, #SV_TEXT
61:     stp     x9, x13, [x12]
        str     x11, [x12, #SV_n]
8:      add     x25, x25, x11
        add     x26, x26, #1
        b       1b
9:      mov     x0, x26
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrd_corrupt:
        bl      sq_corrupt

// sv_serial(x0 value) -> x0 = serial type, x1 = bytes of the value
fn sv_serial
        ldr     x9, [x0, #SV_type]
        cbz     x9, 1f
        cmp     x9, #SV_INT
        b.ne    2f
        ldr     x0, [x0, #SV_i]
        bl      int_serial
        ret_fn
1:      mov     x0, #0
        mov     x1, #0
        ret_fn
2:      cmp     x9, #SV_REAL
        b.ne    3f
        mov     x0, #7
        mov     x1, #8
        ret_fn
3:      ldr     x1, [x0, #SV_n]
        lsl     x0, x1, #1
        add     x0, x0, #12
        cmp     x9, #SV_TEXT
        cinc    x0, x0, eq
        ret_fn

// rec_size(x0 values, x1 n) -> x0 = bytes of the record, x1 = bytes of its header
fn rec_size
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // header bytes (serial types)
        mov     x22, #0                 // value bytes
        mov     x23, #0
1:      cmp     x23, x20
        b.hs    2f
        add     x0, x19, x23, lsl #5
        bl      sv_serial
        add     x22, x22, x1
        bl      sq_varintlen
        add     x21, x21, x0
        add     x23, x23, #1
        b       1b
2:      add     x24, x21, #1            // the header's own size varint
3:      mov     x0, x24
        bl      sq_varintlen
        add     x9, x21, x0
        cmp     x9, x24
        b.eq    4f
        mov     x24, x9
        b       3b
4:      add     x0, x24, x22
        mov     x1, x24
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// rec_encode(x0 values, x1 n, x2 dst) -> x0 = bytes written
fn rec_encode
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      rec_size
        mov     x26, x0                 // total
        mov     x22, x1                 // header size
        mov     x0, x21
        mov     x1, x22
        bl      sq_putvarint
        add     x23, x21, x0            // header cursor
        add     x24, x21, x22           // value cursor
        mov     x25, #0
1:      cmp     x25, x20
        b.hs    9f
        add     x0, x19, x25, lsl #5
        bl      sv_serial
        str     x1, [sp, #-16]!
        mov     x1, x0
        mov     x0, x23
        bl      sq_putvarint
        add     x23, x23, x0
        ldr     x2, [sp], #16           // value bytes
        add     x9, x19, x25, lsl #5
        ldr     x10, [x9, #SV_type]
        cmp     x10, #SV_TEXT
        b.hs    3f
        cbz     x2, 4f
        ldr     x11, [x9, #SV_i]        // big-endian, x2 bytes
        mov     x12, x2
2:      sub     x12, x12, #1
        strb    w11, [x24, x12]
        lsr     x11, x11, #8
        cbnz    x12, 2b
        add     x24, x24, x2
        b       4f
3:      ldr     x1, [x9, #SV_i]
        mov     x0, x24
        str     x2, [sp, #-16]!
        bl      memcpy
        ldr     x2, [sp], #16
        add     x24, x24, x2
4:      add     x25, x25, #1
        b       1b
9:      mov     x0, x26
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// rec_cmp(x0 a, x1 alen, x2 b, x3 blen, x4 fields, x5 tie) -> x0 = -1, 0 or 1: two index keys,
// field by field; tie when the first `fields` (or all either has) are equal
fn rec_cmp
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x2
        mov     x20, x3
        mov     x21, x4
        mov     x22, x5
        cmp     x21, #RCMP_MAX
        mov     x9, #RCMP_MAX
        csel    x21, x9, x21, hi
        la      x2, rc_va
        mov     x3, x21
        bl      rec_decode
        mov     x23, x0
        mov     x0, x19
        mov     x1, x20
        la      x2, rc_vb
        mov     x3, x21
        bl      rec_decode
        cmp     x0, x23
        csel    x23, x0, x23, lo        // fields both have
        mov     x24, #0
1:      cmp     x24, x23
        b.hs    8f
        la      x0, rc_va
        add     x0, x0, x24, lsl #5
        la      x1, rc_vb
        add     x1, x1, x24, lsl #5
        bl      sv_cmp
        cbnz    x0, 9f
        add     x24, x24, #1
        b       1b
8:      mov     x0, x22
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
