# tests/Feature/SecurityTest.sh: regressions from the adversarial pass

serve_also() { # serve_also PORT [VAR=value...]: a second instance on PORT, its pid in OTHER
    local port=$1
    shift
    env "$@" PORT="$port" "$BIN" serve >/dev/null 2>&1 &
    OTHER=$!
    for _ in $(seq 50); do
        curl -s -o /dev/null "http://127.0.0.1:$port/up" && return 0
        sleep 0.05
    done
    fail "the instance on port $port did not boot"
}
stop_also() { kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null; }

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
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nHost: x\r\nReferer: /back\nSet-Cookie: injected=1\r\nConnection: close\r\n\r\n')"
}

test_a_bare_cr_in_a_header_is_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nHost: x\r\nX: a\rZConnection: close\r\n\r\n')"
}

test_folded_header_lines_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nHost: x\r\nX: a\r\n b\r\nConnection: close\r\n\r\n')"
}

test_duplicate_content_lengths_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'POST /api/users HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nContent-Length: 30\r\nConnection: close\r\n\r\nname')"
}

test_unknown_http_versions_are_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up XXXX/9.1\r\nHost: x\r\nConnection: close\r\n\r\n')"
}

test_whitespace_in_a_header_name_is_400() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nHost: x\r\nContent-Length : 0\r\nConnection: close\r\n\r\n')"
}

test_more_than_32_headers_is_431() {
    local headers="" i
    for i in $(seq 33); do headers+="X-H$i: $i\r\n"; done
    assert_equals "HTTP/1.1 431 Request Header Fields Too Large" "$(raw "GET /up HTTP/1.1\r\nHost: x\r\n${headers}Connection: close\r\n\r\n")"
}

test_a_close_token_anywhere_closes_the_connection() {
    local start end line
    start=$(date +%s%N)
    line=$(raw 'GET /up HTTP/1.1\r\nHost: x\r\nConnection: keep-alive, close\r\n\r\n')
    end=$(date +%s%N)
    assert_equals "HTTP/1.1 200 OK" "$line"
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

# The two forged-record tests patch users.db at a record's byte offset: they are about the flat-file
# driver's fixed-width layout, which a SQLite database does not have. SqliteTest checks what the
# SQLite file has to survive instead.
test_a_record_forged_inside_a_field_is_unreachable() {
    [ "$DRIVER" = sqlite ] && { skip "patches users.db, a flat-file table"; return; }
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
    [ "$DRIVER" = sqlite ] && { skip "patches users.db, a flat-file table"; return; }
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

test_http_1_1_needs_exactly_one_host() {
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nConnection: close\r\n\r\n')"
    assert_equals "HTTP/1.1 400 Bad Request" "$(raw 'GET /up HTTP/1.1\r\nHost: a\r\nHost: b\r\nConnection: close\r\n\r\n')"
    assert_equals "HTTP/1.1 200 OK" "$(raw 'GET /up HTTP/1.0\r\n\r\n')"
}

test_a_405_says_which_methods_the_path_allows() {
    request PUT /users/1
    assert_status 405
    assert_header "Allow: GET, HEAD, DELETE"
}

test_a_204_carries_no_content_headers() {
    post /api/users -d 'name=Gone&email=gone@example.com'
    local id
    id=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    request DELETE "/api/users/$id"
    assert_status 204
    if grep -qi '^content-length' <<< "$HEADERS"; then fail "a 204 carried Content-Length"; fi
    if grep -qi '^content-type' <<< "$HEADERS"; then fail "a 204 carried Content-Type"; fi
}

test_expect_100_continue_is_answered() {
    local start end
    start=$(date +%s%N)
    post /api/users -H 'Expect: 100-continue' -d 'name=Patient&email=patient@example.com'
    end=$(date +%s%N)
    assert_status 201
    [ $(( (end - start) / 1000000 )) -lt 800 ] || fail "curl sat out its 1 s Expect timeout"
}

test_a_request_that_trickles_in_gets_408() {
    serve_also 8079 REQUEST_TIMEOUT=1
    local line
    line=$(timeout 8 bash -c '
        exec 3<>/dev/tcp/127.0.0.1/8079
        printf "GET /up HTTP/1.1\r\nHost: x\r\n" >&3
        for i in 1 2; do sleep 0.7; printf "X-Drip-%s: 1\r\n" "$i" >&3; done
        head -1 <&3' | tr -d '\r')
    stop_also
    assert_equals "HTTP/1.1 408 Request Timeout" "$line"
}

test_sigterm_reaches_only_the_servers_own_workers() {
    local out
    out=$(setsid bash -c '
        PORT=8078 "$0" serve >/dev/null 2>&1 &
        pid=$!
        for _ in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8078/up && break; sleep 0.05; done
        kill -TERM "$pid"
        wait "$pid"
        echo "the launcher survived"' "$BIN")
    assert_equals "the launcher survived" "$out"
    sleep 0.2
    if curl -s -o /dev/null --max-time 1 http://127.0.0.1:8078/up; then fail "a worker still answers after SIGTERM"; fi
}

test_production_error_pages_show_only_the_status() {
    serve_also 8080 APP_DEBUG=false
    BODY=$(curl -s http://127.0.0.1:8080/missing)
    stop_also
    assert_see "Not Found"
    assert_dont_see "udf #"
    assert_dont_see 'class="exc"'
}

test_the_welcome_page_counts_without_loading_the_table() {
    # Deleted flat-file records pad users.db past the arena. SqliteTest counts a table too big for
    # the arena instead.
    [ "$DRIVER" = sqlite ] && { skip "pads users.db, a flat-file table"; return; }
    local db=storage/database/users.db size before
    size=$(stat -c %s "$db")
    get /
    before=$(grep -o '<dd class="mono">[0-9]*</dd>' <<< "$BODY" | head -1)
    truncate -s 6M "$db"                                # deleted rows past the 4 MiB arena
    get /
    truncate -s "$size" "$db"
    assert_status 200
    assert_see "$before"
}

db_file() { # the file the current driver keeps the users in
    if [ "$DRIVER" = sqlite ]; then echo storage/database/database.sqlite; else echo storage/database/users.db; fi
}

test_a_body_larger_than_the_output_buffer_is_507() {
    local db cfg=$WORK/bulk.curl name email
    db=$(db_file)
    cp "$db" "$WORK/before-bulk"
    name=$(printf '%%26%.0s' $(seq 64))                 # every & escapes to five bytes
    email="$(printf '%%26%.0s' $(seq 120))@x.io"
    for i in $(seq 1000); do
        [ "$i" = 1 ] || echo next
        printf 'url = "%s/api/users"\ndata = "name=%s&email=%s"\noutput = /dev/null\n' "$BASE" "$name" "$email"
    done > "$cfg"
    curl -s -K "$cfg"
    get /users
    cp "$WORK/before-bulk" "$db"                        # and the thousand users are gone again
    assert_status 507
    assert_see "Insufficient Storage"
    get /users
    assert_status 200
}

test_the_session_lottery_sweeps_expired_files() {
    local dir=storage/framework/sessions
    local old=0123456789abcdef0123456789abcdef keep=fedcba9876543210fedcba9876543210
    head -c 2112 /dev/zero > "$dir/$old"
    touch -d '2020-01-01 00:00:00' "$dir/$old"
    head -c 2112 /dev/zero > "$dir/$keep"
    printf x > "$dir/not-a-session"
    touch -d '2020-01-01 00:00:00' "$dir/not-a-session"
    serve_also 8081 SESSION_LOTTERY=100
    curl -s -o /dev/null http://127.0.0.1:8081/
    stop_also
    if [ -e "$dir/$old" ]; then fail "the expired session survived"; fi
    [ -e "$dir/$keep" ] || fail "a live session was swept"
    [ -e "$dir/not-a-session" ] || fail "a file the driver did not name was swept"
    rm -f "$dir/$keep" "$dir/not-a-session"
}

test_an_expired_session_is_not_resumed() {
    get /
    local first second
    first=$(grep -o 'laravel_asm_session=[0-9a-f]*' <<< "$HEADERS" | head -1 | cut -d= -f2)
    touch -d '2020-01-01 00:00:00' "storage/framework/sessions/$first"
    get /
    second=$(grep -o 'laravel_asm_session=[0-9a-f]*' <<< "$HEADERS" | head -1 | cut -d= -f2)
    [ -n "$first" ] && [ "$first" != "$second" ] || fail "an expired session was resumed"
}
