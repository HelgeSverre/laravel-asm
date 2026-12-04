# tests/Feature/HttpTest.sh: the server, the router and the kernel

test_the_health_route_is_up() {
    get /up
    assert_status 200
    assert_see "Application up"
}

test_global_middleware_runs() {
    get /
    assert_header "X-Powered-By: AArch64"
}

test_unknown_routes_abort_with_udf_404() {
    get /this-does-not-exist
    assert_status 404
    assert_see "Not Found"
    assert_see "udf #404"
    assert_see "Data Abort"
}

test_wrong_method_is_405() {
    post /up
    assert_status 405
    assert_see "udf #405"
}

test_api_errors_are_json() {
    get /api/nothing-here
    assert_status 404
    assert_header "Content-Type: application/json"
    assert_see '"message":"Not Found"'
}

test_accept_json_errors_are_json() {
    get /nothing-here -H "Accept: application/json"
    assert_header "Content-Type: application/json"
}

test_head_requests_have_no_body() {
    local out
    out=$(printf 'HEAD /up HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' |
        timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT; cat >&3; cat <&3" | tr -d '\r')
    assert_contains "$out" "HTTP/1.1 200 OK"
    assert_contains "$out" "Content-Length: 102"
    ! grep -q "Application up" <<< "$out" || fail "HEAD response had a body"
}

test_keep_alive_reuses_one_connection() {
    local out
    out=$(curl -s -w '%{num_connects}' -o /dev/null "$BASE/up" -o /dev/null "$BASE/up" -o /dev/null "$BASE/up")
    assert_equals "100" "$out"
}

test_http_1_0_closes_the_connection() {
    get /up --http1.0
    assert_status 200
    assert_header "Connection: close"
}

test_pipelined_requests_are_answered_in_order() {
    local out
    out=$(printf 'GET /up HTTP/1.1\r\nHost: x\r\n\r\nGET /nope HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' |
        timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT; cat >&3; cat <&3" | grep -c '^HTTP/1.1')
    assert_equals "2" "$out"
}

test_malformed_requests_are_400() {
    local out
    out=$(printf 'NONSENSE\r\n\r\n' | timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT; cat >&3; cat <&3" | head -1 | tr -d '\r')
    assert_equals "HTTP/1.1 400 Bad Request" "$out"
}

test_trailing_slashes_are_ignored() {
    get /up/
    assert_status 200
}

test_one_worker_serves_other_connections_while_one_sits_idle() {
    serve_also 8082 WORKERS=1
    exec 7<>/dev/tcp/127.0.0.1/8082                     # a keep-alive connection that just sits there
    printf 'GET /up HTTP/1.1\r\nHost: x\r\n\r\n' >&7
    local start end code
    start=$(date +%s%N)
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8082/up)
    end=$(date +%s%N)
    exec 7>&-
    stop_also
    assert_equals 200 "$code"
    [ $(( (end - start) / 1000000 )) -lt 500 ] || fail "the second connection waited for the first"
}

test_a_client_that_stops_reading_neither_stalls_the_worker_nor_loses_bytes() {
    local db cfg=$WORK/bulk.curl out=$WORK/slow.out i
    db=$(db_file)
    cp "$db" "$WORK/before-slow"
    for i in $(seq 400); do
        [ "$i" = 1 ] || echo next
        printf 'url = "%s/api/users"\ndata = "name=%s&email=%s%d@x.io"\noutput = /dev/null\n' "$BASE" \
            "$(printf '%%26%.0s' $(seq 64))" "$(printf '%%26%.0s' $(seq 100))" "$i"
    done > "$cfg"
    curl -s -K "$cfg"
    serve_also 8083 WORKERS=1
    exec 7<>/dev/tcp/127.0.0.1/8083                     # ask for ~500 KB, then don't read
    printf 'GET /users HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' >&7
    sleep 0.3
    local start end code length body
    start=$(date +%s%N)
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8083/up)
    end=$(date +%s%N)
    timeout 5 cat <&7 > "$out"                          # now read all of it
    exec 7<&-
    stop_also
    cp "$WORK/before-slow" "$db"                        # and the 400 users are gone again
    assert_equals 200 "$code"
    [ $(( (end - start) / 1000000 )) -lt 500 ] || fail "the worker waited on the slow reader"
    length=$(tr -d '\r' < "$out" | sed -n 's/^Content-Length: //p' | head -1)
    body=$(( $(wc -c < "$out") - $(sed -n $'1,/^\r$/p' "$out" | wc -c) ))   # minus the head, blank line included
    [ "${length:-0}" -gt 400000 ] || fail "the page was only ${length:-0} bytes"
    assert_equals "$length" "$body"
    tail -c 8 "$out" | grep -q '</html>' || fail "the body did not end with </html>"
}
