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

// GET /bti: a route whose handler is not a controller. It is declared with fn, so its first
// instruction is paciasp, not bti j. Where BTI is enforced the router's br cannot enter it: the
// CPU raises a Branch Target exception and the response is 403. Anywhere else it runs.
fn DebugController_unguarded
        lit     x0, x1, "text/plain; charset=utf-8"
        bl      response_content_type
        out     "BTI is not enforced here: this handler starts with paciasp, not bti j, and the router got in.\n"
        ret_fn
