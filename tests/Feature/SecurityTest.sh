# tests/Feature/SecurityTest.sh: regressions from the adversarial pass

raw() { # raw 'bytes with \r\n escapes': send them, print the status line
    printf "$1" | timeout 6 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT; cat >&3; cat <&3" | head -1 | tr -d '\r'
}

test_ids_that_overflow_the_record_offset_are_404() {
    request DELETE /api/users/411757680216731074
    assert_status 404
    get /api/users/4294967297
    assert_status 404
    get /api/users/1
    assert_status 200
}

test_a_bare_lf_in_a_header_is_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nReferer: /back\nSet-Cookie: injected=1\r\nConnection: close\r\n\r\n')"
}

test_a_bare_cr_in_a_header_is_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nX: a\rZConnection: close\r\n\r\n')"
}

test_folded_header_lines_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nX: a\r\n b\r\nConnection: close\r\n\r\n')"
}

test_duplicate_content_lengths_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'POST /api/users HTTP/1.1\r\nContent-Length: 4\r\nContent-Length: 30\r\nConnection: close\r\n\r\nname')"
}

test_unknown_http_versions_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up XXXX/9.1\r\nConnection: close\r\n\r\n')"
}

test_whitespace_in_a_header_name_is_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nContent-Length : 0\r\nConnection: close\r\n\r\n')"
}

test_more_than_32_headers_is_431() {
    local headers="" i
    for i in $(seq 33); do headers+="X-H$i: $i\r\n"; done
    assert_equals "HTTP/1.1 431 Request Header Fields Too Large" "$(raw "GET /up HTTP/1.1\r\n${headers}Connection: close\r\n\r\n")"
}

test_a_close_token_anywhere_closes_the_connection() {
    local start end
    start=$(date +%s%N)
    raw 'GET /up HTTP/1.1\r\nConnection: keep-alive, close\r\n\r\n' > /dev/null
    end=$(date +%s%N)
    [ $(( (end - start) / 1000000 )) -lt 2000 ] || fail "the connection stayed open"
}

test_a_referer_with_control_characters_never_reaches_location() {
    get /users/create
    local token
    token=$(csrf_token)
    post /users -H "Referer: http://127.0.0.1:$PORT/users/create" -d "_token=$token&name=&email=x"
    assert_status 302
    assert_header "Location: http://127.0.0.1:$PORT/users/create"
}

patch_db() { # patch_db OFFSET 'printf bytes': overwrite users.db in place
    printf "$2" | dd of=storage/database/users.db bs=1 seek="$1" conv=notrunc status=none
}

test_a_record_forged_inside_a_field_is_unreachable() {
    post /api/users -d 'name=Victim&email=victim@example.com'
    local r id offset
    r=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    post /api/users -d 'name=Filler&email=filler@example.com'
    offset=$(( (r - 1) * 224 + 32 ))                    # User r's name field...
    patch_db "$offset" '\001\000\000\000\000\000\000\000'   # ...now starts with flags = 1
    id=$(( ( (offset / 32) * 411757680216731063 & ((1 << 59) - 1) ) + 1 ))   # (id - 1) * 224 wraps there
    get "/api/users/$id"
    assert_status 404
    request DELETE "/api/users/$id"
    assert_status 404
}

test_a_slot_holding_another_id_is_not_found() {
    post /api/users -d 'name=Moved&email=moved@example.com'
    local r
    r=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    patch_db $(( (r - 1) * 224 + 8 )) '\377\000\000\000\000\000\000\000'   # REC_id = 255
    get "/api/users/$r"
    assert_status 404
}

json_user() { post /api/users -H "Content-Type: application/json" -d "$1"; }

test_json_keys_inside_strings_and_nested_objects_do_not_count() {
    json_user '{"a":"\"","\"name":"evil","name":"good","email":"j1@example.com"}'
    assert_status 201
    assert_see '"name":"good"'
    json_user '{"user":{"name":"inner"},"name":"outer","email":"j2@example.com"}'
    assert_see '"name":"outer"'
}

test_the_last_duplicate_json_key_wins() {
    json_user '{"name":"first","name":"last","email":"j3@example.com"}'
    assert_see '"name":"last"'
}

test_json_escapes_are_decoded() {
    json_user '{"name":"René \"Q\"","email":"j4@example.com"}'
    assert_status 201
    assert_see '"name":"René \"Q\""'
}

test_json_null_is_missing() {
    json_user '{"name":null,"email":"j5@example.com"}'
    assert_status 422
    assert_see 'The name field is required.'
}

test_whitespace_only_is_missing() {
    post /api/users -d 'name=+++&email=j6@example.com'
    assert_status 422
    assert_see 'The name field is required.'
}

test_nul_bytes_are_not_strings() {
    post /api/users -d 'name=vis%00hidden&email=j7@example.com'
    assert_status 422
    assert_see 'The name field must be a string.'
    json_user '{"name":"a\u0000b","email":"j8@example.com"}'
    assert_status 422
}

test_malformed_emails_are_rejected() {
    local email
    for email in 'a%40%40b' 'a+b%40c' '%40b' 'a%40' 'a%40.b' 'a%40b.'; do
        post /api/users -d "name=E&email=$email"
        [ "$STATUS" = 422 ] || fail "accepted $email ($STATUS)"
    done
    post /api/users -d 'name=E&email=ok%40example.com'
    assert_status 201
}
