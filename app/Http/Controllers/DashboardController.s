// app/Http/Controllers/DashboardController.s

        .include "framework/include/laravel.inc"

// GET /dashboard, behind the auth middleware: return view('dashboard');
controller DashboardController_index
        view    "dashboard"
        ret_fn
