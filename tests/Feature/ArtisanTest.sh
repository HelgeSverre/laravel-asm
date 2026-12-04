# tests/Feature/ArtisanTest.sh: console commands that are not about the ISA

test_route_list_shows_every_route_sorted_by_uri() {
    local out
    out=$(artisan route:list | sed 's/\x1b\[[0-9;]*m//g')
    assert_contains "$out" 'GET|HEAD   users/{user} '
    assert_contains "$out" ' users.show › UserController@show'
    assert_contains "$out" ' api.users.destroy › Api\UserController@destroy'
    assert_contains "$out" 'DELETE     users/{user}'
    grep -qE 'Showing \[[0-9]+\] routes' <<< "$out" || fail "no route count"
    local order
    order=$(grep -oE '(GET\|HEAD|POST|DELETE) +[^ ]+' <<< "$out" | awk '{print $2}' | paste -sd' ' -)
    assert_contains "$order" '/ api/directory api/directory/swap-emails api/users api/users api/users/{user} api/users/{user} bti dashboard dd login login logout register register up users users users/create'
}

test_route_list_shows_an_unnamed_route_with_its_action_alone() {
    local out
    out=$(artisan route:list | sed 's/\x1b\[[0-9;]*m//g')
    grep -qE '^  POST +login \.+ Auth\\AuthenticatedSessionController@store  bti j$' <<< "$out" ||
        fail "no unnamed POST login line in: $(grep login <<< "$out")"
    assert_contains "$out" ' login › Auth\AuthenticatedSessionController@create'
}

test_list_includes_route_list() {
    local out
    out=$(artisan list | sed 's/\x1b\[[0-9;]*m//g')
    assert_contains "$out" 'route:list'
    assert_contains "$out" 'migrate:fresh'
}

test_unknown_commands_are_reported() {
    local out
    out=$(artisan nope 2>&1)
    assert_contains "$out" 'Command "nope" is not defined.'
}

test_a_command_that_aborts_prints_the_error_and_exits_1() {
    local dir out code
    dir=$(mktemp -d)                                    # no storage/: seeding cannot open the table
    out=$(cd "$dir" && env -u DB_CONNECTION "$BIN" db:seed 2>&1)
    code=$?
    rm -rf "$dir"
    assert_equals 1 "$code"
    assert_contains "$out" 'ERROR  Base table or view not found. Did you run `armtisan migrate`?'
    assert_contains "$out" 'udf #500 at model_open'
}
