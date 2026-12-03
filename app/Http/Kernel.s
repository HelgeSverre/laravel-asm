// app/Http/Kernel.s
//
// The middleware stack. Global middleware runs on every request; groups wrap their routes.

        .include "framework/include/laravel.inc"

        global_middleware PoweredBy

        middleware_group web, "", StartSession, VerifyCsrfToken
        middleware_group api, "/api"
