#!/bin/sh
# Applies the benchmark changes to an application fresh from `composer create-project laravel/laravel`
# (run in its root). Each step checks that it landed, so a changed skeleton fails the build.
set -eu
here=$(dirname "$0")

fail() { echo "patch.sh: $*" >&2; exit 1; }

set_env() { # set_env KEY VALUE: replace KEY=... (commented or not) in .env, or append it
    if grep -q "^#\? *$1=" .env; then
        sed -i "s|^#\? *$1=.*|$1=$2|" .env
    else
        echo "$1=$2" >> .env
    fi
}

# 1. Octane on FrankenPHP (the frankenphp binary comes with the base image)
composer require laravel/octane --no-interaction
php artisan octane:install --server=frankenphp --no-interaction
test -f config/octane.php || fail "octane:install did not publish config/octane.php"

# 2. routes/api.php, then the route: Route::get('/users/{user}', fn (User $user) => $user)
php artisan install:api --without-migration-prompt --no-interaction
test -f routes/api.php || fail "install:api did not create routes/api.php"
cat >> routes/api.php <<'EOF'

Route::get('/users/{user}', fn (\App\Models\User $user) => $user);
EOF

# 3. Ten users, the same ones laravel-asm seeds
cp "$here/DatabaseSeeder.php" database/seeders/DatabaseSeeder.php

# 4. Production environment, SQLite (the skeleton's default connection)
set_env APP_ENV production
set_env APP_DEBUG false
set_env LOG_CHANNEL stderr
set_env LOG_LEVEL warning
set_env DB_CONNECTION sqlite
set_env OCTANE_SERVER frankenphp
grep -q '^DB_CONNECTION=sqlite$' .env || fail ".env: DB_CONNECTION not set"

# 5. Production install and caches, as in Laravel's benchmark build command
composer install --no-dev --prefer-dist --optimize-autoloader --no-interaction
php artisan optimize
php artisan route:list --path=api

echo "patch.sh: applied"
