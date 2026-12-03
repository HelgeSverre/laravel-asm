#!/bin/sh
# Applies the benchmark changes to an application fresh from `laravel new bench --go` (run in its root).
# Each edit checks that it landed, so a changed starter app fails the build instead of benchmarking
# something else.
set -eu
here=$(dirname "$0")

fail() { echo "patch.sh: $*" >&2; exit 1; }

set_env() { # set_env KEY VALUE: replace KEY=... in .env, or append it
    if grep -q "^$1=" .env; then
        sed -i "s#^$1=.*#$1=$2#" .env
    else
        echo "$1=$2" >> .env
    fi
}

# 1. SQLite instead of the default PostgreSQL (docs: installation.md, "Databases and migrations")
sed -i \
    -e 's#"go.laravel.com/db/postgres"#"go.laravel.com/db/sqlite"#' \
    -e 's#postgres\.Driver#sqlite.Driver#' \
    bootstrap/app.go
grep -q 'sqlite.Driver' bootstrap/app.go || fail "bootstrap/app.go: driver not replaced"
grep -q 'postgres' bootstrap/app.go && fail "bootstrap/app.go still mentions postgres"

# 2. Production environment, listening on every interface (docs: deployment.md)
set_env APP_ENV production
set_env APP_DEBUG false
set_env LOG_LEVEL warning
set_env DATABASE_URL 'sqlite:storage/database.sqlite'
set_env SERVER_HOST 0.0.0.0
set_env SERVER_PORT 8000
mkdir -p storage

# 3. GET /api/users/{user}, found with model.FromRoute
mkdir -p handlers/users
cp "$here/users.go" handlers/users/users.go
grep -q '^func API(route \*routing.Router, cfg \*config.Config) {$' routes/api.go || fail "api.go: API() not found"
sed -i \
    -e 's#^\t"go.laravel.com/web"$#\t"go.laravel.com/web"\n\n\t"app/handlers/users"#' \
    -e 's#^func API(route \*routing.Router, cfg \*config.Config) {$#func API(route *routing.Router, cfg *config.Config) {\n\troute.Get("/users/{user}", users.Show)\n#' \
    routes/api.go
grep -q 'route.Get("/users/{user}", users.Show)' routes/api.go || fail "api.go: route not added"
grep -q '"app/handlers/users"' routes/api.go || fail "api.go: import not added"

# 4. Ten users, the same ones laravel-asm seeds
cp "$here/seeders.go" database/seeders/seeders.go

gofmt -l . | grep -v node_modules || true
go mod tidy
echo "patch.sh: applied"
cat routes/api.go
