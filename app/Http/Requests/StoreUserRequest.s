// app/Http/Requests/StoreUserRequest.s
//
// A form request. rules(): name required|max:64, email required|email|max:128.
// The first failure is udf #422, which becomes JSON errors on /api and back() on the web.

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// StoreUserRequest_validated() -> x0, x1 = name; x2, x3 = email
fn StoreUserRequest_validated
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "name"
        bl      validate_required
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        mov     x1, #User_name_SIZE
        lit     x2, x3, "name"
        bl      validate_max
        lit     x0, x1, "email"
        bl      validate_required
        mov     x21, x0
        mov     x22, x1
        lit     x2, x3, "email"
        bl      validate_email
        mov     x0, x22
        mov     x1, #User_email_SIZE
        lit     x2, x3, "email"
        bl      validate_max
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        restore x21, x22
        restore x19, x20
        ret_fn

// StoreUserRequest_create() -> x0 = id, x19 = the record: User::create($request->validated())
// Clobbers x19 on purpose, like the `new` macro: callers save it.
fn StoreUserRequest_create
        save    x21, x22
        save    x23, x24
        bl      StoreUserRequest_validated
        mov     x21, x0
        mov     x22, x1
        mov     x23, x2
        mov     x24, x3
        new     User
        mov     x3, x21
        mov     x4, x22
        assign  User, name
        mov     x3, x23
        mov     x4, x24
        assign  User, email
        create  User
        restore x23, x24
        restore x21, x22
        ret_fn
