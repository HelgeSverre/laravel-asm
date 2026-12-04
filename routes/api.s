// routes/api.s
//
// Prefixed with /api by the api middleware group (app/Http/Kernel.s).

        .include "framework/include/laravel.inc"

        group   api

        get     "/users",        Api_UserController_index,   api.users.index
        post    "/users",        Api_UserController_store,   api.users.store
        get     "/users/{user}", Api_UserController_show,    api.users.show
        delete  "/users/{user}", Api_UserController_destroy, api.users.destroy

        get     "/directory",             Api_DirectoryController_index,      api.directory.index
        post    "/directory/swap-emails", Api_DirectoryController_swapEmails, api.directory.swap
