#!/usr/bin/env bash
# verify.sh URL KIND DIR: one GET, then check the status and the body before any load is applied.
# Runs in the laravel-bench-tools container (curl, jq). Prints "PASS" or "FAIL: <reason>" and keeps
# the response as DIR/verify-headers.txt (request line, status, headers) and DIR/verify-body.
#
#   up    200, body contains "Application up" (all three /up pages say it)
#   user  200, application/json, the seeded user 1: id 1, "Test User", test@example.com,
#         created_at and updated_at present, password and remember_token absent
set -uo pipefail
url=$1 kind=$2 dir=$3
headers=$dir/verify-headers.txt body=$dir/verify-body
error=$(mktemp)

code=$(curl -sS -m 10 -D "$headers.tmp" -o "$body" -w '%{http_code}' "$url" 2> "$error")
{
    echo "GET $url"
    cat "$error" "$headers.tmp" 2>/dev/null | tr -d '\r'
} > "$headers"
rm -f "$headers.tmp"
touch "$body"

fail() { echo "FAIL: $*"; exit 0; }

[ -s "$error" ] && fail "curl: $(head -1 "$error")"
[ "$code" = 200 ] || fail "HTTP $code, expected 200"

case $kind in
    up)
        grep -q 'Application up' "$body" || fail "body does not contain 'Application up'"
        ;;
    user)
        grep -i -q '^content-type: *application/json' "$headers" || fail "Content-Type is not application/json"
        jq -e '
            .id == 1 and .name == "Test User" and .email == "test@example.com"
            and has("created_at") and has("updated_at")
            and (has("password") | not) and (has("remember_token") | not)
        ' "$body" > /dev/null 2>&1 || fail "body is not seeded user 1 as JSON"
        ;;
    *)
        fail "unknown check '$kind'"
        ;;
esac
echo PASS
