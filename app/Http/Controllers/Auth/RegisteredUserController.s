// app/Http/Controllers/Auth/RegisteredUserController.s
//
// Registration, as Laravel Breeze has it: the form, then a new user who is logged in at once.

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /register
controller Auth_RegisteredUserController_create
        view    "auth.register"
        ret_fn

// POST /register:
//   name      required|string|max
//   email     required|string|lowercase|email|max|unique:users
//   password  required|confirmed|min:8
// then User::create() with the password hashed, the welcome email queued, Auth::login($user)
// and the dashboard.
controller Auth_RegisteredUserController_store
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        lit     x0, x1, "name"
        bl      validate_required
        mov     x21, x0
        mov     x22, x1
        mov     x0, x22
        mov     x1, #User_name_SIZE
        lit     x2, x3, "name"
        bl      validate_max

        lit     x0, x1, "email"
        bl      validate_required
        mov     x23, x0
        mov     x24, x1
        lit     x2, x3, "email"
        bl      validate_lowercase
        mov     x0, x23
        mov     x1, x24
        lit     x2, x3, "email"
        bl      validate_email
        mov     x0, x24
        mov     x1, #User_email_SIZE
        lit     x2, x3, "email"
        bl      validate_max
        la      x0, User_model
        mov     x1, #User_email
        mov     x2, #User_email_SIZE
        mov     x3, x23
        mov     x4, x24
        lit     x5, x6, "email"
        bl      validate_unique

        lit     x0, x1, "password"
        bl      validate_required
        mov     x25, x0
        mov     x26, x1
        lit     x2, x3, "password"
        bl      validate_confirmed
        mov     x0, x25
        mov     x1, x26
        mov     x2, #8                  // Password::defaults()
        lit     x3, x4, "password"
        bl      validate_min

        mov     x0, x25                 // Hash::make($request->password)
        mov     x1, x26
        bl      password_hash
        mov     x25, x0
        mov     x26, x1
        new     User
        mov     x3, x21
        mov     x4, x22
        assign  User, name
        mov     x3, x23
        mov     x4, x24
        assign  User, email
        mov     x3, x25
        mov     x4, x26
        assign  User, password
        create  User
        bl      u64_to_str
        dispatch SendWelcomeEmail       // SendWelcomeEmail::dispatch($user->id)
        mov     x0, x19
        bl      auth_login
        lit     x0, x1, "dashboard"
        mov     x2, #0
        mov     x3, #0
        bl      route_url
        bl      response_redirect
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
