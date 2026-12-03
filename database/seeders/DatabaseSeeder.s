// database/seeders/DatabaseSeeder.s

        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// seed_user "Name", "email": User::factory()->create([...])
        .macro  seed_user name, email
        new     User
        set     User, name, "\name"
        set     User, email, "\email"
        create  User
        .endm

fn DatabaseSeeder_run
        save    x19, x20
        seed_user "Test User", "test@example.com"
        seed_user "Kathleen Booth", "kathleen@example.com"     // wrote the first assembly language, 1947
        seed_user "Grace Hopper", "grace@example.com"
        seed_user "Ada Lovelace", "ada@example.com"
        seed_user "Alan Turing", "alan@example.com"
        seed_user "Margaret Hamilton", "margaret@example.com"
        seed_user "Edsger Dijkstra", "edsger@example.com"
        seed_user "Donald Knuth", "donald@example.com"
        seed_user "Barbara Liskov", "barbara@example.com"
        seed_user "Ken Thompson", "ken@example.com"
        restore x19, x20
        ret_fn
