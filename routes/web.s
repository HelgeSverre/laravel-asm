// routes/web.s
//
// The web middleware group (app/Http/Kernel.s) starts the session and verifies the CSRF token.

        .include "framework/include/laravel.inc"

        group   web

        get     "/",                WelcomeController_index,  welcome
        get     "/users",           UserController_index,     users.index
        get     "/users/create",    UserController_create,    users.create
        post    "/users",           UserController_store,     users.store
        get     "/users/{user}",    UserController_show,      users.show
        delete  "/users/{user}",    UserController_destroy,   users.destroy
        get     "/dd",              DebugController_dd,       dd
