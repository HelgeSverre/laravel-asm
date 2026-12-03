// app/Http/Controllers/Api/UserController.s
//
// Route::apiResource('users', UserController::class)

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /api/users: return User::all();
controller Api_UserController_index
        bl      response_json
        la      x0, User_model
        bl      model_all
        mov     x2, x1
        mov     x1, x0
        la      x0, User_model
        bl      collection_json
        ret_fn

// user_from_route() -> x0 = the {user} record: implicit route model binding
fn user_from_route
        param   "user"
        bl      dec_to_u64
        cbnz    x1, 1f
        abort   404
1:      find_or_fail User
        ret_fn

// GET /api/users/{user}: return $user;
controller Api_UserController_show
        bl      user_from_route
        mov     x1, x0
        la      x0, User_model
        bl      model_json
        bl      response_json
        ret_fn

// POST /api/users: $request->validate([...]); return User::create(...) with 201
controller Api_UserController_store
        save    x19, x20
        save    x21, x22
        save    x23, x24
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
        bl      validate_email
        mov     x0, x24
        mov     x1, #User_email_SIZE
        lit     x2, x3, "email"
        bl      validate_max
        new     User
        mov     x3, x21
        mov     x4, x22
        assign  User, name
        mov     x3, x23
        mov     x4, x24
        assign  User, email
        create  User
        status  201
        bl      response_json
        la      x0, User_model
        mov     x1, x19
        bl      model_json
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// DELETE /api/users/{user}: $user->delete(); return response()->noContent();
controller Api_UserController_destroy
        bl      user_from_route
        mov     x1, x0
        la      x0, User_model
        bl      model_delete
        status  204
        ret_fn
