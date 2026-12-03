package users

import (
	"go.laravel.com/model"
	"go.laravel.com/web"

	"app/models"
)

// Show is GET /api/users/{user}, the Go spelling of `Route::get('/users/{user}', fn (User $user) => $user)`.
// model.FromRoute finds the user by the route parameter, or answers 404.
func Show(r *web.Request) *web.Response {
	user, err := model.FromRoute[models.User](r, "user")
	if err != nil {
		return web.Fail(err)
	}

	return web.JSON(user)
}
