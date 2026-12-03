// app/Http/Controllers/UserController.s
//
// Route::resource('users', UserController::class)->except(['edit', 'update'])

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /users: return view('users.index', ['users' => User::all()]);
controller UserController_index
        la      x0, User_model
        bl      model_all
        mov     x3, x0
        mov     x4, x1
        la      x5, User_model
        mov     x2, #VT_COLLECTION
        with    "users"
        view    "users.index"
        ret_fn

// GET /users/create
controller UserController_create
        view    "users.create"
        ret_fn

// POST /users: create, queue the welcome email, flash, redirect to the new user
controller UserController_store
        save    x19, x20
        bl      StoreUserRequest_create
        bl      u64_to_str
        mov     x19, x0
        mov     x20, x1
        dispatch SendWelcomeEmail       // SendWelcomeEmail::dispatch($user->id)
        lit     x2, x3, "User created."
        flash   "status"
        mov     x2, x19
        mov     x3, x20
        redirect_route users.show
        restore x19, x20
        ret_fn

// GET /users/{user}: implicit route model binding
controller UserController_show
        bl      user_from_route
        mov     x3, x0
        la      x4, User_model
        mov     x5, #0
        mov     x2, #VT_RECORD
        with    "user"
        view    "users.show"
        ret_fn

// DELETE /users/{user}
controller UserController_destroy
        bl      user_from_route
        mov     x1, x0
        la      x0, User_model
        bl      model_delete
        lit     x2, x3, "User deleted."
        flash   "status"
        mov     x2, #0
        mov     x3, #0
        redirect_route users.index
        ret_fn
