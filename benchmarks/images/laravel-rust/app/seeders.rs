use laravel::db::seeder;
use laravel::model::create;

use crate::models::User;

/// The same ten users, in the same order, as laravel-asm's database/seeders/DatabaseSeeder.s,
/// so `/api/users/1` returns "Test User" everywhere.
const USERS: [(&str, &str); 10] = [
    ("Test User", "test@example.com"),
    ("Kathleen Booth", "kathleen@example.com"),
    ("Grace Hopper", "grace@example.com"),
    ("Ada Lovelace", "ada@example.com"),
    ("Alan Turing", "alan@example.com"),
    ("Margaret Hamilton", "margaret@example.com"),
    ("Edsger Dijkstra", "edsger@example.com"),
    ("Donald Knuth", "donald@example.com"),
    ("Barbara Liskov", "barbara@example.com"),
    ("Ken Thompson", "ken@example.com"),
];

/// Seed the application's database.
#[seeder(default, without_events)]
pub async fn database() -> laravel::Result<()> {
    for (name, email) in USERS {
        create!(User::factory() {
            name: name,
            email: email,
        })
        .await?;
    }

    Ok(())
}
