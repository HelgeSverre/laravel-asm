# tests/Feature/ApiTest.sh: Eloquent over fixed-width records, as JSON

test_it_lists_the_seeded_users() {
    get /api/users
    assert_status 200
    assert_header "Content-Type: application/json"
    assert_see '"name":"Test User"'
    assert_see '"email":"kathleen@example.com"'
}

test_it_shows_one_user_like_laravel_serializes_it() {
    get /api/users/2
    assert_status 200
    assert_see '{"id":2,"name":"Kathleen Booth","email":"kathleen@example.com","created_at":"'
    assert_see '.000000Z","updated_at":"'
}

test_missing_users_are_404_json() {
    get /api/users/9999
    assert_status 404
    assert_see '"message":"Not Found"'
    assert_see '"exception":"udf #404 at model_find_or_fail'
}

test_non_numeric_ids_are_404() {
    get /api/users/abc
    assert_status 404
}

test_it_creates_a_user_from_json() {
    post /api/users -H "Content-Type: application/json" -d '{"name":"Sophie W","email":"sophie@example.com"}'
    assert_status 201
    assert_see '"name":"Sophie W"'
    local id
    id=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    get "/api/users/$id"
    assert_status 200
    assert_see '"email":"sophie@example.com"'
}

test_it_creates_a_user_from_a_form_body() {
    post /api/users -d 'name=Steve+F&email=steve%40example.com'
    assert_status 201
    assert_see '"name":"Steve F"'
    assert_see '"email":"steve@example.com"'
}

test_validation_failures_are_422_with_errors() {
    post /api/users -H "Content-Type: application/json" -d '{"email":"nobody@example.com"}'
    assert_status 422
    assert_see '"message":"The name field is required."'
    assert_see '"errors":{"name":["The name field is required."]}'
    assert_see 'SP Alignment fault'
}

test_emails_are_validated() {
    post /api/users -d 'name=X&email=not-an-email'
    assert_status 422
    assert_see 'The email field must be a valid email address.'
}

test_deleting_is_soft_and_then_404() {
    post /api/users -d 'name=Temp&email=temp@example.com'
    local id
    id=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    request DELETE "/api/users/$id"
    assert_status 204
    get "/api/users/$id"
    assert_status 404
}

test_a_worker_never_reads_a_table_that_migrate_fresh_dropped() {
    # find() keeps the table open between requests; migrate:fresh replaces the file underneath it
    local dir
    dir=$(mktemp -d)
    mkdir -p "$dir/storage/database" "$dir/storage/framework/sessions" "$dir/storage/logs"
    pushd "$dir" > /dev/null || return
    "$BIN" migrate:fresh --seed > /dev/null 2>&1
    serve_also 8084 WORKERS=1
    user_status() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:8084/api/users/$1"; }
    [ "$(user_status 1)" = 200 ] || fail "seeded user 1 was not found"
    "$BIN" migrate:fresh > /dev/null 2>&1
    [ "$(user_status 1)" = 404 ] || fail "user 1 was still served after migrate:fresh"
    "$BIN" migrate:fresh --seed > /dev/null 2>&1
    [ "$(user_status 1)" = 200 ] || fail "user 1 was not found after reseeding"
    stop_also
    popd > /dev/null || return
}
