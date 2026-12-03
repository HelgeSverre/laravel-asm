// routes/web.s

        .include "framework/include/laravel.inc"

        group   web

        get     "/", WelcomeController_index, welcome
