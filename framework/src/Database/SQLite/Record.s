// framework/src/Database/SQLite/Record.s
//
// Serial types (fileformat2.html, 2.1), and dates as Laravel stores them in SQLite. Records
// themselves are encoded and decoded in Value.s.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .text

// serial_size(x0 serial type) -> x0 = bytes of its value, or -1 for the reserved 10 and 11
leaf serial_size
        cmp     x0, #12
        b.lo    1f
        sub     x0, x0, #12
        lsr     x0, x0, #1
        ret
1:      la      x9, serial_sizes
        ldrsb   x0, [x9, x0]
        ret

// int_serial(x0 value) -> x0 = serial type, x1 = bytes: the smallest that holds it
leaf int_serial
        cmp     x0, #0
        b.ne    1f
        mov     x0, #8
        mov     x1, #0
        ret
1:      cmp     x0, #1
        b.ne    2f
        mov     x0, #9
        mov     x1, #0
        ret
2:      la      x9, int_widths
        mov     x10, #0
3:      ldrb    w11, [x9, x10]
        cmp     x11, #8
        b.eq    4f
        lsl     x12, x11, #3
        sub     x12, x12, #1
        asr     x13, x0, x12            // nothing but sign bits from here up: it fits
        cmn     x13, #1
        b.eq    4f
        cbz     x13, 4f
        add     x10, x10, #1
        b       3b
4:      add     x0, x10, #1
        mov     x1, x11
        ret

// ---------------------------------------------------------------------------------------------
// Dates: 'YYYY-MM-DD HH:MM:SS', the way Laravel stores them in SQLite
// ---------------------------------------------------------------------------------------------

// put_digits(x0 value, x1 dst, x2 count): zero-padded decimal
leaf put_digits
        mov     x9, #10
1:      sub     x2, x2, #1
        udiv    x10, x0, x9
        msub    x11, x10, x9, x0
        add     w11, w11, #'0'
        strb    w11, [x1, x2]
        mov     x0, x10
        cbnz    x2, 1b
        ret

// sq_fmt_datetime(x0 unix, x1 dst): nineteen bytes
fn sq_fmt_datetime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x1
        ldr     x9, =253402300799       // 9999-12-31 23:59:59
        cmp     x0, x9
        csel    x0, x0, x9, ls
        bl      civil
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x1, x19
        mov     x2, #4
        bl      put_digits
        mov     x0, x20
        add     x1, x19, #5
        mov     x2, #2
        bl      put_digits
        mov     x0, x21
        add     x1, x19, #8
        mov     x2, #2
        bl      put_digits
        mov     x0, x22
        add     x1, x19, #11
        mov     x2, #2
        bl      put_digits
        mov     x0, x23
        add     x1, x19, #14
        mov     x2, #2
        bl      put_digits
        mov     x0, x24
        add     x1, x19, #17
        mov     x2, #2
        bl      put_digits
        mov     w9, #'-'
        strb    w9, [x19, #4]
        strb    w9, [x19, #7]
        mov     w9, #' '
        strb    w9, [x19, #10]
        mov     w9, #':'
        strb    w9, [x19, #13]
        strb    w9, [x19, #16]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// digits(x0 p, x1 n) -> x0 = value, or -1 unless all n bytes are digits
leaf digits
        mov     x9, #0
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
        ret
3:      mov     x0, #-1
        ret

// sq_parse_datetime(x0 p, x1 len) -> x0 = unix seconds, or 0 if it is not
// YYYY-MM-DD[( |T)HH:MM[:SS[.fraction]]], what SQLite's date functions call a time string
fn sq_parse_datetime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #10
        b.lo    .Lpd_no
        ldrb    w9, [x19, #4]
        cmp     w9, #'-'
        b.ne    .Lpd_no
        ldrb    w9, [x19, #7]
        cmp     w9, #'-'
        b.ne    .Lpd_no
        mov     x0, x19
        mov     x1, #4
        bl      digits
        mov     x21, x0                 // year
        add     x0, x19, #5
        mov     x1, #2
        bl      digits
        mov     x22, x0                 // month
        add     x0, x19, #8
        mov     x1, #2
        bl      digits
        mov     x23, x0                 // day
        cmp     x21, #1
        b.lt    .Lpd_no
        sub     x9, x22, #1
        cmp     x9, #11
        b.hi    .Lpd_no
        sub     x9, x23, #1
        cmp     x9, #30
        b.hi    .Lpd_no
        mov     x24, #0                 // seconds into the day
        cmp     x20, #16
        b.lo    1f
        ldrb    w9, [x19, #10]
        cmp     w9, #' '
        mov     w10, #'T'
        ccmp    w9, w10, #4, ne
        b.ne    1f
        ldrb    w9, [x19, #13]
        cmp     w9, #':'
        b.ne    .Lpd_no
        add     x0, x19, #11
        mov     x1, #2
        bl      digits
        cmp     x0, #23
        b.hi    .Lpd_no                 // -1 is huge, unsigned
        mov     x9, #3600
        mul     x24, x0, x9
        add     x0, x19, #14
        mov     x1, #2
        bl      digits
        cmp     x0, #59
        b.hi    .Lpd_no
        mov     x9, #60
        madd    x24, x0, x9, x24
        cmp     x20, #19
        b.lo    1f
        ldrb    w9, [x19, #16]
        cmp     w9, #':'
        b.ne    1f
        add     x0, x19, #17
        mov     x1, #2
        bl      digits
        cmp     x0, #59
        b.hi    .Lpd_no
        add     x24, x24, x0
1:      cmp     x22, #2                 // days_from_civil
        cset    x9, ls
        sub     x21, x21, x9            // y -= m <= 2
        mov     x9, #400
        udiv    x10, x21, x9            // era
        msub    x11, x10, x9, x21       // yoe
        sub     x12, x22, #3
        add     x13, x22, #9
        cmp     x22, #2
        csel    x12, x13, x12, ls
        mov     x9, #153
        mov     x13, #2
        madd    x12, x12, x9, x13
        mov     x9, #5
        udiv    x12, x12, x9
        add     x12, x12, x23
        sub     x12, x12, #1            // doy
        mov     x9, #365
        mul     x13, x11, x9
        add     x13, x13, x11, lsr #2
        mov     x9, #100
        udiv    x14, x11, x9
        sub     x13, x13, x14
        add     x13, x13, x12           // doe
        ldr     x9, =146097
        mul     x10, x10, x9
        add     x10, x10, x13
        ldr     x9, =719468
        sub     x10, x10, x9            // days since 1970-01-01
        ldr     x9, =86400
        madd    x0, x10, x9, x24
        b       9f
.Lpd_no:
        mov     x0, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

        .section .rodata
serial_sizes:   .byte 0, 1, 2, 3, 4, 6, 8, 8, 0, 0, -1, -1
int_widths:     .byte 1, 2, 3, 4, 6, 8
