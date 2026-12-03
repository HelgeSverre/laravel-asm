# tests/Feature/WebTest.sh: Blade views, sessions, CSRF and forms

new_user_id() { # new_user_id NAME EMAIL: create through the API, print the id
    post /api/users -H "Content-Type: application/json" -d "{\"name\":\"$1\",\"email\":\"$2\"}"
    grep -o '"id":[0-9]*' <<< "$BODY" | head -1 | cut -d: -f2
}
location() { grep -i '^location:' <<< "$HEADERS" | cut -d' ' -f2; }

test_the_welcome_page_renders_through_the_layout() {
    get /
    assert_status 200
    assert_header "Content-Type: text/html"
    assert_see '<title>Welcome - laravel-asm</title>'
    assert_see '<h1>Assembly for Artisans</h1>'
    assert_see '<a href="/users">Users</a>'
    assert_contains "$BODY" 'Rendered in '
    grep -qE '<dt>Users</dt><dd class="mono">[0-9]+</dd>' <<< "$BODY" || fail "no user count"
    grep -qE '<meta name="csrf-token" content="[0-9a-f]{40}">' <<< "$BODY" || fail "no csrf meta tag"
}

test_web_routes_start_a_session() {
    get /
    assert_header "Set-Cookie: laravel_asm_session="
    assert_header "; Max-Age=7200; path=/; httponly; samesite=lax"
    grep -qiE 'set-cookie: laravel_asm_session=[0-9a-f]{32};' <<< "$HEADERS" || fail "bad session id"
}

test_api_routes_have_no_session() {
    get /api/users
    assert_dont_see "laravel_asm_session"
    ! grep -qi 'set-cookie' <<< "$HEADERS" || fail "api set a cookie"
}

test_the_session_survives_between_requests() {
    get /
    local first second
    first=$(csrf_meta)
    get /users
    second=$(csrf_meta)
    assert_equals "$first" "$second"
}
csrf_meta() { grep -o 'name="csrf-token" content="[0-9a-f]*"' <<< "$BODY" | sed 's/.*content="//; s/"//'; }

test_a_forged_session_id_is_replaced() {
    get / -b "laravel_asm_session=..%2F..%2F..%2Fetc%2Fpasswd"
    assert_status 200
    grep -qiE 'set-cookie: laravel_asm_session=[0-9a-f]{32};' <<< "$HEADERS" || fail "kept the forged id"
}

test_the_users_index_loops_over_the_collection() {
    get /users
    assert_status 200
    assert_see '<title>Users - laravel-asm</title>'
    assert_see '<a href="/users/2">Kathleen Booth</a>'
    assert_see '<td>grace@example.com</td>'
    assert_see 'action="/users/2"'
    assert_see '<input type="hidden" name="_method" value="DELETE">'
}

test_a_user_page_binds_the_route_model() {
    get /users/2
    assert_status 200
    assert_see '<h1>Kathleen Booth</h1>'
    assert_see '<dt>Email</dt><dd>kathleen@example.com</dd>'
    assert_see '<pre>{"id":2,"name":"Kathleen Booth"'
    get /users/9999
    assert_status 404
    assert_see 'Not Found'
}

test_echoes_are_escaped_and_json_is_hex_encoded() {
    local id
    id=$(new_user_id '<script>alert(1)</script>' 'xss@example.com')
    get "/users/$id"
    assert_status 200
    assert_dont_see '<script>alert(1)</script>'
    assert_see '<h1>&lt;script&gt;alert(1)&lt;/script&gt;</h1>'
    assert_see '"name":"\u003cscript\u003ealert(1)\u003c/script\u003e"'
}

test_posting_without_a_token_is_419() {
    post /users -d 'name=Mallory&email=mallory@example.com'
    assert_status 419
    assert_see 'Page Expired'
}

test_posting_with_the_wrong_token_is_419() {
    get /users/create
    post /users -d "_token=0000000000000000000000000000000000000000&name=Mallory&email=mallory@example.com"
    assert_status 419
}

test_the_form_creates_a_user_and_flashes_the_status() {
    get /users/create
    assert_status 200
    local token id
    token=$(csrf_token)
    [ ${#token} = 40 ] || fail "no token in the form"
    post /users -d "_token=$token&name=Frances+Allen&email=frances%40example.com"
    assert_status 302
    location | grep -qE '^http://127.0.0.1:[0-9]+/users/[0-9]+$|^/users/[0-9]+$' || fail "location was $(location)"
    id=$(location | grep -o '[0-9]*$')
    get "/users/$id"
    assert_see '<p class="status" role="status">User created.</p>'
    assert_see '<h1>Frances Allen</h1>'
    get "/users/$id"
    assert_dont_see 'User created.'
}

test_the_csrf_header_is_accepted() {
    get /
    local token
    token=$(csrf_meta)
    post /users -H "X-CSRF-TOKEN: $token" -d 'name=Header+User&email=header@example.com'
    assert_status 302
}

test_validation_failures_redirect_back_with_errors_and_old_input() {
    get /users/create
    local token
    token=$(csrf_token)
    post /users -H "Referer: http://127.0.0.1:$PORT/users/create" -d "_token=$token&name=Ada+%3CL%3E&email=not-an-email"
    assert_status 302
    assert_header "Location: http://127.0.0.1:$PORT/users/create"
    get /users/create
    assert_see '<p>The email field must be a valid email address.</p>'
    assert_see 'value="Ada &lt;L&gt;"'
    get /users/create
    assert_dont_see 'The email field'
}

test_method_spoofing_deletes_from_a_form() {
    local id token
    id=$(new_user_id 'Doomed' 'doomed@example.com')
    get /users
    token=$(csrf_token)
    post "/users/$id" -d "_token=$token&_method=DELETE"
    assert_status 302
    assert_equals "/users" "$(location | sed 's#^http://[^/]*##')"
    get /users
    assert_see 'User deleted.'
    get "/users/$id"
    assert_status 404
}

test_dd_dumps_the_registers() {
    get /dd
    assert_status 200
    assert_see 'brk #0xdd'
    assert_see 'DebugController_dd'
    assert_see 'x0'
}
