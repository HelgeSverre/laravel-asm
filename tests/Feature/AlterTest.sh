# tests/Feature/AlterTest.sh: ALTER TABLE RENAME TO, RENAME COLUMN, ADD COLUMN and DROP COLUMN
#
# sqlite3 builds a database and copies it; db:query runs the ALTER on one copy and sqlite3 (with
# PRAGMA foreign_keys=ON) on the other. sqlite_schema, the dump and the schema cookie must then
# match, and PRAGMA integrity_check must pass; a statement that fails must fail in both, with
# SQLite's message.

AL_DB=$WORK/alter.sqlite
AL_REF=$WORK/alter-ref.sqlite
AL_PORT=8093

al_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$AL_DB" "$BIN" "$@"; }
al3() { sed 's/; /;\n/g' <<< "$1" | sqlite3 -cmd 'PRAGMA foreign_keys=ON' -nullvalue NULL "$AL_REF" 2>&1; }
al_state() { # what must match: sqlite_schema with its root pages, the dump, the schema cookie
    sqlite3 "$1" 'SELECT type, name, tbl_name, rootpage, sql FROM sqlite_schema ORDER BY rowid;' .dump 'PRAGMA schema_version;' 2>&1
}

al_fresh() { # al_fresh SCHEMA: both files start with it, as sqlite3 writes it
    rm -f "$AL_DB" "$AL_DB-journal" "$AL_REF" "$AL_REF-journal"
    sed 's/; /;\n/g' <<< "$1" | sqlite3 "$AL_DB"
    cp "$AL_DB" "$AL_REF"
}

al_same() { # al_same SCRIPT: db:query and sqlite3 run it; the files must match
    al_artisan db:query "$1" >/dev/null 2>&1
    al3 "$1" >/dev/null
    local ours theirs
    ours=$(al_state "$AL_DB")
    theirs=$(al_state "$AL_REF")
    [ "$ours" = "$theirs" ] || fail "${1:0:300}"$'\n'"        diff: $(diff <(echo "$theirs") <(echo "$ours") | head -8)"
    assert_equals ok "$(sqlite3 "$AL_DB" 'PRAGMA integrity_check;' 2>&1 | head -5)"
}

al_fails() { # al_fails SQL MESSAGE: both refuse the statement with SQLite's message; nothing changes
    local before
    before=$(al_state "$AL_DB")
    assert_contains "$(al_artisan db:query "$1" 2>&1)" "SQLSTATE[$2 (Connection: sqlite"
    assert_contains "$(al3 "$1")" "${2#*: [0-9]* }"
    assert_equals "$before" "$(al_state "$AL_DB")"
}

al_refused() { # al_refused SQL TEXT: this driver refuses what sqlite3 would do; nothing changes
    local before
    before=$(al_state "$AL_DB")
    assert_contains "$(al_artisan db:query "$1" 2>&1)" "SQLSTATE[HY000]: General error: this driver cannot $2 (Connection"
    assert_equals "$before" "$(al_state "$AL_DB")"
}

al_rows_same() { # al_rows_same SQL: db:query prints the rows sqlite3 prints
    local ours theirs
    ours=$(al_artisan db:query "$1" 2>&1 | sed -n '/^| /p' | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//')
    theirs=$(al3 "$1")
    assert_equals "$theirs" "$ours"
}

AL_KEYS='CREATE TABLE t (id integer primary key autoincrement, a text unique, "b c" int check ("b c" > 0), [d] default 4, foreign key (a) references t(a), check (t.d < 10 and a != '"'a'"'));
    CREATE INDEX t_d on t (d, "b c");
    CREATE TABLE u (x references t(a), y references "t" ("a"), z, foreign key (z) references T(ID));
    INSERT INTO t (a, "b c") VALUES ('"'x'"', 1), ('"'y'"', 2);
    INSERT INTO u VALUES ('"'x'"', '"'y'"', 4);'

test_alter_rename_to_rewrites_what_sqlite3_rewrites() {
    # the table's text, REFERENCES to it everywhere, t.d in its CHECK, its indexes (the
    # autoindex by name), and its sqlite_sequence row
    local name
    for name in v '"w x"' '[y]' '"q""r"' 'main.t RENAME TO z'; do
        al_fresh "$AL_KEYS"
        if [[ $name == main.* ]]; then al_same "ALTER TABLE $name"; else al_same "ALTER TABLE t RENAME TO $name"; fi
    done
    al_fresh "$AL_KEYS"
    al_same "ALTER TABLE t RENAME TO v; INSERT INTO v (a, \"b c\") VALUES ('z', 3); ALTER TABLE u RENAME TO w; INSERT INTO w VALUES ('z', NULL, NULL)"
    al_rows_same "SELECT * FROM v"
    al_fails "INSERT INTO w (x) VALUES ('nope')" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    al_fails "DELETE FROM v WHERE a = 'z'" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    al_fails "ALTER TABLE nope RENAME TO x" "HY000]: General error: 1 no such table: nope"
    al_fails "ALTER TABLE v RENAME TO w" "HY000]: General error: 1 there is already another table or index with this name: w"
    al_fails "ALTER TABLE v RENAME TO t_d" "HY000]: General error: 1 there is already another table or index with this name: t_d"
    al_fails "ALTER TABLE v RENAME TO V" "HY000]: General error: 1 there is already another table or index with this name: V"
    al_fails "ALTER TABLE sqlite_master RENAME TO x" "HY000]: General error: 1 table sqlite_master may not be altered"
    al_fails "ALTER TABLE sqlite_sequence RENAME TO x" "HY000]: General error: 1 table sqlite_sequence may not be altered"
    al_fails "ALTER TABLE v RENAME TO sqlite_x" "HY000]: General error: 1 object name reserved for internal use: sqlite_x"
}

test_alter_rename_column_rewrites_what_sqlite3_rewrites() {
    # the definition, keys, CHECKs, foreign keys here and in other tables, the indexes; a new
    # name written bare stays bare where the old one was bare
    local to
    for to in 'a TO aa' 'COLUMN a TO "A A"' 'd TO dd' '"b c" TO bc' 'a TO A' 'id TO rowid' 'a TO "c""d"' 'a TO [e]' 'a TO a'; do
        al_fresh "$AL_KEYS"
        al_same "ALTER TABLE t RENAME $to"
    done
    al_fresh "$AL_KEYS"
    al_same "ALTER TABLE t RENAME COLUMN a TO code; INSERT INTO u (x) VALUES ('y'); UPDATE t SET \"b c\" = 5 WHERE code = 'x'"
    al_rows_same "SELECT code, \"b c\", d FROM t WHERE code = 'x'"
    al_fails "INSERT INTO u (y) VALUES ('nope')" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    al_fails "INSERT INTO t (code, d) VALUES ('q', 10)" "23000]: Integrity constraint violation: 19 CHECK constraint failed: t.d < 10 and code != 'a'"
    al_fails "ALTER TABLE t RENAME COLUMN nope TO x" 'HY000]: General error: 1 no such column: "nope"'
    al_fails "ALTER TABLE t RENAME COLUMN [nope] TO x" 'HY000]: General error: 1 no such column: "[nope]"'
    al_fails "ALTER TABLE t RENAME COLUMN code TO D" "HY000]: General error: 1 error in table t after rename: duplicate column name: d"
    al_fails "ALTER TABLE t RENAME COLUMN d TO Code" "HY000]: General error: 1 error in table t after rename: duplicate column name: Code"
    al_fails "ALTER TABLE nope RENAME COLUMN a TO b" "HY000]: General error: 1 no such table: nope"
    al_fails "ALTER TABLE sqlite_schema RENAME COLUMN sql TO b" "HY000]: General error: 1 table sqlite_master may not be altered"
}

test_alter_add_column_with_sqlite3s_restrictions() {
    al_fresh "$AL_KEYS"
    al_same "ALTER TABLE t ADD COLUMN e text"
    al_same "ALTER TABLE t ADD f text default 'x' not null;  "
    al_refused "ALTER TABLE t ADD COLUMN g collate nocase" "add a column to t because of a column with a collation other than BINARY"
    al_same "ALTER TABLE t ADD COLUMN h references t(a) default NULL"
    al_same "ALTER TABLE t ADD COLUMN i int constraint pos check (i is null or i > 0)"
    al_fails "ALTER TABLE t ADD COLUMN a" "HY000]: General error: 1 duplicate column name: a"
    al_fails "ALTER TABLE t ADD COLUMN j integer primary key" "HY000]: General error: 1 Cannot add a PRIMARY KEY column"
    al_fails "ALTER TABLE t ADD COLUMN j unique" "HY000]: General error: 1 Cannot add a UNIQUE column"
    # these only where there are rows, as SQLite's raise(ABORT) reports them
    al_fails "ALTER TABLE t ADD COLUMN j not null" "23000]: Integrity constraint violation: 19 Cannot add a NOT NULL column with default value NULL"
    al_fails "ALTER TABLE t ADD COLUMN j default current_timestamp" "23000]: Integrity constraint violation: 19 Cannot add a column with non-constant default"
    al_fails "ALTER TABLE t ADD COLUMN j default (1 + 2)" "23000]: Integrity constraint violation: 19 Cannot add a column with non-constant default"
    al_fails "ALTER TABLE t ADD COLUMN j references u default 3" "23000]: Integrity constraint violation: 19 Cannot add a REFERENCES column with non-NULL default value"
    al_fails "ALTER TABLE t ADD COLUMN j default 0 check (j > 0)" "23000]: Integrity constraint violation: 19 CHECK constraint failed"
    al_fails "ALTER TABLE nope ADD COLUMN j" "HY000]: General error: 1 no such table: nope"
    al_same "DELETE FROM u; DELETE FROM t; ALTER TABLE t ADD COLUMN j not null; ALTER TABLE t ADD COLUMN k default current_timestamp"
    al_same "INSERT INTO t (a, j, k) VALUES ('m', 1, 'now')"
    # rows written before the column read its DEFAULT with the column's affinity
    al_fresh "CREATE TABLE r (id integer primary key, a); INSERT INTO r (a) VALUES (1), (2)"
    al_same "ALTER TABLE r ADD COLUMN x real default 3; ALTER TABLE r ADD COLUMN y text default 5; ALTER TABLE r ADD COLUMN z integer not null default '0'; ALTER TABLE r ADD COLUMN w default -4.5; ALTER TABLE r ADD COLUMN v default 'it''s'"
    al_rows_same "SELECT * FROM r"
    al_rows_same "SELECT id FROM r WHERE x = 3 AND y = '5' AND z = 0 AND w < 0"
    al_same "INSERT INTO r (a, x) VALUES (3, 1.5); UPDATE r SET y = 'six' WHERE id = 1"
    al_rows_same "SELECT * FROM r"
}

test_alter_drop_column_rewrites_every_row() {
    local pad
    pad=$(printf 'x%.0s' $(seq 3000))
    al_fresh "CREATE TABLE t (id integer primary key, a text unique, \"b c\" int check (\"b c\" > 0), [d] default 4, e real, f, g text check (g != 'x') -- trailing
        , h int not null default 0 /* comment */, big, foreign key (f) references t(a), check (d < 10)); CREATE INDEX t_g on t (g);
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300)
        INSERT INTO t (a, \"b c\", e, g, big) SELECT 'a' || i, i, i / 2.0, 'g' || (i % 7), CASE WHEN i % 3 = 0 THEN '$pad' || i ELSE i END FROM n;"
    al_same "ALTER TABLE t DROP COLUMN big"
    al_same "ALTER TABLE t ADD COLUMN late default 'L'; ALTER TABLE t DROP h; ALTER TABLE t DROP COLUMN \"b c\""
    al_rows_same "SELECT * FROM t WHERE id = 1 OR id = 150 OR id = 300"
    al_same "ALTER TABLE t DROP COLUMN e; ALTER TABLE t DROP COLUMN late; INSERT INTO t (a, g) VALUES ('new', 'n')"
    al_fails "ALTER TABLE t DROP COLUMN d" "HY000]: General error: 1 error in table t after drop column: no such column: d"
    al_fails "ALTER TABLE t DROP COLUMN g" "HY000]: General error: 1 error in index t_g after drop column: no such column: g"
    al_fails "ALTER TABLE t DROP COLUMN f" 'HY000]: General error: 1 error in table t after drop column: unknown column "f" in foreign key definition'
    al_fails "ALTER TABLE t DROP COLUMN a" 'HY000]: General error: 1 cannot drop UNIQUE column: "a"'
    al_fails "ALTER TABLE t DROP COLUMN id" 'HY000]: General error: 1 cannot drop PRIMARY KEY column: "id"'
    al_fails "ALTER TABLE t DROP COLUMN nope" 'HY000]: General error: 1 no such column: "nope"'
    al_fresh "CREATE TABLE v (a); CREATE TABLE w (a, b primary key); CREATE TABLE x (a, b, primary key (a, b)); CREATE TABLE y (a, b, unique (a, b));
        CREATE TABLE z (a,b,c, constraint k check (a > 0)); CREATE TABLE q (a, b references z(c))"
    al_fails "ALTER TABLE v DROP COLUMN a" 'HY000]: General error: 1 cannot drop column "a": no other columns exist'
    al_fails "ALTER TABLE w DROP COLUMN b" 'HY000]: General error: 1 cannot drop PRIMARY KEY column: "b"'
    al_fails "ALTER TABLE x DROP COLUMN b" 'HY000]: General error: 1 cannot drop PRIMARY KEY column: "b"'
    al_fails "ALTER TABLE y DROP COLUMN b" "HY000]: General error: 1 error in table y after drop column: no such column: b"
    al_same "ALTER TABLE z DROP COLUMN c; ALTER TABLE q DROP COLUMN a"
    al_fails "ALTER TABLE z DROP COLUMN a" "HY000]: General error: 1 error in table z after drop column: no such column: a"
}

test_alter_views_and_triggers_are_left_alone() {
    al_fresh "CREATE TABLE t (id integer primary key, a, b); CREATE VIEW vv AS SELECT a FROM t; CREATE TABLE u (x);
        CREATE TRIGGER tu AFTER INSERT ON u BEGIN INSERT INTO t (a) VALUES (new.x); END;"
    al_fails "ALTER TABLE vv RENAME TO x" "HY000]: General error: 1 view vv may not be altered"
    al_fails "ALTER TABLE vv ADD COLUMN x" "HY000]: General error: 1 Cannot add a column to a view"
    al_fails "ALTER TABLE vv DROP COLUMN a" 'HY000]: General error: 1 cannot drop column from view "vv"'
    al_fails "ALTER TABLE vv RENAME COLUMN a TO b" 'HY000]: General error: 1 cannot rename columns of view "vv"'
    # sqlite3 would rewrite the view or the trigger; this driver does not, and says so
    al_refused "ALTER TABLE t RENAME TO w" "alter t: it does not rewrite the view vv, which uses it"
    al_refused "ALTER TABLE t DROP COLUMN b" "alter t: it does not rewrite the view vv, which uses it"
    al_refused "ALTER TABLE u RENAME COLUMN x TO y" "alter u: it does not rewrite the trigger tu, which uses it"
    al_refused "ALTER TABLE t ADD COLUMN c AS (a * 2)" "add a column to t because of a generated column"
    al_same "ALTER TABLE t ADD COLUMN c; ALTER TABLE u ADD COLUMN y default 1"
}

test_alter_inside_transactions_rolls_back_with_them() {
    al_fresh "CREATE TABLE t (id integer primary key autoincrement, a); INSERT INTO t (a) VALUES (1), (2)"
    al_same "BEGIN; ALTER TABLE t ADD COLUMN b default 1; ALTER TABLE t RENAME TO w; ROLLBACK"
    al_rows_same "SELECT * FROM t"
    al_same "SAVEPOINT s; ALTER TABLE t DROP COLUMN a; ROLLBACK TO s; ALTER TABLE t RENAME COLUMN a TO c; RELEASE s"
    al_same "BEGIN; ALTER TABLE t ADD COLUMN d default 7; INSERT INTO t (c, d) VALUES (3, 4); ALTER TABLE t RENAME TO w; INSERT INTO w (c) VALUES (5); COMMIT"
    al_rows_same "SELECT * FROM w"
    # a failing ALTER inside a transaction goes alone
    al_same "BEGIN; INSERT INTO w (c) VALUES (6); ALTER TABLE w ADD COLUMN e not null; INSERT INTO w (c) VALUES (7); COMMIT"
}

test_alter_a_serving_app_follows_schema_changes() {
    # columns come and go under a running app, by db:query and by sqlite3; each request sees
    # the schema as the cookie says it is
    rm -f "$AL_DB" "$AL_DB-journal"
    al_artisan migrate:fresh --seed >/dev/null 2>&1 || fail "migrate:fresh --seed failed"
    local base=$BASE
    serve_also $AL_PORT DB_CONNECTION=sqlite DB_DATABASE="$AL_DB" WORKERS=2
    BASE=http://127.0.0.1:$AL_PORT
    get /api/users/1
    assert_status 200
    al_artisan db:query "alter table \"users\" add column \"votes\" integer not null default '0'" >/dev/null
    sqlite3 "$AL_DB" "ALTER TABLE users ADD COLUMN score real default 2"
    get /api/users/1
    assert_status 200
    assert_see '"email":"test@example.com"'
    post '/api/users?email=alter@example.com' -d 'name=Alter'
    assert_status 201
    assert_equals '11|alter@example.com|0|2.0' "$(sqlite3 "$AL_DB" "SELECT id, email, votes, score FROM users WHERE id = 11")"
    al_artisan db:query "alter table users rename column score to rating; alter table users drop column votes" >/dev/null
    get /api/users/11
    assert_status 200
    assert_see '"name":"Alter"'
    sqlite3 "$AL_DB" "ALTER TABLE users DROP COLUMN rating"
    post '/api/users?email=after@example.com' -d 'name=After'
    assert_status 201
    al_artisan db:query "alter table users rename to people" >/dev/null
    get /api/users/1
    assert_status 500
    al_artisan db:query "alter table people rename to users" >/dev/null
    get /api/users/12
    assert_status 200
    assert_see '"name":"After"'
    stop_also
    BASE=$base
    assert_equals ok "$(sqlite3 "$AL_DB" 'PRAGMA integrity_check;')"
    assert_equals 'CREATE TABLE "users" ("id" integer primary key autoincrement not null, "name" varchar not null, "email" varchar not null, "password" varchar not null, "created_at" datetime, "updated_at" datetime)' \
        "$(sqlite3 "$AL_DB" "SELECT sql FROM sqlite_schema WHERE name = 'users'")"
    assert_equals 'users|12' "$(sqlite3 "$AL_DB" 'SELECT * FROM sqlite_sequence')"
}
