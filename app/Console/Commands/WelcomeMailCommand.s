// app/Console/Commands/WelcomeMailCommand.s
//
// ./armtisan mail:welcome 1 [--queue=emails] [--delay=60]

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

        command "mail:welcome", WelcomeMailCommand_handle, "Send a user the welcome email"

controller WelcomeMailCommand_handle
        save    x19, x20
        save    x21, x22
        mov     x0, #2
        bl      argument
        cbnz    x0, 1f
        bl      error_begin
        out     "Not enough arguments (missing: \"user\")."
        bl      error_end
        b       9f
1:      mov     x19, x0
        mov     x20, x1
        bl      dec_to_u64
        cbnz    x1, 2f
        bl      error_begin
        out     "The user must be an id."
        bl      error_end
        b       9f
2:      find_or_fail User               // User::findOrFail($this->argument('user'))
        lit     x0, x1, "--delay"
        mov     x2, #0
        bl      option_number
        cbnz    x1, 3f
        bl      error_begin
        out     "The \"--delay\" option requires a whole number."
        bl      error_end
        b       9f
3:      mov     x21, x0
        lit     x0, x1, "--queue"
        bl      option_value
        mov     x3, x0                  // SendWelcomeEmail::dispatch($id)->onQueue(...)->delay(...)
        mov     x4, x1
        mov     x5, x21
        mov     x0, x19
        mov     x1, x20
        la      x2, SendWelcomeEmail_job
        bl      queue_dispatch
        mov     x21, x0
        out     "\n   \033[44;37m INFO \033[0m "
        cbz     x21, 4f
        out     "Job ["
        mov     x0, x21
        mov     x1, #36
        bl      out_bytes
        out     "] is queued: the welcome email for user ["
        b       5f
4:      out     "Sent the welcome email to user ["
5:      mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "].\n\n"
        mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn
