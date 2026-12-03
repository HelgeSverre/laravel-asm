# tests/Feature/AuthTest.sh: bcrypt, registration, login, logout, the auth and guest middleware,
# and the login throttle

session_id() { grep laravel_asm_session "$JAR" | awk '{print $7}'; }
redirected_to() { # redirected_to PATH: a 302 whose Location is PATH, relative or absolute
    assert_status 302
    local loc
    loc=$(grep -i '^location:' <<< "$HEADERS" | cut -d' ' -f2-)
    [ "$loc" = "$1" ] || [ "$loc" = "http://127.0.0.1:$PORT$1" ] || fail "redirected to [$loc], not $1"
}
form_token() { # form_token PATH: GET the page, print its CSRF token
    get "$1"
    csrf_token
}
log_in() { # log_in EMAIL PASSWORD [curl args...]
    local token email=$1 password=$2
    shift 2
    token=$(form_token /login)
    post /login -H "Referer: http://127.0.0.1:$PORT/login" --data-urlencode "_token=$token" \
        --data-urlencode "email=$email" --data-urlencode "password=$password" "$@"
}
register() { # register NAME EMAIL PASSWORD CONFIRMATION
    local token
    token=$(form_token /register)
    post /register -H "Referer: http://127.0.0.1:$PORT/register" --data-urlencode "_token=$token" \
        --data-urlencode "name=$1" --data-urlencode "email=$2" \
        --data-urlencode "password=$3" --data-urlencode "password_confirmation=$4"
}
hash_check() { artisan hash:check "$1" "$2"; }

# ---- bcrypt ----------------------------------------------------------------------------------

# The vectors PHP's own test suite checks crypt() with (ext/standard/tests/strings/
# crypt_blowfish.phpt, from Openwall's crypt_blowfish), the $2a$ ones under $2y$, which hashes
# them the same: the passwords are ASCII.
test_bcrypt_matches_the_published_vectors() {
    local vectors=(
        'U*U'      '$2y$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW'
        'U*U*'     '$2y$05$CCCCCCCCCCCCCCCCCCCCC.VGOzA784oUp/Z0DY336zx7pLYAy0lwK'
        'U*U*U'    '$2y$05$XXXXXXXXXXXXXXXXXXXXXOAcXxm9kjPGEMsLznoKqmqw7tc8WCx4a'
        ''         '$2y$05$CCCCCCCCCCCCCCCCCCCCC.7uG0VCzI2bS7j6ymqJi9CdcdxiRTWNy'
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789chars after 72 are ignored'
                   '$2y$05$abcdefghijklmnopqrstuu5s2v8.iXieOjg/.AySBTTZIIVFJeBui'
        $'\xa3'    '$2y$05$/OK.fbVrR/bpIqNJ5ianF.Sa7shbm4.OzKpvFnX1pQLmQW96oUlCq'
        $'\xa3'    '$2b$05$/OK.fbVrR/bpIqNJ5ianF.Sa7shbm4.OzKpvFnX1pQLmQW96oUlCq'
        $'\xff\xff\xa3' '$2y$05$/OK.fbVrR/bpIqNJ5ianF.CE5elHaaO4EbggVDjb8P19RukzXSM3e'
        $'\xff\xff\xa3' '$2b$05$/OK.fbVrR/bpIqNJ5ianF.CE5elHaaO4EbggVDjb8P19RukzXSM3e'
        $'\xff\xa3345'  '$2y$05$/OK.fbVrR/bpIqNJ5ianF.nRht2l/HRhr6zmCp9vYUvvsqynflf9e'
        $'\xa3ab'       '$2y$05$/OK.fbVrR/bpIqNJ5ianF.6IflQkJytoRVc1yuaNtHfiuq.FRlSIS'
        $'\xff\xa334\xff\xff\xff\xa3345' '$2y$05$/OK.fbVrR/bpIqNJ5ianF.o./n25XVfn6oAPaUvHe.Csk4zRfsYPi'
    )
    local i out
    for ((i = 0; i < ${#vectors[@]}; i += 2)); do
        out=$(hash_check "${vectors[i]}" "${vectors[i + 1]}")
        assert_equals true "$out"
        out=$(hash_check "x${vectors[i]}" "${vectors[i + 1]}")
        assert_equals false "$out"
    done
    out=$(hash_check "${vectors[8]}!" "${vectors[9]}")      # byte 73 on is not part of the key
    assert_equals true "$out"
}

test_bcrypt_refuses_malformed_hashes() {
    local hash out
    for hash in \
        '$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' \
        '$2y$03$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' \
        '$2y$32$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' \
        '$2c$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' \
        '$2y$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOe' \
        '$2y$05$CCCCCCCCCCCCCCCCCCCCC!E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' \
        ''; do
        out=$(hash_check 'U*U' "$hash")
        assert_equals false "$out"
    done
}

test_bcrypt_hashes_carry_the_cost_from_bcrypt_rounds() {
    local hash
    hash=$(artisan hash:make secret)
    [[ $hash =~ ^\$2y\$04\$[./A-Za-z0-9]{53}$ ]] || fail "hash:make gave [$hash]"
    hash=$(BCRYPT_ROUNDS=6 artisan hash:make secret)
    [[ $hash =~ ^\$2y\$06\$[./A-Za-z0-9]{53}$ ]] || fail "BCRYPT_ROUNDS=6 gave [$hash]"
    assert_equals true "$(hash_check secret "$hash")"
    [ "$(artisan hash:make secret)" != "$(artisan hash:make secret)" ] || fail "the salt repeats"
}

test_htpasswd_accepts_our_hashes_and_we_accept_its() {
    local line hash file=$WORK/htpasswd out
    line=$(htpasswd -bnBC 4 ada 'correct horse battery staple')
    hash=${line#ada:}
    assert_equals true "$(hash_check 'correct horse battery staple' "$hash")"
    assert_equals false "$(hash_check 'correct horse battery stapler' "$hash")"
    hash=$(artisan hash:make 'correct horse battery staple')
    printf 'ada:%s\n' "$hash" > "$file"
    out=$(htpasswd -vb "$file" ada 'correct horse battery staple' 2>&1) || fail "htpasswd refused our hash: $out"
    ! htpasswd -vb "$file" ada 'correct horse battery stapler' >/dev/null 2>&1 || fail "htpasswd took a wrong password"
}

# ---- registration ----------------------------------------------------------------------------

test_registration_logs_the_new_user_in() {
    register 'Sophie Wilson' 'sophie.auth@example.com' 'acorn-risc-1983' 'acorn-risc-1983'
    redirected_to /dashboard
    get /dashboard
    assert_status 200
    assert_see '<h1>Dashboard</h1>'
    assert_see "You're logged in as Sophie Wilson (sophie.auth@example.com)."
    assert_see '<span class="user">Sophie Wilson</span>'
    assert_see '>Log out</button>'
    assert_dont_see '>Log in</a>'
}

test_registration_validates_like_breeze() {
    register 'Dup' 'test@example.com' 'long enough' 'long enough'
    redirected_to /register
    get /register
    assert_see '<p>The email has already been taken.</p>'
    assert_see 'value="Dup"'
    register 'Short' 'short@example.com' 'seven77' 'seven77'
    get /register
    assert_see '<p>The password field must be at least 8 characters.</p>'
    register 'Short' 'short@example.com' 'æææææææ' 'æææææææ'     # 14 bytes, but 7 characters
    get /register
    assert_see '<p>The password field must be at least 8 characters.</p>'
    register 'Mismatch' 'mismatch@example.com' 'long enough' 'long enouhg'
    get /register
    assert_see '<p>The password field confirmation does not match.</p>'
    register 'Upper' 'Upper@example.com' 'long enough' 'long enough'
    get /register
    assert_see '<p>The email field must be lowercase.</p>'
    register 'Bad' 'not-an-email' 'long enough' 'long enough'
    get /register
    assert_see '<p>The email field must be a valid email address.</p>'
    register 'Eight' 'eight@example.com' 'ææææææææ' 'ææææææææ'   # 8 characters
    redirected_to /dashboard
}

test_the_password_is_never_flashed_or_echoed() {
    register 'Echo' 'test@example.com' 'Hunter2-Hunter2' 'Hunter2-Hunter2'
    grep -rqF 'Hunter2' storage/framework/sessions && fail "the password reached a session file"
    get /register
    assert_see 'value="Echo"'
    assert_dont_see 'Hunter2'
}

test_passwords_are_not_trimmed() {
    register 'Spaces' 'spaces@example.com' '  padded pass  ' '  padded pass  '
    redirected_to /dashboard
    rm -f "$JAR"
    log_in 'spaces@example.com' 'padded pass'
    redirected_to /login
    rm -f "$JAR"
    log_in 'spaces@example.com' '  padded pass  '
    redirected_to /dashboard
}

# ---- logging in and out ----------------------------------------------------------------------

test_a_seeded_user_logs_in_with_password() {
    log_in 'test@example.com' 'password'
    redirected_to /dashboard
    get /dashboard
    assert_status 200
    assert_see "You're logged in as Test User (test@example.com)."
}

test_a_guest_is_sent_to_login_and_back_to_where_they_were_going() {
    get '/dashboard?tab=security'
    redirected_to /login
    log_in 'test@example.com' 'password'
    redirected_to '/dashboard?tab=security'
    get '/dashboard?tab=security'
    assert_status 200
}

test_the_intended_url_is_used_once() {
    get '/dashboard?first'
    redirected_to /login
    log_in 'test@example.com' 'password'
    redirected_to '/dashboard?first'
    local token
    token=$(form_token /dashboard)
    post /logout -d "_token=$token"
    log_in 'test@example.com' 'password'
    redirected_to /dashboard
}

test_a_wrong_password_shows_the_error_with_the_old_email() {
    log_in 'grace@example.com' 'not the password'
    redirected_to /login
    get /login
    assert_see '<p>These credentials do not match our records.</p>'
    assert_see 'value="grace@example.com"'
    assert_dont_see 'not the password'
    get /dashboard
    redirected_to /login
}

test_an_unknown_email_gets_the_same_answer() {
    log_in 'nobody@example.com' 'password'
    redirected_to /login
    get /login
    assert_see '<p>These credentials do not match our records.</p>'
}

test_logging_out_ends_the_session() {
    log_in 'ada@example.com' 'password'
    local token
    token=$(form_token /dashboard)
    post /logout -d "_token=$token"
    redirected_to /
    get /dashboard
    redirected_to /login
    get /
    assert_see '>Log in</a>'
    assert_dont_see '>Log out</button>'
}

test_logout_is_only_for_users_and_needs_the_csrf_token() {
    local token
    token=$(form_token /login)
    post /logout -d "_token=$token"
    redirected_to /login
    log_in 'ada@example.com' 'password'
    post /logout
    assert_status 419
    get /dashboard
    assert_status 200
}

test_the_guest_middleware_sends_a_user_to_the_dashboard() {
    log_in 'alan@example.com' 'password'
    get /login
    redirected_to /dashboard
    get /register
    redirected_to /dashboard
    local token
    token=$(form_token /dashboard)
    post /login -d "_token=$token&email=alan@example.com&password=password"
    redirected_to /dashboard
}

test_a_deleted_users_session_is_a_guests() {
    register 'Leaving' 'leaving@example.com' 'leaving-soon' 'leaving-soon'
    get /api/users
    local id
    id=$(grep -o '"id":[0-9]*,"name":"Leaving"' <<< "$BODY" | grep -o '[0-9]*' | head -1)
    get /dashboard
    assert_status 200
    request DELETE "/api/users/$id"
    assert_status 204
    get /dashboard
    redirected_to /login
}

test_a_login_rehashes_a_password_made_at_another_cost() {
    serve_also 8086 BCRYPT_ROUNDS=5                     # the seeded hashes are cost 4
    BASE=http://127.0.0.1:8086 log_in 'test@example.com' 'password'
    stop_also
    redirected_to /dashboard
    grep -aqF '$2y$05$' "$(db_file)" || fail "the hash was not made again at cost 5"
    rm -f "$JAR"
    log_in 'test@example.com' 'password'
    redirected_to /dashboard
}

test_the_session_id_changes_on_login_and_on_logout() {
    local before after_login after_logout token
    get /login
    before=$(session_id)
    log_in 'barbara@example.com' 'password'
    after_login=$(session_id)
    [ -n "$before" ] && [ -n "$after_login" ] || fail "no session cookie"
    [ "$before" != "$after_login" ] || fail "login kept session id $before"
    [ ! -e "storage/framework/sessions/$before" ] || fail "the session before login still exists"
    token=$(form_token /dashboard)
    post /logout -d "_token=$token"
    after_logout=$(session_id)
    [ "$after_login" != "$after_logout" ] || fail "logout kept session id $after_login"
    [ ! -e "storage/framework/sessions/$after_login" ] || fail "the logged-in session still exists"
    curl -s -o /dev/null -w '%{http_code}' -b "laravel_asm_session=$after_login" "$BASE/dashboard" > "$WORK/replay"
    assert_equals 302 "$(cat "$WORK/replay")"
}

test_a_session_id_planted_before_login_is_worthless_after_it() {
    local planted
    get /login
    planted=$(session_id)
    log_in 'ken@example.com' 'password'
    BODY=$(curl -s -D "$HEADERS_FILE" -b "laravel_asm_session=$planted" "$BASE/dashboard")
    HEADERS=$(tr -d '\r' < "$HEADERS_FILE")
    STATUS=$(grep '^HTTP/' <<< "$HEADERS" | tail -1 | cut -d' ' -f2)
    redirected_to /login
}

test_the_csrf_token_changes_on_login_and_on_logout() {
    local before after_login after_logout
    before=$(form_token /login)
    log_in 'donald@example.com' 'password'
    after_login=$(form_token /dashboard)
    [ "$before" != "$after_login" ] || fail "login kept the CSRF token"
    post /logout -d "_token=$after_login"
    after_logout=$(form_token /login)
    [ "$after_login" != "$after_logout" ] || fail "logout kept the CSRF token"
    post /login -d "_token=$after_login&email=donald@example.com&password=password"
    assert_status 419
}

# The layout's nav nests an @if ... @else ... @endif inside @auth ... @else ... @endauth: each
# @else must go with its own block.
test_the_layout_shows_guests_the_way_in_and_users_the_way_out() {
    get /
    assert_see '<a href="/login">Log in</a>'
    assert_see '<a href="/register">Register</a>'
    assert_dont_see 'Log out'
    assert_dont_see 'class="user"'
    log_in 'grace@example.com' 'password'
    get /
    assert_see '<a href="/dashboard">Dashboard</a>'
    assert_see '<span class="user">Grace Hopper</span>'
    assert_dont_see '<span class="user">grace@example.com</span>'
    assert_see '<button type="submit" class="link">Log out</button>'
    assert_dont_see 'Log in'
    assert_dont_see '>Register</a>'
}

test_json_requests_get_401_unauthenticated() {
    get /dashboard -H 'Accept: application/json'
    assert_status 401
    assert_header 'Content-Type: application/json'
    assert_body_is '{"message":"Unauthenticated."}'
}

# ---- the password stays hidden ---------------------------------------------------------------

test_the_password_is_never_serialized() {
    register 'Hidden' 'hidden@example.com' 'hidden-password' 'hidden-password'
    local id
    get /api/users
    id=$(grep -o '"id":[0-9]*,"name":"Hidden"' <<< "$BODY" | grep -o '[0-9]*' | head -1)
    [ -n "$id" ] || fail "the new user is not in /api/users"
    assert_dont_see "password"
    assert_dont_see '$2y$'
    get "/api/users/$id"
    assert_status 200
    assert_see '"name":"Hidden","email":"hidden@example.com","created_at":'
    assert_dont_see 'password'
    assert_dont_see '$2y$'
    get "/users/$id"
    local json
    json=$(grep -o '<pre>.*</pre>' <<< "$BODY")         # @json($user)
    assert_contains "$json" '"name":"Hidden","email":"hidden@example.com","created_at":'
    [[ $json != *password* ]] || fail "@json wrote the password: $json"
    assert_dont_see '$2y$'
    grep -aqF '$2y$04$' "$(db_file)" || fail "no bcrypt hash in the users table"
}

# ---- the throttle ----------------------------------------------------------------------------

test_the_sixth_failed_login_in_a_minute_is_throttled_across_workers() {
    local i seconds key
    serve_also 8086 WORKERS=2
    for i in 1 2 3; do
        log_in 'margaret@example.com' "wrong $i"
        redirected_to /login
    done
    for i in 4 5; do
        rm -f "$JAR"
        BASE=http://127.0.0.1:8086 log_in 'Margaret@Example.com' "wrong $i"   # one key, any case
    done
    stop_also
    log_in 'margaret@example.com' 'password'                 # the right one, too late
    redirected_to /login
    get /login
    grep -qE '<p>Too many login attempts\. Please try again in [0-9]+ seconds\.</p>' <<< "$BODY" ||
        fail "not throttled: $(grep -o '<p>[^<]*</p>' <<< "$BODY")"
    seconds=$(grep -oE 'try again in [0-9]+' <<< "$BODY" | grep -oE '[0-9]+')
    [ "$seconds" -ge 1 ] && [ "$seconds" -le 60 ] || fail "try again in $seconds seconds"
    get /dashboard
    redirected_to /login
    key=$(printf '%s' 'margaret@example.com|127.0.0.1' | sha1sum | cut -d' ' -f1)
    [ -f "storage/framework/cache/$key" ] || fail "no cache entry named sha1(email|ip)"
    log_in 'edsger@example.com' 'password'                   # another key is not limited
    redirected_to /dashboard
}

test_a_successful_login_clears_the_failed_attempts() {
    local i key
    key=$(printf '%s' 'kathleen@example.com|127.0.0.1' | sha1sum | cut -d' ' -f1)
    for i in 1 2 3 4; do
        log_in 'kathleen@example.com' "wrong $i"
    done
    [ -f "storage/framework/cache/$key" ] || fail "no attempts counted"
    log_in 'kathleen@example.com' 'password'
    redirected_to /dashboard
    [ ! -e "storage/framework/cache/$key" ] || fail "the attempts were not cleared"
}
