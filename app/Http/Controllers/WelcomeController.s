// app/Http/Controllers/WelcomeController.s

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /: return view('welcome', ['userCount' => User::count()]);
controller WelcomeController_index
        la      x0, User_model
        bl      model_count
        mov     x3, x0
        mov     x2, #VT_INT
        with    "userCount"
        view    "welcome"
        ret_fn
