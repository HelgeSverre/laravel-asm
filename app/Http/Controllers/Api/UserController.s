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

// POST /api/users: return User::create($request->validated()) with 201, and queue the welcome
// email
controller Api_UserController_store
        save    x19, x20
        bl      StoreUserRequest_create
        bl      u64_to_str
        dispatch SendWelcomeEmail       // SendWelcomeEmail::dispatch($user->id)
        status  201
        bl      response_json
        la      x0, User_model
        mov     x1, x19
        bl      model_json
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
