// app/Http/Controllers/WelcomeController.s

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /: return view('welcome', ['users' => User::all()]);
controller WelcomeController_index
        la      x0, User_model
        bl      model_all
        mov     x3, x0
        mov     x4, x1
        la      x5, User_model
        mov     x2, #VT_COLLECTION
        with    "users"
        view    "welcome"
        ret_fn
