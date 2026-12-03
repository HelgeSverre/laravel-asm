// app/Http/Controllers/Auth/AuthenticatedSessionController.s
//
// Logging in and out, as Laravel Breeze has it.

        .include "framework/include/laravel.inc"

// GET /login
controller Auth_AuthenticatedSessionController_create
        view    "auth.login"
        ret_fn

// POST /login: $request->authenticate(); $request->session()->regenerate();
// return redirect()->intended(route('dashboard'));
controller Auth_AuthenticatedSessionController_store
        bl      LoginRequest_authenticate
        bl      session_regenerate
        lit     x0, x1, "dashboard"
        mov     x2, #0
        mov     x3, #0
        bl      route_url
        bl      auth_redirect_intended
        ret_fn

// POST /logout: Auth::guard('web')->logout(); $request->session()->invalidate();
// $request->session()->regenerateToken(); return redirect('/');
controller Auth_AuthenticatedSessionController_destroy
        bl      auth_logout
        bl      session_invalidate
        bl      session_regenerate_token
        lit     x0, x1, "/"
        bl      response_redirect
        ret_fn
