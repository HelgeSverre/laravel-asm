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
    assert_contains "$order" '/ api/users api/users api/users/{user} api/users/{user} dd up users users users/create'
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
