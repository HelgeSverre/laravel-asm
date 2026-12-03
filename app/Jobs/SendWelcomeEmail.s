// app/Jobs/SendWelcomeEmail.s
//
// The welcome email for a new user. It is queued, so signing up does not wait for the mail.
// The payload is the user's id.

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

        job     SendWelcomeEmail

// handle(x0 payload, x1 length, x2 attempts)
fn SendWelcomeEmail_handle
        save    x19, x20
        save    x21, x22
        bl      dec_to_u64
        cbnz    x1, 1f
        lit     x0, x1, "The payload is not a user id."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
1:      find_or_fail User               // deleted since: the job fails with a 404
        mov     x19, x0
        add     x0, x19, #User_name
        mov     x1, #User_name_SIZE
        bl      strnlen
        mov     x20, x0
        add     x0, x19, #User_email
        mov     x1, #User_email_SIZE
        bl      strnlen
        mov     x21, x0
        bl      mail_begin
        bl      mail_from
        out     "To: "
        add     x0, x19, #User_name
        mov     x1, x20
        bl      out_header_value
        out     " <"
        add     x0, x19, #User_email
        mov     x1, x21
        bl      out_header_value
        out     ">\nSubject: Welcome to "
        bl      app_name
        bl      out_header_value
        out     "\nMIME-Version: 1.0\nContent-Type: text/plain; charset=utf-8\n\nHello "
        add     x0, x19, #User_name
        mov     x1, x20
        bl      out_bytes
        out     ",\n\nWelcome to "
        bl      app_name
        bl      out_bytes
        out     ". Your account is ready.\n"
        bl      mail_send
        restore x21, x22
        restore x19, x20
        ret_fn
