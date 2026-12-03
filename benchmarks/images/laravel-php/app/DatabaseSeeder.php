<?php

namespace Database\Seeders;

use App\Models\User;
use Illuminate\Database\Seeder;

class DatabaseSeeder extends Seeder
{
    /**
     * The same ten users, in the same order, as laravel-asm's database/seeders/DatabaseSeeder.s,
     * so /api/users/1 returns "Test User" everywhere.
     */
    private const USERS = [
        ['Test User', 'test@example.com'],
        ['Kathleen Booth', 'kathleen@example.com'],
        ['Grace Hopper', 'grace@example.com'],
        ['Ada Lovelace', 'ada@example.com'],
        ['Alan Turing', 'alan@example.com'],
        ['Margaret Hamilton', 'margaret@example.com'],
        ['Edsger Dijkstra', 'edsger@example.com'],
        ['Donald Knuth', 'donald@example.com'],
        ['Barbara Liskov', 'barbara@example.com'],
        ['Ken Thompson', 'ken@example.com'],
    ];

    /**
     * Seed the application's database. The image is built with --no-dev, so this writes the
     * same columns UserFactory would instead of calling it (Faker is a dev dependency).
     */
    public function run(): void
    {
        foreach (self::USERS as [$name, $email]) {
            User::forceCreate([
                'name' => $name,
                'email' => $email,
                'email_verified_at' => now(),
                'password' => 'password',
            ]);
        }
    }
}
