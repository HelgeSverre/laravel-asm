// framework/src/Database/SQLite/DateTime.s
//
// date(), time(), datetime(), julianday(), unixepoch() and strftime(), as date.c computes them.
// A time value is held as SQLite holds it: the Julian day times 86,400,000 (milliseconds), and
// the calendar fields it is computed from or into, each with a flag saying whether it is valid.
//
//   values     'YYYY-MM-DD', 'YYYY-MM-DD HH:MM[:SS[.SSS]]' (a 'T' also separates), 'HH:MM[:SS]',
//              each with an optional [+-]HH:MM or Z; 'now'; a number, as a Julian day
//   modifiers  '+N days', hours, minutes, seconds, months, years (or '-'), '+HH:MM[:SS]',
//              'start of day', 'start of month', 'start of year', 'weekday N', 'unixepoch',
//              'julianday', 'auto', 'subsec', and 'localtime' and 'utc', which change nothing:
//              local time is UTC here
//   strftime   %d %f %H %j %J %m %M %s %S %w %W %Y %%, the set of SQLite 3.45
//
// 'now' is read once per statement (Exec.s clears dt_now), with clock_gettime(CLOCK_REALTIME).
// A value or modifier this code cannot read makes the result NULL, as it does in SQLite.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set DT_jd, 0
        .set DT_Y, 8
        .set DT_M, 16
        .set DT_D, 24
        .set DT_h, 32
        .set DT_m, 40
        .set DT_tz, 48
        .set DT_s, 56                   // seconds, a double
        .set DT_validJD, 64             // bytes from here
        .set DT_rawS, 65
        .set DT_validYMD, 66
        .set DT_validHMS, 67
        .set DT_validTZ, 68
        .set DT_tzSet, 69
        .set DT_isError, 70
        .set DT_subsec, 71
        .set DT_SIZE, 80
        .set DT_BUF, 128                // a value or modifier's text, NUL-terminated
        .set JD_UNIX, 210866760000000   // the Unix epoch, as a Julian day in milliseconds
        .set JD_MAX, 464269060799999    // 9999-12-31 23:59:59.999

        .section .rodata
        .balign 8
// The "+N unit" modifiers: name, its length, the largest N, milliseconds per unit / 1000
dt_units:
        .ascii  "second\0\0"
        .quad   6
        .double 4.6427e+14, 1.0
        .ascii  "minute\0\0"
        .quad   6
        .double 7.7379e+12, 60.0
        .ascii  "hour\0\0\0\0"
        .quad   4
        .double 1.2897e+11, 3600.0
        .ascii  "day\0\0\0\0\0"
        .quad   3
        .double 5373485.0, 86400.0
        .ascii  "month\0\0\0"
        .quad   5
        .double 176546.0, 2592000.0
        .ascii  "year\0\0\0\0"
        .quad   4
        .double 14713.0, 31536000.0
        .set DU_SIZE, 32
        .set DU_COUNT, 6
dt_c1867216:    .double 1867216.25
dt_c36524:      .double 36524.25
dt_c122:        .double 122.1
dt_c365:        .double 365.25
dt_c30:         .double 30.6001
dt_c1524:       .double 1524.5
dt_cday:        .double 86400000.0
dt_cmax:        .double 5373484.5
dt_cunix:       .double 210866760000000.0
dt_cjdmax:      .double 464269060800000.0

        .bss
        .balign 8
        .global dt_now
dt_now:         .skip 8                 // 'now' for this statement, in Julian milliseconds, or 0

        .text

// ---------------------------------------------------------------------------------------------
// Computing
// ---------------------------------------------------------------------------------------------

// dt_error(x0 p): the value is out of range: everything cleared, isError set
fn dt_error
        save    x19, x20
        mov     x19, x0
        mov     w1, #0
        mov     x2, #DT_SIZE
        bl      memset
        mov     w9, #1
        strb    w9, [x19, #DT_isError]
        restore x19, x20
        ret_fn

// dt_clear(x0 p): YMD, HMS and TZ no longer valid (clearYMD_HMS_TZ)
leaf dt_clear
        strb    wzr, [x0, #DT_validYMD]
        strb    wzr, [x0, #DT_validHMS]
        strb    wzr, [x0, #DT_validTZ]
        ret

// dt_jd(x0 p): computeJD
fn dt_jd
        ldrb    w9, [x0, #DT_validJD]
        cbnz    w9, 9f
        mov     x10, #2000
        mov     x11, #1
        mov     x12, #1
        ldrb    w9, [x0, #DT_validYMD]
        cbz     w9, 1f
        ldr     x10, [x0, #DT_Y]
        ldr     x11, [x0, #DT_M]
        ldr     x12, [x0, #DT_D]
1:      mov     x9, #-4713
        cmp     x10, x9
        b.lt    8f
        mov     x9, #9999
        cmp     x10, x9
        b.gt    8f
        ldrb    w9, [x0, #DT_rawS]
        cbnz    w9, 8f
        cmp     x11, #2
        b.gt    2f
        sub     x10, x10, #1
        add     x11, x11, #12
2:      mov     x9, #100
        sdiv    x13, x10, x9            // A = Y / 100
        mov     x14, #2
        sub     x14, x14, x13
        asr     x15, x13, #63           // A / 4, truncated toward zero
        add     x15, x13, x15, lsr #62
        asr     x15, x15, #2
        add     x14, x14, x15           // B = 2 - A + A / 4
        mov     x15, #4716
        add     x15, x10, x15
        mov     x16, #36525
        mul     x15, x15, x16
        sdiv    x15, x15, x9            // X1 = 36525 * (Y + 4716) / 100
        add     x16, x11, #1
        ldr     x17, =306001
        mul     x16, x16, x17
        mov     x17, #10000
        sdiv    x16, x16, x17           // X2 = 306001 * (M + 1) / 10000
        add     x15, x15, x16
        add     x15, x15, x12
        add     x15, x15, x14
        scvtf   d0, x15
        la      x9, dt_c1524
        ldr     d1, [x9]
        fsub    d0, d0, d1
        la      x9, dt_cday
        ldr     d1, [x9]
        fmul    d0, d0, d1
        fcvtzs  x13, d0
        str     x13, [x0, #DT_jd]
        mov     w9, #1
        strb    w9, [x0, #DT_validJD]
        ldrb    w9, [x0, #DT_validHMS]
        cbz     w9, 9f
        ldr     x9, [x0, #DT_h]
        ldr     x10, =3600000
        mul     x9, x9, x10
        ldr     x10, [x0, #DT_m]
        ldr     x11, =60000
        madd    x9, x10, x11, x9
        ldr     d0, [x0, #DT_s]
        ldr     x10, =0x408f400000000000 // 1000.0
        fmov    d1, x10
        fmul    d0, d0, d1
        fmov    d1, #0.5
        fadd    d0, d0, d1
        fcvtzs  x10, d0
        add     x9, x9, x10
        add     x13, x13, x9
        str     x13, [x0, #DT_jd]
        ldrb    w9, [x0, #DT_validTZ]
        cbz     w9, 9f
        ldr     x9, [x0, #DT_tz]
        ldr     x10, =60000
        msub    x13, x9, x10, x13
        str     x13, [x0, #DT_jd]
        bl      dt_clear
9:      ret_fn
8:      bl      dt_error
        ret_fn

// dt_valid(x0 jd) -> x0 = 1 if a Julian millisecond count is one this code handles
leaf dt_valid
        tbnz    x0, #63, 1f
        ldr     x9, =JD_MAX
        cmp     x0, x9
        cset    x0, ls
        ret
1:      mov     x0, #0
        ret

// dt_ymd(x0 p): computeYMD
fn dt_ymd
        save    x19, x20
        mov     x19, x0
        ldrb    w9, [x19, #DT_validYMD]
        cbnz    w9, 9f
        ldrb    w9, [x19, #DT_validJD]
        cbnz    w9, 1f
        mov     x9, #2000
        mov     x10, #1
        stp     x9, x10, [x19, #DT_Y]
        str     x10, [x19, #DT_D]
        b       8f
1:      ldr     x0, [x19, #DT_jd]
        bl      dt_valid
        cbnz    x0, 2f
        mov     x0, x19
        bl      dt_error
        b       9f
2:      ldr     x9, [x19, #DT_jd]
        ldr     x10, =43200000
        add     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x9, x9, x10             // Z
        scvtf   d0, x9
        la      x10, dt_c1867216
        ldr     d1, [x10]
        fsub    d0, d0, d1
        la      x10, dt_c36524
        ldr     d1, [x10]
        fdiv    d0, d0, d1
        fcvtzs  x10, d0                 // A
        asr     x11, x10, #63
        add     x11, x10, x11, lsr #62
        asr     x11, x11, #2            // A / 4
        add     x10, x9, x10
        add     x10, x10, #1
        sub     x10, x10, x11           // A = Z + 1 + A - A / 4
        add     x10, x10, #1524         // B
        scvtf   d0, x10
        la      x11, dt_c122
        ldr     d1, [x11]
        fsub    d0, d0, d1
        la      x11, dt_c365
        ldr     d1, [x11]
        fdiv    d0, d0, d1
        fcvtzs  x11, d0                 // C
        and     x12, x11, #32767
        mov     x13, #36525
        mul     x12, x12, x13
        mov     x13, #100
        sdiv    x12, x12, x13           // D
        sub     x13, x10, x12
        scvtf   d0, x13
        la      x14, dt_c30
        ldr     d1, [x14]
        fdiv    d0, d0, d1
        fcvtzs  x13, d0                 // E
        scvtf   d0, x13
        fmul    d0, d0, d1
        fcvtzs  x14, d0                 // X1
        sub     x15, x10, x12
        sub     x15, x15, x14
        str     x15, [x19, #DT_D]
        sub     x15, x13, #1
        sub     x16, x13, #13
        cmp     x13, #14
        csel    x15, x15, x16, lt
        str     x15, [x19, #DT_M]
        mov     x16, #4716
        sub     x16, x11, x16
        add     x17, x16, #1
        cmp     x15, #2
        csel    x16, x16, x17, gt
        str     x16, [x19, #DT_Y]
8:      mov     w9, #1
        strb    w9, [x19, #DT_validYMD]
9:      restore x19, x20
        ret_fn

// dt_hms(x0 p): computeHMS
fn dt_hms
        save    x19, x20
        mov     x19, x0
        ldrb    w9, [x19, #DT_validHMS]
        cbnz    w9, 9f
        bl      dt_jd
        ldr     x9, [x19, #DT_jd]
        ldr     x10, =43200000
        add     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x11, x9, x10
        msub    x9, x11, x10, x9        // day_ms
        ldr     x10, =60000
        sdiv    x11, x9, x10
        msub    x12, x11, x10, x9       // day_ms % 60000
        scvtf   d0, x12
        ldr     x13, =0x408f400000000000
        fmov    d1, x13
        fdiv    d0, d0, d1
        str     d0, [x19, #DT_s]
        mov     x10, #60
        sdiv    x12, x11, x10
        msub    x13, x12, x10, x11
        stp     x12, x13, [x19, #DT_h]
        strb    wzr, [x19, #DT_rawS]
        mov     w9, #1
        strb    w9, [x19, #DT_validHMS]
9:      restore x19, x20
        ret_fn

// dt_ymdhms(x0 p)
fn dt_ymdhms
        save    x19, x20
        mov     x19, x0
        bl      dt_ymd
        mov     x0, x19
        bl      dt_hms
        restore x19, x20
        ret_fn

// dt_set_now(x0 p) -> x0 = 0: 'now'
fn dt_set_now
        save    x19, x20
        mov     x19, x0
        la      x9, dt_now
        ldr     x10, [x9]
        cbnz    x10, 1f
        sub     sp, sp, #16
        mov     x0, #0                  // CLOCK_REALTIME
        mov     x1, sp
        syscall SYS_clock_gettime
        ldp     x10, x11, [sp]
        add     sp, sp, #16
        mov     x12, #1000
        mul     x10, x10, x12
        ldr     x12, =1000000
        udiv    x11, x11, x12
        add     x10, x10, x11
        ldr     x12, =JD_UNIX
        add     x10, x10, x12
        la      x9, dt_now
        str     x10, [x9]
1:      str     x10, [x19, #DT_jd]
        mov     w9, #1
        strb    w9, [x19, #DT_validJD]
        mov     x0, #0
        restore x19, x20
        ret_fn

// dt_raw(x0 p, d0 r): a number as the value (setRawDateNumber): a Julian day when in range
fn dt_raw
        str     d0, [x0, #DT_s]
        mov     w9, #1
        strb    w9, [x0, #DT_rawS]
        fcmp    d0, #0.0
        b.lt    9f
        la      x9, dt_cmax
        ldr     d1, [x9]
        fcmp    d0, d1
        b.ge    9f
        la      x9, dt_cday
        ldr     d1, [x9]
        fmul    d0, d0, d1
        fmov    d1, #0.5
        fadd    d0, d0, d1
        fcvtzs  x9, d0
        str     x9, [x0, #DT_jd]
        mov     w9, #1
        strb    w9, [x0, #DT_validJD]
9:      ret_fn

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

// dt_digits(x0 z, x1 n, x2 min, x3 max) -> x0 = the value of n digits at z, or -1 when they are
// not n digits or out of range
leaf dt_digits
        mov     x9, #0
        mov     x10, #0
1:      cmp     x10, x1
        b.hs    2f
        ldrb    w11, [x0, x10]
        sub     w11, w11, #'0'
        cmp     w11, #9
        b.hi    8f
        mov     x12, #10
        madd    x9, x9, x12, x11
        add     x10, x10, #1
        b       1b
2:      cmp     x9, x2
        b.lt    8f
        cmp     x9, x3
        b.gt    8f
        mov     x0, x9
        ret
8:      mov     x0, #-1
        ret

// dt_strlen(x0 z) -> x0 = the length of a value or modifier's text
leaf dt_strlen
        mov     x1, #DT_BUF
        b       strnlen

// dt_isspace(w0 c) -> x0 = 1 for an ASCII space
leaf dt_isspace
        cmp     w0, #' '
        b.eq    1f
        sub     w9, w0, #9
        cmp     w9, #4
        b.ls    1f
        mov     x0, #0
        ret
1:      mov     x0, #1
        ret

// dt_skipsp(x0 z) -> x0 = past any spaces
fn dt_skipsp
        save    x19, x20
        mov     x19, x0
1:      ldrb    w0, [x19]
        bl      dt_isspace
        cbz     x0, 2f
        add     x19, x19, #1
        b       1b
2:      mov     x0, x19
        restore x19, x20
        ret_fn

// dt_parse_tz(x0 z, x1 p) -> x0 = 0 if the rest is a time zone or nothing (parseTimezone)
fn dt_parse_tz
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        bl      dt_skipsp
        mov     x19, x0
        str     xzr, [x20, #DT_tz]
        ldrb    w9, [x19]
        mov     x21, #-1
        cmp     w9, #'-'
        b.eq    1f
        mov     x21, #1
        cmp     w9, #'+'
        b.eq    1f
        orr     w10, w9, #0x20
        cmp     w10, #'z'
        b.eq    3f
        cmp     w9, #0
        cset    x0, ne
        b       9f
1:      add     x0, x19, #1
        mov     x1, #2
        mov     x2, #0
        mov     x3, #14
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x22, x0
        ldrb    w9, [x19, #3]
        cmp     w9, #':'
        b.ne    8f
        add     x0, x19, #4
        mov     x1, #2
        mov     x2, #0
        mov     x3, #59
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x9, #60
        madd    x0, x22, x9, x0
        mul     x0, x0, x21
        str     x0, [x20, #DT_tz]
        add     x19, x19, #6
        b       4f
3:      add     x19, x19, #1
4:      mov     x0, x19
        bl      dt_skipsp
        mov     w9, #1
        strb    w9, [x20, #DT_tzSet]
        ldrb    w9, [x0]
        cmp     w9, #0
        cset    x0, ne
        b       9f
8:      mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// dt_parse_hms(x0 z, x1 p) -> x0 = 0 if z is HH:MM[:SS[.SSS]] and a time zone (parseHhMmSs)
fn dt_parse_hms
        save    x19, x20
        save    x21, x22
        save    x23, x24
        str     d8, [sp, #-16]!
        mov     x19, x0
        mov     x20, x1
        mov     x1, #2
        mov     x2, #0
        mov     x3, #24
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x21, x0                 // h
        ldrb    w9, [x19, #2]
        cmp     w9, #':'
        b.ne    8f
        add     x0, x19, #3
        mov     x1, #2
        mov     x2, #0
        mov     x3, #59
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x22, x0                 // m
        add     x19, x19, #5
        mov     x23, #0                 // s
        movi    d8, #0                  // the fraction
        ldrb    w9, [x19]
        cmp     w9, #':'
        b.ne    5f
        add     x0, x19, #1
        mov     x1, #2
        mov     x2, #0
        mov     x3, #59
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x23, x0
        add     x19, x19, #3
        ldrb    w9, [x19]
        cmp     w9, #'.'
        b.ne    5f
        ldrb    w9, [x19, #1]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    5f
        add     x19, x19, #1
        fmov    d1, #1.0                // the scale
        fmov    d2, #10.0
3:      ldrb    w9, [x19]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    4f
        fmul    d8, d8, d2
        scvtf   d3, w9
        fadd    d8, d8, d3
        fmul    d1, d1, d2
        add     x19, x19, #1
        b       3b
4:      fdiv    d8, d8, d1
5:      strb    wzr, [x20, #DT_validJD]
        strb    wzr, [x20, #DT_rawS]
        mov     w9, #1
        strb    w9, [x20, #DT_validHMS]
        stp     x21, x22, [x20, #DT_h]
        scvtf   d0, x23
        fadd    d0, d0, d8
        str     d0, [x20, #DT_s]
        mov     x0, x19
        mov     x1, x20
        bl      dt_parse_tz
        cbnz    x0, 8f
        ldr     x9, [x20, #DT_tz]
        cmp     x9, #0
        cset    w9, ne
        strb    w9, [x20, #DT_validTZ]
        mov     x0, #0
        b       9f
8:      mov     x0, #1
9:      ldr     d8, [sp], #16
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// dt_parse_ymd(x0 z, x1 p) -> x0 = 0 if z is YYYY-MM-DD, then an optional time (parseYyyyMmDd)
fn dt_parse_ymd
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x24, #0                 // negative
        ldrb    w9, [x19]
        cmp     w9, #'-'
        b.ne    1f
        add     x19, x19, #1
        mov     x24, #1
1:      mov     x0, x19
        mov     x1, #4
        mov     x2, #0
        mov     x3, #9999
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x21, x0
        ldrb    w9, [x19, #4]
        cmp     w9, #'-'
        b.ne    8f
        add     x0, x19, #5
        mov     x1, #2
        mov     x2, #1
        mov     x3, #12
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x22, x0
        ldrb    w9, [x19, #7]
        cmp     w9, #'-'
        b.ne    8f
        add     x0, x19, #8
        mov     x1, #2
        mov     x2, #1
        mov     x3, #31
        bl      dt_digits
        tbnz    x0, #63, 8f
        mov     x23, x0
        add     x19, x19, #10
2:      ldrb    w0, [x19]               // spaces and a T
        cmp     w0, #'T'
        b.eq    3f
        bl      dt_isspace
        cbz     x0, 4f
3:      add     x19, x19, #1
        b       2b
4:      mov     x0, x19
        mov     x1, x20
        bl      dt_parse_hms
        cbz     x0, 5f
        ldrb    w9, [x19]
        cbnz    w9, 8f
        strb    wzr, [x20, #DT_validHMS]
5:      strb    wzr, [x20, #DT_validJD]
        mov     w9, #1
        strb    w9, [x20, #DT_validYMD]
        cbz     x24, 6f
        neg     x21, x21
6:      stp     x21, x22, [x20, #DT_Y]
        str     x23, [x20, #DT_D]
        ldrb    w9, [x20, #DT_validTZ]
        cbz     w9, 7f
        mov     x0, x20
        bl      dt_jd
7:      mov     x0, #0
        b       9f
8:      mov     x0, #1
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// dt_word(x0 z, x1 word) -> x0 = 1 if the NUL-terminated z is the lower-case word, in any case
leaf dt_word
1:      ldrb    w9, [x0], #1
        ldrb    w10, [x1], #1
        sub     w11, w9, #'A'
        cmp     w11, #25
        b.hi    2f
        orr     w9, w9, #0x20
2:      cmp     w9, w10
        b.ne    8f
        cbnz    w9, 1b
        mov     x0, #1
        ret
8:      mov     x0, #0
        ret

// dt_prefix(x0 z, x1 word) -> x0 = 1 if z starts with the lower-case word, in any case
leaf dt_prefix
1:      ldrb    w10, [x1], #1
        cbz     w10, 9f
        ldrb    w9, [x0], #1
        sub     w11, w9, #'A'
        cmp     w11, #25
        b.hi    2f
        orr     w9, w9, #0x20
2:      cmp     w9, w10
        b.eq    1b
        mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// dt_number(x0 z, x1 n) -> x0 = 1 if the n bytes are a number and nothing else, d0 = its value
fn dt_number
        mov     x2, #1
        bl      sv_parse_num
        cbz     x0, 8f
        fmov    d0, x1
        cmp     x0, #SV_REAL
        b.eq    1f
        scvtf   d0, x1
1:      mov     x0, #1
        ret_fn
8:      mov     x0, #0
        ret_fn

// dt_parse(x0 z, x1 p) -> x0 = 0 if z is a time value (parseDateOrTime)
fn dt_parse
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      dt_parse_ymd
        cbz     x0, 9f
        mov     x0, x19
        mov     x1, x20
        bl      dt_parse_hms
        cbz     x0, 9f
        mov     x0, x19
        lit     x1, x2, "now\0"
        bl      dt_word
        cbz     x0, 1f
        mov     x0, x20
        bl      dt_set_now
        b       9f
1:      mov     x0, x19
        bl      dt_strlen
        mov     x1, x0
        mov     x0, x19
        bl      dt_number
        cbz     x0, 2f
        mov     x0, x20
        bl      dt_raw
        mov     x0, #0
        b       9f
2:      mov     x0, x19
        lit     x1, x2, "subsec\0"
        bl      dt_word
        cbnz    x0, 3f
        mov     x0, x19
        lit     x1, x2, "subsecond\0"
        bl      dt_word
        cbz     x0, 8f
3:      mov     w9, #1
        strb    w9, [x20, #DT_subsec]
        mov     x0, x20
        bl      dt_set_now
        b       9f
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// dt_cstr(x0 value, x1 buffer) -> x0 = the value's text in the buffer, NUL-terminated; 0 for
// NULL or text too long to be a time value
fn dt_cstr
        save    x19, x20
        mov     x19, x1
        bl      fx_str
        cbz     x0, 9f
        cmp     x1, #(DT_BUF - 1)
        b.hs    8f
        mov     x20, x1
        mov     x1, x0
        mov     x0, x19
        mov     x2, x20
        bl      memcpy
        strb    wzr, [x19, x20]
        mov     x0, x19
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Modifiers
// ---------------------------------------------------------------------------------------------

// dt_modifier(x0 p, x1 z, x2 index) -> x0 = 0 if z is a modifier, applied (parseModifier)
fn dt_modifier
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        stp     d8, d9, [sp, #-16]!
        sub     sp, sp, #DT_SIZE
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x20
        lit     x1, x2, "auto\0"
        bl      dt_word
        cbnz    x0, .Lmd_auto
        mov     x0, x20
        lit     x1, x2, "julianday\0"
        bl      dt_word
        cbnz    x0, .Lmd_julianday
        mov     x0, x20
        lit     x1, x2, "localtime\0"
        bl      dt_word
        cbnz    x0, .Lmd_localtime
        mov     x0, x20
        lit     x1, x2, "unixepoch\0"
        bl      dt_word
        cbnz    x0, .Lmd_unixepoch
        mov     x0, x20
        lit     x1, x2, "utc\0"
        bl      dt_word
        cbnz    x0, .Lmd_utc
        mov     x0, x20
        lit     x1, x2, "weekday \0"
        bl      dt_prefix
        cbnz    x0, .Lmd_weekday
        mov     x0, x20
        lit     x1, x2, "start of \0"
        bl      dt_prefix
        cbnz    x0, .Lmd_start
        mov     x0, x20
        lit     x1, x2, "subsec\0"
        bl      dt_word
        cbnz    x0, .Lmd_subsec
        mov     x0, x20
        lit     x1, x2, "subsecond\0"
        bl      dt_word
        cbnz    x0, .Lmd_subsec
        ldrb    w9, [x20]
        cmp     w9, #'+'
        b.eq    .Lmd_add
        cmp     w9, #'-'
        b.eq    .Lmd_add
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.ls    .Lmd_add
        b       .Lmd_fail

.Lmd_auto:      // a raw number: a Julian day, or Unix seconds when it cannot be one
        cmp     x21, #1
        b.hi    .Lmd_fail
        ldrb    w9, [x19, #DT_rawS]
        cbz     w9, 1f
        ldrb    w9, [x19, #DT_validJD]
        cbz     w9, 2f
1:      strb    wzr, [x19, #DT_rawS]
        b       .Lmd_ok
2:      ldr     d0, [x19, #DT_s]
        ldr     x9, =-210866760000      // -21086676 * 10000
        scvtf   d1, x9
        fcmp    d0, d1
        b.lt    .Lmd_fail
        ldr     x9, =253402300799       // 25340230 * 10000 + 799
        scvtf   d1, x9
        fcmp    d0, d1
        b.gt    .Lmd_fail
        b       .Lmd_unix_set
.Lmd_julianday:
        cmp     x21, #1
        b.hi    .Lmd_fail
        ldrb    w9, [x19, #DT_validJD]
        cbz     w9, .Lmd_fail
        ldrb    w9, [x19, #DT_rawS]
        cbz     w9, .Lmd_fail
        strb    wzr, [x19, #DT_rawS]
        b       .Lmd_ok
.Lmd_localtime: // local time is UTC: the fields from the Julian day, which stays the same
        mov     x0, x19
        bl      dt_jd
        ldrb    w9, [x19, #DT_isError]
        cbnz    w9, .Lmd_fail
        mov     x0, x19
        bl      dt_ymdhms
        strb    wzr, [x19, #DT_validJD]
        strb    wzr, [x19, #DT_rawS]
        strb    wzr, [x19, #DT_validTZ]
        b       .Lmd_ok
.Lmd_utc:
        ldrb    w9, [x19, #DT_tzSet]
        cbnz    w9, .Lmd_ok
        mov     x0, x19
        bl      dt_jd
        ldr     x22, [x19, #DT_jd]
        mov     x0, x19
        mov     w1, #0
        mov     x2, #DT_SIZE
        bl      memset
        str     x22, [x19, #DT_jd]
        mov     w9, #1
        strb    w9, [x19, #DT_validJD]
        strb    w9, [x19, #DT_tzSet]
        b       .Lmd_ok
.Lmd_unixepoch:
        ldrb    w9, [x19, #DT_rawS]
        cbz     w9, .Lmd_fail
        cmp     x21, #1
        b.hi    .Lmd_fail
        ldr     d0, [x19, #DT_s]
.Lmd_unix_set:  // d0: Unix seconds
        ldr     x9, =0x408f400000000000
        fmov    d1, x9
        fmul    d0, d0, d1
        la      x9, dt_cunix
        ldr     d1, [x9]
        fadd    d0, d0, d1
        fcmp    d0, #0.0
        b.lt    .Lmd_fail
        la      x9, dt_cjdmax
        ldr     d1, [x9]
        fcmp    d0, d1
        b.ge    .Lmd_fail
        mov     x0, x19
        bl      dt_clear
        fmov    d1, #0.5
        fadd    d0, d0, d1
        fcvtzs  x9, d0
        str     x9, [x19, #DT_jd]
        mov     w9, #1
        strb    w9, [x19, #DT_validJD]
        strb    wzr, [x19, #DT_rawS]
        b       .Lmd_ok
.Lmd_subsec:
        mov     w9, #1
        strb    w9, [x19, #DT_subsec]
        b       .Lmd_ok
.Lmd_weekday:   // weekday N: forward to the next day that is weekday N (0 is Sunday)
        add     x0, x20, #8
        bl      dt_strlen
        mov     x1, x0
        add     x0, x20, #8
        bl      dt_number
        cbz     x0, .Lmd_fail
        fcmp    d0, #0.0
        b.lt    .Lmd_fail
        fmov    d1, #7.0
        fcmp    d0, d1
        b.ge    .Lmd_fail
        fcvtzs  x22, d0
        scvtf   d1, x22
        fcmp    d0, d1
        b.ne    .Lmd_fail
        mov     x0, x19
        bl      dt_ymdhms
        str     xzr, [x19, #DT_tz]
        strb    wzr, [x19, #DT_validJD]
        mov     x0, x19
        bl      dt_jd
        ldr     x9, [x19, #DT_jd]
        ldr     x10, =129600000
        add     x10, x9, x10
        ldr     x11, =86400000
        sdiv    x10, x10, x11
        mov     x12, #7
        sdiv    x13, x10, x12
        msub    x10, x13, x12, x10      // Z
        cmp     x10, x22
        b.le    1f
        sub     x10, x10, #7
1:      sub     x10, x22, x10
        madd    x9, x10, x11, x9
        str     x9, [x19, #DT_jd]
        mov     x0, x19
        bl      dt_clear
        b       .Lmd_ok
.Lmd_start:     // start of day, month or year
        ldrb    w9, [x19, #DT_validJD]
        ldrb    w10, [x19, #DT_validYMD]
        orr     w9, w9, w10
        ldrb    w10, [x19, #DT_validHMS]
        orr     w9, w9, w10
        cbz     w9, .Lmd_fail
        mov     x0, x19
        bl      dt_ymd
        mov     w9, #1
        strb    w9, [x19, #DT_validHMS]
        stp     xzr, xzr, [x19, #DT_h]
        str     xzr, [x19, #DT_s]
        strb    wzr, [x19, #DT_rawS]
        strb    wzr, [x19, #DT_validTZ]
        strb    wzr, [x19, #DT_validJD]
        add     x20, x20, #9
        mov     x0, x20
        lit     x1, x2, "month\0"
        bl      dt_word
        cbz     x0, 1f
        mov     x9, #1
        str     x9, [x19, #DT_D]
        b       .Lmd_ok
1:      mov     x0, x20
        lit     x1, x2, "year\0"
        bl      dt_word
        cbz     x0, 2f
        mov     x9, #1
        str     x9, [x19, #DT_M]
        str     x9, [x19, #DT_D]
        b       .Lmd_ok
2:      mov     x0, x20
        lit     x1, x2, "day\0"
        bl      dt_word
        cbnz    x0, .Lmd_ok
        b       .Lmd_fail

.Lmd_add:       // [+-]N unit, or [+-]HH:MM[:SS]
        mov     x22, #1                 // n: the number's length
1:      ldrb    w0, [x20, x22]
        cbz     w0, 3f
        cmp     w0, #':'
        b.eq    3f
        bl      dt_isspace
        cbnz    x0, 3f
        ldrb    w9, [x20, x22]
        cmp     w9, #'-'
        b.ne    2f
        cmp     x22, #5                 // +YYYY-MM-DD: not done here
        b.eq    .Lmd_fail
        cmp     x22, #6
        b.eq    .Lmd_fail
2:      add     x22, x22, #1
        b       1b
3:      mov     x0, x20
        mov     x1, x22
        bl      dt_number
        cbz     x0, .Lmd_fail
        fmov    d8, d0                  // r
        ldrb    w9, [x20, x22]
        cmp     w9, #':'
        b.eq    .Lmd_hms
        add     x0, x20, x22            // the unit
        bl      dt_skipsp
        mov     x23, x0
        bl      dt_strlen
        mov     x24, x0
        cmp     x24, #10
        b.hi    .Lmd_addfail
        cmp     x24, #3
        b.lo    .Lmd_addfail
        sub     x9, x24, #1
        ldrb    w10, [x23, x9]
        orr     w10, w10, #0x20
        cmp     w10, #'s'
        b.ne    4f
        mov     x24, x9
4:      mov     x0, x19
        bl      dt_jd
        fmov    d9, #0.5                // the rounder
        fcmp    d8, #0.0
        b.ge    41f
        fneg    d9, d9
41:     la      x25, dt_units
        mov     x26, #0
5:      cmp     x26, #DU_COUNT
        b.hs    .Lmd_addfail
        ldr     x9, [x25, #8]
        cmp     x9, x24
        b.ne    6f
        mov     x9, #0                  // the name, in any case
51:     cmp     x9, x24
        b.hs    52f
        ldrb    w10, [x23, x9]
        sub     w11, w10, #'A'
        cmp     w11, #25
        b.hi    511f
        orr     w10, w10, #0x20
511:    ldrb    w11, [x25, x9]
        cmp     w10, w11
        b.ne    6f
        add     x9, x9, #1
        b       51b
52:     ldr     d1, [x25, #16]          // -limit < r < limit
        fcmp    d8, d1
        b.ge    6f
        fneg    d1, d1
        fcmp    d8, d1
        b.le    6f
        cmp     x26, #4
        b.lo    55f
        mov     x0, x19                 // months and years move the calendar fields
        bl      dt_ymdhms
        fcvtzs  x9, d8                  // (int)r
        scvtf   d1, x9
        fsub    d8, d8, d1
        strb    wzr, [x19, #DT_validJD]
        cmp     x26, #4
        b.ne    54f
        ldr     x10, [x19, #DT_M]       // months
        add     x10, x10, x9
        sub     x11, x10, #1
        sub     x12, x10, #12
        cmp     x10, #0
        csel    x11, x11, x12, gt
        mov     x12, #12
        sdiv    x11, x11, x12           // x
        ldr     x13, [x19, #DT_Y]
        add     x13, x13, x11
        str     x13, [x19, #DT_Y]
        msub    x10, x11, x12, x10
        str     x10, [x19, #DT_M]
        b       55f
54:     ldr     x13, [x19, #DT_Y]       // years
        add     x13, x13, x9
        str     x13, [x19, #DT_Y]
55:     mov     x0, x19
        bl      dt_jd
        ldr     x9, =0x408f400000000000
        fmov    d1, x9
        fmul    d0, d8, d1
        ldr     d1, [x25, #24]
        fmul    d0, d0, d1
        fadd    d0, d0, d9
        fcvtzs  x9, d0
        ldr     x10, [x19, #DT_jd]
        add     x10, x10, x9
        str     x10, [x19, #DT_jd]
        mov     x0, x19
        bl      dt_clear
        b       .Lmd_ok
6:      add     x25, x25, #DU_SIZE
        add     x26, x26, #1
        b       5b
.Lmd_addfail:
        mov     x0, x19
        bl      dt_clear
        b       .Lmd_fail
.Lmd_hms:       // [+-]HH:MM[:SS[.SSS]]: that much time
        mov     x0, sp
        mov     w1, #0
        mov     x2, #DT_SIZE
        bl      memset
        mov     x0, x20
        ldrb    w9, [x0]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.ls    1f
        add     x0, x0, #1
1:      mov     x1, sp
        bl      dt_parse_hms
        cbnz    x0, .Lmd_fail
        mov     x0, sp
        bl      dt_jd
        ldr     x9, [sp, #DT_jd]
        ldr     x10, =43200000
        sub     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x11, x9, x10
        msub    x9, x11, x10, x9
        ldrb    w10, [x20]
        cmp     w10, #'-'
        b.ne    2f
        neg     x9, x9
2:      mov     x22, x9
        mov     x0, x19
        bl      dt_jd
        mov     x0, x19
        bl      dt_clear
        ldr     x9, [x19, #DT_jd]
        add     x9, x9, x22
        str     x9, [x19, #DT_jd]
        b       .Lmd_ok

.Lmd_ok:
        mov     x0, #0
        b       9f
.Lmd_fail:
        mov     x0, #1
9:      add     sp, sp, #DT_SIZE
        ldp     d8, d9, [sp], #16
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// dt_isdate(x0 p, x1 arguments, x2 count) -> x0 = 0 if they are a time value and modifiers,
// computed (isDate)
fn dt_isdate
        save    x19, x20
        save    x21, x22
        save    x23, x24
        sub     sp, sp, #DT_BUF
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     w1, #0
        mov     x2, #DT_SIZE
        bl      memset
        cbnz    x21, 1f
        mov     x0, x19
        bl      dt_set_now
        b       9f
1:      ldr     x9, [x20, #SV_type]
        cmp     x9, #SV_INT
        b.eq    2f
        cmp     x9, #SV_REAL
        b.ne    3f
2:      mov     x0, x20
        bl      fx_realval
        mov     x0, x19
        bl      dt_raw
        b       4f
3:      mov     x0, x20
        mov     x1, sp
        bl      dt_cstr
        cbz     x0, 8f
        mov     x1, x19
        bl      dt_parse
        cbnz    x0, 8f
4:      mov     x22, #1
5:      cmp     x22, x21
        b.hs    6f
        add     x0, x20, x22, lsl #5
        mov     x1, sp
        bl      dt_cstr
        cbz     x0, 8f
        mov     x1, x0
        mov     x0, x19
        mov     x2, x22
        bl      dt_modifier
        cbnz    x0, 8f
        add     x22, x22, #1
        b       5b
6:      mov     x0, x19
        bl      dt_jd
        ldrb    w9, [x19, #DT_isError]
        cbnz    w9, 8f
        ldr     x0, [x19, #DT_jd]
        bl      dt_valid
        cbz     x0, 8f
        cmp     x21, #1                 // a lone YYYY-MM-DD past the 28th: normalized by the JD
        b.ne    7f
        ldrb    w9, [x19, #DT_validYMD]
        cbz     w9, 7f
        ldr     x9, [x19, #DT_D]
        cmp     x9, #28
        b.le    7f
        strb    wzr, [x19, #DT_validYMD]
7:      mov     x0, #0
        b       9f
8:      mov     x0, #1
9:      add     sp, sp, #DT_BUF
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------------------------

// dt_put(x0 dst, x1 value, x2 digits) -> x0 = past the value, zero-padded to that many digits
leaf dt_put
        add     x0, x0, x2
        mov     x10, x0
        mov     x11, #10
1:      cbz     x2, 2f
        udiv    x12, x1, x11
        msub    x13, x12, x11, x1
        add     w13, w13, #'0'
        sub     x10, x10, #1
        strb    w13, [x10]
        mov     x1, x12
        sub     x2, x2, #1
        b       1b
2:      ret

// dt_put_date(x0 dst, x1 p) -> x0 = past YYYY-MM-DD (a minus first for a negative year)
fn dt_put_date
        save    x19, x20
        mov     x20, x1
        ldr     x1, [x20, #DT_Y]
        tbz     x1, #63, 1f
        mov     w9, #'-'
        strb    w9, [x0], #1
        neg     x1, x1
1:      mov     x2, #4
        bl      dt_put
        mov     w9, #'-'
        strb    w9, [x0], #1
        ldr     x1, [x20, #DT_M]
        mov     x2, #2
        bl      dt_put
        mov     w9, #'-'
        strb    w9, [x0], #1
        ldr     x1, [x20, #DT_D]
        mov     x2, #2
        bl      dt_put
        restore x19, x20
        ret_fn

// dt_put_time(x0 dst, x1 p) -> x0 = past HH:MM:SS, or HH:MM:SS.SSS with subsec
fn dt_put_time
        save    x19, x20
        mov     x20, x1
        ldr     x1, [x20, #DT_h]
        mov     x2, #2
        bl      dt_put
        mov     w9, #':'
        strb    w9, [x0], #1
        ldr     x1, [x20, #DT_m]
        mov     x2, #2
        bl      dt_put
        mov     w9, #':'
        strb    w9, [x0], #1
        ldr     d0, [x20, #DT_s]
        ldrb    w9, [x20, #DT_subsec]
        cbnz    w9, 1f
        fcvtzs  x1, d0
        mov     x2, #2
        bl      dt_put
        b       9f
1:      ldr     x9, =0x408f400000000000
        fmov    d1, x9
        fmul    d0, d0, d1
        fmov    d1, #0.5
        fadd    d0, d0, d1
        fcvtzs  x19, d0                 // milliseconds
        mov     x9, #1000
        udiv    x1, x19, x9
        msub    x19, x1, x9, x19
        mov     x2, #2
        bl      dt_put
        mov     w9, #'.'
        strb    w9, [x0], #1
        mov     x1, x19
        mov     x2, #3
        bl      dt_put
9:      restore x19, x20
        ret_fn

// dt_result(x0 out, x1 start, x2 end): the text between, copied into the arena
fn dt_result
        save    x19, x20
        mov     x19, x0
        mov     x0, x1
        sub     x1, x2, x1
        bl      arena_dup
        mov     x2, x1
        mov     x1, x0
        mov     x0, x19
        bl      fx_text
        restore x19, x20
        ret_fn

// The functions: fn(x0 out, x1 arguments, x2 count, x3 node)

fn fn_date
        save    x19, x20
        sub     sp, sp, #(DT_SIZE + 32)
        mov     x19, x0
        mov     x0, sp
        bl      dt_isdate
        cbnz    x0, 8f
        mov     x0, sp
        bl      dt_ymd
        add     x0, sp, #DT_SIZE
        mov     x1, sp
        bl      dt_put_date
        mov     x2, x0
        mov     x0, x19
        add     x1, sp, #DT_SIZE
        bl      dt_result
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      add     sp, sp, #(DT_SIZE + 32)
        restore x19, x20
        ret_fn

fn fn_time
        save    x19, x20
        sub     sp, sp, #(DT_SIZE + 32)
        mov     x19, x0
        mov     x0, sp
        bl      dt_isdate
        cbnz    x0, 8f
        mov     x0, sp
        bl      dt_hms
        add     x0, sp, #DT_SIZE
        mov     x1, sp
        bl      dt_put_time
        mov     x2, x0
        mov     x0, x19
        add     x1, sp, #DT_SIZE
        bl      dt_result
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      add     sp, sp, #(DT_SIZE + 32)
        restore x19, x20
        ret_fn

fn fn_datetime
        save    x19, x20
        sub     sp, sp, #(DT_SIZE + 32)
        mov     x19, x0
        mov     x0, sp
        bl      dt_isdate
        cbnz    x0, 8f
        mov     x0, sp
        bl      dt_ymdhms
        add     x0, sp, #DT_SIZE
        mov     x1, sp
        bl      dt_put_date
        mov     w9, #' '
        strb    w9, [x0], #1
        mov     x1, sp
        bl      dt_put_time
        mov     x2, x0
        mov     x0, x19
        add     x1, sp, #DT_SIZE
        bl      dt_result
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      add     sp, sp, #(DT_SIZE + 32)
        restore x19, x20
        ret_fn

fn fn_julianday
        save    x19, x20
        sub     sp, sp, #DT_SIZE
        mov     x19, x0
        mov     x0, sp
        bl      dt_isdate
        cbnz    x0, 8f
        ldr     x9, [sp, #DT_jd]
        scvtf   d0, x9
        la      x9, dt_cday
        ldr     d1, [x9]
        fdiv    d0, d0, d1
        mov     x0, x19
        bl      fx_real
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      add     sp, sp, #DT_SIZE
        restore x19, x20
        ret_fn

fn fn_unixepoch
        save    x19, x20
        sub     sp, sp, #DT_SIZE
        mov     x19, x0
        mov     x0, sp
        bl      dt_isdate
        cbnz    x0, 8f
        ldr     x9, [sp, #DT_jd]
        ldrb    w10, [sp, #DT_subsec]
        cbnz    w10, 1f
        mov     x10, #1000
        sdiv    x9, x9, x10
        ldr     x10, =210866760000
        sub     x1, x9, x10
        mov     x0, x19
        bl      fx_int
        b       9f
1:      ldr     x10, =JD_UNIX
        sub     x9, x9, x10
        scvtf   d0, x9
        ldr     x9, =0x408f400000000000
        fmov    d1, x9
        fdiv    d0, d0, d1
        mov     x0, x19
        bl      fx_real
        b       9f
8:      mov     x0, x19
        bl      fx_null
9:      add     sp, sp, #DT_SIZE
        restore x19, x20
        ret_fn

// dt_put_jd(x0 dst, x1 p) -> x0 = past the Julian day as printf("%.16g") writes it (the values
// a time value can have: up to seven digits before the point)
fn dt_put_jd
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x1, #DT_jd]
        ldr     x10, =86400000
        sdiv    x20, x9, x10            // the whole days
        msub    x11, x20, x10, x9       // and the milliseconds after
        scvtf   d0, x9                  // the REAL, as SQLite has it
        scvtf   d1, x10
        fdiv    d0, d0, d1
        scvtf   d1, x20
        fsub    d0, d0, d1              // its fraction, exactly
        mov     x21, #1                 // digits before the point
        mov     x9, x20
        mov     x10, #10
1:      cmp     x9, #10
        b.lo    2f
        udiv    x9, x9, x10
        add     x21, x21, #1
        b       1b
2:      mov     x22, #16
        sub     x22, x22, x21           // decimals
        cbnz    x20, 21f
        mov     x22, #16                // 0.xxx: sixteen significant digits after the zeros
21:     mov     x0, x22
        str     d0, [sp, #-16]!
        bl      sv_pow10
        ldr     d1, [sp], #16
        fmul    d1, d1, d0
        frinta  d1, d1
        fcmp    d1, d0
        b.lt    3f
        add     x20, x20, #1            // the fraction rounded up to a whole day
        movi    d1, #0
3:      fcvtzu  x21, d1
        mov     x0, x20
        mov     x1, x19
        bl      u64_to_dec
        add     x19, x19, x0
        cbz     x21, 9f
        mov     w9, #'.'
        strb    w9, [x19], #1
        mov     x0, x19                 // the decimals, then trailing zeros dropped
        mov     x1, x21
        mov     x2, x22
        bl      dt_put
        mov     x19, x0
4:      ldrb    w9, [x19, #-1]
        cmp     w9, #'0'
        b.ne    9f
        sub     x19, x19, #1
        b       4b
9:      mov     x0, x19
        restore x21, x22
        restore x19, x20
        ret_fn

// strftime(format, value, modifier, ...)
fn fn_strftime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        sub     sp, sp, #(DT_SIZE * 2)
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x20
        bl      fx_str
        cbz     x0, .Lsf_null
        mov     x22, x0                 // the format
        mov     x23, x1
        mov     x0, sp
        add     x1, x20, #32
        sub     x2, x21, #1
        bl      dt_isdate
        cbnz    x0, .Lsf_null
        mov     x0, sp
        bl      dt_jd
        mov     x0, sp
        bl      dt_ymdhms
        lsl     x0, x23, #2             // room: no conversion writes more than 4 bytes per
        add     x0, x0, #32             // byte of format, apart from %J and %s
        bl      arena_alloc
        mov     x24, x0                 // the start
        mov     x25, x0                 // the cursor
        mov     x26, #0                 // position in the format
.Lsf_loop:
        cmp     x26, x23
        b.hs    .Lsf_done
        ldrb    w9, [x22, x26]
        cbz     w9, .Lsf_done
        add     x26, x26, #1
        cmp     w9, #'%'
        b.eq    1f
        strb    w9, [x25], #1
        b       .Lsf_loop
1:      mov     w9, #0
        cmp     x26, x23
        b.hs    2f
        ldrb    w9, [x22, x26]
        add     x26, x26, #1
2:      mov     x0, x25
        cmp     w9, #'d'
        b.ne    3f
        ldr     x1, [sp, #DT_D]
        b       .Lsf_two
3:      cmp     w9, #'H'
        b.ne    4f
        ldr     x1, [sp, #DT_h]
        b       .Lsf_two
4:      cmp     w9, #'m'
        b.ne    5f
        ldr     x1, [sp, #DT_M]
        b       .Lsf_two
5:      cmp     w9, #'M'
        b.ne    6f
        ldr     x1, [sp, #DT_m]
        b       .Lsf_two
6:      cmp     w9, #'S'
        b.ne    7f
        ldr     d0, [sp, #DT_s]
        fcvtzs  x1, d0
        b       .Lsf_two
7:      cmp     w9, #'Y'
        b.ne    8f
        ldr     x1, [sp, #DT_Y]
        tbz     x1, #63, 71f
        mov     w9, #'-'
        strb    w9, [x0], #1
        neg     x1, x1
        mov     x2, #3
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
71:     mov     x2, #4
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
8:      cmp     w9, #'f'
        b.ne    9f
        ldr     d0, [sp, #DT_s]         // %06.3f, at most 59.999
        ldr     x9, =0x408f400000000000
        fmov    d1, x9
        fmul    d0, d0, d1
        frinta  d0, d0
        fcvtzs  x10, d0
        ldr     x9, =59999
        cmp     x10, x9
        csel    x10, x10, x9, ls
        mov     x9, #1000
        udiv    x1, x10, x9
        msub    x21, x1, x9, x10
        mov     x2, #2
        bl      dt_put
        mov     w9, #'.'
        strb    w9, [x0], #1
        mov     x1, x21
        mov     x2, #3
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
9:      cmp     w9, #'j'
        b.eq    10f
        cmp     w9, #'W'
        b.ne    11f
10:     mov     w21, w9                 // days since January 1st, from a copy at that date
        add     x0, sp, #DT_SIZE
        mov     x1, sp
        mov     x2, #DT_SIZE
        bl      memcpy
        add     x0, sp, #DT_SIZE
        strb    wzr, [x0, #DT_validJD]
        mov     x9, #1
        str     x9, [x0, #DT_M]
        str     x9, [x0, #DT_D]
        bl      dt_jd
        ldr     x9, [sp, #DT_jd]
        ldr     x10, [sp, #(DT_SIZE + DT_jd)]
        sub     x9, x9, x10
        ldr     x10, =43200000
        add     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x1, x9, x10             // nDay
        mov     x0, x25
        cmp     w21, #'W'
        b.eq    101f
        add     x1, x1, #1
        mov     x2, #3
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
101:    ldr     x9, [sp, #DT_jd]        // weeks starting on Monday
        ldr     x10, =43200000
        add     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x9, x9, x10
        mov     x10, #7
        sdiv    x11, x9, x10
        msub    x9, x11, x10, x9        // wd: 0 is Monday
        add     x1, x1, #7
        sub     x1, x1, x9
        udiv    x1, x1, x10
        b       .Lsf_two
11:     cmp     w9, #'w'
        b.ne    12f
        ldr     x9, [sp, #DT_jd]
        ldr     x10, =129600000
        add     x9, x9, x10
        ldr     x10, =86400000
        sdiv    x9, x9, x10
        mov     x10, #7
        sdiv    x11, x9, x10
        msub    x1, x11, x10, x9
        mov     x2, #1
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
12:     cmp     w9, #'s'
        b.ne    13f
        ldr     x9, [sp, #DT_jd]
        ldrb    w10, [sp, #DT_subsec]
        cbnz    w10, .Lsf_null          // %s with subsec: "%.3f", not done here
        mov     x10, #1000
        sdiv    x9, x9, x10
        ldr     x10, =210866760000
        sub     x0, x9, x10
        mov     x1, x25
        bl      sv_fmt_int
        add     x25, x25, x0
        b       .Lsf_loop
13:     cmp     w9, #'J'
        b.ne    14f
        mov     x1, sp
        bl      dt_put_jd
        mov     x25, x0
        b       .Lsf_loop
14:     cmp     w9, #'%'
        b.ne    .Lsf_null
        strb    w9, [x25], #1
        b       .Lsf_loop
.Lsf_two:
        mov     x2, #2
        bl      dt_put
        mov     x25, x0
        b       .Lsf_loop
.Lsf_done:
        mov     x0, x19
        mov     x1, x24
        sub     x2, x25, x24
        bl      fx_text
        b       .Lsf_ret
.Lsf_null:
        mov     x0, x19
        bl      fx_null
.Lsf_ret:
        add     sp, sp, #(DT_SIZE * 2)
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
