package seeders

import (
	"context"

	laravel "go.laravel.com"

	"app/database/factories"
	"app/models"
)

var All = []laravel.Seeder{
	{Name: "database", Run: database},
}

// users are the same ten users, in the same order, as laravel-asm's
// database/seeders/DatabaseSeeder.s, so /api/users/1 returns "Test User" everywhere.
var users = [][2]string{
	{"Test User", "test@example.com"},
	{"Kathleen Booth", "kathleen@example.com"},
	{"Grace Hopper", "grace@example.com"},
	{"Ada Lovelace", "ada@example.com"},
	{"Alan Turing", "alan@example.com"},
	{"Margaret Hamilton", "margaret@example.com"},
	{"Edsger Dijkstra", "edsger@example.com"},
	{"Donald Knuth", "donald@example.com"},
	{"Barbara Liskov", "barbara@example.com"},
	{"Ken Thompson", "ken@example.com"},
}

func database(ctx context.Context) error {
	for _, u := range users {
		_, err := factories.User.Create(ctx, func(user *models.User) {
			user.Name = u[0]
			user.Email = u[1]
		})
		if err != nil {
			return err
		}
	}

	return nil
}
