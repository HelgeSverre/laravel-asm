# tests/Feature/TransactionTest.sh: BEGIN, COMMIT, ROLLBACK and savepoints on the SQLite driver
#
# A script goes to db:query on one copy of a database and to sqlite3 on another; the two files
# must then dump the same, and pass PRAGMA integrity_check. Locking is checked against a sqlite3
# process that holds its transaction open while db:query runs.

TX_DB=$WORK/tx.sqlite
TX_REF=$WORK/tx-ref.sqlite

tx_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$TX_DB" "$BIN" "$@"; }
tx3() { sqlite3 -cmd '.timeout 10000' -nullvalue NULL "$TX_DB" "$@"; }
tx_ok() { assert_equals ok "$(tx3 'PRAGMA integrity_check;' 2>&1 | head -5)"; }
tx_rows() { # tx_rows SQL: the rows of db:query's last table, as sqlite3 prints them
    tx_artisan db:query "$@" 2>&1 | sed -n '/^| /p' | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//'
}

tx_fresh() { # an items table of 60 rows with two indexes, one of them unique, in both files
    rm -f "$TX_DB" "$TX_DB-journal" "$TX_REF" "$TX_REF-journal"
    local i rows=()
    for i in $(seq 60); do rows+=("('n$i', $((i % 7)), '$(printf 'x%.0s' $(seq $((i % 5 * 40))))')"); done
    sqlite3 "$TX_DB" "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER, pad TEXT);
        CREATE UNIQUE INDEX items_name ON items (name);
        CREATE INDEX items_qty ON items (qty);
        INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]}");"
    cp "$TX_DB" "$TX_REF"
}

tx_same_as_sqlite3() { # tx_same_as_sqlite3 SCRIPT: db:query and sqlite3 run it; the files must match
    # sqlite3 gives up on the rest of a line after an error, and goes on with the next line: one
    # statement per line is how it runs what db:query runs
    tx_artisan db:query "$1" >/dev/null 2>&1
    sed 's/; /;\n/g' <<< "$1" | sqlite3 "$TX_REF" >/dev/null 2>&1
    local ours theirs
    ours=$(sqlite3 "$TX_DB" .dump 2>&1)
    theirs=$(sqlite3 "$TX_REF" .dump 2>&1)
    [ "$ours" = "$theirs" ] || fail "${1:0:300}"$'\n'"        diff: $(diff <(echo "$theirs") <(echo "$ours") | head -8)"
    tx_ok
}

test_txn_scripts_leave_the_file_sqlite3_leaves() {
    tx_fresh
    tx_same_as_sqlite3 "BEGIN; INSERT INTO items (name, qty) VALUES ('a', 1); UPDATE items SET qty = 10 WHERE id < 20; COMMIT;"
    tx_same_as_sqlite3 "BEGIN TRANSACTION; DELETE FROM items WHERE qty = 3; INSERT INTO items (name) VALUES ('b'); ROLLBACK TRANSACTION;"
    tx_same_as_sqlite3 "begin deferred; insert into items (name, qty) values ('c', 2); end;"
    tx_same_as_sqlite3 "begin immediate transaction; delete from items where qty in (0, 2, 4); commit transaction;"
    tx_same_as_sqlite3 "begin exclusive; update items set pad = 'short' where qty = 4; end transaction;"
    # a failing statement undoes only itself: the transaction and its other changes stay
    tx_same_as_sqlite3 "BEGIN; INSERT INTO items (name, qty) VALUES ('d', 5); INSERT INTO items (name) VALUES ('n1'); UPDATE items SET name = 'n3' WHERE id > 10; INSERT INTO items (name, qty) VALUES ('e', 6); COMMIT;"
    tx_same_as_sqlite3 "BEGIN; UPDATE items SET qty = NULL WHERE qty = 1; INSERT INTO items (qty) VALUES (1); DELETE FROM items WHERE qty IS NULL; COMMIT;"
    # ... also when it fails halfway, on pages earlier statements changed, and with overflow pages
    local big
    big=$(printf 'z%.0s' $(seq 3000))
    tx_same_as_sqlite3 "BEGIN; UPDATE items SET qty = 9 WHERE id < 30; UPDATE items SET name = 'zz' WHERE id > 10; INSERT INTO items (name) VALUES ('p1'), ('p2'), ('n5'); INSERT INTO items (name, pad) VALUES ('big', '$big'), ('n7', 'x'); INSERT INTO items (name, pad) VALUES ('big2', '$big'); COMMIT;"
    # schema changes commit and roll back with the rows
    tx_same_as_sqlite3 "BEGIN; CREATE TABLE t (x INTEGER PRIMARY KEY, y TEXT); INSERT INTO t (y) VALUES ('one'); CREATE INDEX t_y ON t (y); ROLLBACK; CREATE TABLE u (z); INSERT INTO u VALUES (1);"
    tx_same_as_sqlite3 "BEGIN; CREATE TABLE t (x INTEGER PRIMARY KEY, y TEXT); INSERT INTO t (y) VALUES ('one'), ('two'); DROP TABLE u; COMMIT;"
    tx_same_as_sqlite3 "BEGIN; DROP TABLE t; DROP INDEX items_qty; INSERT INTO items (name) VALUES ('f'); ROLLBACK; INSERT INTO t (y) VALUES ('three');"
    # enough rows to split pages, and a rollback of all of it
    local i rows=()
    for i in $(seq 400); do rows+=("('m$i', $((i % 9)), '$(printf 'y%.0s' $(seq $((i % 7 * 30))))')"); done
    tx_same_as_sqlite3 "BEGIN; INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]}"); DELETE FROM items WHERE qty IN (0, 3, 6); ROLLBACK;"
    tx_same_as_sqlite3 "BEGIN; INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]}"); DELETE FROM items WHERE qty IN (0, 3, 6); INSERT INTO items (name) VALUES ('m5'); COMMIT;"
    assert_equals "$(sqlite3 "$TX_REF" 'SELECT count(*) FROM items;')" "$(tx_rows 'select count(*) from items')"
}

test_txn_a_script_runs_on_past_a_failing_statement() {
    tx_fresh
    local out code
    out=$(tx_artisan db:query "begin; insert into items (name) values ('n1'); insert into items (name) values ('g'); commit; select name from items where name = 'g'" 2>&1)
    code=$?
    assert_equals 1 "$code"
    assert_contains "$out" "UNIQUE constraint failed: items.name (Connection: sqlite, SQL: insert into items (name) values ('n1'))"
    assert_equals g "$(tx3 "SELECT name FROM items WHERE name = 'g';")"
    out=$(tx_artisan db:query "insert into items (name) values ('h'); select count(*) from items" 2>&1)
    assert_equals 0 "$?"
    assert_contains "$out" '| 62       |'
}

test_txn_errors_are_the_errors_sqlite3_gives() {
    tx_fresh
    local sql msg
    while IFS='|' read -r sql msg; do
        assert_contains "$(tx_artisan db:query "$sql" 2>&1)" "SQLSTATE[HY000]: General error: 1 $msg"
        assert_contains "$(sqlite3 "$TX_REF" <<< "$sql" 2>&1)" "$msg"
    done <<'SQL'
commit|cannot commit - no transaction is active
end transaction|cannot commit - no transaction is active
rollback|cannot rollback - no transaction is active
begin; begin immediate|cannot start a transaction within a transaction
begin transaction nope nope|near "nope": syntax error
begin later|near "later": syntax error
SQL
    tx_ok
}

test_txn_rollback_leaves_the_file_as_it_was() {
    tx_fresh
    local before
    before=$(cksum < "$TX_DB")
    tx_artisan db:query "begin; insert into items (name) values ('r'); update items set qty = 99; delete from items where id < 30; create table r (x); insert into r values (1); create index items_pad on items (pad); rollback" >/dev/null 2>&1
    assert_equals "$before" "$(cksum < "$TX_DB")"
    tx_artisan db:query "begin; insert into items (name) values ('s'); drop index items_qty"   >/dev/null 2>&1   # never committed
    assert_equals "$before" "$(cksum < "$TX_DB")"
    [ -e "$TX_DB-journal" ] && fail 'a journal was left behind'
    tx3 "INSERT INTO items (name) VALUES ('after');"   # and the locks are gone
    assert_equals 61 "$(tx3 'SELECT count(*) FROM items;')"
    tx_ok
}

test_txn_other_processes_see_only_committed_rows() {
    tx_fresh
    # sqlite3 keeps a read transaction open across 1.5 s; the app's COMMIT waits for it to end
    { echo 'BEGIN; SELECT count(*) FROM items;'; sleep 1.5; echo 'SELECT count(*) FROM items; COMMIT;'; } |
        sqlite3 -cmd '.timeout 10000' "$TX_DB" > "$WORK/tx-reader" 2>&1 &
    local reader=$! out
    sleep 0.3
    out=$(tx_artisan db:query "begin; insert into items (name) values ('new'); select count(*) from items; commit" 2>&1)
    assert_equals 0 "$?"
    assert_contains "$out" '| 61       |'
    wait $reader
    assert_equals '60 60' "$(tr '\n' ' ' < "$WORK/tx-reader" | sed 's/ $//')"
    assert_equals 61 "$(tx3 'SELECT count(*) FROM items;')"
    # and the other way: rows sqlite3 has not committed are not there for the app
    { echo "BEGIN; INSERT INTO items (name) VALUES ('pending');"; sleep 1; echo 'COMMIT;'; } | sqlite3 "$TX_DB" &
    local writer=$!
    sleep 0.3
    assert_equals 61 "$(tx_rows 'select count(*) from items')"
    wait $writer
    assert_equals 62 "$(tx_rows 'select count(*) from items')"
    tx_ok
}

test_txn_a_deferred_transaction_cannot_upgrade_past_a_writer() {
    tx_fresh
    # sqlite3 holds RESERVED for 2 s. The app's transaction has read, so its first write fails at
    # once with SQLITE_BUSY, as sqlite3BtreeBeginTrans does: waiting could deadlock the two.
    { echo "BEGIN IMMEDIATE; INSERT INTO items (name) VALUES ('held');"; sleep 2; echo 'COMMIT;'; } | sqlite3 "$TX_DB" &
    local writer=$! out start
    sleep 0.3
    start=$(date +%s%N)
    out=$(tx_artisan db:query "begin; select count(*) from items; insert into items (name) values ('late'); commit" 2>&1)
    assert_equals 1 "$?"
    assert_contains "$out" "SQLSTATE[HY000]: General error: 5 database is locked (Connection: sqlite, SQL: insert into items (name) values ('late'))"
    [ $(( ($(date +%s%N) - start) / 1000000 )) -lt 1500 ] || fail 'the upgrade waited'
    # BEGIN IMMEDIATE waits for the lock instead, as a busy timeout does
    out=$(tx_artisan db:query "begin immediate; insert into items (name) values ('waited'); commit" 2>&1)
    assert_equals 0 "$?"
    wait $writer
    assert_equals 'held waited' "$(tx3 "SELECT name FROM items WHERE id > 60 ORDER BY id;" | tr '\n' ' ' | sed 's/ $//')"
    tx_ok
}

test_txn_db_query_hands_bindings_out_in_order() {
    tx_fresh
    local out
    out=$(tx_artisan db:query "insert into items (name, qty) values (?, ?); select name, qty from items where name = ?; select ?2 as a, ?1 as b" b1 7 b1 x y 2>&1)
    assert_equals 0 "$?"
    assert_contains "$out" '| b1   | 7   |'
    assert_contains "$out" '| y | x |'
    out=$(tx_artisan db:query "select ?; select ?" 1 2 3 2>&1)
    assert_equals 1 "$?"
    assert_contains "$out" 'SQLSTATE[HY000]: General error: 25 column index out of range'
    out=$(tx_artisan db:query "select ';' as a, 'it''s; fine' as \"b;\" -- a comment; with a semicolon
        ; /* ; */ select 2 as c;;" 2>&1)
    assert_contains "$out" "| ; | it's; fine |"
    assert_contains "$out" '| 2 |'
}

test_txn_savepoints_nest_as_sqlite3_nests_them() {
    tx_fresh
    # a SAVEPOINT outside a transaction starts one; releasing it commits
    tx_same_as_sqlite3 "SAVEPOINT a; INSERT INTO items (name) VALUES ('s1'); SAVEPOINT b; INSERT INTO items (name) VALUES ('s2'); ROLLBACK TO b; INSERT INTO items (name) VALUES ('s3'); RELEASE a;"
    tx_same_as_sqlite3 "BEGIN; INSERT INTO items (name) VALUES ('q1'); SAVEPOINT x; DELETE FROM items WHERE qty IN (1, 2); SAVEPOINT y; UPDATE items SET pad = 'p'; ROLLBACK TRANSACTION TO SAVEPOINT x; INSERT INTO items (name) VALUES ('q2'); RELEASE SAVEPOINT x; COMMIT;"
    # ROLLBACK TO keeps the savepoint open, and may run again
    tx_same_as_sqlite3 "SAVEPOINT a; INSERT INTO items (name) VALUES ('k1'); ROLLBACK TO a; INSERT INTO items (name) VALUES ('k2'); ROLLBACK TO a; INSERT INTO items (name) VALUES ('k3'); RELEASE a;"
    # the newest savepoint of a name is the one meant; names ignore case
    tx_same_as_sqlite3 "SAVEPOINT a; INSERT INTO items (name) VALUES ('d1'); SAVEPOINT A; INSERT INTO items (name) VALUES ('d2'); ROLLBACK TO a; RELEASE a; INSERT INTO items (name) VALUES ('d3'); RELEASE a;"
    # releasing an outer savepoint releases the ones inside it; ROLLBACK and COMMIT end them all
    tx_same_as_sqlite3 "SAVEPOINT a; SAVEPOINT b; INSERT INTO items (name) VALUES ('e1'); RELEASE a; INSERT INTO items (name) VALUES ('e2');"
    tx_same_as_sqlite3 "SAVEPOINT a; INSERT INTO items (name) VALUES ('f1'); SAVEPOINT b; ROLLBACK; INSERT INTO items (name) VALUES ('f2');"
    tx_same_as_sqlite3 "BEGIN; SAVEPOINT a; INSERT INTO items (name) VALUES ('g1'); SAVEPOINT b; COMMIT; INSERT INTO items (name) VALUES ('g2');"
    # inside BEGIN, releasing the outermost savepoint does not commit
    tx_same_as_sqlite3 "BEGIN; SAVEPOINT a; INSERT INTO items (name) VALUES ('h1'); RELEASE a; ROLLBACK;"
    # schema changes, page splits and failing statements inside savepoints
    tx_same_as_sqlite3 "SAVEPOINT a; CREATE TABLE sp (x INTEGER PRIMARY KEY, y TEXT); SAVEPOINT b; INSERT INTO sp (y) VALUES ('1'); CREATE INDEX sp_y ON sp (y); ROLLBACK TO b; INSERT INTO sp (y) VALUES ('2'); RELEASE a;"
    local i rows=()
    for i in $(seq 300); do rows+=("('w$i', $((i % 9)), '$(printf 'v%.0s' $(seq $((i % 6 * 50))))')"); done
    tx_same_as_sqlite3 "BEGIN; SAVEPOINT one; INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]:0:150}"); SAVEPOINT two; INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]:150}"); DELETE FROM items WHERE qty IN (2, 5); INSERT INTO items (name) VALUES ('w9'); ROLLBACK TO two; DELETE FROM items WHERE qty = 7; UPDATE items SET name = 'w1' WHERE qty = 8; RELEASE one; COMMIT;"
    tx_same_as_sqlite3 "SAVEPOINT a; DROP TABLE sp; DELETE FROM items WHERE qty IN (0, 1, 3); SAVEPOINT b; INSERT INTO items (name, qty, pad) VALUES $(IFS=,; echo "${rows[*]:0:100}"); ROLLBACK TO a; INSERT INTO sp (y) VALUES ('3'); RELEASE a;"
    assert_equals "$(sqlite3 "$TX_REF" 'SELECT count(*) FROM items;')" "$(tx_rows 'select count(*) from items')"
}

test_txn_savepoint_errors_are_the_errors_sqlite3_gives() {
    tx_fresh
    local sql msg
    while IFS='|' read -r sql msg; do
        assert_contains "$(tx_artisan db:query "$sql" 2>&1)" "SQLSTATE[HY000]: General error: 1 $msg"
        assert_contains "$(sqlite3 "$TX_REF" <<< "$sql" 2>&1)" "$msg"
    done <<'SQL'
release nope|no such savepoint: nope
rollback to nope|no such savepoint: nope
savepoint a; rollback to b|no such savepoint: b
begin; savepoint a; release a; release a|no such savepoint: a
savepoint|incomplete input
release savepoint|incomplete input
SQL
    tx_ok
}
