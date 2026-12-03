use laravel::prelude::*;

use crate::models::User;

/// GET /api/users/{user}, the Rust spelling of `Route::get('/users/{user}', fn (User $user) => $user)`.
///
/// Route model binding loads the user (or answers 404) before the handler runs.
pub async fn show(user: User) -> Json<User> {
    Json(user)
}
