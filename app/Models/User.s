// app/Models/User.s
//
// The schema is the struct. Include this file wherever you use App\Models\User.

        .include "framework/include/laravel.inc"

        model   User, users
        field   User, name, STRING, 64
        field   User, email, STRING, 128
        field   User, password, STRING, 60, hidden
        endmodel User

        authenticatable User
