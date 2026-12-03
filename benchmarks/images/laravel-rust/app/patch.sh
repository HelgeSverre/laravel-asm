#!/bin/sh
# Applies the benchmark changes to an application fresh from `laravel new bench --rust` (run in its root).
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
grep -q '"database-postgres"' Cargo.toml || fail "Cargo.toml has no database-postgres feature"
sed -i 's/"database-postgres"/"database-sqlite"/' Cargo.toml
grep -q '^\[profile\.release\]' Cargo.toml && fail "Cargo.toml already has a release profile"
cat >> Cargo.toml <<'EOF'

# Same release profile as Laravel's own benchmark app
# (github.com/laravel/laravel-framework-benchmarking-2026, laravel-rust/Cargo.toml).
[profile.release]
lto = "thin"
codegen-units = 1
EOF

sed -i \
    -e 's#"postgres",#"sqlite",#' \
    -e 's#ConnectionConfig::new("postgres://[^"]*")#ConnectionConfig::new("sqlite://storage/app/database.sqlite?mode=rwc")#' \
    src/config/database.rs
grep -q 'sqlite://storage/app/database.sqlite' src/config/database.rs || fail "database.rs: connection not replaced"
grep -q 'postgres' src/config/database.rs && fail "database.rs still mentions postgres"

# 2. Production environment, listening on every interface (docs: deployment.md)
set_env APP_ENV production
set_env APP_DEBUG false
set_env LOG_LEVEL warning
set_env DB_CONNECTION sqlite
set_env DATABASE_URL 'sqlite://storage/app/database.sqlite?mode=rwc'
set_env SERVER_HOST 0.0.0.0
set_env SERVER_PORT 8000
mkdir -p storage/app

# 3. GET /api/users/{user} with route model binding
cp "$here/users.rs" src/http/handlers/users.rs
echo 'pub mod users;' >> src/http/handlers/mod.rs
grep -q '^pub fn routes(route: &mut Router) {$' src/routes/api.rs || fail "api.rs: routes() not found"
sed -i \
    -e 's#^use laravel::prelude::\*;$#use laravel::prelude::*;\n\nuse crate::http::handlers::users;#' \
    -e 's#^pub fn routes(route: &mut Router) {$#pub fn routes(route: \&mut Router) {\n    route.get("/users/{user}", users::show);\n#' \
    src/routes/api.rs
grep -q 'route.get("/users/{user}", users::show);' src/routes/api.rs || fail "api.rs: route not added"
grep -q '^use crate::http::handlers::users;' src/routes/api.rs || fail "api.rs: use not added"

# 4. Ten users, the same ones laravel-asm seeds
cp "$here/seeders.rs" database/seeders/mod.rs

echo "patch.sh: applied"
cat src/routes/api.rs
