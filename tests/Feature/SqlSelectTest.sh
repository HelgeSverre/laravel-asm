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

qs_fixture_groups() { # duplicates, NULL keys, mixed types, a NOCASE column, a sum that overflows
    rm -f "$QS_DB" "$QS_DB-journal"
    qs3 "CREATE TABLE t (id integer primary key, a integer, b real, c text, e, g text);
         INSERT INTO t VALUES (1, 10, 2.5, 'Hello', 'x', 'p'), (2, -3, NULL, 'world', 5, 'q'),
             (3, NULL, 0.1, NULL, 2.5, 'p'), (4, 7, -1.75, '  12abc', '2024-03-15 10:20:30', NULL),
             (5, 10, 2.5, 'hello', 1, 'q'), (6, 1, 1.0, '', 1.0, 'p');
         CREATE TABLE empty (id integer primary key, x);
         CREATE TABLE u (id integer primary key, name text collate nocase, created_at text, score integer);
         INSERT INTO u VALUES (1, 'Alice', '2024-01-31 08:00:00', 5), (2, 'bob', '2024-02-29 23:59:59', 3),
             (3, 'ALICE', '2023-12-31 00:00:00', 9), (4, 'Bob', NULL, NULL), (5, 'carol', '2024-02-01', 3);
         CREATE TABLE big (id integer primary key, v integer);
         INSERT INTO big VALUES (1, 9223372036854775807), (2, 1), (3, -5);
         CREATE TABLE m (id integer primary key, k text, v);
         INSERT INTO m VALUES (1, 'a', 1), (2, 'a', 1.0), (3, 'b', '1'), (4, 'b', NULL), (5, 'c', 'x'), (6, NULL, 2);"
}

test_sql_select_aggregates_follow_sqlite() {
    qs_fixture_groups
    qs_same <<'SQL'
select count(*) from t
select count(a), count(b), count(c), count(e), count(*) from t
select sum(a), total(a), avg(a), min(a), max(a) from t
select sum(b), total(b), avg(b), min(b), max(b) from t
select sum(c), total(c), avg(c), min(c), max(c) from t
select sum(e), total(e), avg(e), min(e), max(e), typeof(sum(e)) from t
select group_concat(c), group_concat(c, '-'), group_concat(a, NULL), string_agg(c, ';') from t
select count(*), sum(x), total(x), avg(x), min(x), max(x), group_concat(x), count(x) from empty
select count(distinct a), sum(distinct a), avg(distinct a), group_concat(distinct a), count(distinct e) from t
select sum(v) from big where id < 3
select sum(v) from big where id > 1
select total(v), avg(v) from big
select typeof(avg(a)), typeof(total(a)), typeof(sum(a)), typeof(count(a)) from t
select avg(1), total(1), sum(1), count(1), count(*), max(1)
select sum(a) + 1, count(*) * 2, max(a) - min(a) from t
select max(c), min(c), max(name), min(name) from t, u where t.id = u.id
select count(distinct name), count(distinct name collate binary), count(distinct lower(name)) from u
select max(name collate binary), min(name collate binary) from u
select count(*) - count(score) from u
select count(*) as aggregate from "t"
select max("id") as aggregate from "t"
select sum("score") as aggregate from "u" where "name" = 'alice'
select avg("score") as aggregate from "u"
SQL
}

test_sql_select_group_by_follows_sqlite() {
    qs_fixture_groups
    qs_same <<'SQL'
select a, count(*) from t group by a
select a, count(*) from t group by a order by a desc
select g, count(*), sum(a), group_concat(id) from t group by g
select g, count(*) from t group by 1
select g as gg, count(*) from t group by gg
select a % 3 as r, count(*) from t group by r
select g, a, count(*) from t group by g, a order by 3 desc, 1
select g, sum(a) from t group by g order by 2 desc
select g, sum(a) from t group by g order by 2
select g, sum(a) from t group by g order by sum(a)
select name, count(*) from u group by name
select name, count(*) from u group by name collate binary
select lower(name), count(*) from u group by lower(name)
select k, count(v), count(distinct v), group_concat(v) from m group by k
select upper(g), count(*) from t group by upper(g)
select coalesce(g, 'none') as k, count(*) from t group by k
select substr(created_at, 1, 7) as mon, count(*) from u group by mon order by mon
select strftime('%Y', created_at) y, max(score) from u group by y
select score, count(*) from u group by score order by score
select a as b, b from t group by b order by 1
select a as id, count(*) from t group by id
select x.a, count(*) from t x group by x.a
select 1 from u group by 1
select 'x' from u group by 'x'
select count(*) from u group by 1.5
select a, count(*) from t where a > 100 group by a
select g, count(*) from t where a > 0 group by g order by g desc
select g, count(*) from t group by g limit 1 offset 1
SQL
}

test_sql_select_bare_columns_take_the_row_sqlite_takes() {
    qs_fixture_groups
    qs_same <<'SQL'
select g, id from t group by g
select g, max(a), id from t group by g
select g, min(a), id from t group by g
select g, max(a), min(a), id from t group by g
select max(a), id, c from t
select min(a), id, c from t
select max(b), b, max(a), a from t
select max(a), a, min(a), b from t
select max(a), id, max(a), min(a) from t
select b, min(b), id, max(id) from t
select id, max(b), b from t group by a order by id
select name, max(score), id from u group by name order by name
select * from t group by g
select t.*, count(*) as n from t group by g order by n, g
select count(*), id from empty
select max(x), id from empty
SQL
}

test_sql_select_having_and_distinct_follow_sqlite() {
    qs_fixture_groups
    qs_same <<'SQL'
select count(*) from t having count(*) > 3
select count(*) from t having count(*) > 30
select 1 from t having count(*) > 0
select g, count(*) c from t group by g having c > 1 order by c desc, g
select g, count(*) from t group by g having g is not null
select g, count(*) from t group by g having max(a) > 9
select g from t group by g having count(*) > 1 and sum(a) > 8
select a % 3 as r, count(*) from t group by a % 3 having count(*) > 1
select a, sum(b) from t group by a having sum(b) is null
select 7 from u group by score having score is null
select distinct g from t
select distinct a from t order by a
select distinct name from u
select distinct v from m
select distinct k, v from m order by k, v
select distinct a % 2 from t
select distinct * from m
select distinct c from t limit 2 offset 1
select distinct typeof(e) from t
select distinct name collate binary from u
select distinct t.g from t join u on t.id = u.id
SQL
}

test_sql_select_aggregate_misuse_is_refused_like_sqlite() {
    qs_fixture_groups
    qs_same <<'SQL'
select a from t where count(*) > 1
select a, count(*) from t where count(*) > 1
select a, count(*) from t where sum(a) > 1 group by a
select a, sum(a) s from t where s > 1
select a from t having a > 1
select a from t order by count(*)
select count(*) from t group by count(*)
select sum(a) as s from t group by s
select sum(count(*)) from t
select a from t group by 0
select a from t group by 3
select a, b from t group by 3
select count(distinct a, b) from t
select count(*) from t limit count(*)
select sum(*) from t
select count(1, 2) from t
select min() from t
select x.a, count(*) from t x group by t.a
select sum(v) from big
SQL
}

qs_fixture_access() { # indexes on one and two columns, a UNIQUE one, a NOCASE one, mixed types, and
    # tables of a few thousand rows, so the b-trees have interior pages
    rm -f "$QS_DB" "$QS_DB-journal"
    qs3 "CREATE TABLE t (id integer primary key, a int, b int, c text, d real);
         CREATE INDEX ta ON t (a);
         CREATE INDEX tbc ON t (b, c);
         INSERT INTO t VALUES (1, 3, 1, 'x', 1.0), (2, 1, 2, 'y', 2.5), (3, 2, 1, 'a', 3.0), (4, 1, 1, 'b', NULL),
             (5, NULL, 2, 'x', 4.5), (6, 3, NULL, 'q', 0.5), (7, 'abc', 1, 'z', 1.5), (8, x'01', 2, NULL, NULL);
         CREATE TABLE w (id integer primary key, name text, n numeric);
         CREATE INDEX wn ON w (name);
         CREATE INDEX wnum ON w (n);
         INSERT INTO w VALUES (1, '1', 1), (2, '2', '2'), (3, 'abc', 'x'), (4, x'31', 1.5), (5, NULL, NULL), (6, '10', 10);
         CREATE TABLE u (id integer primary key, x int, y int, z text);
         CREATE UNIQUE INDEX ux ON u (x);
         CREATE INDEX uy ON u (y);
         CREATE INDEX uy2 ON u (y, x);
         INSERT INTO u VALUES (1, 10, 1, 'p'), (2, 20, 1, 'q'), (3, 30, 2, 'r'), (4, 40, 2, 's'), (5, 50, NULL, 't'), (6, NULL, 3, 'u');
         CREATE TABLE nc (id integer primary key, k text collate nocase, v int);
         CREATE INDEX nck ON nc (k);
         INSERT INTO nc (k, v) VALUES ('a', 1), ('B', 2), ('b', 3), ('A', 4), ('c', 5);
         CREATE TABLE big (id integer primary key, k int, s text, r real, g text);
         CREATE INDEX bk ON big (k);
         CREATE INDEX bgs ON big (g, s);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000)
         INSERT INTO big SELECT i * 3, (i * 7919) % 257, printf('s%05d-%s', (i * 104729) % 5003, 'abcdefghijklmnopqrstuvwxyz'), i / 7.0, char(65 + i % 5) FROM n;
         CREATE TABLE posts (id integer primary key autoincrement, user_id integer not null, title varchar(255), created_at datetime);
         CREATE INDEX posts_user_id_index ON posts (user_id);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 500)
         INSERT INTO posts (user_id, title, created_at) SELECT (i * 31) % 40 + 1, 'post ' || i, datetime('2026-01-01', '+' || i || ' hours') FROM n;"
}

test_sql_select_in_and_ranges_find_the_rows_sqlite_finds() {
    qs_fixture_access
    qs_same <<'SQL'
select id from t where id in (3, 1, 2, 3, 1.0)
select id from t where id in ('2', 3.0, 4.5, null, x'01')
select id from t where id in ()
select id from t where id = null
select id from t where id > 2.5 and id <= 5.5
select id from t where id between 3 and 5
select id from t where 3 > id
select id from t where id < 'x'
select id from t where id > 'x'
select id from t where id >= 9223372036854775807
select id from t where id > 1e30
select id from t where id < -1e30
select id from t where id > -9223372036854775808
select id, a from t where a in (3, 1, '1')
select id, a from t where a in (null)
select id, a from t where a in (1, null)
select id, a from t where a > 1
select id, a from t where a < 3
select id, a from t where 2 <= a
select id, a from t where a >= '1'
select id, a from t where a < 'b'
select id, a from t where a between 1 and 2
select id, a from t where a > 1 and a > 2
select id, a from t where a >= 1 and a <= 1
select id, a from t where a > 3 and a < 1
select id, a from t where a > x'00'
select id, b, c from t where b = 1 and c > 'a'
select id, b, c from t where b in (2, 1) and c in ('x', 'b', 'a')
select id, b, c from t where b = 1 and c between 'b' and 'y'
select id, b, c from t where b < 2 and c is not null
select id from t where id > 5 and a = 3
select id from t where id in (1, 2) and a = 3
select * from t where a > 5 and b = 1
select id, d from t where d > 1
select id, name from w where name in (1, 2, '10')
select id, name from w where name > 1
select id, name from w where name < 'b'
select id, n from w where n in ('1', 2.0, 'x')
select id, n from w where n > '1.2'
select id, n from w where n between 1 and 9
select * from u where x = 20 and y = 1
select * from u where x > 10 and y = 2
select * from u where y in (2, 1)
select id, x from u where x > 15
select * from nc where k = 'a'
select * from nc where k > 'a'
select * from nc where k in ('A', 'c')
select id from nc where k collate binary = 'a'
select count(*) from big where k = 5
select count(*) from big where k in (1, 2, 3, 300)
select count(*) from big where k between 10 and 20
select id, k from big where k in (7, 3) and id > 4000
select id from big where id between 2990 and 3010
select id from big where id in (9000, 3, 6000, 4500, 4501)
select id, g, s from big where g = 'C' and s > 's04990' limit 5
select id, g, s from big where g in ('B', 'D') and s < 's00020'
select id from big where r > 400 and r < 401
select k, count(*) from big where k < 3 group by k
select distinct k from big where k < 5
select * from "posts" where "posts"."user_id" in (1, 2, 3)
select * from "posts" where "posts"."user_id" in (5, 3) and "created_at" > '2026-01-05'
select count(*) from posts where created_at between '2026-01-02' and '2026-01-03'
select id from posts where id > 490
select 1 where 2 in (1, 2)
select 1 where 1 < 2
SQL
}

test_sql_select_rows_come_in_the_order_sqlite_gives_them() {
    qs_fixture_access
    qs_same <<'SQL'
select id from t where id in (3, 1, 2) order by id desc
select id, a from t where a in (3, 1) order by a
select id, a from t where a in (3, 1) order by a, id
select * from t order by a
select * from t order by a, id
select * from t order by b, c
select * from t order by b, c, id
select * from t order by id
select * from t where b = 1 order by c
select id, d from t where d < 2.5 order by d
select id from t where a > 0 limit 2
select id from t where a > 0 limit 2 offset 1
select id from t where a > 0 order by a limit 3
select * from u where y = 1
select * from u where y in (2, 1) order by y
select * from u where x in (50, 10) order by x desc
select * from u order by x
select * from u order by y
select * from u order by y, x
select * from nc order by k
select id, s from big where g = 'A' order by s limit 4
select id from big where k > 250 order by k, id limit 10
select id from big order by k limit 5
select id from big order by g, s limit 5
select * from posts where user_id = 7 order by id desc
select * from posts where user_id = 7 order by created_at
select id from posts where id >= 495 order by id
SQL
}

qs_fixture_joins() { # Laravel-shaped tables with foreign keys, a pivot table, and two small tables
    # whose keys repeat and go NULL
    rm -f "$QS_DB" "$QS_DB-journal"
    qs3 "CREATE TABLE users (id integer primary key autoincrement, name varchar(255) not null, email varchar(255) not null, created_at datetime);
         CREATE UNIQUE INDEX users_email_unique ON users (email);
         CREATE TABLE posts (id integer primary key autoincrement, user_id integer not null, title varchar(255), score integer, created_at datetime);
         CREATE INDEX posts_user_id_index ON posts (user_id);
         CREATE TABLE tags (id integer primary key autoincrement, name varchar(255));
         CREATE TABLE post_tag (post_id integer not null, tag_id integer not null);
         CREATE INDEX post_tag_post_id_tag_id_index ON post_tag (post_id, tag_id);
         CREATE TABLE comments (id integer primary key, post_id int, body text);
         CREATE TABLE t (id integer primary key, a int, b text);
         CREATE TABLE m (id integer primary key, k text, v);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 40)
         INSERT INTO users (name, email, created_at) SELECT 'user ' || i, 'u' || ((i * 7) % 40) || '@example.com', datetime('2026-01-01', '+' || i || ' days') FROM n;
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300)
         INSERT INTO posts (user_id, title, score, created_at) SELECT (i * 31) % 40 + 1, 'post ' || i, i % 7, datetime('2026-02-01', '+' || i || ' hours') FROM n;
         INSERT INTO tags (name) VALUES ('php'), ('asm'), ('sql'), ('arm');
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300)
         INSERT INTO post_tag SELECT i, (i % 4) + 1 FROM n WHERE i % 3 != 0;
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 200)
         INSERT INTO comments SELECT i, (i * 13) % 300 + 1, 'comment ' || i FROM n;
         INSERT INTO t VALUES (1, 10, 'x'), (2, 20, 'y'), (3, 10, 'z'), (4, null, 'x');
         INSERT INTO m VALUES (1, 'x', 1), (2, 'y', 2), (3, 'x', 3), (5, null, 5);"
}

test_sql_select_joins_find_the_rows_sqlite_finds() {
    qs_fixture_joins
    qs_same <<'SQL'
select users.id, posts.id from users join posts on posts.user_id = users.id limit 12
select users.id, posts.id from posts join users on users.id = posts.user_id limit 12
select users.id, posts.id from users, posts where posts.user_id = users.id limit 12
select users.id, posts.id from users cross join posts on posts.user_id = users.id limit 12
select users.id, posts.id from users left join posts on posts.user_id = users.id limit 12
select users.id, posts.id from users join posts on posts.user_id = users.id where users.id = 3
select users.id, posts.id from users join posts on posts.user_id = users.id where posts.id = 3
select users.id, posts.id from users join posts on posts.user_id = users.id order by users.id limit 12
select users.id, posts.id from users join posts on posts.user_id = users.id where users.email = 'u7@example.com'
select users.name, posts.title from users join posts on posts.user_id = users.id where posts.title = 'post 17'
select users.id, posts.id from users join posts on posts.user_id = users.id and posts.score = 3 limit 10
select users.id, posts.id from users join posts on posts.user_id = users.id where users.id in (3, 5) and posts.score > 2
select tags.name, post_tag.post_id from tags join post_tag on post_tag.tag_id = tags.id where post_tag.post_id in (1, 2, 4, 5)
select u.id, p.id, c.id from users u join posts p on p.user_id = u.id join comments c on c.post_id = p.id limit 15
select u.id, p.id, c.id from comments c join posts p on p.id = c.post_id join users u on u.id = p.user_id limit 15
select p.id, t.name from posts p join post_tag pt on pt.post_id = p.id join tags t on t.id = pt.tag_id where p.user_id = 5
select a.id, b.id, c.id from t a join t b on a.id = b.id join t c on c.id = a.id where a.id = 2
select x.id, y.id from t x, t y where x.a = y.a and x.id < y.id
select count(*) from t, m, users
select count(*) from posts p1 join posts p2 on p1.user_id = p2.user_id
select users.id, count(posts.id) from users left join posts on posts.user_id = users.id group by users.id limit 10
select distinct users.id from users join posts on posts.user_id = users.id where posts.score = 6 limit 10
select * from t left join m on t.b = m.k
select * from t left join m on t.b = m.k where m.v is null
select * from t left join m on t.b = m.k and m.v > 1
select * from t, m where t.b = m.k order by t.id, m.id
select t.id from t, m
SQL
}

test_sql_select_join_columns_resolve_like_sqlite() {
    qs_fixture_joins
    qs_same <<'SQL'
select * from t join m using (id)
select * from t natural join m
select id from t join m using (id)
select t.*, m.v from t join m on m.id = t.id
select m.*, t.a from t join m using (id)
select "users".*, "posts"."title" from "users" inner join "posts" on "users"."id" = "posts"."user_id" where "posts"."score" = 6 limit 5
select "posts".* from "posts" inner join "users" on "users"."id" = "posts"."user_id" where "users"."email" = 'u14@example.com'
select "tags".*, "post_tag"."post_id" as "pivot_post_id", "post_tag"."tag_id" as "pivot_tag_id" from "tags" inner join "post_tag" on "tags"."id" = "post_tag"."tag_id" where "post_tag"."post_id" = 4
select id from t, m
select nope.id from t
select t.nope from t
select * from t join m using (nope)
select * from t natural join m on t.id = m.id
SQL
}

test_sql_select_subqueries_give_what_sqlite_gives() {
    qs_fixture_joins
    qs_same <<'SQL'
select * from "users" where exists (select * from "posts" where "users"."id" = "posts"."user_id")
select "users".*, (select count(*) from "posts" where "users"."id" = "posts"."user_id") as "posts_count" from "users"
select * from "users" where not exists (select * from "posts" where "users"."id" = "posts"."user_id")
select * from "users" where exists (select * from "posts" where "users"."id" = "posts"."user_id" and "score" > 5)
select * from "users" where (select count(*) from "posts" where "users"."id" = "posts"."user_id") >= 9
select (select 1)
select (select name from users where id = 3)
select (select name from users where id = 999)
select (select name from users order by name desc limit 1)
select id, (select max(score) from posts where user_id = users.id) from users where id < 6
select users.id, (select title from posts where posts.user_id = users.id order by id desc limit 1) as last from users limit 5
select (select a from t where id = x.id) from t x
select coalesce((select v from m where id = t.id), -1) from t
select a, (select group_concat(id) from m where m.k = t.b) from t
select exists (select 1 from t where a = 99)
select not exists (select 1 from t where a = 10)
select count(*) from posts where exists (select 1 from comments where comments.post_id = posts.id)
select count(*) from posts p where (select count(*) from comments c where c.post_id = p.id) > 1
select id, (select count(*) from comments where post_id = posts.id) as c from posts where user_id = 5 order by c desc, id
select id from users order by (select count(*) from posts where user_id = users.id) desc, id limit 6
select (select count(*) from posts where user_id = u.id) c, count(*) from users u group by c order by c
select user_id, count(*) from posts group by user_id having count(*) > (select count(*) / 40 from posts) limit 5
select sum((select count(*) from posts where user_id = users.id)) from users
select * from t where a = (select max(a) from t)
select * from t where (select count(*) from m where m.k = t.b) = 2
select * from t where exists (select 1 from m where m.k = t.b and m.v > t.a / 10)
select u.id from users u where exists (select 1 from posts p where p.user_id = u.id and exists (select 1 from comments c where c.post_id = p.id)) limit 8
select id, (select (select count(*) from comments c where c.post_id = p.id) from posts p where p.user_id = users.id order by p.id limit 1) from users where id < 8
select (select max(id) from posts) - (select min(id) from posts)
SQL
}

test_sql_select_in_subqueries_give_what_sqlite_gives() {
    qs_fixture_joins
    qs_same <<'SQL'
select id from users where id in (select user_id from posts where score = 6) limit 10
select id from users where id not in (select user_id from posts where score = 6) limit 10
select id from users where id in (select user_id from posts where user_id < 0)
select id from users where id not in (select user_id from posts where user_id < 0) limit 3
select id, user_id from posts where user_id in (select id from users where id < 4)
select id, user_id from posts where user_id in (select id from users where name like 'user 3%')
select id, user_id from posts where user_id in (select id + 0 from users where id in (7, 2, 7))
select id, user_id from posts where user_id in (select '3' from users limit 1)
select id from posts where id in (select post_id from comments where id < 10) order by id desc
select id from posts where id in (select post_id from comments) and user_id = 4
select * from tags where id in (select tag_id from post_tag where post_id in (select id from posts where user_id = 2))
select users.id, posts.id from users join posts on posts.user_id = users.id and posts.id in (select post_id from comments where id < 5)
select user_id, count(*) from posts group by user_id having user_id in (select id from users where id < 5)
select 1 in (select a from t)
select null in (select a from t)
select null in (select a from t where 0)
select 5 not in (select a from t)
select '10' in (select a from t)
select 'x' in (select b from t)
select id, a in (select a from t where t.id > users.id) from users where id < 6
select id, b in (select k from m where m.id = t.id) from t
select * from t where b not in (select k from m)
select * from t where b not in (select k from m where k is not null)
select * from t where b in (select k collate nocase from m)
select count(*) from posts where user_id not in (select id from users where id > 10)
SQL
}

test_sql_select_subqueries_in_from_give_what_sqlite_gives() {
    qs_fixture_joins
    qs_same <<'SQL'
select * from (select 1)
select a from (select 1 as a, 2 as b) x
select x.* from (select 1 a, 2 b) x
select count(*) as aggregate from (select user_id from posts group by user_id) as "aggregate_table"
select count(*) as aggregate from (select distinct "user_id" from "posts") as "aggregate_table"
select * from (select id, name from users where id < 4) u where u.id > 1
select u.name, p.title from (select * from users where id < 3) u join posts p on p.user_id = u.id
select u.id, s.c from users u join (select user_id, count(*) c from posts group by user_id) s on s.user_id = u.id where u.id < 6
select * from (select a, count(*) n from t group by a) order by n desc, a
select max(n) from (select count(*) n from posts group by user_id)
select * from (select * from m order by v desc limit 2)
select * from t, (select count(*) from m)
select id, (select count(*) from (select * from posts where user_id = users.id)) from users where id < 4
select * from (select id from t) a join (select id from m) b using (id)
select rowid from (select 1 a)
select nope from (select 1 a)
SQL
}

test_sql_select_subquery_errors_match_sqlite() {
    qs_fixture_joins
    qs_same <<'SQL'
select (select 1, 2)
select (select * from t)
select 1 in (select 1, 2)
select * from t where id = (select 1, 2)
select * from t where id in (select nope from m)
select * from t where exists (select 1 from m where m.nope = t.id)
select * from (select 1 a) x where x.b = 1
SQL
}

qs_write_same() { # qs_write_same < lines "STATEMENT ;; CHECK": the statement on two copies of the
    # database, one through db:query and one through sqlite3; CHECK must then read the same
    local line q c ours theirs oerr terr
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        q=${line%% ;; *}; c=${line#* ;; }
        qs_fixture_joins
        cp "$QS_DB" "$QS_DB.b"
        oerr=$(qs_rows "$q" | grep -o 'General error: .*')
        terr=$(sqlite3 "$QS_DB.b" "$q" 2>&1 >/dev/null | sed -n '1s/^\(Error: in prepare, \|Error: stepping, \|Parse error: \|Error: \)/General error: 1 /p' | sed 's/ (1)$//')
        ours=$(qs3 "$c"); theirs=$(sqlite3 -nullvalue NULL "$QS_DB.b" "$c")
        [ "$oerr" = "$terr" ] || fail "$q"$'\n'"        db:query: $oerr"$'\n'"        sqlite3:  $terr"
        [ "$ours" = "$theirs" ] || fail "$q"$'\n'"        then $c: ${ours:0:300}"$'\n'"        sqlite3: ${theirs:0:300}"
    done
}

test_sql_update_and_delete_run_subqueries_like_sqlite() {
    qs_write_same <<'SQL'
delete from t where id in (select id from m) ;; select * from t
delete from t where b not in (select k from m where k is not null) ;; select * from t
update t set a = (select max(v) from m) where id = 1 ;; select * from t
delete from posts where user_id in (select id from users where id > 30) ;; select count(*), sum(id) from posts
update posts set score = 99 where user_id = (select id from users where email = 'u7@example.com') ;; select id, score from posts where score = 99
delete from t where exists (select 1 from m where m.id = t.id) ;; select * from t
delete from posts where not exists (select 1 from comments where comments.post_id = posts.id) ;; select count(*), sum(id) from posts
update t set a = (select v from m where m.id = t.id) ;; select * from t
update users set name = (select title from posts where posts.user_id = users.id order by id limit 1) where id < 4 ;; select id, name from users where id < 5
update t set a = (select count(*) from t t2 where t2.id < t.id) ;; select * from t
update t set a = a + (select sum(a) from t t2 where t2.id <= t.id) ;; select * from t
update m set v = (select count(*) from t where t.b = m.k) where exists (select 1 from t where t.b = m.k) ;; select * from m
delete from t where id = (select 1, 2) ;; select * from t
delete from t where id in (select id from m where m.id = t.nope) ;; select * from t
delete from t where id in (select id from m except select 1) ;; select * from t
update t set a = (select max(v) from m union all select 0 order by 1 desc limit 1) ;; select * from t
delete from t where exists (select 1 from m where m.id = t.id union all select 1 from m where m.k = t.b) ;; select * from t
update t set a = (select count(*) from (select id from t t2 where t2.id < t.id union all select id from m where m.id < t.id)) ;; select * from t
delete from posts where user_id in (select id from users where id < 5 union select user_id from posts where score = 6) ;; select count(*), sum(id) from posts
with x as (select id from m) delete from t where id in (select id from x) ;; select * from t
with x(i) as (select 2) update t set a = 99 where id in (select i from x) ;; select * from t
insert into t (id, a) with x(i) as (select max(id) + 1 from t) select i, i * 2 from x ;; select * from t
with x as (select id, k from m) insert into t (a, b) select x.id, x.k || '!' from x join m using (id) union all select 0, 'z' ;; select * from t
with x as (select 1 i) replace into t (id, a) select i, 42 from x ;; select * from t
SQL
}

test_sql_select_compounds_give_what_sqlite_gives() {
    qs_fixture_joins
    qs_same <<'SQL'
select 2 union select 1 union all select 0
select 1 intersect select 1
select 1 except select 1
select a from t union select v from m
select a from t union all select v from m
select a from t intersect select v from m
select a from t except select v from m
select b from t except select k from m
select id, a from t union all select id, v from m order by 2 desc, 1 desc
select id, a as x from t union select id, v from m order by x desc
select id, a from t union select id, v from m order by v
select id, a from t union select id, v from m order by t.a
select id from t union select id from m limit 3 offset 2
select id from t union all select id from m limit 2, 3
select id from t union all select id from m order by id desc limit 3
select a from t union all select v from m limit 1 offset 7
select null union select 1 union select 'a' union select x'01' union select 2.5
select 1 union select 1.0
select 2.0 intersect select 2
select 'X' union select 'x' collate nocase
select 'b' union all select 'B' union all select 'a' order by 1 collate nocase
select a, count(*) from t group by a union all select k, count(*) from m group by k
select * from t union all select * from m order by 3, 1
select id, b from t union select id, k from m order by "b" desc, "id"
select 1 union select 2 union select 3 except select 2
select 'a' union select 'b' except select 'a' union all select 'c' intersect select 'c'
select 1 a, 2 b union select 3 b, 4 a order by b
select u.id from users u where u.id < 3 union select p.id from posts p where p.id < 3 order by p.id
select count(*) from (select id from t union select id from m)
select * from (select id, a from t union all select id, v from m) where a > 5
select x from (select a x from t union all select v from m) where x = '10'
select x = 10 from (select b x from t union all select 5)
select * from (select 1 a union all select 2) a join (select 2 b union all select 3) b on a.a = b.b
select * from t where id in (select id from m union select 4)
select * from t where id not in (select id from m except select 1)
select 1 in (select '1' union select 2)
select '1' in (select 1 union select '2')
select * from t where a = (select v from m where v > 2 union select 10 order by 1 desc limit 1)
select id, exists (select 1 from m where m.id = t.id union all select 1 from m where m.k = t.b) from t
select u.id, (select count(*) from (select id from posts where user_id = u.id union all select id from comments where post_id = u.id)) c from users u order by c desc, u.id limit 5
select * from (select * from "users" where "id" < 3) union select * from (select * from "users" where "id" > 38) order by "name" desc
select * from (select * from "users" where "id" < 3) union all select * from (select * from "users" where "id" > 38) order by "name" asc limit 3
select count(*) as aggregate from (select * from (select * from "users" where "id" < 3) union select * from (select * from "users" where "id" < 5)) as "temp_table"
select * from (select "id", "name" from "users" where "id" < 4 order by "name" desc limit 2) union select * from (select "id", "name" from "users" where "id" > 38) order by "id" desc
SQL
}

test_sql_select_compound_errors_match_sqlite() {
    qs_fixture_joins
    qs_same <<'SQL'
select id from t union select id, v from m
select id from t union all select id, v from m
select id from t intersect select id, v from m
select id from t except select id, v from m
select id from t union select nope from m
select id from t order by id union select id from m
select id from t limit 1 union select id from m
select id, a from t union select id, v from m order by 3
select id, a from t union select id, v from m order by 0
select 1, 2 union select 3, 4 order by nope, 3
select id, a from t union select id, v from m order by id + 1
select 1 union select 2 order by 1 collate foo
select (select 1, 2 union select 3, 4)
select * from t where id = (select 1, 2 union select 3, 4)
SQL
}

test_sql_select_with_tables_give_what_sqlite_gives() {
    qs_fixture_joins
    qs_same <<'SQL'
with x as (select 1 a) select * from x
with x(c) as (select 1 a) select c, x.c from x
with x as (select 1 a), y as (select a + 1 b from x) select * from x, y
with y as (select a + 1 b from x), x as (select 1 a) select * from y
with t as (select 5 a) select * from t
with X as (select 1 a) select * from x
with x as materialized (select 1 a), y as not materialized (select 2 b) select * from x, y
with x as (select 1 a) select * from (with y as (select a + 1 b from x) select b from y)
with x as (select 1 a) select * from x where a = (with x as (select 2 a) select a from x)
with x as (select 1 a), y as (select * from z), z as (select * from y) select * from x
with u as (select * from users where id < 4) select u.name, count(p.id) from u left join posts p on p.user_id = u.id group by u.id order by u.id
with u as (select id from users where id < 4) select * from posts where user_id in (select id from u) order by id limit 5
with u as (select id from users where id < 4) select * from u union select id from users where id > 38 order by 1
with a as (select id, name from users), b as (select a.id, p.title from a join posts p on p.user_id = a.id) select count(*) from b
with a as (select 1 x union all select 2) select * from a a1 join a a2 on a1.x < a2.x
with x(p, q) as (select a, b from t) select q from x where p is null
select (with q as (select 7 v) select v from q)
select * from t where id in (with q as (select 2 v union select 3) select v from q)
select 1 where exists (with q as (select 1 v) select v from q where v = 1)
SQL
}

test_sql_select_with_errors_match_sqlite() {
    qs_fixture_joins
    qs_same <<'SQL'
with x(a, b) as (select 1) select * from x
with x(a) as (select 1, 2) select * from x
with x as (select 1), x as (select 2) select * from x
with x as (select * from x) select * from x
with x as (select * from y), y as (select * from x) select * from x
with x as (select * from y), y as (select * from x) select * from y
with x(p, q) as (select a, b from t) select a from x
with x as (select 1 a) create table z(a)
with x as (select 1) begin
with x as (select 1) pragma foreign_keys
SQL
}

test_sql_with_tables_take_bindings_and_refuse_recursion() {
    qs_fixture_joins
    assert_equals "1|1|2" "$(qs_rows 'with x as (select ? a) select x.a, y.a, ? from x, x y' 1 2)"
    assert_equals "3" "$(qs_rows 'with x as (select id from t where a = ?) select * from x where id > ?' 10 1)"
    assert_contains "$(qs_rows 'with recursive x(i) as (select 1 union all select i + 1 from x where i < 3) select * from x')" "this driver does not run recursive WITH queries"
}

test_sql_with_select_reads_while_sqlite3_writes() {
    qs_fixture_joins
    # a WITH ... SELECT takes SHARED, as a SELECT does: sqlite3's RESERVED does not hold it up,
    # and in a deferred transaction the write after it fails at once
    local before writer start out
    before=$(qs3 "SELECT count(*) FROM t")
    { echo "BEGIN IMMEDIATE; INSERT INTO t (a) VALUES (1);"; sleep 2; echo 'COMMIT;'; } | sqlite3 "$QS_DB" &
    writer=$!
    sleep 0.3
    start=$(date +%s%N)
    assert_equals "$before" "$(qs_rows "with x as (select id from t) select count(*) from x")"
    out=$(qs_artisan db:query "begin; with x as (select 1) select * from x; insert into t (a) values (2); commit" 2>&1)
    assert_contains "$out" "SQLSTATE[HY000]: General error: 5 database is locked (Connection: sqlite, SQL: insert into t (a) values (2))"
    [ $(( ($(date +%s%N) - start) / 1000000 )) -lt 1500 ] || fail 'the read waited'
    wait $writer
    assert_equals "$((before + 1))" "$(qs3 "SELECT count(*) FROM t")"
}
