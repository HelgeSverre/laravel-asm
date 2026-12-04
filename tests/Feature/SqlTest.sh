# tests/Feature/SqlTest.sh: the SQLite driver's SQL, refereed by the sqlite3 CLI
#
# The same statements go to db:query and to sqlite3 on the same database file, and must give the
# same rows. Writes go both ways, and PRAGMA integrity_check, which checks every index against its
# table, has the last word on the file.

SQL_DB=$WORK/sql.sqlite
SQL_PORT=8088
SQL_PID=""

sql_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$SQL_DB" "$BIN" "$@"; }
sql3() { sqlite3 -cmd '.timeout 10000' -nullvalue NULL "$SQL_DB" "$@"; }
sql_ok() { assert_equals ok "$(sql3 'PRAGMA integrity_check;' 2>&1 | head -5)"; }
sql_plain() { sed 's/\x1b\[[0-9;]*m//g'; }

sql_serve() { # SQL_WORKERS=1 sql_serve: an instance on the test database
    DB_CONNECTION=sqlite DB_DATABASE="$SQL_DB" PORT=$SQL_PORT WORKERS=${SQL_WORKERS:-2} "$BIN" serve >/dev/null 2>&1 &
    SQL_PID=$!
    for _ in $(seq 50); do
        curl -s -o /dev/null "http://127.0.0.1:$SQL_PORT/up" && return 0
        sleep 0.05
    done
    fail "the SQLite instance did not boot"
}
sql_stop() { kill "$SQL_PID" 2>/dev/null; wait "$SQL_PID" 2>/dev/null; SQL_PID=""; }
sql_api() { local BASE=http://127.0.0.1:$SQL_PORT; request "$@"; }

sql_rows() { # sql_rows SQL [BINDING...]: the rows db:query prints, as sqlite3 prints them
    local out
    out=$(sql_artisan db:query "$@" 2>&1) || { echo "$out"; return; }
    sed -n '/^| /p' <<< "$out" | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//'
}

sql_exec() { # sql_exec SQL [BINDING...]: a statement through db:query, which must succeed
    local out
    out=$(sql_artisan db:query "$@" 2>&1) || fail "$1:$out"
}

sql_same() { # sql_same SQL: the same rows in the same order
    local ours theirs
    ours=$(sql_rows "$1")
    theirs=$(sql3 "$1" 2>&1)
    [ "$ours" = "$theirs" ] || fail "$1"$'\n'"        db:query: ${ours:0:400}"$'\n'"        sqlite3:  ${theirs:0:400}"
}

sql_same_set() { # sql_same_set SQL: the same rows, in whatever order (there is no ORDER BY)
    local ours theirs
    ours=$(sql_rows "$1" | sort)
    theirs=$(sql3 "$1" 2>&1 | sort)
    [ "$ours" = "$theirs" ] || fail "$1"$'\n'"        db:query: ${ours:0:400}"$'\n'"        sqlite3:  ${theirs:0:400}"
}

sql_refused() { # sql_refused SQL MESSAGE: both refuse it, with that message
    local ours theirs
    ours=$(sql_artisan db:query "$1" 2>&1)
    theirs=$(sql3 "$1" 2>&1)
    assert_contains "$ours" "$2 (Connection: sqlite, SQL: $1)"
    assert_contains "$theirs" "$2"
}

sql_items() { # a table of 200 rows: the first 100 written by sqlite3, the rest by db:query
    local names=(Ada ada ADA Bob bob b_b 'c%c' Émile '' 10 9 Zed 'a b' Mallory O_o 'x\y')
    local tags=("'a'" "'b'" "'c'" "'B'" NULL)
    local i qty price rows=()
    rm -f "$SQL_DB" "$SQL_DB-journal"
    : > "$SQL_DB"                                       # an empty file is an empty database
    sql_exec 'create table items (id integer primary key, name varchar not null, qty integer, price real, tag text, note text)'
    sql_exec 'create index items_tag on items (tag)'
    sql_exec 'create index items_qty_name on items (qty, name)'
    for i in $(seq 200); do
        if [ $((i % 13)) = 0 ]; then qty=NULL; else qty=$((i * 7 % 11)); fi
        if [ $((i % 5)) = 0 ]; then price=$((i % 9)); else price=$((i * 37 % 100)).$((i % 4 * 25)); fi
        rows+=("('${names[$((i * 7 % ${#names[@]}))]}', $qty, $price, ${tags[$((i % 5))]}, 'n$i$([ $((i % 17)) = 0 ] && echo '%_')')")
    done
    sql3 "INSERT INTO items (name, qty, price, tag, note) VALUES $(IFS=,; echo "${rows[*]:0:100}");"
    sql_exec "insert into items (name, qty, price, tag, note) values $(IFS=,; echo "${rows[*]:100}")"
    assert_equals 200 "$(sql3 'SELECT count(*) FROM items;')"
}

test_sql_selects_give_what_sqlite3_gives() {
    sql_items
    local q
    while IFS= read -r q; do
        [ -n "$q" ] && sql_same "$q"
    done <<'SQL'
select * from items order by id
select * from items where id = 5
select * from items where id = '5'
select * from items where id = 5.0
select name, id from items where id > 190 order by id
select * from items where id >= 10 and id <= 14 order by id desc
select * from items where qty = 3 order by id
select * from items where qty = '3' order by id
select * from items where qty != 3 and tag = 'b' order by id
select * from items where qty <> 3 and qty > 7 order by id
select * from items where qty < 2 or qty > 8 order by id
select * from items where not qty = 1 order by id
select * from items where not (qty = 1 or tag = 'a') order by id
select id from items where qty is null order by id
select id from items where qty is not null and tag is null order by id
select id from items where tag is null or name = 'ada' order by id
select id from items where tag in ('a', 'c') order by id
select id from items where tag not in ('a', 'c') order by id
select id from items where tag in ('a', null) order by id
select id from items where tag not in ('a', null) order by id
select id from items where id in (1, 2, 3, 500) order by id
select id from items where qty in ('1', 2) order by id
select id from items where qty in () order by id
select id, name from items where name like 'a%' order by id
select id, name from items where name like 'A%' order by id
select id, name from items where name like '%b_' order by id
select id, name from items where name like '_b%' order by id
select id, name from items where name like 'b_b' order by id
select id, name from items where name like '%' order by id
select id, name from items where name not like '%a%' order by id
select id, name from items where name like 'é%' order by id
select id, name from items where name like 'É%' order by id
select id, note from items where note like '%\%\_' escape '\' order by id
select id, name from items where name like 'c!%c' escape '!' order by id
select id, name from items where name like 'x\y' order by id
select id, qty from items where qty like '1%' order by id
select id, name from items where name = 10 order by id
select id, name from items where name > 9 order by id
select id, name from items where name < 'B' order by id
select id, price from items where price > 50 order by id
select id, price from items where price = 2 order by id
select id, price from items where price = '2' order by id
select id, price from items where price between 10.5 and 20 order by id
select id, price from items where price not between 10.5 and 90 order by id
select * from items order by qty, name, id
select * from items order by qty desc, name, id
select * from items order by tag desc, qty asc, id desc
select * from items order by tag, price desc, id
select id, name from items order by name, id
select id, name from items order by 2 desc, 1
select id, name as n from items order by n, id
select * from items order by id limit 5
select * from items order by id limit 5 offset 10
select * from items order by id limit 10, 5
select * from items order by id limit 0
select * from items order by id limit -1 offset 195
select * from items order by id limit '3'
select * from items where tag = 'b' order by qty desc, id limit 4 offset 2
select count(*) from items
select count(*) from items where tag = 'a'
select count(*) as aggregate from items where qty is null
select count(*) from items where id > 1000
select id, id from items order by id limit 2
select id, qty = 3, tag is null from items order by id limit 6
select 1, 'x', null, 2.5, -3
select * from items where tag = 'b' and qty = 4 order by id
select * from items where qty = 5 and name = 'bob' order by id
select * from items where qty = 5 order by name, id
select * from items where (tag = 'a' or tag = 'B') and qty >= 5 order by id
select * from items where tag = 'a' and (qty = 1 or qty is null) order by id
select * from items where items.id = 7
select i.id, i.name from items i where i.qty = 2 order by i.id
select * from items where rowid = 9
select rowid, name from items where id < 4 order by rowid
SQL
    while IFS= read -r q; do
        [ -n "$q" ] && sql_same_set "$q"
    done <<'SQL'
select * from items
select id, tag from items where tag in ('B', 'b', 'c')
select id from items where qty = 3
select * from items where tag = 'c'
SQL
    sql_ok
}

test_sql_bindings_compare_as_sqlite_compares_them() {
    sql_items
    assert_equals "$(sql3 "SELECT id FROM items WHERE tag = 'b' AND qty > '5' ORDER BY id;")" \
        "$(sql_rows 'select id from items where tag = ? and qty > ? order by id' b 5)"
    assert_equals "$(sql3 "SELECT id, name FROM items WHERE name = '10' OR id = '3' ORDER BY id;")" \
        "$(sql_rows 'select id, name from items where name = ? or id = ? order by id' 10 3)"
    assert_equals "$(sql3 "SELECT id FROM items WHERE name LIKE 'a%' ORDER BY id LIMIT '2' OFFSET '1';")" \
        "$(sql_rows 'select id from items where name like ? order by id limit ? offset ?' a% 2 1)"
    assert_equals "$(sql3 "SELECT id FROM items WHERE id IN ('1', '7') ORDER BY id;")" \
        "$(sql_rows 'select id from items where id in (?, ?) order by id' 1 7)"
}

test_sql_errors_are_the_errors_sqlite3_gives() {
    sql_items
    sql_refused 'select nope from items' 'no such column: nope'
    sql_refused 'select items.nope from items' 'no such column: items.nope'
    sql_refused 'select * from nothere' 'no such table: nothere'
    sql_refused 'select * from items where' 'incomplete input'
    sql_refused 'select * form items' 'near "form": syntax error'
    sql_refused 'select * from items order by 9' '1st ORDER BY term out of range - should be between 1 and 6'
    sql_refused "select * from items limit 'x'" 'datatype mismatch'
    sql_refused "select 'abc" "unrecognized token: \"'abc\""
    sql_refused "select * from items where name like 'a' escape 'xy'" 'ESCAPE expression must be a single character'
    sql_refused 'insert into items (nope) values (1)' 'table items has no column named nope'
    sql_refused 'insert into items (name, qty) values (1)' '1 values for 2 columns'
    sql_refused 'insert into items (qty) values (1)' 'NOT NULL constraint failed: items.name'
    sql_refused "update items set name = null where id = 3" 'NOT NULL constraint failed: items.name'
    sql_refused "update items set nope = 1" 'no such column: nope'
    sql_refused 'delete from nothere' 'no such table: nothere'
    sql_refused 'create table items (x)' 'table items already exists'
    sql_refused 'create index items_tag on items (tag)' 'index items_tag already exists'
    sql_refused 'create index items_x on items (nope)' 'no such column: nope'
    sql_refused 'drop table nothere' 'no such table: nothere'
    local out
    out=$(sql_artisan db:query 'select * from items where id = ?' 1 2 2>&1)
    assert_contains "$out" 'SQLSTATE[HY000]: General error: 25 column index out of range'
    assert_equals '' "$(sql_rows 'select * from items where id = ?')"   # unbound is NULL
    out=$(sql_artisan db:query 2>&1)
    assert_contains "$out" 'Not enough arguments (missing: "sql").'
    assert_equals 200 "$(sql3 'SELECT count(*) FROM items;')"
    sql_ok
}

test_sql_writes_keep_every_index_consistent() {
    sql_items
    local i
    for i in $(seq 40); do
        sql_exec "update items set tag = 'b' where id = $((i * 5))"
        sql_exec "update items set qty = $((i % 4)), name = 'u$i' where id >= $((i * 4)) and id <= $((i * 4 + 3))"
        sql_exec "delete from items where id = $((i * 3)) or qty is null"
        sql_exec "insert into items (name, qty, price, tag, note) values ('w$i', $((i % 7)), 1.5, 'c', 'n'), ('v$i', null, 2, null, null)"
    done
    sql_exec "update items set tag = 'z', qty = qty where tag = 'a'"
    sql_exec "delete from items where name like 'v%' and id > 150"
    sql_ok
    assert_equals "$(sql3 'SELECT count(*) FROM items NOT INDEXED;')" "$(sql_rows 'select count(*) from items')"
    local q
    for q in "tag = 'b'" "tag = 'z'" "tag is null" "qty = 2" "qty = 1 and name = 'u5'"; do
        assert_equals "$(sql3 "SELECT id FROM items NOT INDEXED WHERE $q ORDER BY id;")" "$(sql_rows "select id from items where $q order by id")"
    done
    assert_equals "$(sql3 "SELECT id FROM items NOT INDEXED WHERE tag = 'b' ORDER BY id;")" \
        "$(sql3 "SELECT id FROM items INDEXED BY items_tag WHERE tag = 'b' ORDER BY id;")"
    assert_equals "$(sql3 "SELECT id FROM items NOT INDEXED WHERE qty = 1 AND name = 'u5' ORDER BY id;")" \
        "$(sql3 "SELECT id FROM items INDEXED BY items_qty_name WHERE qty = 1 AND name = 'u5' ORDER BY id;")"
    assert_contains "$(sql3 "EXPLAIN QUERY PLAN SELECT * FROM items WHERE tag = 'b';")" 'USING INDEX items_tag (tag=?)'
    assert_contains "$(sql3 "EXPLAIN QUERY PLAN SELECT * FROM items WHERE qty = 1 AND name = 'u5';")" \
        'USING INDEX items_qty_name (qty=? AND name=?)'
    sql_exec 'drop index items_qty_name'
    sql_exec 'delete from items where id < 100'
    sql_ok
    assert_equals 'items_tag' "$(sql3 "SELECT name FROM sqlite_schema WHERE type = 'index';")"
}

test_sql_sqlite3_and_the_app_write_through_each_others_indexes() {
    sql_items
    sql3 "UPDATE items SET tag = 'z' WHERE id % 10 = 0; INSERT INTO items (name, tag) VALUES ('from sqlite3', 'z');"
    assert_equals "$(sql3 "SELECT id FROM items WHERE tag = 'z' ORDER BY id;")" "$(sql_rows "select id from items where tag = 'z' order by id")"
    sql_exec "update items set tag = 'y' where tag = 'z' and id < 100"
    sql_exec "insert into items (name, tag) values ('from the app', 'y')"
    assert_equals "$(sql3 "SELECT id FROM items NOT INDEXED WHERE tag = 'y' ORDER BY id;")" \
        "$(sql3 "SELECT id FROM items INDEXED BY items_tag WHERE tag = 'y' ORDER BY id;")"
    assert_equals 'from the app' "$(sql3 "SELECT name FROM items INDEXED BY items_tag WHERE tag = 'y' AND name LIKE 'from%';")"
    sql3 "DELETE FROM items WHERE tag = 'y' AND id < 50;"
    sql_exec "delete from items where tag = 'z'"
    assert_equals 0 "$(sql3 "SELECT count(*) FROM items INDEXED BY items_tag WHERE tag = 'z';")"
    sql_ok
}

test_sql_unique_indexes_hold_for_both_writers() {
    rm -f "$SQL_DB" "$SQL_DB-journal"
    : > "$SQL_DB"
    sql_exec 'create table codes (id integer primary key autoincrement, code text, n integer)'
    sql_exec 'create unique index codes_code on codes (code)'
    sql_exec 'create unique index codes_n_code on codes (n, code)'
    sql_exec "insert into codes (code, n) values ('a', 1), (null, 1), (null, 1)"
    sql3 "INSERT INTO codes (code, n) VALUES ('b', 2);"
    local out
    out=$(sql_artisan db:query "insert into codes (code, n) values ('b', 3)" 2>&1)
    assert_contains "$out" 'SQLSTATE[23000]: Integrity constraint violation: 19 UNIQUE constraint failed: codes.code'
    assert_contains "$(sql3 "INSERT INTO codes (code, n) VALUES ('a', 3);" 2>&1)" 'UNIQUE constraint failed: codes.code'
    out=$(sql_artisan db:query "update codes set code = 'a' where code = 'b'" 2>&1)
    assert_contains "$out" 'UNIQUE constraint failed: codes.code'
    sql_exec "update codes set code = 'c' where code = 'b'"
    sql_exec "update codes set code = 'c' where code = 'c'"   # onto itself
    out=$(sql_artisan db:query "insert into codes (id, code) values (1, 'd')" 2>&1)
    assert_contains "$out" 'UNIQUE constraint failed: codes.id'
    assert_equals '1|a|1 2|NULL|1 3|NULL|1 4|c|2 ' "$(sql3 'SELECT * FROM codes ORDER BY id;' | tr '\n' ' ')"
    sql_exec "delete from codes where code = 'a'"
    sql_exec "insert into codes (code, n) values ('a', 5)"
    assert_equals 'codes|5' "$(sql3 'SELECT * FROM sqlite_sequence;')"
    sql_ok
}

test_sql_db_query_prints_rows_as_a_table() {
    sql_items
    local out
    out=$(sql_artisan db:query 'select id, name, tag from items where id in (?, ?, ?) order by id' 5 3 4)
    assert_equals '+----+------+------+
| id | name | tag  |
+----+------+------+
| 3  | b_b  | B    |
| 4  | a b  | NULL |
| 5  | Bob  | a    |
+----+------+------+' "$out"
    out=$(sql_artisan db:query "update items set note = 'x' where tag = ?" a | sql_plain)
    assert_contains "$out" "INFO  $(sql3 "SELECT count(*) FROM items WHERE tag = 'a';") rows changed."
    out=$(sql_artisan db:query 'delete from items where id = 1' | sql_plain)
    assert_contains "$out" 'INFO  1 row changed.'
    out=$(sql_artisan db:query 'select * from items where id = 1')
    assert_equals '+----+------+-----+-------+-----+------+
| id | name | qty | price | tag | note |
+----+------+-----+-------+-----+------+' "$out"
    out=$(sql_artisan db:query 'create table t (x)' | sql_plain)
    assert_contains "$out" 'INFO  Statement executed.'
}

test_sql_eloquent_sends_the_sql_laravel_sends() {
    rm -f "$SQL_DB" "$SQL_DB-journal"
    sql_artisan migrate >/dev/null 2>&1
    sql_artisan db:seed >/dev/null 2>&1
    sql3 'CREATE TRIGGER users_keep BEFORE DELETE ON users BEGIN SELECT 1; END;'
    sql_serve
    sql_api DELETE /api/users/2
    assert_see 'because of a trigger (Connection: sqlite, SQL: delete from \"users\" where \"id\" = 2)'
    sql3 'DROP TRIGGER users_keep;'
    sql_api POST /api/users -d 'name=Ada Again&email=ada@example.com'
    assert_status 500
    assert_see 'UNIQUE constraint failed: users.email (Connection: sqlite, SQL: insert into \"users\" (\"name\", \"email\", \"password\", \"updated_at\", \"created_at\") values (Ada Again, ada@example.com, , '
    sql3 'ALTER TABLE users RENAME TO people;'
    sql_api GET /api/users/1
    assert_see 'no such table: users (Connection: sqlite, SQL: select * from \"users\" where \"users\".\"id\" = 1 limit 1)'
    sql_api GET /api/users
    assert_see 'no such table: users (Connection: sqlite, SQL: select * from \"users\")'
    sql_api GET /
    assert_see 'no such table: users (Connection: sqlite, SQL: select count(*) as aggregate from &quot;users&quot;)'
    sql_api GET /login
    sql_api POST /login --data-urlencode "_token=$(csrf_token)" -d 'email=ada@example.com&password=password'
    assert_see 'no such table: users (Connection: sqlite, SQL: select * from &quot;users&quot; where &quot;email&quot; = ada@example.com limit 1)'
    sql_stop
}

test_sql_columns_map_to_model_fields_by_name() {
    rm -f "$SQL_DB" "$SQL_DB-journal"
    sql3 "CREATE TABLE users (email varchar not null, extra text default 'kept', id integer primary key autoincrement,
              password varchar not null, updated_at datetime, name varchar not null, created_at datetime);
          CREATE UNIQUE INDEX users_email_unique ON users (email);
          INSERT INTO users (email, password, name, created_at) VALUES ('grace@example.com', '', 'Grace Hopper', '2026-01-02 03:04:05');"
    SQL_WORKERS=1 sql_serve
    sql_api GET /api/users/1
    assert_body_is '{"id":1,"name":"Grace Hopper","email":"grace@example.com","created_at":"2026-01-02T03:04:05.000000Z","updated_at":null}'
    sql_api POST /api/users -d 'name=Ada Lovelace&email=ada@example.com'
    assert_status 201
    assert_see '"id":2,"name":"Ada Lovelace","email":"ada@example.com"'
    sql3 'ALTER TABLE users ADD COLUMN nickname text;'   # the cached statements are stale now
    sql_api GET /api/users/2
    assert_see '"name":"Ada Lovelace"'
    sql3 'DROP INDEX users_email_unique;'
    sql_api POST /api/users -d 'name=Ada Twice&email=ada@example.com'
    assert_status 201                                   # no index left to keep, or to refuse it
    sql_stop
    assert_equals 'ada@example.com|kept|Ada Lovelace|NULL ada@example.com|kept|Ada Twice|NULL ' \
        "$(sql3 "SELECT email, extra, name, nickname FROM users WHERE id > 1 ORDER BY id;" | tr '\n' ' ')"
    sql_ok
}

test_sql_long_rows_and_keys_go_to_overflow_pages() {
    rm -f "$SQL_DB" "$SQL_DB-journal"
    : > "$SQL_DB"
    sql_exec 'create table docs (id integer primary key, title text, body text)'
    sql_exec 'create index docs_title on docs (title)'
    local long key
    long=$(printf 'x%.0s' $(seq 10000))
    key=$(printf 'k%.0s' $(seq 3000))
    sql_exec 'insert into docs (title, body) values (?, ?)' "$key-1" "$long"
    sql_exec 'insert into docs (title, body) values (?, ?)' short "$long$long$long"
    sql_exec 'insert into docs (title, body) values (?, ?)' "$key-2" small
    sql_ok
    assert_equals '1|3002|10000 2|5|30000 3|3002|5 ' "$(sql3 'SELECT id, length(title), length(body) FROM docs;' | tr '\n' ' ')"
    assert_equals 3 "$(sql3 "SELECT id FROM docs INDEXED BY docs_title WHERE title = '$key-2';")"
    assert_equals 3 "$(sql_rows 'select id from docs where title = ?' "$key-2")"
    assert_equals "$long" "$(sql_rows 'select body from docs where id = 1')"
    sql_exec 'update docs set body = ? where id = 1' "$long$long"
    sql_exec 'update docs set title = ? where id = 2' "$key-3"
    sql_ok
    assert_equals 2 "$(sql_rows 'select id from docs where title = ?' "$key-3")"
    assert_equals 20000 "$(sql3 'SELECT length(body) FROM docs WHERE id = 1;')"
    sql_exec 'delete from docs where id < 3'
    sql_ok
    # page 1, the two roots, and the overflow page of the one index key left
    assert_equals 4 "$(( $(sql3 'PRAGMA page_count;') - $(sql3 'PRAGMA freelist_count;') ))"
}
