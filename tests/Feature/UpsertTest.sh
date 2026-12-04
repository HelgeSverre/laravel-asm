# tests/Feature/UpsertTest.sh: INSERT OR ..., REPLACE INTO, ON CONFLICT, INSERT ... SELECT and
# DEFAULT VALUES
#
# A script goes to db:query on one copy of a database and to sqlite3 with PRAGMA foreign_keys=ON
# on another; the two files must then dump the same (sqlite_sequence included) and pass PRAGMA
# integrity_check, db:query must report the rows sqlite3's changes() counts, and a statement that
# fails must fail in both, with SQLite's message.

UP_DB=$WORK/upsert.sqlite
UP_REF=$WORK/upsert-ref.sqlite

up_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$UP_DB" "$BIN" "$@"; }
up3() { sed 's/; /;\n/g' <<< "$1" | sqlite3 -cmd 'PRAGMA foreign_keys=ON' -nullvalue NULL "$UP_REF" 2>&1; }

up_fresh() { # up_fresh SCHEMA: both files start with it
    rm -f "$UP_DB" "$UP_DB-journal" "$UP_REF" "$UP_REF-journal"
    sqlite3 "$UP_DB" "$1"
    cp "$UP_DB" "$UP_REF"
}

up_same() { # up_same SCRIPT: db:query and sqlite3 run it; the files must match
    up_artisan db:query "$1" >/dev/null 2>&1
    up3 "$1" >/dev/null
    local ours theirs
    ours=$(sqlite3 "$UP_DB" .dump 2>&1)
    theirs=$(sqlite3 "$UP_REF" .dump 2>&1)
    [ "$ours" = "$theirs" ] || fail "${1:0:300}"$'\n'"        diff: $(diff <(echo "$theirs") <(echo "$ours") | head -8)"
    assert_equals ok "$(sqlite3 "$UP_DB" 'PRAGMA integrity_check;' 2>&1 | head -5)"
}

up_changes() { # up_changes SQL: as up_same, for one statement, and the rows changed must match too
    local ours theirs
    ours=$(up_artisan db:query "$1" 2>&1 | grep -o '[0-9]* rows\? changed' | grep -o '^[0-9]*')
    theirs=$(up3 "$1; SELECT changes()" | tail -1)
    assert_equals "$theirs" "$ours"
    up_same ""
}

up_fails() { # up_fails SQL MESSAGE: both refuse the statement with SQLite's message, and nothing changes
    local before
    before=$(sqlite3 "$UP_DB" .dump)
    assert_contains "$(up_artisan db:query "$1" 2>&1)" "SQLSTATE[$2 (Connection: sqlite"
    assert_contains "$(up3 "$1")" "${2#*: [0-9]* }"
    assert_equals "$before" "$(sqlite3 "$UP_DB" .dump)"
}

up_rows_same() { # up_rows_same SQL: db:query prints the rows sqlite3 prints
    local ours theirs
    ours=$(up_artisan db:query "$1" 2>&1 | sed -n '/^| /p' | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//')
    theirs=$(up3 "$1")
    assert_equals "$theirs" "$ours"
}

UP_T="CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, a TEXT UNIQUE, b INT NOT NULL DEFAULT 7,
        c INT CHECK (c IS NULL OR c > 0), d TEXT NOT NULL);
    CREATE TABLE u (x UNIQUE, y UNIQUE, z);
    INSERT INTO t VALUES (1, 'x', 1, 1, 'd1'), (2, 'y', 2, 2, 'd2');
    INSERT INTO u VALUES (1, 1, 'one'), (2, 2, 'two');"

test_upsert_or_actions_do_what_sqlite3_does() {
    local s
    for s in "INSERT OR IGNORE INTO t (a, d) VALUES ('x', 'n'), ('z', 'n')" \
        "INSERT OR IGNORE INTO t (a, d) VALUES ('q', NULL), ('z', 'n')" \
        "INSERT OR IGNORE INTO t (a, c, d) VALUES ('q', -1, 'n'), ('z', 5, 'n')" \
        "INSERT OR IGNORE INTO t (a, b, d) VALUES ('p', NULL, 'n')" \
        "INSERT OR IGNORE INTO t (id, a, d) VALUES (1, 'q', 'n'), (9, 'z', 'n')" \
        "INSERT OR IGNORE INTO u VALUES (1, 2, 'a'), (3, 1, 'b'), (4, 4, 'c')" \
        "INSERT OR REPLACE INTO t (a, d) VALUES ('x', 'n')" \
        "INSERT OR REPLACE INTO t (id, a, d) VALUES (1, 'y', 'n')" \
        "INSERT OR REPLACE INTO t (id, a, d) VALUES (1, 'y', 'n'), (5, 'x', 'm')" \
        "INSERT OR REPLACE INTO t (a, b, d) VALUES ('x', NULL, 'n')" \
        "INSERT OR REPLACE INTO u VALUES (1, 2, 'both')" \
        "REPLACE INTO t (a, d) VALUES ('y', 'r')" \
        "INSERT OR ABORT INTO t (a, d) VALUES ('p', 'n'), ('q', 'n')"; do
        up_fresh "$UP_T"
        up_changes "$s"
    done
    # FAIL keeps the rows before the one that failed, and leaves sqlite_sequence alone
    up_fresh "$UP_T"
    up_same "INSERT OR FAIL INTO t (a, d) VALUES ('p', 'n'), ('x', 'n'), ('q', 'n')"
    up_same "INSERT OR FAIL INTO t (a, d) VALUES ('r', 'n'), ('s', NULL)"
    up_same "INSERT OR FAIL INTO t (a, c, d) VALUES ('t', 1, 'n'), ('v', 0, 'n')"
    up_same "INSERT OR ROLLBACK INTO t (a, d) VALUES ('w', 'n'), ('x', 'n')"
    up_same "INSERT OR ABORT INTO t (a, d) VALUES ('w', 'n'), ('x', 'n')"
    up_same "INSERT OR IGNORE INTO t (a, d) VALUES ('w', 'n'), ('x', 'n')"
    up_rows_same "SELECT * FROM t"
    up_fails "INSERT OR REPLACE INTO t (a, d) VALUES ('q', NULL)" "23000]: Integrity constraint violation: 19 NOT NULL constraint failed: t.d"
    up_fails "INSERT OR REPLACE INTO t (a, c, d) VALUES ('q', -1, 'n')" "23000]: Integrity constraint violation: 19 CHECK constraint failed: c IS NULL OR c > 0"
    up_fails "INSERT OR FAIL INTO t (a, d) VALUES ('x', 'n')" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.a"
    up_fails "INSERT OR ROLLBACK INTO t (id, a, d) VALUES (1, 'n', 'n')" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.id"
    # two UNIQUE constraints broken at once: SQLite names the one declared last
    up_fails "INSERT INTO u VALUES (1, 2, 'a')" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: u.y"
    up_fails "UPDATE u SET x = 2, y = 2 WHERE x = 1" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: u.y"
    up_fails "INSERT OR SOMETHING INTO t (a, d) VALUES ('x', 'n')" 'HY000]: General error: 1 near "SOMETHING": syntax error'
}

test_upsert_on_conflict_does_what_sqlite3_does() {
    local s
    for s in "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO NOTHING" \
        "INSERT INTO t (a, d) VALUES ('x', 'n'), ('z', 'm') ON CONFLICT DO NOTHING" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = excluded.d, c = excluded.b" \
        "INSERT INTO t AS old (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = excluded.d, c = old.b" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = excluded.d WHERE excluded.d = 'zz'" \
        "INSERT INTO t (a, d) VALUES ('x', 'n'), ('y', 'm') ON CONFLICT (a) DO UPDATE SET d = excluded.d WHERE t.b = 1" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = excluded.id" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET id = 9" \
        "INSERT INTO t (a, d) VALUES ('x', 'n'), ('x', 'm') ON CONFLICT (a) DO UPDATE SET d = excluded.d" \
        "INSERT INTO t (id, a, d) VALUES (1, 'n', 'n') ON CONFLICT (id) DO UPDATE SET a = excluded.a" \
        "INSERT INTO t (id, a, d) VALUES (1, 'n', 'n') ON CONFLICT (rowid) DO NOTHING" \
        "INSERT INTO t (id, a, d) VALUES (1, 'x', 'n') ON CONFLICT (a) DO UPDATE SET d = 'a' ON CONFLICT (id) DO UPDATE SET d = 'i'" \
        "INSERT INTO t (id, a, d) VALUES (1, 'y', 'n') ON CONFLICT (a) DO UPDATE SET d = 'a' ON CONFLICT (id) DO UPDATE SET d = 'i'" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = 'first' ON CONFLICT (a) DO UPDATE SET d = 'second'" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT DO UPDATE SET d = 'u'" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT DO UPDATE SET d = 'u' WHERE 0" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (A) DO UPDATE SET D = EXCLUDED.D" \
        "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) WHERE a > 'a' DO NOTHING" \
        "INSERT OR REPLACE INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO NOTHING" \
        "INSERT OR IGNORE INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = 'u'" \
        "INSERT INTO u VALUES (1, 2, 'new') ON CONFLICT (y) DO UPDATE SET z = excluded.z" \
        "INSERT INTO u VALUES (1, 9, 'new') ON CONFLICT (y) DO UPDATE SET z = excluded.z ON CONFLICT (x) DO NOTHING" \
        "INSERT INTO u VALUES (5, 1, 'new') ON CONFLICT (y) DO UPDATE SET x = 7"; do
        up_fresh "$UP_T"
        up_changes "$s"
    done
    # the column list in any order; a non-integer PRIMARY KEY is a UNIQUE index; rowid tables
    up_fresh "CREATE TABLE p (a, b, c, UNIQUE (b, a)); CREATE TABLE k (name TEXT PRIMARY KEY, n INT); CREATE TABLE r (a, b);
        INSERT INTO p VALUES (1, 1, 1); INSERT INTO k VALUES ('a', 1); INSERT INTO r VALUES (1, 1);"
    up_same "INSERT INTO p VALUES (1, 1, 2) ON CONFLICT (a, b) DO UPDATE SET c = excluded.c"
    up_same "INSERT INTO k VALUES ('a', 2), ('b', 3) ON CONFLICT (name) DO UPDATE SET n = excluded.n"
    up_same "INSERT INTO r VALUES (1, 1) ON CONFLICT (rowid) DO NOTHING"
    up_same "INSERT INTO r (rowid, a) VALUES (1, 5) ON CONFLICT (rowid) DO UPDATE SET b = excluded.a"
    up_rows_same "SELECT rowid, a, b FROM r"
    # as Laravel's query builder writes upsert(), with bindings
    up_fresh "CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL UNIQUE, name TEXT, updated_at TEXT);
        INSERT INTO users (email, name) VALUES ('a@x', 'A'), ('b@x', 'B');"
    up_artisan db:query 'insert into "users" ("email", "name", "updated_at") values (?, ?, ?), (?, ?, ?) on conflict ("email") do update set "name" = "excluded"."name", "updated_at" = "excluded"."updated_at"' \
        a@x Ann 2026-01-02 c@x Cy 2026-01-03 >/dev/null 2>&1
    up3 "insert into users (email, name, updated_at) values ('a@x', 'Ann', '2026-01-02'), ('c@x', 'Cy', '2026-01-03') on conflict (email) do update set name = excluded.name, updated_at = excluded.updated_at" >/dev/null
    up_same ""
    up_same "insert or ignore into \"users\" (\"email\", \"name\") values ('b@x', 'Nope'), ('d@x', 'Di')"
}

test_upsert_insert_select_and_default_values() {
    up_fresh "$UP_T CREATE TABLE v (a, b DEFAULT 'b', n INTEGER PRIMARY KEY);"
    up_changes "INSERT INTO v (a) SELECT a FROM t"
    up_changes "INSERT INTO v SELECT a, b, NULL FROM v WHERE a = 'x' ORDER BY n DESC LIMIT 1"
    up_changes "INSERT INTO v (n, a) SELECT n, a FROM v WHERE n > 2 ON CONFLICT DO NOTHING"
    up_changes "INSERT INTO v (n, a) SELECT n, 'again' FROM v WHERE 1 ON CONFLICT (n) DO UPDATE SET a = excluded.a"
    up_changes "INSERT INTO v SELECT a, b, NULL FROM v"
    up_changes "INSERT INTO v (a) SELECT count(*) FROM v"
    up_changes "INSERT INTO v (a, b) SELECT 'lit', 2"
    up_changes "INSERT INTO t (a, d) SELECT a, 'dup' FROM t WHERE 1 ON CONFLICT (a) DO UPDATE SET d = excluded.d"
    up_changes "INSERT INTO v DEFAULT VALUES"
    up_changes "INSERT INTO t (a, d) SELECT a, b FROM v WHERE n = 1"
    up_rows_same "SELECT * FROM v"
    up_fails "INSERT INTO v (a, b) SELECT a FROM t" "HY000]: General error: 1 1 values for 2 columns"
    up_fails "INSERT INTO v SELECT a, d FROM t" "HY000]: General error: 1 table v has 3 columns but 2 values were supplied"
    up_fails "INSERT INTO t SELECT * FROM t" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.id"
    up_fails "INSERT INTO t DEFAULT VALUES" "23000]: Integrity constraint violation: 19 NOT NULL constraint failed: t.d"
    up_fails "INSERT INTO v (a) DEFAULT VALUES" "HY000]: General error: 1 0 values for 1 columns"
    up_fails "INSERT INTO nope SELECT * FROM t" "HY000]: General error: 1 no such table: nope"
    up_fails "INSERT INTO v SELECT * FROM nope" "HY000]: General error: 1 no such table: nope"
    # bindings, in order, in the SELECT and in the clause
    up_artisan db:query "insert into v (a, b) select ?, ? from t where a = ? on conflict (n) do nothing" q1 q2 x >/dev/null 2>&1
    up3 "insert into v (a, b) select 'q1', 'q2' from t where a = 'x' on conflict (n) do nothing" >/dev/null
    up_same ""
}

test_upsert_expressions_do_what_sqlite3_does() {
    local s
    for s in "INSERT INTO k VALUES ('a', 5) ON CONFLICT (name) DO UPDATE SET n = n + 1" \
        "INSERT INTO k VALUES ('a', 5), ('b', 7) ON CONFLICT (name) DO UPDATE SET n = excluded.n + n" \
        "INSERT INTO k VALUES ('a', 5), ('c', 6) ON CONFLICT (name) DO UPDATE SET n = n * 2 WHERE excluded.n % 2 = 1 AND abs(n) < 10" \
        "INSERT INTO k VALUES ('a', 5) ON CONFLICT (name) DO UPDATE SET n = (SELECT max(n) FROM k) * 10 + excluded.n" \
        "INSERT INTO k VALUES ('a', 5) ON CONFLICT (name) DO UPDATE SET n = (SELECT max(j.n) FROM k AS j WHERE j.name > 'b'), name = excluded.name || upper('x')" \
        "INSERT INTO k VALUES ('a', 5), ('c', 1) ON CONFLICT (name) DO UPDATE SET n = (SELECT group_concat(j.name || excluded.n) FROM k AS j WHERE j.n < excluded.n + n)" \
        "INSERT INTO k VALUES ('a', 5) ON CONFLICT (name) DO UPDATE SET n = 0 WHERE EXISTS (SELECT 1 FROM k AS j WHERE j.n = excluded.n - 2)" \
        "INSERT INTO k (name, n) SELECT name, n + 10 FROM k WHERE true ON CONFLICT (name) DO UPDATE SET n = excluded.n - n"; do
        up_fresh "CREATE TABLE k (name TEXT PRIMARY KEY, n INT); INSERT INTO k VALUES ('a', 1), ('c', 3);"
        up_changes "$s"
    done
    up_fresh "CREATE TABLE d (id INTEGER PRIMARY KEY, a INT DEFAULT (2 + 3), b TEXT DEFAULT ('x' || upper('y')),
        c DEFAULT (abs(-4) * 2.5), e DEFAULT (CASE WHEN 1 < 2 THEN 'lt' END));"
    up_same "INSERT INTO d (id) VALUES (1); INSERT INTO d DEFAULT VALUES; INSERT INTO d (a) VALUES (9)"
    up_rows_same "SELECT id, a, b, c, e FROM d"
    up_fresh "CREATE TABLE k (name TEXT PRIMARY KEY, n INT); INSERT INTO k VALUES ('a', 1);"
    up_fails "INSERT INTO k VALUES ('a', 5) ON CONFLICT (name) DO UPDATE SET n = (SELECT excluded.zz)" "HY000]: General error: 1 no such column: excluded.zz"
}

test_upsert_errors_are_the_errors_sqlite3_gives() {
    up_fresh "$UP_T"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (d) DO NOTHING" "HY000]: General error: 1 ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a, a) DO NOTHING" "HY000]: General error: 1 ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (zz) DO NOTHING" "HY000]: General error: 1 no such column: zz"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET zz = 1" "HY000]: General error: 1 no such column: zz"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = excluded.zz" "HY000]: General error: 1 no such column: excluded.zz"
    up_fails "INSERT INTO t AS o (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = t.d" "HY000]: General error: 1 no such column: t.d"
    up_fails "INSERT INTO t (a, d) VALUES ('x', excluded.d)" "HY000]: General error: 1 no such column: excluded.d"
    up_fails "SELECT excluded.a FROM t" "HY000]: General error: 1 no such column: excluded.a"
    up_fails "UPDATE t SET a = excluded.a" "HY000]: General error: 1 no such column: excluded.a"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT DO NOTHING ON CONFLICT (a) DO NOTHING" 'HY000]: General error: 1 near "ON": syntax error'
    up_fails "INSERT INTO t DEFAULT VALUES ON CONFLICT DO NOTHING" 'HY000]: General error: 1 near "ON": syntax error'
    up_fails "INSERT INTO t SELECT * FROM t ON CONFLICT DO NOTHING" 'HY000]: General error: 1 near "DO": syntax error'
    up_fails "INSERT INTO t x (a, d) VALUES ('x', 'n')" 'HY000]: General error: 1 near "x": syntax error'
    # a conflict in what DO UPDATE writes is not resolved again: it fails the statement
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET a = 'y'" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.a"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET d = NULL" "23000]: Integrity constraint violation: 19 NOT NULL constraint failed: t.d"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (a) DO UPDATE SET c = -1" "23000]: Integrity constraint violation: 19 CHECK constraint failed: c IS NULL OR c > 0"
    # and a conflict the clause does not name fails as INSERT's would
    up_fails "INSERT INTO t (id, a, d) VALUES (1, 'q', 'n') ON CONFLICT (a) DO NOTHING" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.id"
    up_fails "INSERT INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (id) DO NOTHING" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.a"
    up_fails "INSERT OR FAIL INTO t (a, d) VALUES ('x', 'n') ON CONFLICT (id) DO UPDATE SET d = 'u'" "23000]: Integrity constraint violation: 19 UNIQUE constraint failed: t.a"
}

test_upsert_fail_and_rollback_inside_transactions() {
    up_fresh "$UP_T"
    # FAIL: the rows before stay in the transaction; ROLLBACK: the transaction is gone, so the
    # COMMIT after it has nothing to commit
    up_same "BEGIN; INSERT INTO t (a, d) VALUES ('p', 'n'); INSERT OR FAIL INTO t (a, d) VALUES ('o', 'n'), ('x', 'n'); COMMIT"
    up_same "BEGIN; INSERT INTO t (a, d) VALUES ('q', 'n'); INSERT OR ROLLBACK INTO t (a, d) VALUES ('r', 'n'), ('x', 'n'); COMMIT"
    assert_contains "$(up_artisan db:query "BEGIN; INSERT OR ROLLBACK INTO t (a, d) VALUES ('x', 'n'); COMMIT" 2>&1)" 'cannot commit - no transaction is active'
    up_same "BEGIN; INSERT INTO t (a, d) VALUES ('s', 'n'); INSERT OR ABORT INTO t (a, d) VALUES ('u', 'n'), ('x', 'n'); COMMIT"
    up_same "SAVEPOINT a; INSERT OR FAIL INTO t (a, d) VALUES ('v', 'n'), ('x', 'n'); ROLLBACK TO a; INSERT OR IGNORE INTO t (a, d) VALUES ('w', 'n'), ('x', 'n'); RELEASE a"
    up_same "SAVEPOINT a; INSERT INTO t (a, d) VALUES ('y2', 'n'); SAVEPOINT b; INSERT OR ROLLBACK INTO t (a, d) VALUES ('x', 'n'); RELEASE a"
    up_same "BEGIN; INSERT OR REPLACE INTO t (a, d) VALUES ('x', 'r'); INSERT INTO t (a, d) VALUES ('z', 'n') ON CONFLICT DO NOTHING; ROLLBACK"
    up_rows_same "SELECT * FROM t"
    sqlite3 "$UP_DB" 'BEGIN IMMEDIATE; ROLLBACK;' || fail 'a lock was kept'
}

test_upsert_replace_runs_foreign_key_actions() {
    up_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY, k TEXT UNIQUE);
        CREATE TABLE c (id INTEGER PRIMARY KEY, p INTEGER REFERENCES p ON DELETE CASCADE);
        CREATE TABLE n (id INTEGER PRIMARY KEY, k TEXT REFERENCES p(k));
        CREATE TABLE s (id INTEGER PRIMARY KEY, p INTEGER REFERENCES p ON DELETE SET NULL);
        INSERT INTO p VALUES (1, 'a'), (2, 'b'), (3, 'c'); INSERT INTO c VALUES (1, 1), (2, 2);
        INSERT INTO n VALUES (1, 'a'); INSERT INTO s VALUES (1, 3);"
    up_same "INSERT OR REPLACE INTO p VALUES (2, 'b2')"                 # CASCADE: the child goes
    up_same "REPLACE INTO p VALUES (4, 'a')"                            # the key is back: nothing broken
    up_same "INSERT OR REPLACE INTO p VALUES (3, 'z')"                  # SET NULL
    up_fails "INSERT OR REPLACE INTO p VALUES (4, 'q')" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    up_fails "INSERT OR IGNORE INTO c VALUES (9, 9)" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    up_same "INSERT INTO c VALUES (1, 4) ON CONFLICT (id) DO UPDATE SET p = excluded.p"
    up_same "INSERT INTO c VALUES (1, 2) ON CONFLICT (id) DO UPDATE SET p = excluded.p"
    up_fails "INSERT INTO c VALUES (1, 4) ON CONFLICT (id) DO UPDATE SET p = 9" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    up_rows_same "SELECT * FROM c"
}

test_upsert_writers_at_once_keep_one_row_per_key() {
    # four db:query processes and sqlite3 upsert the same 60 names at once, each statement a
    # transaction of its own: every name ends up in one row, written by one of them
    up_fresh "CREATE TABLE seen (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL, who TEXT, first TEXT);"
    local w i script pids=() sql
    for w in 1 2 3 4; do
        script=
        for i in $(seq 60); do
            case $(( (i + w) % 3 )) in
                0) sql="INSERT INTO seen (name, who, first) VALUES ('n$i', 'w$w', 'w$w') ON CONFLICT (name) DO UPDATE SET who = excluded.who" ;;
                1) sql="INSERT OR IGNORE INTO seen (name, who, first) VALUES ('n$i', 'w$w', 'w$w')" ;;
                2) sql="INSERT INTO seen (name, who, first) SELECT 'n$i', 'w$w', 'w$w' WHERE 1 ON CONFLICT DO NOTHING" ;;
            esac
            script+="$sql; "
        done
        up_artisan db:query "$script" > "$WORK/upsert-w$w" 2>&1 &
        pids+=($!)
    done
    script=
    for i in $(seq 60); do script+="INSERT INTO seen (name, who, first) VALUES ('n$i', 's', 's') ON CONFLICT (name) DO UPDATE SET who = 's';"$'\n'; done
    sqlite3 -cmd '.timeout 20000' "$UP_DB" <<< "$script" || fail 'sqlite3 could not write'
    for w in "${pids[@]}"; do wait "$w" || fail "a writer failed: $(grep -h ERROR "$WORK"/upsert-w* | head -3)"; done
    ! grep -q ERROR "$WORK"/upsert-w* || fail "a writer failed: $(grep -h ERROR "$WORK"/upsert-w* | head -3)"
    assert_equals ok "$(sqlite3 "$UP_DB" 'PRAGMA integrity_check;')"
    assert_equals 60 "$(sqlite3 "$UP_DB" 'SELECT count(*) FROM seen;')"
    assert_equals 60 "$(sqlite3 "$UP_DB" 'SELECT count(DISTINCT name) FROM seen;')"
    assert_equals 0 "$(sqlite3 "$UP_DB" "SELECT count(*) FROM seen WHERE who NOT IN ('w1', 'w2', 'w3', 'w4', 's') OR first NOT IN ('w1', 'w2', 'w3', 'w4', 's');")"
    # every rowid handed out is counted, whatever became of its row; none is handed out twice
    local seq
    seq=$(sqlite3 "$UP_DB" "SELECT seq FROM sqlite_sequence WHERE name = 'seen';")
    [ "$seq" -ge "$(sqlite3 "$UP_DB" 'SELECT max(id) FROM seen;')" ] || fail "sqlite_sequence is behind: $seq"
}
