// framework/src/Mail/Mailer.s
//
// Illuminate\Mail with the `log` transport: a message is written to storage/logs/mail.log as
// one log entry instead of being sent.
//
//   bl  mail_begin
//   out "To: ..."                  // the headers, a blank line, the body
//   bl  mail_send
//
// The message is composed in out_buf after whatever is already there, and taken out again by
// mail_send, so a mail can be sent in the middle of building a response.

        .include "framework/include/laravel.inc"

        .set ENOENT, 2

        .bss
        .balign 8
mail_mark:      .skip 8                 // out_len at mail_begin

        .section .rodata
mail_log:       .asciz "storage/logs/mail.log"
logs_dir:       .asciz "storage/logs"

        .text

// mail_begin(): "[2026-12-03 21:15:02] production.DEBUG: "
fn mail_begin
        la      x9, out_len
        ldr     x10, [x9]
        la      x9, mail_mark
        str     x10, [x9]
        mov     w0, #'['
        bl      out_char
        bl      now
        bl      out_datetime
        out     "] "
        lit     x0, x1, "APP_ENV"
        bl      env
        cbnz    x0, 1f
        lit     x0, x1, "production"
1:      bl      out_bytes
        out     ".DEBUG: "
        ret_fn

// mail_from(): "From: <APP_NAME> <MAIL_FROM_ADDRESS>\n"
fn mail_from
        out     "From: "
        lit     x0, x1, "MAIL_FROM_NAME"
        bl      env
        cbnz    x0, 1f
        bl      app_name
1:      bl      out_header_value
        out     " <"
        lit     x0, x1, "MAIL_FROM_ADDRESS"
        bl      env
        cbnz    x0, 2f
        lit     x0, x1, "hello@example.com"
2:      bl      out_header_value
        out     ">\n"
        ret_fn

// out_header_value(x0 p, x1 len): a header value on one line. Control characters become
// spaces, so a value cannot start a header of its own.
fn out_header_value
        save    x19, x20
        mov     x19, x0
        add     x20, x0, x1
1:      cmp     x19, x20
        b.hs    9f
        ldrb    w0, [x19], #1
        cmp     w0, #0x20
        b.lo    2f
        cmp     w0, #0x7f
        b.ne    3f
2:      mov     w0, #' '
3:      bl      out_char
        b       1b
9:      restore x19, x20
        ret_fn

// mail_send(): append the message to storage/logs/mail.log in one write, and take it out of
// out_buf again. A log that cannot be written aborts with a 500, as Laravel's would throw.
fn mail_send
        save    x19, x20
        save    x21, x22
        mov     w0, #'\n'
        bl      out_char
        la      x9, mail_mark
        ldr     x19, [x9]
        la      x9, out_len
        ldr     x20, [x9]
        sub     x20, x20, x19           // the message's length
        mov     x21, #0                 // made storage/logs already?
1:      mov     x0, #AT_FDCWD
        la      x1, mail_log
        mov     x2, #(O_WRONLY | O_CREAT | O_APPEND)
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0644
        syscall SYS_openat
        tbz     x0, #63, 2f
        cmn     x0, #ENOENT
        b.ne    8f
        cbnz    x21, 8f
        mov     x21, #1
        mov     x0, #AT_FDCWD
        la      x1, logs_dir
        mov     x2, #0755
        syscall SYS_mkdirat
        b       1b
2:      mov     x22, x0
        la      x1, out_buf
        add     x1, x1, x19
        mov     x2, x20
        syscall SYS_write
        mov     x21, x0
        mov     x0, x22
        syscall SYS_close
        cmp     x21, x20
        b.ne    8f
        la      x9, out_len
        str     x19, [x9]
        restore x21, x22
        restore x19, x20
        ret_fn
8:      la      x9, out_len
        str     x19, [x9]
        lit     x0, x1, "Failed to write storage/logs/mail.log."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
