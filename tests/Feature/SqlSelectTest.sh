# tests/Feature/SqlSelectTest.sh: expressions, functions, aggregates, joins and subqueries in
# SELECT, refereed by the sqlite3 CLI
#
# Every line of a heredoc goes to db:query and to sqlite3 on the same file. Rows must match, in
# order; when sqlite3 refuses a statement, db:query must refuse it with the same message.

QS_DB=$WORK/select.sqlite

qs_artisan() { DB_CONNECTION=sqlite DB_DATABASE="$QS_DB" "$BIN" "$@"; }
qs3() { sqlite3 -cmd '.timeout 10000' -nullvalue NULL "$QS_DB" "$@"; }

qs_rows() { # qs_rows SQL [BINDING...]: the rows db:query prints, as sqlite3 prints them, or the error
    local out
    out=$(qs_artisan db:query "$@" 2>&1) || { grep -o 'General error: .*' <<< "$out" | sed 's/ (Connection: sqlite.*//' | head -1; return; }
    sed -n '/^| /p' <<< "$out" | sed '1d; s/^| //; s/ *| /|/g; s/ *|$//'
}

qs_theirs() { # qs_theirs SQL: what sqlite3 prints, an error as db:query words it
    local out
    if out=$(qs3 "$1" 2>&1); then
        printf '%s\n' "$out"
    else
        sed -n '1s/^\(Error: in prepare, \|Error: stepping, \|Parse error: \|Error: \)/General error: 1 /p' <<< "$out" | sed 's/ (1)$//'
    fi
}

qs_same() { # qs_same < lines: each statement gives the same rows, or the same error
    local q ours theirs
    while IFS= read -r q; do
        [ -z "$q" ] && continue
        ours=$(qs_rows "$q")
        theirs=$(qs_theirs "$q")
        [ "$ours" = "$theirs" ] || fail "$q"$'\n'"        db:query: ${ours:0:400}"$'\n'"        sqlite3:  ${theirs:0:400}"
    done
}

qs_fixture() { # values of every type, NULLs, a NOCASE column, dates, and an empty table
    rm -f "$QS_DB" "$QS_DB-journal"
    qs3 "CREATE TABLE t (id integer primary key, a integer, b real, c text, d blob, e);
         INSERT INTO t VALUES (1, 10, 2.5, 'Hello', x'0102', 'x'), (2, -3, NULL, 'world', NULL, 5),
             (3, NULL, 0.1, NULL, x'ff', 2.5), (4, 7, -1.75, '  12abc', NULL, '2024-03-15 10:20:30'),
             (5, 0, 1e20, 'Ünïcode ß', x'', -0.0);
         CREATE TABLE empty (id integer primary key, x);
         CREATE TABLE u (id integer primary key, name text collate nocase, created_at text);
         CREATE INDEX u_name ON u (name);
         INSERT INTO u VALUES (1, 'Alice', '2024-01-31 08:00:00'), (2, 'bob', '2024-02-29 23:59:59'),
             (3, 'ALICE', '2023-12-31 00:00:00'), (4, 'Bob', NULL), (5, 'carol', '2024-01-31 23:00:00');"
}

test_sql_select_arithmetic_follows_sqlite() {
    qs_fixture
    qs_same <<'SQL'
select 1+2, 7/2, 7.0/2, 7%3, -7%3, 7%-3, 5.5%2, 1/0, 1%0, 1.0/0
select 'abc'+1, '1.5x'*2, '12'+'3', x'31'+1, NULL+1, 9223372036854775807+1, -9223372036854775808-1, 9223372036854775807*2
select -9223372036854775808/-1, -9223372036854775808%-1, typeof(-9223372036854775808%-1), 2*3+4, 2+3*4, (2+3)*4, 10-2-3, 100/10/2
select -9223372036854775808, typeof(-9223372036854775808), -9223372036854775809, 0x10, 0xff + 1, -0x1, 0xffffffffffffffff
select 10 / 3.0, 10 / 4, -10 / 4, -10 % 4, 10.5 % 3, 1e308 * 10, -1e308 * 10, 0.1 + 0.2, 1.0 / 3
select 9223372036854775807 + 0.0, -9223372036854775807 - 2, 4611686018427387904 * 2, 4611686018427387904 * -2
select 1 & 3, 1 | 2, 1 << 3, -16 >> 2, ~5, 1 << 64, 1 << -1, 5 & NULL, '1e3' & 4095, 2.9 | 0, 'x' | 1
select 'a'||'b', 'a'||NULL, 1||2, 1.5||'x', x'41'||'b'
select id, a+b, a*2, b/2, c||'!', -a, +a, not a, - - a, a % 3 from t order by id
select id, e, typeof(e), e + 1, e || '' from t order by id
select id, a, b, a > b, a = 10.0, c > 5, b * 2 = 5.0 from t order by id
select 1 between 0 and 2, 'b' between 'a' and 'c', NULL between 1 and 2, 5 not between 1 and 3
select 1 is 1, NULL is NULL, 1 is not NULL, 1 in (1, 2), 3 in (1, 2), NULL in (1), 1 in (NULL, 1), 2 in (NULL, 1)
select x'0102' = x'0102', x'0102' < x'03', 'a' < x'00', 1 < 'a', NULL = NULL
select id from t where a + 0 > 5 order by id
select id, a from t order by a * -1, id
select id from t order by coalesce(a, 100) limit 1 + 1 offset abs(-1)
select 0x
select 0x1g
select 0x10000000000000000
SQL
}

test_sql_select_case_and_cast_follow_sqlite() {
    qs_fixture
    qs_same <<'SQL'
select case when a > 5 then 'big' when a < 0 then 'neg' else 'other' end from t order by id
select case a when 10 then 'ten' when 7 then 'seven' end from t order by id
select case when NULL then 1 end, case 1 when 1 then 'a' else 'b' end, case NULL when NULL then 1 else 2 end
select case 2 when 1 then 'a' when 2 then 'b' end, case 'B' collate nocase when 'b' then 'x' else 'y' end
select cast('12abc' as integer), cast('1e3' as integer), cast('  42  ' as integer), cast(3.9 as integer), cast(-3.9 as integer)
select cast(12 as text), cast(1.5 as text), cast('3.0' as real), cast('abc' as real), cast(NULL as integer), cast(x'3132' as integer)
select cast('3.0' as numeric), cast('3.5' as numeric), cast('abc' as numeric), cast('1e2' as numeric), cast(4.0 as numeric)
select typeof(cast('3.0' as numeric)), typeof(1), typeof(1.0), typeof('a'), typeof(x'00'), typeof(NULL)
select cast(1 as blob), typeof(cast(1 as blob)), cast('a' as foo), typeof(cast('12' as foo)), cast('12' as int), cast(12.0 as varchar(5))
select cast('1.0e2' as integer), cast('0x10' as integer), cast('-' as integer), cast('9223372036854775808' as integer), cast(9.9e18 as integer), cast(-9.9e18 as integer)
select cast('9223372036854775807' as real), cast(' 1.5 ' as numeric), cast('1.' as numeric), typeof(cast('1.' as numeric)), cast('1e400' as real)
select length(cast(1.0 as text)), cast(0.1 as text), cast(1e100 as text), cast(-1.5e-7 as text), cast(123456789012345.6 as text)
select id, cast(a as text) || '/' || cast(b as integer), cast(e as real) from t order by id
SQL
}

test_sql_select_scalar_functions_follow_sqlite() {
    qs_fixture
    qs_same <<'SQL'
select lower('ÀBC'), upper('abcé'), length('héllo'), length(x'0102'), length(NULL), length(123), length(1.5), octet_length('héllo')
select abs(-5), abs(5.5), abs(NULL), abs('-3'), abs('x'), abs(-9223372036854775807)
select abs(-9223372036854775808)
select coalesce(NULL, NULL, 3, 4), ifnull(NULL, 'x'), ifnull(1, 2), nullif(1, 1), nullif(1, 2), iif(1, 'y', 'n'), iif(0, 'y', 'n'), iif(NULL, 'y', 'n')
select coalesce(NULL, NULL), coalesce(NULL, 1, 1/0), ifnull(NULL, NULL)
select substr('hello', 2), substr('hello', 2, 3), substr('hello', -3), substr('hello', -3, 2), substr('hello', 0, 2), substr('hello', 2, -1), substr('héllo', 2, 2), substring('abc', 1, 1)
select substr(x'01020304', 2, 2), substr(NULL, 1), substr('abc', NULL), substr(12345, 2, 2)
select '[' || trim('  a  ') || ']', '[' || ltrim('  a  ') || ']', '[' || rtrim('  a  ') || ']', trim('xxaxx', 'x'), ltrim('abcba', 'ab'), rtrim('abcba', 'ab'), trim(NULL)
select replace('hello', 'l', 'L'), replace('hello', '', 'x'), replace(NULL, 'a', 'b'), replace('aaa', 'a', 'bb'), replace(123, 2, 9)
select instr('hello', 'l'), instr('hello', 'z'), instr('hello', ''), instr(NULL, 'a'), instr('héllo', 'l'), instr(x'010203', x'03')
select round(2.5), round(-2.5), round(2.675, 2), round(1.25, 1), round(1234.5678, -1), round(NULL), round(3), round('2.6'), round(0.5), round(1.005, 2)
select typeof(round(3)), typeof(round(2.5)), round(123456789.123456789, 5), round(1e300, 2), round(-0.4)
select min(3, 1, 2), max(3, 1, 2), min(1, NULL), max('a', 'b', 1), min(1, 'a'), max(1.5, 2)
select hex('abc'), hex(x'00ff'), hex(NULL), hex(12), hex(1.5), quote('it''s'), quote(NULL), quote(1), quote(1.5), quote(x'0aff')
select quote(1e100), quote(0.1), quote(-0.0), quote(100.0)
select concat('a', NULL, 1), concat_ws('-', 'a', NULL, 'b'), char(72, 105), unicode('é'), sign(-3), sign(0), sign(2.5), sign('x')
select sign('12abc'), sign(' 3 '), sign('-0.0'), sign(NULL), sign(x'31'), sign(-0.0)
select typeof(random()), random() = random(), last_insert_rowid(), changes(), total_changes()
select id, upper(c), lower(c), length(c), hex(d), quote(e), typeof(e) from t order by id
select id, c from t order by length(c) desc, id
select id from t where c like 'h%' order by id
select id from t where typeof(e) = 'text' order by id
select lower(), foo(1)
select foo(1)
select lower(1, 2)
select substr('a')
select iif(1, 2)
select coalesce(1)
SQL
}

test_sql_select_collations_follow_sqlite() {
    qs_fixture
    qs_same <<'SQL'
select 'abc' = 'ABC', 'abc' = 'ABC' collate nocase, 'abc ' = 'abc' collate rtrim, 'a' < 'B', 'a' < 'B' collate nocase
select id, name from u where name = 'alice' order by id
select id, name from u order by name, id
select id, name from u order by name collate binary, id
select id, name from u order by name desc, id desc
select id from u where name = 'bob' collate binary
select id from u where name collate binary = 'Alice'
select id from u where lower(name) = 'alice' order by id
select id from u where name in ('ALICE', 'BOB') order by id
select id from u where name > 'b' order by id
select id from u where name like 'a%' order by id
select id from u where name = 'alice' and id > 1
select 'x' collate nocase = 'X', 'a' collate foo = 'a'
SQL
}

test_sql_select_date_and_time_functions_follow_sqlite() {
    qs_fixture
    qs_same <<'SQL'
select date('2024-03-15'), time('2024-03-15 10:20:30'), datetime('2024-03-15T10:20:30.123'), date('2024-02-30'), date('2024-02-31 12:00'), datetime('2024-03-15 10:20')
select date('2024-03-15', '+1 day'), date('2024-01-31', '+1 month'), date('2024-02-29', '+1 year'), datetime('2024-03-15 10:00:00', '-90 minutes'), datetime('2024-03-15', '+36 hours'), datetime('2024-03-15', '+30 seconds')
select date('2024-03-15 10:20', 'start of month'), date('2024-03-15', 'start of year'), datetime('2024-03-15 10:20', 'start of day'), date('2024-03-15', 'weekday 0'), date('2024-03-17', 'weekday 0')
select datetime(1710498030, 'unixepoch'), datetime('1710498030', 'unixepoch'), datetime(2460385.0), julianday('2024-03-15'), julianday('2000-01-01 12:00:00'), unixepoch('2024-03-15 10:20:30')
select strftime('%Y-%m-%d %H:%M:%S', '2024-03-15 10:20:30'), strftime('%j %w %W %s', '2024-03-15'), strftime('%f', '2024-03-15 10:20:30.5'), strftime('%J', '2024-03-15 10:20:30'), strftime('%%'), strftime('%a', 'now')
select strftime('%Y', NULL), date(NULL), date('garbage'), date('2024-13-01'), date('2024-03-15', 'garbage'), datetime('2024-03-15 10:20:30+02:00'), datetime('2024-03-15 10:20:30Z'), time('10:20'), date('10:20')
select date('2024-03-15', '+1.5 days'), datetime('2024-03-15', '+1.5 days'), date('2024-03-31', '-1 month'), date('2024-01-31', '+13 months'), datetime('2024-03-15', '+01:30'), datetime('2024-03-15', '-01:30:15')
select datetime('2024-03-15 10:20:30.999', 'subsec'), unixepoch('2024-03-15 10:20:30.250', 'subsec'), strftime('%s', '1970-01-01'), date(-1), date(0), julianday(0)
select date('0000-01-01'), date('-0001-12-31'), date('9999-12-31', '+1 day'), strftime('%Y', '0005-01-01'), date('2024-03-15', 'localtime'), date('2024-03-15', 'utc'), date('2024-03-15', 'auto')
select datetime(1710498030, 'auto'), datetime(2460385.5, 'auto'), datetime(2460385.5, 'julianday'), datetime('2024-03-15', 'julianday')
select julianday('2024-03-15 10:20:30.123'), julianday('2024-03-15 06:00'), strftime('%J', '2024-03-15 06:00'), strftime('%J', 0.25), strftime('%J', 12.125)
select date('2024-03-15', '+1 month', 'start of month', '-1 day'), date('2023-02-28', '+1 year'), date('2024-02-29', '-1 year'), date('2024-12-31', '+2 months')
select datetime('2024-03-15 10:20:30', '+1.75 hours'), datetime('2024-03-15 23:59:59', '+1 second'), datetime('2024-03-15', '-0.5 day'), time('12:00', '+90 minutes')
select strftime('%H', 'now') = strftime('%H', datetime('now')), datetime('now') = current_timestamp, date('now', 'start of day') = date('now'), current_date = date('now'), length(current_time)
select time('25:00'), time('10:60'), time('10:20:60'), date('2024-00-10'), date('2024-01-00'), date('24-01-01'), date('2024-1-1'), datetime('2024-03-15 10:20:30.12345')
select strftime('%W', '2024-01-01'), strftime('%W', '2024-01-07'), strftime('%W', '2023-01-01'), strftime('%j', '2024-12-31'), strftime('%w', '2024-03-17'), strftime('%Y-%m', 1710498030, 'unixepoch')
select julianday('2024-03-15') - julianday('2024-03-01'), unixepoch() > 1700000000, typeof(unixepoch()), unixepoch('now') = unixepoch()
select date(2460385), date('2460385'), date(2460385.75), datetime(2460385.75), datetime('2460385.75'), date(1e7), date('abc', 'unixepoch')
select strftime('%s', '2024-03-15 10:20:30'), strftime('%S', '2024-03-15 10:20:30.999'), strftime('%f', '2024-03-15 10:20:59.9999'), strftime('%J', '-4713-11-24 12:00:00'), strftime('%J', '9999-12-31 23:59:59.999')
select strftime('%d/%m/%Y', '2024-03-15'), strftime('', '2024-03-15'), strftime('abc'), strftime('%'), strftime('%Y%'), strftime(NULL, 'now'), strftime(1, 'now')
select datetime('2024-03-15 10:20:30 +01:00'), datetime('2024-03-15 10:20:30-0130'), datetime('2024-03-15T10:20:30z'), datetime(' 2024-03-15 '), datetime('2024-03-15 10:20:30.5 '), date('2024-03-15x')
select id, date(created_at), time(created_at), strftime('%Y', created_at), julianday(created_at) from u order by id
select id, created_at from u where created_at between '2024-01-01' and '2024-02-01' order by id
select id from u where date(created_at) = '2024-02-29'
select id, date(e), datetime(e, '+1 day') from t order by id
SQL
    local ours theirs
    ours=$(qs_rows "select unixepoch('now')")
    theirs=$(qs3 "SELECT unixepoch('now');")
    [ $((ours - theirs)) -le 2 ] && [ $((theirs - ours)) -le 2 ] || fail "now: $ours, sqlite3: $theirs"
}

test_sql_select_laravel_date_wheres_find_the_rows_sqlite3_finds() {
    qs_fixture
    local where value literal
    while IFS='|' read -r where value; do
        literal="'$value'"
        assert_equals "$(qs3 "SELECT * FROM u WHERE ${where/\?/$literal} ORDER BY id;")" \
            "$(qs_rows "select * from \"u\" where $where order by \"id\"" "$value")"
    done <<'SQL'
strftime('%Y-%m-%d', "created_at") = cast(? as text)|2024-01-31
strftime('%Y-%m-%d', "created_at") >= cast(? as text)|2024-01-31
strftime('%Y', "created_at") = cast(? as text)|2024
strftime('%m', "created_at") = cast(? as text)|02
strftime('%d', "created_at") = cast(? as text)|31
strftime('%H:%M:%S', "created_at") = cast(? as text)|23:59:59
strftime('%H:%M:%S', "created_at") < cast(? as text)|12:00:00
SQL
    assert_equals 2 "$(qs_rows 'select count(*) from "u" where strftime('"'%Y-%m-%d'"', "created_at") = cast(? as text)' 2024-01-31)"
}
