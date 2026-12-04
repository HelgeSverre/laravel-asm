# tests/Feature/ConstraintTest.sh: CHECK and FOREIGN KEY constraints, and the PRAGMAs about them
#
# A script goes to db:query on one copy of a database and to sqlite3 with PRAGMA foreign_keys=ON
# on another; the two files must then dump the same and pass PRAGMA integrity_check, and a
# statement that fails must fail in both, with SQLite's message.

CK_DB=$WORK/ck.sqlite
CK_REF=$WORK/ck-ref.sqlite

ck_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$CK_DB" "$BIN" "$@"; }
ck3() { sed 's/; /;\n/g' <<< "$1" | sqlite3 -cmd 'PRAGMA foreign_keys=ON' -nullvalue NULL "$CK_REF" 2>&1; }

ck_fresh() { # ck_fresh SCHEMA: both files start with it
    rm -f "$CK_DB" "$CK_DB-journal" "$CK_REF" "$CK_REF-journal"
    sqlite3 "$CK_DB" "$1"
    cp "$CK_DB" "$CK_REF"
}

ck_same() { # ck_same SCRIPT: db:query and sqlite3 run it; the files must match
    ck_artisan db:query "$1" >/dev/null 2>&1
    ck3 "$1" >/dev/null
    local ours theirs
    ours=$(sqlite3 "$CK_DB" .dump 2>&1)
    theirs=$(sqlite3 "$CK_REF" .dump 2>&1)
    [ "$ours" = "$theirs" ] || fail "${1:0:300}"$'\n'"        diff: $(diff <(echo "$theirs") <(echo "$ours") | head -8)"
    assert_equals ok "$(sqlite3 "$CK_DB" 'PRAGMA integrity_check;' 2>&1 | head -5)"
}

ck_fails() { # ck_fails SQL MESSAGE: both refuse the statement with SQLite's message, and nothing changes
    local before
    before=$(sqlite3 "$CK_DB" .dump)
    assert_contains "$(ck_artisan db:query "$1" 2>&1)" "SQLSTATE[$2"
    assert_contains "$(ck3 "$1")" "${2#*: [0-9]* }"
    assert_equals "$before" "$(sqlite3 "$CK_DB" .dump)"
}

ck_rows_same() { # ck_rows_same SQL: db:query prints the rows sqlite3 prints
    local ours theirs
    ours=$(ck_artisan db:query "$1" 2>&1 | sed -n '/^| /p' | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//')
    theirs=$(ck3 "$1")
    assert_equals "$theirs" "$ours"
}

CK_FAMILY="CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);
    CREATE TABLE books (id INTEGER PRIMARY KEY, author_id INTEGER REFERENCES authors ON DELETE CASCADE ON UPDATE CASCADE, title TEXT UNIQUE, pages INTEGER CHECK (pages > 0));
    CREATE TABLE chapters (id INTEGER PRIMARY KEY, book TEXT REFERENCES books(title) ON DELETE CASCADE ON UPDATE CASCADE, n INTEGER, pad TEXT);
    CREATE INDEX chapters_book ON chapters (book);
    CREATE TABLE notes (id INTEGER PRIMARY KEY, author_id INTEGER DEFAULT 2 REFERENCES authors ON DELETE SET DEFAULT, editor_id INTEGER REFERENCES authors(id) ON DELETE SET NULL, body TEXT);
    CREATE TABLE loans (id INTEGER PRIMARY KEY, book_id INTEGER NOT NULL REFERENCES books ON DELETE RESTRICT);"

ck_family() { # three authors, their books and chapters, and notes on them
    ck_fresh "$CK_FAMILY"
    local pad i rows=()
    pad=$(printf 'p%.0s' $(seq 1500))
    for i in $(seq 40); do rows+=("('t$((i % 6))', $i, '$([ $((i % 9)) = 0 ] && echo "$pad")')"); done
    ck_same "INSERT INTO authors VALUES (1, 'Ann'), (2, 'Bo'), (3, 'Cy'); INSERT INTO books VALUES (10, 1, 't0', 100), (11, 1, 't1', 200), (12, 2, 't2', 300), (13, 3, 't3', 50), (14, NULL, 't4', 10), (15, 2, 't5', 20); INSERT INTO chapters (book, n, pad) VALUES $(IFS=,; echo "${rows[*]}"); INSERT INTO notes (author_id, editor_id, body) VALUES (1, 1, 'a'), (3, 1, 'b'), (1, 3, 'c'), (NULL, NULL, 'd')"
}

test_constraints_check_fails_as_sqlite3_fails() {
    ck_fresh "CREATE TABLE t (id INTEGER PRIMARY KEY, x INT CHECK (x > 0), y INT CONSTRAINT y_small CHECK (y < 10), z TEXT, CHECK (z IN ('a', 'b') OR z IS NULL), CONSTRAINT both_set CHECK (x IS NOT NULL OR y IS NULL));"
    ck_fails "INSERT INTO t (x) VALUES (-1)" "23000]: Integrity constraint violation: 19 CHECK constraint failed: x > 0"
    ck_fails "INSERT INTO t (x, y) VALUES (1, 11)" "23000]: Integrity constraint violation: 19 CHECK constraint failed: y_small"
    ck_fails "INSERT INTO t (x, z) VALUES (1, 'c')" "23000]: Integrity constraint violation: 19 CHECK constraint failed: z IN ('a', 'b') OR z IS NULL"
    ck_fails "INSERT INTO t (y) VALUES (5)" "23000]: Integrity constraint violation: 19 CHECK constraint failed: both_set"
    # NULL is not false; the affinity comes first ('7' is 7); rows already there are checked on UPDATE
    ck_same "INSERT INTO t (x, y, z) VALUES (2, NULL, NULL), ('7', 9, 'a'), (3, -100, 'b'), (NULL, NULL, NULL)"
    ck_fails "UPDATE t SET x = 0 WHERE id = 2" "23000]: Integrity constraint violation: 19 CHECK constraint failed: x > 0"
    ck_fails "UPDATE t SET y = 8, x = -5 WHERE x > 1" "23000]: Integrity constraint violation: 19 CHECK constraint failed: x > 0"
    # the third row fails, so the two before it are put back
    ck_fails "UPDATE t SET y = 1 WHERE id > 1" "23000]: Integrity constraint violation: 19 CHECK constraint failed: both_set"
    ck_same "UPDATE t SET y = 1 WHERE x = 7; DELETE FROM t WHERE x = 3"
    # inside a transaction the failing statement goes, and the transaction stays
    ck_same "BEGIN; INSERT INTO t (x) VALUES (40); INSERT INTO t (x) VALUES (-40); INSERT INTO t (x) VALUES (41); COMMIT"
}

test_constraints_child_rows_need_their_parent() {
    ck_family
    local fk="23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    ck_fails "INSERT INTO books (author_id, title) VALUES (9, 'x')" "$fk"
    ck_fails "INSERT INTO chapters (book) VALUES ('nope')" "$fk"
    ck_fails "UPDATE books SET author_id = 4 WHERE id = 10" "$fk"
    ck_fails "UPDATE chapters SET book = 'T0' WHERE n = 6" "$fk"
    ck_fails "INSERT INTO notes (body, editor_id) VALUES ('default 2', NULL), ('bad', 9)" "$fk"
    # NULL needs no parent; '3' is 3 to an INTEGER PRIMARY KEY; a row may be its own parent
    ck_same "INSERT INTO books (author_id, title) VALUES (NULL, 'x'), ('3', 'y'); UPDATE books SET author_id = NULL WHERE id = 14"
    ck_same "CREATE TABLE people (id INTEGER PRIMARY KEY, boss INTEGER REFERENCES people)"
    ck_same "INSERT INTO people VALUES (1, 1); INSERT INTO people VALUES (2, 3), (3, 2)"
    ck_fails "INSERT INTO people VALUES (4, 5), (5, 6)" "$fk"
    ck_fails "UPDATE people SET id = 9 WHERE id = 3" "$fk"
    # composite keys, against a UNIQUE index whose columns come in another order
    ck_same "CREATE TABLE editions (book TEXT, year INT, UNIQUE (year, book)); CREATE TABLE prints (id INTEGER PRIMARY KEY, book TEXT, year INT, FOREIGN KEY (book, year) REFERENCES editions (book, year)); INSERT INTO editions VALUES ('t1', 2001), ('t2', 2002); INSERT INTO prints (book, year) VALUES ('t1', 2001), ('t2', NULL)"
    ck_fails "INSERT INTO prints (book, year) VALUES ('t1', 2002)" "$fk"
}

test_constraints_parent_actions_run_as_sqlite3_runs_them() {
    ck_family
    # CASCADE two tables deep (books by title, chapters through an index), SET DEFAULT, SET NULL
    ck_same "DELETE FROM authors WHERE id = 1"
    ck_same "UPDATE books SET title = 'T2' WHERE id = 12; UPDATE authors SET id = 20 WHERE id = 2"
    ck_same "UPDATE authors SET name = 'Bob' WHERE id = 20; DELETE FROM authors WHERE name = 'Cy'"
    # RESTRICT fails at once, also when a later action would have fixed it
    ck_same "INSERT INTO loans (book_id) VALUES (15)"
    ck_fails "DELETE FROM books WHERE id = 15" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    ck_fails "DELETE FROM authors" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    ck_same "DELETE FROM loans; DELETE FROM authors"
    # NO ACTION: deleting a parent with children fails unless the statement fixes it
    ck_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER PRIMARY KEY, p INT NOT NULL REFERENCES p, q INT REFERENCES p ON DELETE SET NULL); INSERT INTO p VALUES (1), (2), (3); INSERT INTO c (p, q) VALUES (1, 2), (2, 2), (2, 3);"
    ck_fails "DELETE FROM p WHERE id = 2" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    ck_same "DELETE FROM p WHERE id = 3"
    ck_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER PRIMARY KEY, p INT NOT NULL REFERENCES p ON DELETE SET NULL); INSERT INTO p VALUES (1); INSERT INTO c (p) VALUES (1);"
    ck_fails "DELETE FROM p" "23000]: Integrity constraint violation: 19 NOT NULL constraint failed: c.p"
    # a tree that deletes itself, and ON UPDATE through a composite key
    ck_fresh "CREATE TABLE t (id INTEGER PRIMARY KEY, parent INT REFERENCES t ON DELETE CASCADE ON UPDATE CASCADE, pad TEXT); CREATE TABLE k (a INT, b TEXT, PRIMARY KEY (a, b)); CREATE TABLE kc (id INTEGER PRIMARY KEY, a INT, b TEXT, FOREIGN KEY (a, b) REFERENCES k ON UPDATE CASCADE ON DELETE SET NULL);"
    local i rows=()
    for i in $(seq 2 300); do rows+=("($i, $((i / 2)), '$(printf 'q%.0s' $(seq $((i % 4 * 90))))')"); done
    ck_same "INSERT INTO t VALUES (1, NULL, ''), $(IFS=,; echo "${rows[*]}"); INSERT INTO k VALUES (1, 'x'), (2, 'y'); INSERT INTO kc (a, b) VALUES (1, 'x'), (1, 'x'), (2, 'y'), (2, NULL)"
    ck_same "UPDATE t SET id = 1000 WHERE id = 3; DELETE FROM t WHERE id = 2"
    ck_same "UPDATE k SET b = 'z' WHERE a = 1; DELETE FROM k WHERE a = 2"
    ck_same "DELETE FROM t WHERE id = 1"
    assert_equals 0 "$(sqlite3 "$CK_DB" 'SELECT count(*) FROM t;')"
}

test_constraints_deferred_keys_wait_for_commit() {
    ck_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER PRIMARY KEY, p INT REFERENCES p DEFERRABLE INITIALLY DEFERRED);"
    local fk="SQLSTATE[23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    # outside a transaction the statement is the transaction
    ck_fails "INSERT INTO c (p) VALUES (5)" "23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"
    ck_same "BEGIN; INSERT INTO c (p) VALUES (5); INSERT INTO p VALUES (5); COMMIT"
    # COMMIT fails while one is left, and the transaction stays open to be fixed or rolled back
    local out
    out=$(ck_artisan db:query "BEGIN; INSERT INTO c (p) VALUES (6); COMMIT; INSERT INTO p VALUES (6); COMMIT" 2>&1)
    assert_contains "$out" "$fk (Connection: sqlite, SQL: COMMIT)"
    assert_equals 6 "$(sqlite3 "$CK_DB" 'SELECT p FROM c WHERE id = 2;')"
    out=$(ck_artisan db:query "BEGIN; INSERT INTO c (p) VALUES (7); COMMIT; ROLLBACK" 2>&1)
    assert_contains "$out" "$fk (Connection: sqlite, SQL: COMMIT)"
    assert_equals 2 "$(sqlite3 "$CK_DB" 'SELECT count(*) FROM c;')"
    ck3 "INSERT INTO p VALUES (6); INSERT INTO c (p) VALUES (6)" >/dev/null
    # a savepoint rolled back takes its violations with it; one released keeps them
    ck_same "BEGIN; SAVEPOINT a; INSERT INTO c (p) VALUES (8); ROLLBACK TO a; INSERT INTO c (p) VALUES (5); COMMIT"
    ck_same "SAVEPOINT a; SAVEPOINT b; INSERT INTO c (p) VALUES (9); RELEASE b; RELEASE a; ROLLBACK"
    ck_same "BEGIN; DELETE FROM p WHERE id = 5; INSERT INTO p VALUES (5); COMMIT"
    # a statement that fails takes its own back
    ck_same "BEGIN; INSERT INTO c (p) VALUES (10); INSERT INTO c (id, p) VALUES (1, 11); INSERT INTO p VALUES (10); COMMIT"
}

test_constraints_pragmas_answer_as_sqlite3_does() {
    ck_family
    ck_same "CREATE TABLE d (a INT DEFAULT 5, b TEXT DEFAULT 'x', c DEFAULT (4 > 3), e DEFAULT NULL, f VARCHAR(20) NOT NULL DEFAULT '', g INTEGER PRIMARY KEY, h DEFAULT -7, i Real, j DEFAULT CURRENT_TIMESTAMP); CREATE TABLE g (a, b, c, PRIMARY KEY (b, a)); CREATE UNIQUE INDEX g_c ON g (c); CREATE INDEX g_ab ON g (a, b)"
    local sql
    for sql in 'PRAGMA foreign_keys' 'pragma table_info(books)' "PRAGMA table_info('notes')" 'PRAGMA main.table_info(d)' \
        'pragma table_info(g)' 'pragma table_info(sqlite_master)' 'pragma table_info(nothere)' 'pragma index_list(books)' \
        'pragma index_list(g)' 'pragma index_list(loans)' 'pragma foreign_key_list(books)' 'pragma foreign_key_list(notes)' \
        'pragma foreign_key_list(chapters)' 'pragma foreign_key_list(authors)' 'pragma nonsense' \
        'pragma foreign_keys = off; pragma foreign_keys' 'pragma foreign_keys = 0; pragma foreign_keys' \
        "pragma foreign_keys = 'yes'; pragma foreign_keys" 'pragma foreign_keys(1); pragma foreign_keys' \
        'begin; pragma foreign_keys = off; pragma foreign_keys; commit'; do
        ck_rows_same "$sql"
    done
    # off for the rest of the script: an orphan goes in, as in sqlite3
    ck_same "PRAGMA foreign_keys = OFF; INSERT INTO books (author_id, title) VALUES (77, 'orphan'); PRAGMA foreign_keys = ON; DELETE FROM authors WHERE id = 3"
}

test_constraints_db_foreign_keys_false_leaves_them_off() {
    ck_family
    local out
    out=$(DB_FOREIGN_KEYS=false ck_artisan db:query "PRAGMA foreign_keys; INSERT INTO books (author_id, title) VALUES (99, 'loose'); DELETE FROM authors WHERE id = 1; SELECT count(*) FROM books" 2>&1)
    assert_equals 0 "$?"
    assert_contains "$out" '| 0            |'
    assert_contains "$out" '| 7        |'
    assert_contains "$(DB_FOREIGN_KEYS=0 ck_artisan db:query 'PRAGMA foreign_keys' 2>&1)" '| 0            |'
    assert_contains "$(DB_FOREIGN_KEYS='(null)' ck_artisan db:query 'PRAGMA foreign_keys' 2>&1)" '| 0            |'
    assert_contains "$(DB_FOREIGN_KEYS=true ck_artisan db:query 'PRAGMA foreign_keys' 2>&1)" '| 1            |'
    # PRAGMA foreign_keys = ON still turns them on
    out=$(DB_FOREIGN_KEYS=false ck_artisan db:query "PRAGMA foreign_keys = ON; INSERT INTO books (author_id, title) VALUES (98, 'stopped')" 2>&1)
    assert_contains "$out" "FOREIGN KEY constraint failed"
}

test_constraints_errors_for_keys_that_cannot_work() {
    ck_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY, n INT, code TEXT UNIQUE); CREATE TABLE k (x REFERENCES p(n)); CREATE TABLE h (x REFERENCES nothere(id)); CREATE TABLE np (a, b); CREATE TABLE nc (x REFERENCES np); INSERT INTO p VALUES (1, 5, 'a'); INSERT INTO np VALUES (1, 2);"
    ck_fails "INSERT INTO k VALUES (1)" 'HY000]: General error: 1 foreign key mismatch - "k" referencing "p"'
    ck_fails "INSERT INTO h VALUES (1)" "HY000]: General error: 1 no such table: main.nothere"
    ck_fails "INSERT INTO nc VALUES (1)" 'HY000]: General error: 1 foreign key mismatch - "nc" referencing "np"'
    # an UPDATE that assigns no column of any key leaves the keys alone, broken or not
    ck_fails "UPDATE p SET n = 2" 'HY000]: General error: 1 foreign key mismatch - "k" referencing "p"'
    ck_same "UPDATE p SET code = 'c'; UPDATE np SET a = 3; UPDATE np SET b = 4"
    local sql msg
    while IFS='|' read -r sql msg; do
        assert_contains "$(ck_artisan db:query "$sql" 2>&1)" "SQLSTATE[HY000]: General error: 1 $msg"
        assert_contains "$(ck3 "$sql")" "$msg"
    done <<'SQL'
create table a (x references p(id, n))|foreign key on x should reference only one column of table p
create table a (x, y, foreign key (x, y) references p (id))|number of columns in foreign key does not match the number of columns in the referenced table
create table a (x, foreign key (z) references p)|unknown column "z" in foreign key definition
SQL
}

test_constraints_tables_with_them_are_writable() {
    # foreign keys, CHECKs and DEFAULT expressions used to leave a table read-only
    ck_fresh "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE w (id INTEGER PRIMARY KEY, p INT REFERENCES p, n INT CHECK (n >= 0) DEFAULT (0), t TEXT DEFAULT ('none'));"
    ck_same "INSERT INTO p VALUES (1); INSERT INTO w (p) VALUES (1); INSERT INTO w (p, n, t) VALUES (NULL, 4, 'four'); UPDATE w SET n = 7 WHERE p IS NULL"
    # a CHECK the expression parser cannot read still leaves it read-only, and readable
    ck_fresh "CREATE TABLE r (a TEXT CHECK (a GLOB 'x*'), b); INSERT INTO r VALUES ('xy', 1);"
    assert_contains "$(ck_artisan db:query "INSERT INTO r VALUES ('xz', 2)" 2>&1)" 'this driver cannot write to r because of a CHECK constraint this driver cannot evaluate'
    ck_rows_same 'SELECT * FROM r'
}
