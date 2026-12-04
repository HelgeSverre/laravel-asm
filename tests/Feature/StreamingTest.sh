# tests/Feature/StreamingTest.sh: bodies larger than the 1 MiB output buffer stream in chunks.
#
# One instance on port 8085, one worker, with 1,500 more users, each bulked up so that
# /api/users (about 1.1 MB) and /users (about 1.8 MB) outgrow the buffer: a name of control
# characters is \u0001 six times over in JSON, and an email of quotes is &quot; in HTML.

STREAM=http://127.0.0.1:8085
BIG_DIR=""

big_instance() { # started once, for every test in this file that needs it
    [ -n "$BIG_DIR" ] && return 0
    local name email cfg
    BIG_DIR=$(mktemp -d -p /dev/shm 2>/dev/null || mktemp -d)   # SQLite syncs every insert
    mkdir -p "$BIG_DIR/storage/database" "$BIG_DIR/storage/framework/sessions" "$BIG_DIR/storage/logs"
    cfg=$BIG_DIR/bulk.curl
    pushd "$BIG_DIR" > /dev/null || return
    "$BIN" migrate:fresh --seed > /dev/null 2>&1
    serve_also 8085 WORKERS=1
    BIG_PIDS="${BIG_PIDS:-} $OTHER"
    popd > /dev/null || return
    name="a$(printf '%%01%.0s' $(seq 62))a"                # required trims control characters
    email="$(printf '%%22%.0s' $(seq 118))"             # and a number: emails are unique
    for i in $(seq 1500); do
        [ "$i" = 1 ] || echo next
        printf 'url = "%s/api/users"\ndata = "name=%s&email=%s%04d@x.io"\noutput = /dev/null\n' "$STREAM" "$name" "$email" "$i"
    done > "$cfg"
    curl -s -K "$cfg"
}

dechunk() { # dechunk RAW OUT: rebuild a chunked body into OUT; 1 on any framing error
    local raw=$1 out=$2 off=0 total line size
    total=$(stat -c %s "$raw")
    : > "$out"
    while [ "$off" -lt "$total" ]; do
        line=$(tail -c +$((off + 1)) "$raw" | head -c 16 | head -n 1)
        [[ $line =~ ^([0-9a-f]+)$'\r'$ ]] || return 1
        size=$((16#${BASH_REMATCH[1]}))
        off=$((off + ${#line} + 1))
        if [ "$size" = 0 ]; then
            [ "$(tail -c +$((off + 1)) "$raw" | od -An -tx1 | tr -d ' \n')" = 0d0a ]
            return
        fi
        tail -c +$((off + 1)) "$raw" | head -c "$size" >> "$out"
        off=$((off + size))
        [ "$(tail -c +$((off + 1)) "$raw" | head -c 2 | od -An -tx1 | tr -d ' \n')" = 0d0a ] || return 1
        off=$((off + 2))
    done
    return 1                                            # it never ended
}

json_users() { grep -o '"id":' "$1" | wc -l; }          # the emails are all quotes, never "id":

test_a_json_body_past_the_buffer_streams_in_chunks() {
    big_instance
    local raw=$WORK/s.raw body=$WORK/s.json rebuilt=$WORK/s.rebuilt head
    curl -s --raw -D "$WORK/s.head" -o "$raw" "$STREAM/api/users"
    curl -s -o "$body" "$STREAM/api/users"
    head=$(tr -d '\r' < "$WORK/s.head")
    assert_contains "$head" "HTTP/1.1 200 OK"
    assert_contains "$head" "Transfer-Encoding: chunked"
    ! grep -qi '^content-length' <<< "$head" || fail "a streamed response has a Content-Length"
    dechunk "$raw" "$rebuilt" || fail "the chunk framing is broken"
    cmp -s "$rebuilt" "$body" || fail "the chunks do not add up to the body"
    [ "$(stat -c %s "$body")" -gt 1048576 ] || fail "the body is only $(stat -c %s "$body") bytes"
    [ "$(tail -c 1 "$body")" = "]" ] || fail "the JSON is cut off"
    assert_equals 1510 "$(json_users "$body")"
}

test_an_html_page_past_the_buffer_streams_with_its_session_cookie() {
    big_instance
    local page=$WORK/s.html head
    curl -s -D "$WORK/s.head" -o "$page" "$STREAM/users"
    head=$(tr -d '\r' < "$WORK/s.head")
    assert_contains "$head" "Transfer-Encoding: chunked"
    assert_contains "$head" "Set-Cookie: laravel_asm_session="
    [ "$(stat -c %s "$page")" -gt 1048576 ] || fail "the page is only $(stat -c %s "$page") bytes"
    assert_contains "$(tail -c 400 "$page")" "1510 users"
    assert_contains "$(tail -c 20 "$page")" "</html>"
}

test_the_connection_is_reused_after_a_streamed_response() {
    big_instance
    local out
    out=$(curl -s -o /dev/null -o /dev/null -w '%{http_code} %{num_connects}\n' "$STREAM/api/users" "$STREAM/api/users/1")
    assert_equals $'200 1\n200 0' "$out"
}

test_http_1_0_gets_the_whole_body_without_chunks_and_a_close() {
    big_instance
    local body=$WORK/s10.json head
    curl -s --http1.0 -D "$WORK/s.head" -o "$body" "$STREAM/api/users"
    head=$(tr -d '\r' < "$WORK/s.head")
    assert_contains "$head" "Connection: close"
    ! grep -qi '^transfer-encoding' <<< "$head" || fail "HTTP/1.0 has no chunked encoding"
    ! grep -qi '^content-length' <<< "$head" || fail "the length is not known up front"
    [ "$(tail -c 1 "$body")" = "]" ] || fail "the JSON is cut off"
    assert_equals 1510 "$(json_users "$body")"
}

test_head_of_a_streamed_page_sends_the_headers_only() {
    big_instance
    local out
    out=$(printf 'HEAD /api/users HTTP/1.1\r\nHost: x\r\n\r\nGET /up HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' |
        timeout 5 bash -c "exec 3<>/dev/tcp/127.0.0.1/8085; cat >&3; cat <&3" | tr -d '\r')
    assert_contains "$(head -1 <<< "$out")" "HTTP/1.1 200 OK"
    assert_contains "$out" "Transfer-Encoding: chunked"
    # the next thing on the wire after HEAD's blank line is the /up response, not a body
    assert_equals "HTTP/1.1 200 OK" "$(sed -n '/^$/{n;p;q;}' <<< "$out")"
}

test_a_slow_reader_of_a_stream_stalls_neither_the_worker_nor_its_bytes() {
    big_instance
    local body=$WORK/slow.json reader t0 code ms
    curl -s --limit-rate 400k -o "$body" "$STREAM/api/users" &
    reader=$!
    sleep 0.3
    t0=$(date +%s%N)
    code=$(curl -s -m 2 -o /dev/null -w '%{http_code}' "$STREAM/up")   # the only worker
    ms=$((($(date +%s%N) - t0) / 1000000))
    wait "$reader"
    assert_equals 200 "$code"
    [ "$ms" -lt 1000 ] || fail "the other client waited ${ms} ms"
    [ "$(tail -c 1 "$body")" = "]" ] || fail "the slow reader's JSON is cut off"
    assert_equals 1510 "$(json_users "$body")"
}

test_an_abort_after_the_first_chunk_cuts_the_body_off() {
    big_instance
    local raw=$WORK/abort.raw code head after
    pushd "$BIG_DIR" > /dev/null || return
    serve_also 8086 WORKERS=1 STREAM_TEST_ABORT=1       # a 500 right after the first chunk
    popd > /dev/null || return
    curl -s --raw -D "$WORK/s.head" -o "$raw" "http://127.0.0.1:8086/api/users"
    code=$?
    after=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:8086/api/users/1")
    stop_also
    head=$(tr -d '\r' < "$WORK/s.head")
    assert_contains "$head" "HTTP/1.1 200 OK"            # already sent: it cannot become a 500
    assert_contains "$head" "Transfer-Encoding: chunked"
    [ "$code" != 0 ] || fail "curl took a cut-off body for a complete one"
    [ "$(tail -c 5 "$raw" | od -An -tx1 | tr -d ' \n')" != 300d0a0d0a ] || fail "the body ended with the last chunk"
    assert_equals 200 "$after"                          # and the worker lives on
}

test_small_responses_keep_their_content_length() {
    get /api/users/1
    assert_status 200
    assert_header "Content-Length:"
    ! grep -qi '^transfer-encoding' <<< "$HEADERS" || fail "a small response was chunked"
}
