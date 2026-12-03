// app/Http/Controllers/DebugController.s

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /dd: dd(User::find(1)). The breakpoint dumps every register; x0 holds the record.
controller DebugController_dd
        la      x0, User_model
        mov     x1, #1
        bl      model_find
        mov     x1, x0
        la      x0, User_model
        dd
        ret_fn
