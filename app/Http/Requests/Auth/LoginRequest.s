// app/Http/Requests/Auth/LoginRequest.s
//
// Breeze's LoginRequest. rules(): email required|string|email, password required|string.
// authenticate() allows five failed attempts a minute per email address and IP, counted in the
// file cache so that every worker sees the same count.

        .include "framework/include/laravel.inc"

        .set MAX_ATTEMPTS, 5
        .set DECAY_SECONDS, 60

// LoginRequest_throttle_key(x0 email, x1 len) -> x0, x1 = Str::lower($email) . '|' . $this->ip()
fn LoginRequest_throttle_key
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      request_ip
        mov     x21, x0
        mov     x22, x1
        add     x0, x20, x22
        add     x0, x0, #1
        bl      arena_alloc
        mov     x9, #0
1:      cmp     x9, x20                 // lower-case ASCII
        b.hs    2f
        ldrb    w10, [x19, x9]
        sub     w11, w10, #'A'
        cmp     w11, #25
        b.hi    11f
        add     w10, w10, #('a' - 'A')
11:     strb    w10, [x0, x9]
        add     x9, x9, #1
        b       1b
2:      mov     w10, #'|'
        strb    w10, [x0, x9]
        add     x9, x9, #1
        mov     x10, #0
3:      cmp     x10, x22
        b.hs    4f
        ldrb    w11, [x21, x10]
        strb    w11, [x0, x9]
        add     x9, x9, #1
        add     x10, x10, #1
        b       3b
4:      mov     x1, x9
        restore x21, x22
        restore x19, x20
        ret_fn

// LoginRequest_authenticate(): logs the user in, or fails on the email field with
// auth.failed, or with auth.throttle once the attempts are used up
fn LoginRequest_authenticate
        save    x19, x20
        save    x21, x22
        save    x23, x24
        lit     x0, x1, "email"
        bl      validate_required
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "email"
        bl      validate_email
        lit     x0, x1, "password"
        bl      validate_required
        mov     x21, x0
        mov     x22, x1

        mov     x0, x19
        mov     x1, x20
        bl      LoginRequest_throttle_key
        mov     x23, x0
        mov     x24, x1
        mov     x2, #MAX_ATTEMPTS       // ensureIsNotRateLimited()
        bl      rate_limiter_available_in
        cbnz    x0, 8f

        mov     x0, x19                 // Auth::attempt($request->only('email', 'password'))
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        bl      auth_attempt
        cbz     x0, 7f
        mov     x0, x23
        mov     x1, x24
        bl      rate_limiter_clear
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

7:      mov     x0, x23                 // RateLimiter::hit($this->throttleKey())
        mov     x1, x24
        mov     x2, #DECAY_SECONDS
        bl      rate_limiter_hit
        lit     x0, x1, "email"
        lit     x2, x3, "These credentials do not match our records."
        bl      fail_validation

8:      mov     x19, x0                 // the seconds left
        bl      msg_reset
        lit     x0, x1, "Too many login attempts. Please try again in "
        bl      msg_add
        mov     x0, x19
        bl      msg_add_u64
        lit     x0, x1, " seconds."
        bl      msg_add
        lit     x0, x1, "email"
        bl      msg_fail
