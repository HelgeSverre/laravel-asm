# tests/Feature/DbFacadeTest.sh: the DB facade, through the example routes in
# app/Http/Controllers/Api/DirectoryController.s
#
# DB::select's JSON is compared with what `sqlite3 -json` prints for the same query, and every
# transaction is checked in the file afterwards: what it committed, what it took back, and that
# sqlite3 can write the moment the request is over.

dbf3() { sqlite3 -cmd '.timeout 10000' "$(db_file)" "$@"; }
dbf_sqlite_only() { [ "$DRIVER" = sqlite ] || { skip "the DB facade runs SQL"; return 1; }; }

test_db_select_gives_the_rows_sqlite3_gives() {
    dbf_sqlite_only || return
    get '/api/directory?after=3'
    assert_status 200
    assert_header 'Content-Type: application/json'
    local rows
    rows=$(dbf3 -json 'SELECT id, name, email FROM users WHERE id > 3 ORDER BY id LIMIT 5;' | tr -d '\n')
    assert_body_is "{\"total\":$(dbf3 'SELECT count(*) FROM users;'),\"users\":$rows}"
    get '/api/directory?after=nope'                     # $request->integer(): 0
    assert_contains "$BODY" '"users":[{"id":1,'
    get '/api/directory?after=100000'
    assert_contains "$BODY" '"users":[]}'
}

test_db_transaction_commits_its_work_and_a_nested_one_as_a_savepoint() {
    dbf_sqlite_only || return
    dbf3 "UPDATE users SET updated_at = '2000-01-01 00:00:00' WHERE id IN (2, 3);"
    local a b
    a=$(dbf3 'SELECT email FROM users WHERE id = 2;')
    b=$(dbf3 'SELECT email FROM users WHERE id = 3;')
    post /api/directory/swap-emails -d 'user=2&other=3'
    assert_status 200
    assert_body_is "$(dbf3 -json 'SELECT id, name, email FROM users WHERE id IN (2, 3) ORDER BY id;' | tr -d '\n')"
    assert_equals "$b $a" "$(dbf3 'SELECT email FROM users WHERE id IN (2, 3) ORDER BY id;' | tr '\n' ' ' | sed 's/ $//')"
    assert_equals 0 "$(dbf3 "SELECT count(*) FROM users WHERE id IN (2, 3) AND updated_at = '2000-01-01 00:00:00';")"
    post /api/directory/swap-emails -d 'user=3&other=2'        # and back, for the tests after this one
    assert_equals "$a $b" "$(dbf3 'SELECT email FROM users WHERE id IN (2, 3) ORDER BY id;' | tr '\n' ' ' | sed 's/ $//')"
    assert_equals ok "$(dbf3 'PRAGMA integrity_check;')"
}

test_db_transaction_takes_everything_back_when_the_callback_throws() {
    dbf_sqlite_only || return
    dbf3 "UPDATE users SET updated_at = '2000-01-01 00:00:00' WHERE id IN (2, 3);"
    local before
    before=$(dbf3 'SELECT * FROM users ORDER BY id;')
    post /api/directory/swap-emails -d 'user=2&other=99999'      # the 404 comes after two writes
    assert_status 404
    assert_equals "$before" "$(dbf3 'SELECT * FROM users ORDER BY id;')"
    sqlite3 "$(db_file)" "UPDATE users SET name = name WHERE id = 2;" || fail 'the request kept a lock'
    # a statement that fails inside the transaction: the whole transaction goes, with a 500
    local seq
    seq=$(dbf3 "SELECT seq FROM sqlite_sequence WHERE name = 'users';")
    dbf3 "INSERT INTO users (name, email, password) VALUES ('Blank', '', 'x');"
    post /api/directory/swap-emails -d 'user=2&other=3' -H 'Accept: application/json'
    assert_status 500
    assert_see "UNIQUE constraint failed: users.email (Connection: sqlite, SQL: update users set email = '' where id = 2)"
    dbf3 "DELETE FROM users WHERE email = ''; UPDATE sqlite_sequence SET seq = $seq WHERE name = 'users';"
    assert_equals "$before" "$(dbf3 'SELECT * FROM users ORDER BY id;')"
    sqlite3 "$(db_file)" "UPDATE users SET name = name WHERE id = 2;" || fail 'the request kept a lock'
    get /api/users/2                                            # and the worker carries on
    assert_status 200
    assert_equals ok "$(dbf3 'PRAGMA integrity_check;')"
}

test_db_transaction_tries_again_on_a_lock_and_then_gives_up() {
    dbf_sqlite_only || return
    local before start name
    before=$(dbf3 'SELECT email FROM users ORDER BY id;')
    name=$(dbf3 'SELECT name FROM users WHERE id = 5;')
    # sqlite3 holds RESERVED: each attempt reads, cannot write, and is rolled back at once
    { echo "BEGIN IMMEDIATE; UPDATE users SET name = 'held' WHERE id = 5;"; sleep 1.5; echo 'COMMIT;'; } |
        sqlite3 "$(db_file)" &
    local writer=$!
    sleep 0.3
    start=$(date +%s%N)
    post /api/directory/swap-emails -d 'user=2&other=3' -H 'Accept: application/json'
    assert_status 500
    assert_see 'database is locked'
    [ $(( ($(date +%s%N) - start) / 1000000 )) -lt 1000 ] || fail 'an attempt waited for the lock'
    wait $writer
    assert_equals "$before" "$(dbf3 'SELECT email FROM users ORDER BY id;')"
    assert_equals held "$(dbf3 'SELECT name FROM users WHERE id = 5;')"
    post /api/directory/swap-emails -d 'user=2&other=3'
    assert_status 200
    post /api/directory/swap-emails -d 'user=2&other=3'        # and back
    assert_equals "$before" "$(dbf3 'SELECT email FROM users ORDER BY id;')"
    dbf3 "UPDATE users SET name = '$name' WHERE id = 5;"
}

test_db_facade_on_the_flat_file_driver_is_a_500_that_says_why() {
    [ "$DRIVER" = files ] || { skip "the SQLite driver runs SQL"; return; }
    get /api/directory -H 'Accept: application/json'
    assert_status 500
    assert_see 'The DB facade needs DB_CONNECTION=sqlite: the flat-file driver does not run SQL.'
    post /api/directory/swap-emails -d 'user=2&other=3' -H 'Accept: application/json'
    assert_status 500
}
