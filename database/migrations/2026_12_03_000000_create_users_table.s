// database/migrations/2026_12_03_000000_create_users_table.s
//
// Schema::create('users', ...). The columns are in app/Models/User.s; on SQLite the email
// column gets its unique index, users_email_unique.

        .include "framework/include/laravel.inc"

        migration 2026_12_03_000000_create_users_table, User
        unique  User, email
