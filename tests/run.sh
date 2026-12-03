#!/usr/bin/env bash
# tests/run.sh: the feature test runner (./armtisan test runs it in the dev container).
#
# Boots the real binary against a scratch storage directory, then runs every test_* function
# in tests/Feature/*.sh. Assertions read real HTTP responses; nothing is mocked.
set -uo pipefail

APP=$(cd "$(dirname "$0")/.." && pwd)
BIN=$APP/build/armtisan
PORT=${TEST_PORT:-8077}
BASE=http://127.0.0.1:$PORT
FILTER=${1:-}

WORK=$(mktemp -d)
mkdir -p "$WORK/storage/database" "$WORK/storage/framework/sessions" "$WORK/storage/logs"
cat > "$WORK/.env" <<ENV
APP_NAME=laravel-asm
APP_ENV=testing
APP_DEBUG=true
BCRYPT_ROUNDS=4
PORT=$PORT
WORKERS=4
ENV
[ -n "${DB_CONNECTION:-}" ] && echo "DB_CONNECTION=$DB_CONNECTION" >> "$WORK/.env"   # DB_CONNECTION=sqlite ./armtisan test
DRIVER=${DB_CONNECTION:-files}
cd "$WORK"
printf '\n  Database: \e[1m%s\e[0m\n' "$DRIVER"

artisan() { "$BIN" "$@"; }

artisan migrate:fresh --seed >/dev/null 2>&1 || true
artisan serve >"$WORK/serve.log" 2>&1 &
SERVER=$!
trap 'kill $SERVER ${BIG_PIDS:-} 2>/dev/null; wait $SERVER 2>/dev/null' EXIT   # BIG_PIDS: StreamingTest's instances
for _ in $(seq 50); do
    curl -s -o /dev/null "$BASE/up" && break
    sleep 0.05
done

# ---- the HTTP client -------------------------------------------------------------------------
JAR=$WORK/cookies
HEADERS_FILE=$WORK/headers
STATUS=""
BODY=""
HEADERS=""

request() { # request METHOD PATH [curl args...]
    local method=$1 path=$2
    shift 2
    BODY=$(curl -s -X "$method" -D "$HEADERS_FILE" -b "$JAR" -c "$JAR" "$@" "$BASE$path")
    HEADERS=$(tr -d '\r' < "$HEADERS_FILE")
    STATUS=$(grep '^HTTP/' <<< "$HEADERS" | tail -1 | cut -d' ' -f2)   # past any 100 Continue
}
get() { request GET "$@"; }
post() { request POST "$@"; }
csrf_token() { grep -o 'name="_token" value="[0-9a-f]*"' <<< "$BODY" | head -1 | sed 's/.*value="//; s/"//'; }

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
db_file() { # the file the current driver keeps the users in
    if [ "$DRIVER" = sqlite ]; then echo storage/database/database.sqlite; else echo storage/database/users.db; fi
}

# ---- assertions -------------------------------------------------------------------------------
FAILED=0
PASSED=0
SKIPPED=0
CURRENT_FAILED=0
CURRENT_SKIPPED=""

fail() {
    CURRENT_FAILED=1
    printf '      \e[31m%s\e[0m\n' "$1"
}
assert_status() { [ "$STATUS" = "$1" ] || fail "expected status $1, got $STATUS"; }
assert_see() { grep -qF -- "$1" <<< "$BODY" || fail "did not see: $1"; }
assert_dont_see() { ! grep -qF -- "$1" <<< "$BODY" || fail "saw: $1"; }
assert_header() { grep -qiF -- "$1" <<< "$HEADERS" || fail "missing header: $1"; }
assert_body_is() { [ "$BODY" = "$1" ] || fail "body was: ${BODY:0:200}"; }
assert_equals() { [ "$1" = "$2" ] || fail "expected [$1], got [$2]"; }
assert_contains() { grep -qF -- "$2" <<< "$1" || fail "[$2] not in: ${1:0:300}"; }
skip() { CURRENT_SKIPPED=$1; }   # skip "reason"; return: the test does not apply to this driver

# ---- run --------------------------------------------------------------------------------------
for file in "$APP"/tests/Feature/*.sh; do
    # shellcheck source=/dev/null
    source "$file"
    suite=$(basename "$file" .sh)
    printf '\n  \e[1m%s\e[0m\n' "$suite"
    for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
        if [ -n "$FILTER" ] && [[ $t != *$FILTER* ]]; then unset -f "$t"; continue; fi
        CURRENT_FAILED=0
        CURRENT_SKIPPED=""
        rm -f "$JAR"
        "$t"
        name=${t#test_}
        if [ -n "$CURRENT_SKIPPED" ] && [ $CURRENT_FAILED = 0 ]; then
            SKIPPED=$((SKIPPED + 1))
            printf '  \e[33m-\e[0m %s \e[90m(skipped: %s)\e[0m\n' "${name//_/ }" "$CURRENT_SKIPPED"
        elif [ $CURRENT_FAILED = 0 ]; then
            PASSED=$((PASSED + 1))
            printf '  \e[32m✓\e[0m %s\n' "${name//_/ }"
        else
            FAILED=$((FAILED + 1))
            printf '  \e[31m⨯\e[0m %s\n' "${name//_/ }"
        fi
        unset -f "$t"
    done
done

printf '\n  Tests:    '
[ $FAILED -gt 0 ] && printf '\e[31m%d failed\e[0m, ' "$FAILED"
printf '\e[32m%d passed\e[0m' "$PASSED"
[ $SKIPPED -gt 0 ] && printf ', \e[33m%d skipped\e[0m' "$SKIPPED"
printf '\n\n'
if [ $FAILED -gt 0 ]; then
    printf '  serve.log:\n'
    tail -20 "$WORK/serve.log"
    exit 1
fi
