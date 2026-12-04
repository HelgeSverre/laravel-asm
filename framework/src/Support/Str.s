// framework/src/Support/Str.s
//
// Illuminate\Support\Str, the output buffer and the per-request arena.
// Strings are (pointer, length) pairs. Nothing is NUL-terminated unless a syscall insists.

        .include "framework/include/laravel.inc"

        .set OUT_CAP, 0x100000          // 1 MiB of response body
        .set ARENA_CAP, 0x400000        // 4 MiB per request, reset before every request

        .bss
        .balign 16
        .global out_buf
out_buf:        .skip OUT_CAP
        .global out_len
out_len:        .skip 8
        .global out_overflow
out_overflow:   .skip 8                 // set when a write did not fit
        .balign 16
arena:          .skip ARENA_CAP
arena_used:     .skip 8
scratch:        .skip 64
        .global json_hex_tags
json_hex_tags:  .skip 8                 // @json: JSON_HEX_TAG | APOS | AMP | QUOT

        .text

// memcpy(x0 dst, x1 src, x2 n) -> x0 dst. Sixteen bytes at a time, through a NEON register.
leaf memcpy
        mov     x9, x0
1:      cmp     x2, #16
        b.lo    2f
        ldr     q16, [x1], #16
        str     q16, [x9], #16
        sub     x2, x2, #16
        b       1b
2:      cbz     x2, 3f
        ldrb    w10, [x1], #1
        strb    w10, [x9], #1
        sub     x2, x2, #1
        b       2b
3:      ret

// u64_to_str(x0 n) -> x0, x1 = the decimal digits, in the arena
fn u64_to_str
        save    x19, x20
        mov     x19, x0
        mov     x0, #24
        bl      arena_alloc
        mov     x20, x0
        mov     x1, x0
        mov     x0, x19
        bl      u64_to_dec
        mov     x1, x0
        mov     x0, x20
        restore x19, x20
        ret_fn

// memset(x0 dst, w1 byte, x2 n) -> x0 dst. dup fills a q register with the byte.
leaf memset
        mov     x9, x0
        dup     v16.16b, w1
1:      cmp     x2, #16
        b.lo    2f
        str     q16, [x9], #16
        sub     x2, x2, #16
        b       1b
2:      cbz     x2, 3f
        strb    w1, [x9], #1
        sub     x2, x2, #1
        b       2b
3:      ret

// memeq(x0 a, x1 alen, x2 b, x3 blen) -> x0 = 1 if equal
leaf memeq
        cmp     x1, x3
        b.ne    2f
1:      cbz     x1, 3f
        ldrb    w9, [x0], #1
        ldrb    w10, [x2], #1
        cmp     w9, w10
        b.ne    2f
        sub     x1, x1, #1
        b       1b
2:      mov     x0, #0
        ret
3:      mov     x0, #1
        ret

// memieq(x0 a, x1 alen, x2 b, x3 blen) -> x0 = 1 if equal, ASCII case-insensitive
leaf memieq
        cmp     x1, x3
        b.ne    2f
1:      cbz     x1, 3f
        ldrb    w9, [x0], #1
        ldrb    w10, [x2], #1
        sub     w11, w9, #'A'
        cmp     w11, #25
        b.hi    4f
        add     w9, w9, #32
4:      sub     w11, w10, #'A'
        cmp     w11, #25
        b.hi    5f
        add     w10, w10, #32
5:      cmp     w9, w10
        b.ne    2f
        sub     x1, x1, #1
        b       1b
2:      mov     x0, #0
        ret
3:      mov     x0, #1
        ret

// memchr(x0 p, x1 n, w2 c) -> x0 = index or -1
leaf memchr
        mov     x9, #0
1:      cmp     x9, x1
        b.hs    2f
        ldrb    w10, [x0, x9]
        cmp     w10, w2
        b.eq    3f
        add     x9, x9, #1
        b       1b
2:      mov     x0, #-1
        ret
3:      mov     x0, x9
        ret

// memfind(x0 hay, x1 hlen, x2 needle, x3 nlen) -> x0 = index or -1
leaf memfind
        cbz     x3, 5f
        cmp     x3, x1
        b.hi    4f
        sub     x12, x1, x3             // last start
        mov     x9, #0
1:      cmp     x9, x12
        b.hi    4f
        mov     x10, #0
2:      cmp     x10, x3
        b.eq    6f
        add     x13, x9, x10
        ldrb    w14, [x0, x13]
        ldrb    w15, [x2, x10]
        cmp     w14, w15
        b.ne    3f
        add     x10, x10, #1
        b       2b
3:      add     x9, x9, #1
        b       1b
4:      mov     x0, #-1
        ret
5:      mov     x0, #0
        ret
6:      mov     x0, x9
        ret

// strnlen(x0 p, x1 max) -> x0 length up to the first NUL
leaf strnlen
        mov     x9, #0
1:      cmp     x9, x1
        b.hs    2f
        ldrb    w10, [x0, x9]
        cbz     w10, 2f
        add     x9, x9, #1
        b       1b
2:      mov     x0, x9
        ret

// u64_to_dec(x0 n, x1 dst) -> x0 = number of digits written
leaf u64_to_dec
        la      x9, scratch + 32
        mov     x10, x9
        mov     x11, #10
1:      udiv    x12, x0, x11
        msub    x13, x12, x11, x0
        add     w13, w13, #'0'
        strb    w13, [x10, #-1]!
        mov     x0, x12
        cbnz    x0, 1b
        sub     x0, x9, x10             // length
        mov     x12, #0
2:      cmp     x12, x0
        b.eq    3f
        ldrb    w13, [x10, x12]
        strb    w13, [x1, x12]
        add     x12, x12, #1
        b       2b
3:      ret

// dec_to_u64(x0 p, x1 len) -> x0 = value, x1 = 1 if p..len is all digits (and not empty)
leaf dec_to_u64
        mov     x9, #0
        cbz     x1, 3f
        cmp     x1, #19
        b.hi    3f
        mov     x11, #10
1:      cbz     x1, 2f
        ldrb    w10, [x0], #1
        sub     w10, w10, #'0'
        cmp     w10, #9
        b.hi    3f
        madd    x9, x9, x11, x10
        sub     x1, x1, #1
        b       1b
2:      mov     x0, x9
        mov     x1, #1
        ret
3:      mov     x0, #0
        mov     x1, #0
        ret

// hex_encode(x0 dst, x1 src, x2 n): 2n lower-case hex digits
leaf hex_encode
        la      x9, hexdigits
1:      cbz     x2, 2f
        ldrb    w10, [x1], #1
        lsr     w11, w10, #4
        and     w10, w10, #15
        ldrb    w11, [x9, x11]
        ldrb    w10, [x9, x10]
        strb    w11, [x0], #1
        strb    w10, [x0], #1
        sub     x2, x2, #1
        b       1b
2:      ret

// unhex(w0 c) -> w0 = 0..15, or -1
leaf unhex
        sub     w9, w0, #'0'
        cmp     w9, #9
        b.ls    1f
        orr     w0, w0, #0x20
        sub     w9, w0, #'a'
        cmp     w9, #5
        b.hi    2f
        add     w9, w9, #10
1:      mov     w0, w9
        ret
2:      mov     w0, #-1
        ret

// url_decode(x0 dst, x1 src, x2 n) -> x0 = decoded length. '+' is a space, %XX is a byte.
fn url_decode
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0                 // dst cursor
        mov     x20, x1
        add     x21, x1, x2             // end
        mov     x22, x0                 // dst start
1:      cmp     x20, x21
        b.hs    9f
        ldrb    w23, [x20], #1
        cmp     w23, #'+'
        b.ne    2f
        mov     w23, #' '
        b       8f
2:      cmp     w23, #'%'
        b.ne    8f
        add     x9, x20, #2
        cmp     x9, x21
        b.hi    8f
        ldrb    w0, [x20]
        bl      unhex
        tbnz    w0, #31, 8f
        mov     w24, w0
        ldrb    w0, [x20, #1]
        bl      unhex
        tbnz    w0, #31, 8f
        orr     w23, w0, w24, lsl #4
        add     x20, x20, #2
8:      strb    w23, [x19], #1
        b       1b
9:      sub     x0, x19, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The arena: every allocation lives until the response is sent
// ---------------------------------------------------------------------------------------------

// arena_alloc(x0 n) -> x0 = 16-byte aligned pointer. Aborts with 500 when exhausted.
leaf arena_alloc
        la      x9, arena_used
        ldr     x10, [x9]
        add     x11, x10, x0
        add     x11, x11, #15
        and     x11, x11, #~15
        mov     x12, #ARENA_CAP
        cmp     x11, x12
        b.hi    1f
        str     x11, [x9]
        la      x0, arena
        add     x0, x0, x10
        ret
1:      abort   507                     // Insufficient Storage

// arena_try_alloc(x0 n) -> x0 = 16-byte aligned memory, or 0 when the arena is full
leaf arena_try_alloc
        la      x9, arena_used
        ldr     x10, [x9]
        add     x11, x10, x0
        add     x11, x11, #15
        and     x11, x11, #~15
        mov     x12, #ARENA_CAP
        cmp     x11, x12
        b.hi    1f
        str     x11, [x9]
        la      x0, arena
        add     x0, x0, x10
        ret
1:      mov     x0, #0
        ret

// arena_top() -> x0 = where the next arena allocation will start
leaf arena_top
        la      x9, arena_used
        ldr     x10, [x9]
        la      x0, arena
        add     x0, x0, x10
        ret

// arena_rewind(x0 p): give back everything allocated since arena_top() returned p
leaf arena_rewind
        la      x9, arena
        sub     x10, x0, x9
        la      x9, arena_used
        str     x10, [x9]
        ret

leaf arena_reset
        la      x9, arena_used
        str     xzr, [x9]
        ret

// arena_dup(x0 src, x1 n) -> x0 copy, x1 n
fn arena_dup
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, x1
        bl      arena_alloc
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        mov     x1, x20
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The output buffer: the response body, or stdout for console commands
// ---------------------------------------------------------------------------------------------

leaf out_reset
        la      x9, out_len
        str     xzr, [x9]
        la      x9, out_overflow
        str     xzr, [x9]
        ret

// out_bytes(x0 src, x1 n). Touches x0, x2, x9-x13 and q16 only. In a request, a body that
// outgrows the 1 MiB buffer streams out in chunks (out_spill, Response.s); anywhere else it is
// cut off at 1 MiB and out_overflow is raised.
leaf out_bytes
        la      x9, out_len
        ldr     x10, [x9]
        mov     x12, #OUT_CAP
        sub     x13, x12, x10
        cmp     x1, x13
        b.hi    out_bytes_slow          // a tail call: out_bytes_slow returns to our caller
        add     x11, x10, x1
        str     x11, [x9]
        mov     x2, x1
        la      x9, out_buf
        add     x9, x9, x10
1:      cmp     x2, #16
        b.lo    2f
        ldr     q16, [x0], #16
        str     q16, [x9], #16
        sub     x2, x2, #16
        b       1b
2:      cbz     x2, 3f
        ldrb    w10, [x0], #1
        strb    w10, [x9], #1
        sub     x2, x2, #1
        b       2b
3:      ret

// out_char(w0 c). Touches x9-x12 only.
leaf out_char
        la      x9, out_len
        ldr     x10, [x9]
        mov     x12, #OUT_CAP
        cmp     x10, x12
        b.hs    out_char_slow
        la      x11, out_buf
        strb    w0, [x11, x10]
        add     x10, x10, #1
        str     x10, [x9]
        ret

// The slow paths run once per mebibyte at most. They keep every register the leaves keep, and
// all of the vector registers: out_html holds its five comparison masks across out_bytes.
        .macro  scratch_push
        sub     sp, sp, #656
        stp     x0, x1, [sp]
        stp     x2, x3, [sp, #16]
        stp     x4, x5, [sp, #32]
        stp     x6, x7, [sp, #48]
        stp     x8, x9, [sp, #64]
        stp     x10, x11, [sp, #80]
        stp     x12, x13, [sp, #96]
        stp     x14, x15, [sp, #112]
        stp     x16, x17, [sp, #128]
        stp     q0, q1, [sp, #144]
        stp     q2, q3, [sp, #176]
        stp     q4, q5, [sp, #208]
        stp     q6, q7, [sp, #240]
        stp     q8, q9, [sp, #272]
        stp     q10, q11, [sp, #304]
        stp     q12, q13, [sp, #336]
        stp     q14, q15, [sp, #368]
        stp     q16, q17, [sp, #400]
        stp     q18, q19, [sp, #432]
        stp     q20, q21, [sp, #464]
        stp     q22, q23, [sp, #496]
        stp     q24, q25, [sp, #528]
        stp     q26, q27, [sp, #560]
        stp     q28, q29, [sp, #592]
        stp     q30, q31, [sp, #624]
        .endm

        .macro  scratch_pop
        ldp     x0, x1, [sp]
        ldp     x2, x3, [sp, #16]
        ldp     x4, x5, [sp, #32]
        ldp     x6, x7, [sp, #48]
        ldp     x8, x9, [sp, #64]
        ldp     x10, x11, [sp, #80]
        ldp     x12, x13, [sp, #96]
        ldp     x14, x15, [sp, #112]
        ldp     x16, x17, [sp, #128]
        ldp     q0, q1, [sp, #144]
        ldp     q2, q3, [sp, #176]
        ldp     q4, q5, [sp, #208]
        ldp     q6, q7, [sp, #240]
        ldp     q8, q9, [sp, #272]
        ldp     q10, q11, [sp, #304]
        ldp     q12, q13, [sp, #336]
        ldp     q14, q15, [sp, #368]
        ldp     q16, q17, [sp, #400]
        ldp     q18, q19, [sp, #432]
        ldp     q20, q21, [sp, #464]
        ldp     q22, q23, [sp, #496]
        ldp     q24, q25, [sp, #528]
        ldp     q26, q27, [sp, #560]
        ldp     q28, q29, [sp, #592]
        ldp     q30, q31, [sp, #624]
        add     sp, sp, #656
        .endm

// out_bytes_slow(x0 src, x1 n): out_bytes for bytes that do not fit. Fill the buffer, spill it,
// repeat. Returns as out_bytes does: x0 past the source, x1 = n, x2 = 0.
fn out_bytes_slow
        scratch_push
        save    x19, x20
        save    x21, x22
        mov     x19, x0                 // what is left to copy
        mov     x20, x1                 // and how much
        add     x21, x0, x1             // the x0 to return
1:      la      x9, out_len
        ldr     x10, [x9]
        mov     x12, #OUT_CAP
        sub     x22, x12, x10           // room
        cmp     x20, x22
        csel    x2, x20, x22, ls
        add     x11, x10, x2
        str     x11, [x9]
        la      x0, out_buf
        add     x0, x0, x10
        mov     x1, x19
        add     x19, x19, x2
        sub     x20, x20, x2
        bl      memcpy
        cbz     x20, 8f
        la      x9, in_request
        ldr     x9, [x9]
        cbz     x9, 7f                  // a console command: cut it off
        bl      out_spill
        b       1b
7:      la      x9, out_overflow
        mov     x10, #1
        str     x10, [x9]
8:      str     x21, [sp, #32]          // the saved x0
        str     xzr, [sp, #48]          // the saved x2
        restore x21, x22
        restore x19, x20
        scratch_pop
        ret_fn

// out_char_slow(w0 c): out_char on a full buffer
fn out_char_slow
        scratch_push
        la      x9, in_request
        ldr     x9, [x9]
        cbz     x9, 7f
        bl      out_spill
        ldr     x0, [sp]                // the character
        la      x9, out_len
        ldr     x10, [x9]
        la      x11, out_buf
        strb    w0, [x11, x10]
        add     x10, x10, #1
        str     x10, [x9]
        b       8f
7:      la      x9, out_overflow
        mov     x10, #1
        str     x10, [x9]
8:      scratch_pop
        ret_fn

// out_reserve(x0 n): make room for n bytes now, so no flush can fall inside what comes next
fn out_reserve
        la      x9, out_len
        ldr     x10, [x9]
        mov     x12, #OUT_CAP
        sub     x13, x12, x10
        cmp     x0, x13
        b.ls    9f
        la      x9, in_request
        ldr     x9, [x9]
        cbz     x9, 9f
        bl      out_spill
9:      ret_fn

// out_spaces(x0 n)
fn out_spaces
        save    x19, x20
        mov     x19, x0
1:      cbz     x19, 2f
        mov     w0, #' '
        bl      out_char
        sub     x19, x19, #1
        b       1b
2:      restore x19, x20
        ret_fn

// out_padded(x0 src, x1 n, x2 width): the string, then spaces up to width
fn out_padded
        save    x19, x20
        mov     x19, x1
        mov     x20, x2
        bl      out_bytes
        subs    x0, x20, x19
        b.ls    1f
        bl      out_spaces
1:      restore x19, x20
        ret_fn

// out_u64(x0 n)
fn out_u64
        save    x19, x20
        la      x19, scratch
        add     x1, x19, #40
        bl      u64_to_dec
        mov     x1, x0
        add     x0, x19, #40
        bl      out_bytes
        restore x19, x20
        ret_fn

// out_u64_pad(x0 n, x1 width): zero-padded
fn out_u64_pad
        save    x19, x20
        save    x21, x22
        mov     x21, x1
        la      x19, scratch
        add     x1, x19, #40
        bl      u64_to_dec
        mov     x20, x0
1:      cmp     x21, x20
        b.ls    2f
        mov     w0, #'0'
        bl      out_char
        sub     x21, x21, #1
        b       1b
2:      add     x0, x19, #40
        mov     x1, x20
        bl      out_bytes
        restore x21, x22
        restore x19, x20
        ret_fn

// out_hex64(x0 n): 0x%016x
fn out_hex64
        save    x19, x20
        mov     x19, x0
        out     "0x"
        mov     x20, #60
1:      lsr     x9, x19, x20
        and     x9, x9, #15
        la      x10, hexdigits
        ldrb    w0, [x10, x9]
        bl      out_char
        subs    x20, x20, #4
        b.pl    1b
        restore x19, x20
        ret_fn

// out_html(x0 src, x1 n): {{ $value }}. htmlspecialchars(ENT_QUOTES), sixteen bytes at a time:
// NEON compares every lane against the five special characters, and clean chunks are copied whole.
fn out_html
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        add     x20, x0, x1
        movi    v1.16b, #'&'
        movi    v2.16b, #'<'
        movi    v3.16b, #'>'
        movi    v4.16b, #'"'
        movi    v5.16b, #0x27           // '
1:      sub     x9, x20, x19
        cmp     x9, #16
        b.lo    3f
        ldr     q0, [x19]
        cmeq    v6.16b, v0.16b, v1.16b
        cmeq    v7.16b, v0.16b, v2.16b
        orr     v6.16b, v6.16b, v7.16b
        cmeq    v7.16b, v0.16b, v3.16b
        orr     v6.16b, v6.16b, v7.16b
        cmeq    v7.16b, v0.16b, v4.16b
        orr     v6.16b, v6.16b, v7.16b
        cmeq    v7.16b, v0.16b, v5.16b
        orr     v6.16b, v6.16b, v7.16b
        umaxv   b7, v6.16b
        fmov    w9, s7
        cbnz    w9, 2f
        mov     x0, x19                 // clean: copy all sixteen
        mov     x1, #16
        bl      out_bytes
        add     x19, x19, #16
        b       1b
2:      add     x21, x19, #16           // dirty: byte by byte for this chunk
        b       4f
3:      mov     x21, x20
4:      cmp     x19, x21
        b.hs    9f
        ldrb    w22, [x19], #1
        cmp     w22, #'&'
        b.eq    5f
        cmp     w22, #'<'
        b.eq    6f
        cmp     w22, #'>'
        b.eq    7f
        cmp     w22, #'"'
        b.eq    8f
        cmp     w22, #0x27
        b.eq    10f
        mov     w0, w22
        bl      out_char
        b       4b
5:      out     "&amp;"
        b       4b
6:      out     "&lt;"
        b       4b
7:      out     "&gt;"
        b       4b
8:      out     "&quot;"
        b       4b
10:     out     "&#039;"
        b       4b
9:      cmp     x19, x20
        b.lo    1b
        restore x21, x22
        restore x19, x20
        ret_fn

// out_json_str(x0 src, x1 n): a JSON string literal, quotes included
fn out_json_str
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        add     x20, x0, x1
        mov     w0, #'"'
        bl      out_char
1:      cmp     x19, x20
        b.hs    9f
        ldrb    w21, [x19], #1
        la      x9, json_hex_tags
        ldr     x9, [x9]
        cbz     x9, 6f
        cmp     w21, #'<'
        b.eq    4f
        cmp     w21, #'>'
        b.eq    4f
        cmp     w21, #'&'
        b.eq    4f
        cmp     w21, #0x27
        b.eq    4f
        cmp     w21, #'"'
        b.eq    4f
6:      cmp     w21, #'"'
        b.eq    2f
        cmp     w21, #'\\'
        b.eq    2f
        cmp     w21, #'\n'
        b.eq    3f
        cmp     w21, #0x20
        b.lo    4f
        mov     w0, w21
        bl      out_char
        b       1b
2:      mov     w0, #'\\'
        bl      out_char
        mov     w0, w21
        bl      out_char
        b       1b
3:      out     "\\n"
        b       1b
4:      out     "\\u00"
        la      x9, hexdigits
        lsr     w10, w21, #4
        ldrb    w0, [x9, x10]
        bl      out_char
        la      x9, hexdigits
        and     w10, w21, #15
        ldrb    w0, [x9, x10]
        bl      out_char
        b       1b
9:      mov     w0, #'"'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Carbon
// ---------------------------------------------------------------------------------------------

// now() -> x0 = unix seconds
fn now
        sub     sp, sp, #16
        mov     x0, #0                  // CLOCK_REALTIME
        mov     x1, sp
        syscall SYS_clock_gettime
        ldr     x0, [sp]
        add     sp, sp, #16
        ret_fn

// hrtime() -> x0 = monotonic nanoseconds, from the generic timer: no syscall
fn hrtime
        mrs     x9, cntvct_el0
        mrs     x10, cntfrq_el0
        udiv    x11, x9, x10            // whole seconds
        msub    x12, x11, x10, x9       // and the ticks left over
        ldr     x13, =1000000000
        mul     x12, x12, x13
        udiv    x12, x12, x10
        madd    x0, x11, x13, x12
        ret_fn

// civil(x0 unix) -> x0 year, x1 month, x2 day, x3 hour, x4 minute, x5 second
// Howard Hinnant's days_from_civil, inverted.
leaf civil
        ldr     x9, =86400
        udiv    x10, x0, x9             // days
        msub    x11, x10, x9, x0        // seconds of day
        mov     x9, #3600
        udiv    x3, x11, x9
        msub    x11, x3, x9, x11
        mov     x9, #60
        udiv    x4, x11, x9
        msub    x5, x4, x9, x11
        ldr     x9, =719468
        add     x10, x10, x9            // z
        ldr     x9, =146097
        udiv    x12, x10, x9            // era
        msub    x13, x12, x9, x10       // doe
        mov     x9, #1460
        udiv    x14, x13, x9
        sub     x15, x13, x14
        ldr     x9, =36524
        udiv    x14, x13, x9
        add     x15, x15, x14
        ldr     x9, =146096
        udiv    x14, x13, x9
        sub     x15, x15, x14
        mov     x9, #365
        udiv    x15, x15, x9            // yoe
        mov     x9, #400
        madd    x0, x12, x9, x15        // y
        mov     x9, #365
        mul     x14, x15, x9
        add     x14, x14, x15, lsr #2
        mov     x9, #100
        udiv    x16, x15, x9
        sub     x14, x14, x16
        sub     x14, x13, x14           // doy
        mov     x9, #5
        mov     x16, #2
        madd    x15, x14, x9, x16
        mov     x9, #153
        udiv    x15, x15, x9            // mp
        mov     x9, #153
        mov     x16, #2
        madd    x16, x15, x9, x16
        mov     x9, #5
        udiv    x16, x16, x9
        sub     x2, x14, x16
        add     x2, x2, #1              // d
        cmp     x15, #10
        add     x1, x15, #3
        sub     x16, x15, #9
        csel    x1, x1, x16, lo         // m
        cmp     x1, #2
        cinc    x0, x0, ls
        ret

// out_datetime(x0 unix): Y-m-d H:i:s
fn out_datetime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        bl      civil
        mov     x19, x1
        mov     x20, x2
        mov     x21, x3
        mov     x22, x4
        mov     x23, x5
        mov     x1, #4
        bl      out_u64_pad
        mov     w0, #'-'
        bl      out_char
        mov     x0, x19
        mov     x1, #2
        bl      out_u64_pad
        mov     w0, #'-'
        bl      out_char
        mov     x0, x20
        mov     x1, #2
        bl      out_u64_pad
        mov     w0, #' '
        bl      out_char
        mov     x0, x21
        mov     x1, #2
        bl      out_u64_pad
        mov     w0, #':'
        bl      out_char
        mov     x0, x22
        mov     x1, #2
        bl      out_u64_pad
        mov     w0, #':'
        bl      out_char
        mov     x0, x23
        mov     x1, #2
        bl      out_u64_pad
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// out_iso8601(x0 unix): "2026-12-03T13:45:00.000000Z", like Carbon's toJSON()
fn out_iso8601
        save    x19, x20
        mov     x19, x0
        mov     x0, #28                 // the T is swapped in afterwards: keep it in the buffer
        bl      out_reserve
        mov     w0, #'"'
        bl      out_char
        mov     x0, x19
        bl      out_datetime
        la      x9, out_overflow        // truncated: there is no space to swap
        ldr     x9, [x9]
        cbnz    x9, 1f
        la      x9, out_len             // swap the space for a T
        ldr     x10, [x9]
        sub     x10, x10, #9
        la      x11, out_buf
        mov     w12, #'T'
        strb    w12, [x11, x10]
1:
        out     ".000000Z\""
        restore x19, x20
        ret_fn

        .section .rodata
hexdigits:
        .ascii  "0123456789abcdef"
