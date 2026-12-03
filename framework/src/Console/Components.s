// framework/src/Console/Components.s
//
// Illuminate\Console\View\Components, the parts the console commands here use:
//
//   twoColumnDetail   "  Debug Mode ........................................ ENABLED"
//   error             "   ERROR  Not enough arguments (missing: "word")."  on stderr
//
// A detail row is written in three steps, so that both columns can be rendered with the usual
// out_* helpers: detail_begin, the first column, detail_middle, the second column, detail_end.
// detail_end lifts the second column back out of the buffer, measures both, and puts the dots
// in between.

        .include "framework/include/laravel.inc"

        .set SYS_ioctl, 29
        .set TIOCGWINSZ, 0x5413
        .set WIDTH_MIN, 80              // Symfony's default when stdout is not a terminal
        .set WIDTH_MAX, 150             // `about` caps it here too
        .set DETAIL_CAP, 1024

        .bss
        .balign 8
detail_first:   .skip 8                 // out_len where the first column starts
detail_second:  .skip 8                 // out_len where the second column starts
term_width:     .skip 8
detail_buf:     .skip DETAIL_CAP

        .text

// console_width() -> x0: the terminal's columns, between 80 and 150
fn console_width
        la      x9, term_width
        ldr     x0, [x9]
        cbnz    x0, 9f
        sub     sp, sp, #16
        mov     x0, #1
        mov     x1, #TIOCGWINSZ
        mov     x2, sp
        syscall SYS_ioctl
        ldrh    w10, [sp, #2]           // struct winsize: ws_row, ws_col, ...
        add     sp, sp, #16
        cmp     x0, #0
        csel    x0, x10, xzr, eq
        cmp     x0, #WIDTH_MIN
        mov     x11, #WIDTH_MIN
        csel    x0, x0, x11, hs
        cmp     x0, #WIDTH_MAX
        mov     x11, #WIDTH_MAX
        csel    x0, x0, x11, ls
        la      x9, term_width
        str     x0, [x9]
9:      ret_fn

// visible_len(x0 p, x1 n) -> x0 columns: ANSI colour codes and UTF-8 continuation bytes are free
leaf visible_len
        mov     x9, #0
        add     x10, x0, x1
1:      cmp     x0, x10
        b.hs    9f
        ldrb    w11, [x0], #1
        cmp     w11, #0x1b
        b.ne    3f
2:      cmp     x0, x10                 // ESC [ ... m
        b.hs    9f
        ldrb    w11, [x0], #1
        cmp     w11, #'m'
        b.ne    2b
        b       1b
3:      and     w12, w11, #0xc0
        cmp     w12, #0x80
        b.eq    1b
        add     x9, x9, #1
        b       1b
9:      mov     x0, x9
        ret

// detail_begin(): a row starts; what follows is the first column
fn detail_begin
        out     "  "
        la      x9, out_len
        ldr     x10, [x9]
        la      x9, detail_first
        str     x10, [x9]
        ret_fn

// detail_middle(): what follows is the second column
leaf detail_middle
        la      x9, out_len
        ldr     x10, [x9]
        la      x9, detail_second
        str     x10, [x9]
        ret

// detail_end(): fill the gap between the columns with dots, up to the console width
fn detail_end
        save    x19, x20
        save    x21, x22
        la      x9, detail_second
        ldr     x19, [x9]               // where the second column starts
        la      x9, out_len
        ldr     x20, [x9]
        sub     x20, x20, x19           // and its length
        mov     x9, #DETAIL_CAP
        cmp     x20, x9
        csel    x20, x20, x9, ls
        la      x0, detail_buf
        la      x1, out_buf
        add     x1, x1, x19
        mov     x2, x20
        bl      memcpy
        la      x9, out_len             // take it back out of the buffer
        str     x19, [x9]
        la      x0, detail_buf
        mov     x1, x20
        bl      visible_len
        mov     x21, x0
        la      x9, detail_first
        ldr     x10, [x9]
        la      x0, out_buf
        add     x0, x0, x10
        sub     x1, x19, x10
        bl      visible_len
        add     x21, x21, x0
        bl      console_width
        sub     x22, x0, x21
        sub     x22, x22, #4            // two spaces of indent, one either side of the dots
        cmp     x20, #0
        cinc    x22, x22, eq            // a heading has no space after its dots
        cmp     x22, #1
        b.ge    1f
        mov     x22, #1
1:      out     " \033[90m"
2:      mov     w0, #'.'
        bl      out_char
        subs    x22, x22, #1
        b.ne    2b
        out     "\033[0m"
        cbz     x20, 3f
        mov     w0, #' '
        bl      out_char
        la      x0, detail_buf
        mov     x1, x20
        bl      out_bytes
3:      mov     w0, #'\n'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// error_begin(): send what stdout has so far, then start an error line
fn error_begin
        mov     x0, #1
        bl      out_flush
        out     "\n   \033[41;37m ERROR \033[0m "
        ret_fn

// error_end() -> x0 = 1: finish the error line and write it to stderr
fn error_end
        out     "\n\n"
        mov     x0, #2
        bl      out_flush
        mov     x0, #1
        ret_fn

// out_hexn(x0 n, x1 digits): "0x" and the low `digits` hex digits of n
fn out_hexn
        save    x19, x20
        mov     x19, x0
        lsl     x20, x1, #2
        out     "0x"
1:      cbz     x20, 2f
        sub     x20, x20, #4
        lsr     x9, x19, x20
        and     w9, w9, #15
        add     w0, w9, #'0'
        cmp     w9, #10
        b.lo    3f
        add     w0, w9, #('a' - 10)
3:      bl      out_char
        b       1b
2:      restore x19, x20
        ret_fn
