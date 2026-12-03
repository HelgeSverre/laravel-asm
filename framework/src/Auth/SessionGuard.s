// framework/src/Auth/SessionGuard.s
//
// Illuminate\Auth\SessionGuard, the `web` guard, with the users provider folded in, and the two
// middleware that use it: Authenticate (`auth`) and RedirectIfAuthenticated (`guest`).
//
// The session holds the logged-in user's id (Session.s). auth()->user() loads that user from
// the model declared `authenticatable` (app/Models/User.s), once per request. Logging in and
// out move the session to a new id, so an id known before the change is worthless after it.

        .include "framework/include/laravel.inc"

        .set INTENDED_MAX, 464          // the longest value a session slot holds

        .bss
        .balign 8
auth_loaded:    .skip 8                 // auth_user() has looked during this request
auth_record:    .skip 8                 // and found this record (0: a guest)

        .text

leaf auth_reset
        la      x9, auth_loaded
        str     xzr, [x9]
        la      x9, auth_record
        str     xzr, [x9]
        ret

// auth_remember(x0 record): what auth_user() returns for the rest of the request
leaf auth_remember
        la      x9, auth_record
        str     x0, [x9]
        la      x9, auth_loaded
        mov     x10, #1
        str     x10, [x9]
        ret

// auth_user() -> x0 = auth()->user(): the record, or 0 for a guest. A session whose user has
// been deleted is a guest's.
fn auth_user
        la      x9, auth_loaded
        ldr     x9, [x9]
        cbnz    x9, 8f
        bl      session_auth_id
        cbz     x0, 1f
        mov     x1, x0
        la      x9, auth_provider
        ldr     x0, [x9, #AP_model]
        bl      model_find
1:      bl      auth_remember
8:      la      x9, auth_record
        ldr     x0, [x9]
        ret_fn

// auth_check() -> x0 = auth()->check()
fn auth_check
        bl      auth_user
        cmp     x0, #0
        cset    x0, ne
        ret_fn

// auth_id() -> x0 = auth()->id(), 0 for a guest
fn auth_id
        bl      auth_user
        cbz     x0, 1f
        ldr     x0, [x0, #REC_id]
1:      ret_fn

// auth_validate(x0 email, x1 elen, x2 password, x3 plen) -> x0 = the user if the credentials are
// right, else 0: Auth::validate(). Exactly one bcrypt either way: against the user's hash, or a
// dummy one when no user has the email.
fn auth_validate
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        la      x24, auth_provider      // retrieveByCredentials(): where('email', ...)->first()
        ldr     x0, [x24, #AP_model]
        ldr     x1, [x24, #AP_email]
        ldr     x2, [x24, #AP_email_size]
        mov     x3, x19
        mov     x4, x20
        bl      model_first_where
        mov     x23, x0
        cbnz    x23, 1f
        mov     x0, x21
        mov     x1, x22
        bl      password_verify_dummy
        mov     x0, #0
        b       9f
1:      mov     x0, x23                 // validateCredentials(): Hash::check()
        ldr     x1, [x24, #AP_password]
        ldr     x2, [x24, #AP_password_size]
        bl      record_get
        mov     x2, x0
        mov     x3, x1
        mov     x0, x21
        mov     x1, x22
        bl      password_verify
        cmp     x0, #0
        csel    x0, x23, xzr, ne
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// auth_attempt(x0 email, x1 elen, x2 password, x3 plen) -> x0 = 1 and the user logged in, or 0:
// Auth::attempt(). As Laravel 11 does on login, a hash made at another cost is made again at
// today's (Hash::needsRehash) and saved.
fn auth_attempt
        save    x19, x20
        save    x21, x22
        mov     x21, x2
        mov     x22, x3
        bl      auth_validate
        cbz     x0, 9f
        mov     x19, x0
        la      x20, auth_provider
        ldr     x1, [x20, #AP_password]
        ldr     x2, [x20, #AP_password_size]
        bl      record_get
        bl      password_needs_rehash
        cbz     x0, 1f
        mov     x0, x21
        mov     x1, x22
        bl      password_hash
        mov     x3, x0
        mov     x4, x1
        mov     x0, x19
        ldr     x1, [x20, #AP_password]
        ldr     x2, [x20, #AP_password_size]
        bl      record_set
        ldr     x0, [x20, #AP_model]
        mov     x1, x19
        bl      model_save
1:      mov     x0, x19
        bl      auth_login
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// auth_login(x0 record): Auth::login($user). The id goes into the session, and the session to
// a new id, the old file deleted: whoever knew the old id does not get the login.
fn auth_login
        save    x19, x20
        mov     x19, x0
        ldr     x0, [x19, #REC_id]
        bl      session_auth_set
        mov     x0, #1
        bl      session_migrate
        mov     x0, x19
        bl      auth_remember
        restore x19, x20
        ret_fn

// auth_logout(): Auth::logout(). Forgets the user; the controller then invalidates the session
// and regenerates the CSRF token.
fn auth_logout
        mov     x0, #0
        bl      session_auth_set
        bl      session_save
        mov     x0, #0
        bl      auth_remember
        ret_fn

// auth_remember_intended(): redirect()->guest()'s half: for a GET, the URL asked for (path and
// query) goes into the session as url.intended, for intended() to send the user back to
fn auth_remember_intended
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "GET"
        bl      request_method_is
        cbz     x0, 9f
        la      x9, request
        ldr     x19, [x9, #REQ_path]
        ldr     x20, [x9, #REQ_path_len]
        ldr     x21, [x9, #REQ_query]
        ldr     x22, [x9, #REQ_query_len]
        cbz     x22, 1f
        add     x0, x20, x22            // path?query
        add     x0, x0, #1
        bl      arena_alloc
        mov     x1, x19
        mov     x2, x20
        mov     x19, x0
        bl      memcpy
        add     x0, x19, x20
        mov     w9, #'?'
        strb    w9, [x0], #1
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        add     x20, x20, x22
        add     x20, x20, #1
1:      cmp     x20, #INTENDED_MAX      // too long to keep whole: not kept at all
        b.hi    9f
        lit     x0, x1, "url.intended"
        mov     x2, x19
        mov     x3, x20
        bl      session_put
9:      restore x21, x22
        restore x19, x20
        ret_fn

// auth_redirect_intended(x0 default, x1 len): redirect()->intended($default). The URL the
// user was sent away from, once, or the default.
fn auth_redirect_intended
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        lit     x0, x1, "url.intended"
        bl      session_pull
        cbnz    x0, 1f
        mov     x0, x19
        mov     x1, x20
1:      bl      response_redirect
        restore x19, x20
        ret_fn

// auth_home() -> x0, x1 = route('dashboard') if there is one, else "/": where a user who is
// already logged in is sent
fn auth_home
        lit     x0, x1, "dashboard"
        bl      route_find
        cbz     x0, 1f
        lit     x0, x1, "dashboard"
        mov     x2, #0
        mov     x3, #0
        bl      route_url
        ret_fn
1:      lit     x0, x1, "/"
        ret_fn

// ---------------------------------------------------------------------------------------------
// Middleware
// ---------------------------------------------------------------------------------------------

// Authenticate (`auth`): guests are sent to route('login'), with the URL they wanted kept for
// intended(); a request that expects JSON gets 401 {"message":"Unauthenticated."}, with or
// without APP_DEBUG.
middleware Authenticate
        bl      auth_user
        cbz     x0, 1f
        next
        ret_fn
1:      bl      request_expects_json
        cbnz    x0, 2f
        bl      auth_remember_intended
        mov     x2, #0
        mov     x3, #0
        redirect_route login
        ret_fn
2:      mov     x0, #401                // the Handler's unauthenticated(): the message, nothing more
        bl      response_status
        bl      response_json
        out     "{\"message\":\"Unauthenticated.\"}"
        ret_fn

// RedirectIfAuthenticated (`guest`): a logged-in user has no business on the login and
// registration screens, and is sent to the dashboard
middleware RedirectIfAuthenticated
        bl      auth_user
        cbnz    x0, 1f
        next
        ret_fn
1:      bl      auth_home
        bl      response_redirect
        ret_fn
