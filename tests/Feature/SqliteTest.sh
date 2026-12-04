# tests/Feature/SqliteTest.sh: the SQLite driver, refereed by the sqlite3 CLI
#
# Whichever driver the rest of the suite uses, every test here runs its own instance with
# DB_CONNECTION=sqlite against its own database file, and asks sqlite3 what it makes of the file.
# The bulk tests keep their database on /dev/shm: fsync is what makes a write cost milliseconds,
# and those tests are about the b-tree, not the disk.

SQ_PORT=8085
SQ_BASE=http://127.0.0.1:$SQ_PORT
SQ_DB=$WORK/database.sqlite
SQ_PID=""

sq_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$SQ_DB" "$BIN" "$@"; }
sq() { sqlite3 -cmd '.timeout 10000' "$SQ_DB" "$@"; }
sq_ok() { assert_equals ok "$(sq 'PRAGMA integrity_check;' 2>&1 | head -5)"; }
api() { local BASE=$SQ_BASE; request "$@"; }   # api GET /api/users: the SQLite instance
sq_id() { grep -o '"id":[0-9]*' <<< "$BODY" | head -1 | cut -d: -f2; }

sq_use() { # sq_use NAME [DIR]: point at a database file, with no file or journal there yet
    SQ_DB=${2:-$WORK}/$1.sqlite
    rm -f "$SQ_DB" "$SQ_DB-journal"
}

sq_fresh() { # sq_fresh NAME [DIR]: a migrated, seeded database
    sq_use "$@"
    sq_artisan migrate:fresh --seed >/dev/null 2>&1 || fail "migrate:fresh --seed failed"
}

sq_serve() { # SQ_WORKERS=1 sq_serve: one worker, so every request meets the same page cache
    DB_CONNECTION=sqlite DB_DATABASE="$SQ_DB" PORT=$SQ_PORT WORKERS=${SQ_WORKERS:-4} "$BIN" serve >/dev/null 2>&1 &
    SQ_PID=$!
    for _ in $(seq 50); do
        curl -s -o /dev/null "$SQ_BASE/up" && return 0
        sleep 0.05
    done
    fail "the SQLite instance did not boot"
}
sq_stop() { kill "$SQ_PID" 2>/dev/null; wait "$SQ_PID" 2>/dev/null; SQ_PID=""; }

shm_dir() { # a directory on tmpfs if the container has one
    if [ -w /dev/shm ]; then mkdir -p /dev/shm/laravel-asm-tests && echo /dev/shm/laravel-asm-tests; else echo "$WORK"; fi
}

# sq_curl_posts N STREAMS PREFIX: curl configs that create N users, one file per stream
sq_curl_posts() {
    local n=$1 streams=$2 prefix=$3 i pad
    pad=$(printf 'p%.0s' $(seq 50))
    rm -f "$WORK"/stream.*
    for i in $(seq "$n"); do
        printf 'url = "%s/api/users"\ndata = "name=%s-%06d-%s&email=%s%d@%s.example.com"\noutput = /dev/null\nwrite-out = "%%{http_code}\\n"\nnext\n' \
            "$SQ_BASE" "$prefix" "$i" "$pad" "$prefix" "$i" "$pad" >> "$WORK/stream.$((i % streams))"
    done
}

# sq_curl_deletes STREAMS ID...: curl configs that delete those users
sq_curl_deletes() {
    local streams=$1 i=0 id
    shift
    rm -f "$WORK"/stream.*
    for id in "$@"; do
        printf 'url = "%s/api/users/%d"\nrequest = "DELETE"\noutput = /dev/null\nwrite-out = "%%{http_code}\\n"\nnext\n' \
            "$SQ_BASE" "$id" >> "$WORK/stream.$((i % streams))"
        i=$((i + 1))
    done
}

sq_run_streams() { # every stream at once; their status codes, counted, in CODES
    local f pids=()
    for f in "$WORK"/stream.*; do
        sed -i '$d' "$f"                                # the last "next" opens an empty request
        curl -s -K "$f" > "$f.codes" &
        pids+=($!)
    done
    wait "${pids[@]}"
    CODES=$(cat "$WORK"/stream.*.codes | sort | uniq -c | awk '{print $2 "x" $1}' | tr '\n' ' ')
}

sq_depth() { # the depth of the users b-tree: the most slashes in a dbstat path
    sq "SELECT max(length(path) - length(replace(path, '/', ''))) FROM dbstat WHERE name = 'users';"
}

test_sqlite_create_find_all_delete() {
    sq_fresh crud
    sq_serve
    api POST /api/users -d 'name=Sophie Wilson&email=sophie@example.com'
    assert_status 201
    assert_see '"id":11,"name":"Sophie Wilson"'
    api GET /api/users/11
    assert_status 200
    assert_see '"email":"sophie@example.com"'
    api GET /api/users
    assert_see '"name":"Test User"'
    assert_see '"name":"Sophie Wilson"'
    api GET /users
    assert_see '<a href="/users/11">Sophie Wilson</a>'
    api GET /
    assert_see '<dd class="mono">11</dd>'
    api DELETE /api/users/11
    assert_status 204
    api GET /api/users/11
    assert_status 404
    api DELETE /api/users/11
    assert_status 404
    sq_stop
    assert_equals 10 "$(sq 'SELECT count(*) FROM users;')"
    assert_equals "" "$(sq 'SELECT name FROM users WHERE id = 11;')"
    sq_ok
}

test_sqlite_rows_from_sqlite3_reach_the_app() {
    sq_fresh cli
    sq "INSERT INTO users (name, email, password, created_at, updated_at) VALUES ('Sophie Wilson', 'sophie@example.com', '', '2026-01-02 03:04:05', '2026-01-02 03:04:06');"
    sq "INSERT INTO users (name, email, password) VALUES ('No Dates', 'nodates@example.com', '');"
    sq "INSERT INTO users (id, name, email, password, created_at, updated_at) VALUES (500, 'Far Away', 'far@example.com', '', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP);"
    sq_serve
    api GET /api/users/11
    assert_status 200
    assert_body_is '{"id":11,"name":"Sophie Wilson","email":"sophie@example.com","created_at":"2026-01-02T03:04:05.000000Z","updated_at":"2026-01-02T03:04:06.000000Z"}'
    api GET /api/users/12
    assert_see '"name":"No Dates","email":"nodates@example.com","created_at":null,"updated_at":null}'
    api GET /api/users
    assert_see '"name":"Sophie Wilson"'
    assert_see '"id":500,"name":"Far Away"'
    api GET /users
    assert_see '<a href="/users/11">Sophie Wilson</a>'
    assert_see '<td>far@example.com</td>'
    api GET /users/11
    assert_see '2026-01-02 03:04:05'
    api POST /api/users -d 'name=After Far&email=after@example.com'
    assert_see '"id":501'                               # the largest rowid, plus one
    sq_stop
    sq_ok
}

test_sqlite_rows_from_the_app_reach_sqlite3() {
    sq_fresh app
    sq_serve
    api POST /api/users -d 'name=Sophie Wilson&email=sophie@example.com'
    sq_stop
    assert_equals 'Sophie Wilson|sophie@example.com|integer|text' \
        "$(sq 'SELECT name, email, typeof(id), typeof(created_at) FROM users WHERE id = 11;')"
    local created
    created=$(sq 'SELECT created_at FROM users WHERE id = 11;')
    [[ $created =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] || fail "created_at was [$created]"
    assert_equals "$created" "$(sq "SELECT datetime('$created');")"
    assert_equals 'CREATE TABLE IF NOT EXISTS "users" ("id" integer primary key autoincrement not null, "name" varchar not null, "email" varchar not null, "password" varchar not null, "created_at" datetime, "updated_at" datetime);
CREATE UNIQUE INDEX "users_email_unique" on "users" ("email");' \
        "$(sq '.schema users')"
    assert_equals 'CREATE TABLE "users" ("id" integer primary key autoincrement not null, "name" varchar not null, "email" varchar not null, "password" varchar not null, "created_at" datetime, "updated_at" datetime)' \
        "$(sq "SELECT sql FROM sqlite_schema WHERE name = 'users';")"
    assert_equals 'users_email_unique|1|c|email' \
        "$(sq "SELECT l.name, l.\"unique\", l.origin, i.name FROM pragma_index_list('users') l, pragma_index_info(l.name) i;")"
    assert_equals 'users|11' "$(sq 'SELECT name, seq FROM sqlite_sequence;')"
    assert_equals '4096|UTF-8|delete|0' "$(sq 'PRAGMA page_size; PRAGMA encoding; PRAGMA journal_mode; PRAGMA freelist_count;' | tr '\n' '|' | sed 's/|$//')"
    # the header: change counter == version-valid-for, and the in-header size is the file's
    local counter valid pages
    counter=$(od -A n -t x1 -j 24 -N 4 "$SQ_DB" | tr -d ' ')
    valid=$(od -A n -t x1 -j 92 -N 4 "$SQ_DB" | tr -d ' ')
    pages=$(( 16#$(od -A n -t x1 -j 28 -N 4 "$SQ_DB" | tr -d ' ') ))
    assert_equals "$counter" "$valid"
    assert_equals "$(stat -c %s "$SQ_DB")" "$((pages * 4096))"
    [ "$counter" = 0000000d ] || fail "the change counter was $counter after 13 write transactions"
    sq_ok
}

test_sqlite_a_write_by_sqlite3_between_two_requests_to_one_worker_is_seen() {
    sq_fresh stale
    SQ_WORKERS=1 sq_serve
    api GET /api/users/1
    assert_see '"name":"Test User"'
    api GET /api/users/11
    assert_status 404
    sq "UPDATE users SET name = 'Renamed' WHERE id = 1;
        INSERT INTO users (id, name, email, password) VALUES (11, 'From the CLI', 'cli@example.com', '');"
    api GET /api/users/1                                # the cached leaf is stale: the header says so
    assert_see '"name":"Renamed"'
    api GET /api/users/11
    assert_status 200
    assert_see '"name":"From the CLI"'
    sq "DELETE FROM users WHERE id = 11;"
    api GET /api/users/11
    assert_status 404
    api GET /
    assert_see '<dd class="mono">10</dd>'
    api POST /api/users -d 'name=After the CLI&email=after@example.com'
    assert_see '"id":12'                                # AUTOINCREMENT: sqlite3's 11 is not used again
    sq_stop
    assert_equals 'Renamed|After the CLI' "$(sq 'SELECT name FROM users WHERE id IN (1, 12) ORDER BY id;' | tr '\n' '|' | sed 's/|$//')"
    sq_ok
}

test_sqlite_a_worker_follows_the_database_file_when_it_is_deleted_or_replaced() {
    sq_fresh replacement
    sq "UPDATE users SET name = 'Replacement' WHERE id = 1;"
    mv "$SQ_DB" "$WORK/replacement.moved"
    sq_fresh replaced
    SQ_WORKERS=1 sq_serve
    api GET /api/users/1
    assert_see '"name":"Test User"'
    mv "$WORK/replacement.moved" "$SQ_DB"               # renamed over the file the worker has open
    api GET /api/users/1
    assert_see '"name":"Replacement"'
    rm "$SQ_DB"
    api GET /api/users/1
    assert_status 500
    assert_see "Database file at path [$SQ_DB] does not exist."
    sq_artisan migrate:fresh --seed >/dev/null 2>&1
    api GET /api/users/1
    assert_status 200
    assert_see '"name":"Test User"'
    sq_stop
    sq_ok
}

test_sqlite_overflow_pages_are_read_and_freed() {
    sq_fresh overflow
    sq "INSERT INTO users (name, email, password, created_at, updated_at) VALUES (replace(hex(zeroblob(4500)), '0', 'x'), 'long@example.com', '', '2026-01-02 03:04:05', NULL);"
    local before
    before=$(sq 'PRAGMA page_count;')
    [ "$before" -ge 4 ] || fail "9000 bytes took only $before pages"
    sq_serve
    api GET /api/users/11
    assert_status 200
    assert_see "\"name\":\"$(printf 'x%.0s' $(seq 64))\",\"email\":\"long@example.com\",\"created_at\":\"2026-01-02T03:04:05.000000Z\",\"updated_at\":null}"
    api DELETE /api/users/11
    assert_status 204
    sq_stop
    assert_equals "$((before - 4))" "$(sq 'PRAGMA freelist_count;')"   # page 1 and three roots stay
    sq_ok
}

test_sqlite_twenty_thousand_inserts_reach_depth_three_and_survive_spread_deletes() {
    sq_fresh bulk "$(shm_dir)"
    sq_serve
    sq_curl_posts 20000 4 bulk
    sq_run_streams
    assert_equals "201x20000 " "$CODES"
    sq_ok
    assert_equals 20010 "$(sq 'SELECT count(*) FROM users;')"
    assert_equals 3 "$(sq_depth)"
    api GET /
    assert_see '<dd class="mono">20010</dd>'             # counted leaf by leaf
    api GET /api/users
    assert_status 507                                   # 20,010 structs do not fit in the arena
    api GET /api/users/15000
    assert_status 200
    assert_see '"name":"bulk-'
    # every seventh row, then a run long enough to empty a whole interior page
    local ids
    ids=$(seq 3 7 20010; seq 4001 14000 | awk '($1 - 3) % 7')
    sq_curl_deletes 4 $ids
    sq_run_streams
    assert_equals "204x$(wc -w <<< "$ids" | tr -d ' ') " "$CODES"
    sq_ok
    assert_equals "$((20010 - $(wc -w <<< "$ids")))" "$(sq 'SELECT count(*) FROM users;')"
    [ "$(sq 'PRAGMA freelist_count;')" -gt 400 ] || fail "deletes freed only $(sq 'PRAGMA freelist_count;') pages"
    assert_equals 0 "$(sq 'SELECT count(*) FROM users WHERE id % 7 = 3 OR id BETWEEN 4001 AND 14000;')"
    api GET /api/users/3
    assert_status 404
    api GET /api/users/14001
    assert_status 200
    api GET /
    assert_see "<dd class=\"mono\">$((20010 - $(wc -w <<< "$ids")))</dd>"
    sq_curl_posts 2000 4 again                          # the freed pages get used again
    sq_run_streams
    sq_stop
    assert_equals "201x2000 " "$CODES"
    sq "INSERT INTO users (name, email, password) VALUES ('From the CLI', 'cli@example.com', '');"
    sq_ok
    rm -f "$SQ_DB"
}

test_sqlite_small_pages_grow_four_deep_and_empty_out() {
    sq_use small "$(shm_dir)"
    sqlite3 "$SQ_DB" 'PRAGMA page_size = 512; CREATE TABLE t (x); DROP TABLE t;'
    sq_artisan migrate >/dev/null 2>&1
    sq_serve
    sq_curl_posts 10000 4 small
    sq_run_streams
    assert_equals "201x10000 " "$CODES"
    sq_ok
    assert_equals 512 "$(sq 'PRAGMA page_size;')"
    assert_equals 4 "$(sq_depth)"
    sq_curl_deletes 4 $(seq 1000 6000)                  # whole subtrees
    sq_run_streams
    sq_ok
    sq_curl_deletes 4 $(seq 1 3 999; seq 6001 2 10000)  # every other leaf, thinly
    sq_run_streams
    sq_ok
    sq_curl_deletes 4 $(sq 'SELECT id FROM users;')     # and the rest
    sq_run_streams
    assert_equals "204x$((10000 - 5001 - 333 - 2000)) " "$CODES"
    sq_ok
    assert_equals 0 "$(sq 'SELECT count(*) FROM users;')"
    # page 1 and sqlite_schema's second page, and the roots of users, its index and sqlite_sequence
    assert_equals "$(( $(sq 'PRAGMA page_count;') - 5 ))" "$(sq 'PRAGMA freelist_count;')"
    assert_equals 0 "$(sq "SELECT count(*) FROM dbstat WHERE name = 'users_email_unique' AND pagetype != 'leaf';")"
    api POST /api/users -d 'name=Last&email=last@example.com'
    assert_status 201
    sq_stop
    sq_ok
    rm -f "$SQ_DB"
}

test_sqlite_sqlite3_and_the_app_write_at_the_same_time() {
    sq_fresh concurrent
    sq_serve
    local i cli
    (for i in $(seq 300); do
        echo "INSERT INTO users (name, email, password, created_at, updated_at) VALUES ('cli $i', 'cli$i@example.com', '', datetime('now'), datetime('now'));"
    done | sqlite3 -cmd '.timeout 20000' "$SQ_DB") &
    cli=$!
    sq_curl_posts 300 4 app
    sq_run_streams
    wait "$cli" || fail "sqlite3 failed"
    sq_stop
    assert_equals "201x300 " "$CODES"
    sq_ok
    assert_equals 610 "$(sq 'SELECT count(*) FROM users;')"
    assert_equals 300 "$(sq "SELECT count(DISTINCT name) FROM users WHERE name LIKE 'cli %';")"
    assert_equals 300 "$(sq "SELECT count(DISTINCT name) FROM users WHERE name LIKE 'app-%';")"
    assert_equals 610 "$(sq 'SELECT count(DISTINCT id) FROM users;')"
}

test_sqlite_a_hot_journal_left_by_a_killed_sqlite3_is_rolled_back() {
    sq_fresh hot
    local before pid i
    before=$(md5sum < "$SQ_DB")
    sqlite3 "$SQ_DB" >/dev/null 2>&1 <<'SQL' &
PRAGMA cache_size = 1;
BEGIN;
UPDATE users SET name = 'clobbered';
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000)
INSERT INTO users (name, email, password) SELECT 'filler ' || i, 'filler' || i || '@example.com', '' FROM n;
.system sleep 20
SQL
    pid=$!
    for i in $(seq 100); do
        [ "$(md5sum < "$SQ_DB")" != "$before" ] && break   # spilled into the database file
        sleep 0.05
    done
    kill -9 "$pid"
    wait "$pid" 2>/dev/null
    [ -s "$SQ_DB-journal" ] || fail "sqlite3 left no journal"
    [ "$(md5sum < "$SQ_DB")" != "$before" ] || fail "sqlite3 never wrote the database file"
    sq_serve
    api GET /api/users
    assert_status 200
    assert_see '"name":"Test User"'
    assert_dont_see 'clobbered'
    assert_dont_see 'filler'
    sq_stop
    [ ! -e "$SQ_DB-journal" ] || fail "the journal is still there"
    assert_equals "$before" "$(md5sum < "$SQ_DB")"     # byte for byte what it was
    sq_ok
}

test_sqlite_a_journal_left_by_a_killed_app_is_rolled_back() {
    sq_fresh crash
    local before
    before=$(md5sum < "$SQ_DB")
    DB_TEST_CRASH=1 sq_artisan db:query "insert into users (name, email, password) values ('Crash', 'crash@example.com', '')" >/dev/null 2>&1
    [ -s "$SQ_DB-journal" ] || fail "the app left no journal"
    [ "$(md5sum < "$SQ_DB")" != "$before" ] || fail "the app never wrote the database file"
    assert_equals ok "$(sq 'PRAGMA integrity_check;')"   # sqlite3 rolls it back
    [ ! -e "$SQ_DB-journal" ] || fail "sqlite3 left the journal"
    assert_equals "$before" "$(md5sum < "$SQ_DB")"
    DB_TEST_CRASH=1 sq_artisan db:query "insert into users (name, email, password) values ('Crash', 'crash@example.com', '')" >/dev/null 2>&1
    [ -s "$SQ_DB-journal" ] || fail "the app left no journal the second time"
    sq_serve                                            # and so does the app
    api GET /
    assert_see '<dd class="mono">10</dd>'
    sq_stop
    [ ! -e "$SQ_DB-journal" ] || fail "the app left the journal"
    assert_equals "$before" "$(md5sum < "$SQ_DB")"
}

test_sqlite_migrate_creates_the_database_and_fresh_frees_its_pages() {
    sq_use migrate
    local out version
    out=$(sq_artisan migrate 2>&1)
    assert_contains "$out" "The SQLite database configured for this application does not exist: $SQ_DB."
    assert_contains "$out" "create_users_table"
    assert_contains "$(sq_artisan migrate 2>&1)" "Nothing to migrate."
    sq_artisan db:seed >/dev/null
    out=$(sq_artisan db:seed 2>&1)                     # the seeder's fixed emails, a second time
    assert_contains "$out" 'SQLSTATE[23000]: Integrity constraint violation: 19 UNIQUE constraint failed: users.email (Connection: sqlite, SQL: insert into "users" ("name", "email", "password", "updated_at", "created_at") values (Test User, test@example.com, '
    assert_equals 10 "$(sq 'SELECT count(*) FROM users;')"
    sq "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 400)
        INSERT INTO users (name, email, password) SELECT 'user ' || i, 'user' || i || '@example.com', '' FROM n;"
    sq "CREATE TABLE notes (body text); INSERT INTO notes VALUES ('dropped with the rest');"
    version=$(sq 'PRAGMA schema_version;')
    out=$(sq_artisan migrate:fresh --seed 2>&1)
    assert_contains "$out" "Dropping all tables"
    assert_contains "$out" "DatabaseSeeder"
    sq_ok
    assert_equals 10 "$(sq 'SELECT count(*) FROM users;')"
    assert_equals 'sqlite_sequence users users_email_unique ' "$(sq 'SELECT name FROM sqlite_schema;' | tr '\n' ' ')"
    [ "$(sq 'PRAGMA freelist_count;')" -gt 0 ] || fail "fresh freed no pages"
    [ "$(sq 'PRAGMA schema_version;')" -gt "$version" ] || fail "the schema cookie did not move"
}

test_sqlite_a_missing_database_or_table_is_a_500() {
    sq_use missing
    sq_serve
    api GET /api/users
    assert_status 500
    assert_see "Database file at path [$SQ_DB] does not exist. Ensure this is an absolute path to the database."
    : > "$SQ_DB"
    api GET /api/users
    assert_status 500
    assert_see 'SQLSTATE[HY000]: General error: 1 no such table: users (Connection: sqlite, SQL: select * from \"users\")'
    sq_stop
    local out
    out=$(DB_CONNECTION=sqlite DB_DATABASE="$WORK/no/such/dir.sqlite" "$BIN" db:seed 2>&1)
    assert_contains "$out" "ERROR  Database file at path [$WORK/no/such/dir.sqlite] does not exist."
}

test_sqlite_what_the_driver_refuses_it_refuses_out_loud() {
    sq_fresh refuse
    sq 'CREATE INDEX users_recent ON users (created_at) WHERE created_at IS NOT NULL;'
    sq_serve
    api GET /api/users/1
    assert_status 200                                   # reading is fine
    api POST /api/users -d 'name=Partial&email=partial@example.com'
    assert_status 500
    assert_see 'this driver cannot write to users because of an index this driver cannot maintain'
    sq 'DROP INDEX users_recent; CREATE TRIGGER users_touch AFTER DELETE ON users BEGIN SELECT 1; END;'
    api DELETE /api/users/2
    assert_status 500
    assert_see 'this driver cannot write to users because of a trigger (Connection: sqlite, SQL: delete from \"users\" where \"id\" = 2)'
    sq 'DROP TRIGGER users_touch; PRAGMA journal_mode = WAL;' >/dev/null
    api GET /api/users/1
    assert_status 500
    assert_see 'WAL mode'
    sq_stop
    sq 'PRAGMA journal_mode = DELETE;' >/dev/null
    sq_ok
    assert_equals 10 "$(sq 'SELECT count(*) FROM users;')"
}

test_sqlite_a_tree_sqlite3_built_and_pruned_is_read_and_written() {
    sq_fresh built "$(shm_dir)"
    sq "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000)
        INSERT INTO users (name, email, password, created_at, updated_at)
        SELECT substr(hex(randomblob(32)), 1 + abs(random()) % 63), lower(hex(randomblob(1 + i % 50))) || i || '@example.com', '',
               CASE WHEN i % 5 = 0 THEN 1700000000 ELSE datetime(1700000000 + i * 60, 'unixepoch') END, NULL
        FROM n;
        DELETE FROM users WHERE id % 3 = 0;"          # freeblocks, and sqlite3's own rebalancing
    local expected id gone
    sq_serve
    for id in 1 2 4 1000 1501 2999 3010; do
        expected=$(sq "SELECT '{\"id\":' || id || ',\"name\":\"' || name || '\",\"email\":\"' || email || '\",' FROM users WHERE id = $id;")
        api GET "/api/users/$id"
        assert_status 200
        assert_contains "$BODY" "$expected"
    done
    api GET /api/users/20
    assert_see '"created_at":"2023-11-14T22:13:20.000000Z","updated_at":null}'   # unix seconds, read as such
    api GET /api/users/21
    assert_status 404
    api GET /
    assert_see '<dd class="mono">2007</dd>'
    gone=$(sq 'SELECT count(*) FROM users WHERE id % 4 = 1;')
    sq_curl_deletes 4 $(sq 'SELECT id FROM users WHERE id % 4 = 1;')
    sq_run_streams
    assert_equals "204x$gone " "$CODES"
    sq_curl_posts 300 4 grown
    sq_run_streams
    sq_stop
    assert_equals "201x300 " "$CODES"
    sq_ok
    assert_equals "$((2007 - gone + 300))" "$(sq 'SELECT count(*) FROM users;')"
    rm -f "$SQ_DB"
}
