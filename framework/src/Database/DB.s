// framework/src/Database/DB.s
//
// Illuminate\Support\Facades\DB: raw SQL and transactions on the SQLite connection.
//
//   DB::select($sql, $bindings)        DB_select        x0 = the rows, x1 = how many
//   DB::selectOne($sql, $bindings)     DB_selectOne     x0 = the rows (one at most), x1 = 0 or 1
//   DB::scalar($sql, $bindings)        DB_scalar        x0, x1, x2 = the value (type, i, n)
//   DB::insert / update / delete       DB_insert ...    x0 = rows changed
//   DB::statement($sql, $bindings)     DB_statement     x0 = 1
//   DB::beginTransaction()             DB_beginTransaction
//   DB::commit() / DB::rollBack()      DB_commit, DB_rollBack
//   DB::transaction($fn, $attempts)    DB_transaction   x0 = what the callback returned
//   DB::transactionLevel()             DB_transactionLevel
//
// The `db` and `bind` macros (laravel.inc) write these calls. Bindings are made one at a time
// before the call (db_bind_text, db_bind_int, db_bind_null), as the array Laravel takes; each
// call takes all the bindings made since the last one. Rows live in the request's arena:
// db_json writes them out as Laravel's JSON response writes an array of rows, integers and
// reals as numbers, text as strings, NULL as null.
//
// The transaction calls count levels as Illuminate\Database\Concerns\ManagesTransactions does:
// the first is BEGIN, the ones inside it SAVEPOINT trans2, trans3 ...; commit() at level 1 is
// COMMIT and only counts down inside; rollBack() is ROLLBACK at level 1, otherwise ROLLBACK TO
// SAVEPOINT. transaction() runs the callback inside a catch: anything thrown in it rolls back
// its level and is thrown on, and a "database is locked" is tried again while attempts are left.
// The level goes back to 0 when the request ends (db_request_end, Txn.s).
//
// The flat-file driver has no SQL: every call there is a 500 that says so.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set DB_MAXB, 64

// A result: the rows of a SELECT
        .set DR_ncol, 0
        .set DR_cols, 8                 // the column names: (pointer, length) each
        .set DR_n, 16
        .set DR_rows, 24                // a pointer per row, to its DR_ncol values (SV_SIZE each)
        .set DR_cap, 32
        .set DR_limit, 40               // stop after this many rows (0: all of them)
        .set DR_SIZE, 48

// DB_transaction's frame, above its saved registers
        .set DT_fn, 0
        .set DT_attempts, 8
        .set DT_ctx, 16
        .set DT_attempt, 24
        .set DT_pc, 32                  // the catch it found, put back when it is done
        .set DT_sp, 40
        .set DT_fp, 48
        .set DT_quiet, 56
        .set DT_result, 64
        .set DT_SIZE, 80

        .bss
        .balign 16
        .global db_level
db_level:       .skip 8                 // transactionLevel()
db_nb:          .skip 8                 // bindings made for the next call
db_binds:       .skip SV_SIZE * DB_MAXB
db_sql:         .skip 64                // SAVEPOINT trans<n>, ROLLBACK TO SAVEPOINT trans<n>
db_num:         .skip 48

        .text

// db_needs_sqlite(): a 500 on the flat-file driver. Keeps x0-x7.
fn db_needs_sqlite
        bl      db_sqlite
        cbz     x9, 1f
        ret_fn
1:      lit     x0, x1, "The DB facade needs DB_CONNECTION=sqlite: the flat-file driver does not run SQL."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

// ---------------------------------------------------------------------------------------------
// Bindings
// ---------------------------------------------------------------------------------------------

// db_bind(x0 type, x1 i, x2 n): one more binding for the next call
fn db_bind
        la      x9, db_nb
        ldr     x10, [x9]
        cmp     x10, #DB_MAXB
        b.hs    1f
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, db_binds
        add     x9, x9, x10, lsl #5
        str     x0, [x9, #SV_type]
        stp     x1, x2, [x9, #SV_i]
        ret_fn
1:      la      x9, db_nb
        str     xzr, [x9]
        lit     x0, x1, "The DB facade binds at most 64 values to a statement."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

// db_bind_text(x0 text, x1 len): a string binding. The text must last until the call.
fn db_bind_text
        mov     x2, x1
        mov     x1, x0
        mov     x0, #SV_TEXT
        bl      db_bind
        ret_fn

// db_bind_int(x0 value): an integer binding
fn db_bind_int
        mov     x1, x0
        mov     x0, #SV_INT
        mov     x2, #0
        bl      db_bind
        ret_fn

// db_bind_null(): a NULL binding
fn db_bind_null
        mov     x0, #SV_NULL
        mov     x1, #0
        mov     x2, #0
        bl      db_bind
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running statements
// ---------------------------------------------------------------------------------------------

// db_none(x0 ctx, x1 values, x2 count, x3 stmt) -> x0 = 1: rows nobody asked for
leaf db_none
        mov     x0, #1
        ret

// db_keep(x0 result, x1 values, x2 count, x3 stmt) -> x0 = 1 to stop: the row, copied into the
// arena (text and blobs too: the values last only until the sink returns)
fn db_keep
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x0, x21, #5
        add     x0, x0, #16
        bl      arena_alloc
        mov     x22, x0
        mov     x23, #0
1:      cmp     x23, x21
        b.hs    3f
        add     x9, x20, x23, lsl #5
        add     x24, x22, x23, lsl #5
        ldr     x10, [x9, #SV_type]
        ldp     x0, x1, [x9, #SV_i]
        str     x10, [x24, #SV_type]
        stp     x0, x1, [x24, #SV_i]
        cmp     x10, #SV_TEXT
        b.lo    2f
        bl      arena_dup
        stp     x0, x1, [x24, #SV_i]
2:      add     x23, x23, #1
        b       1b
3:      ldr     x9, [x19, #DR_n]        // onto the list, which doubles when it is full
        ldr     x10, [x19, #DR_cap]
        cmp     x9, x10
        b.lo    4f
        lsl     x23, x10, #1
        cmp     x23, #16
        mov     x9, #16
        csel    x23, x23, x9, hs
        lsl     x0, x23, #3
        bl      arena_alloc
        mov     x24, x0
        ldr     x1, [x19, #DR_rows]
        ldr     x2, [x19, #DR_n]
        lsl     x2, x2, #3
        bl      memcpy
        str     x24, [x19, #DR_rows]
        str     x23, [x19, #DR_cap]
4:      ldr     x9, [x19, #DR_rows]
        ldr     x10, [x19, #DR_n]
        str     x22, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x19, #DR_n]
        ldr     x11, [x19, #DR_limit]
        cmp     x10, x11
        cset    x0, eq                  // a limit of 0 is never reached
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// db_run(x0 sql, x1 len, x2 sink, x3 context) -> x0 = what db_statement returns: the statement,
// with the bindings made since the last call
fn db_run
        save    x19, x20
        bl      db_needs_sqlite
        mov     x4, x2
        mov     x5, x3
        la      x9, db_nb               // they are taken now: a statement that throws leaves none
        ldr     x3, [x9]
        str     xzr, [x9]
        la      x2, db_binds
        bl      db_statement
        restore x19, x20
        ret_fn

// db_query(x0 sql, x1 len, x2 limit) -> x0 = a result, x1 = its rows
fn db_query
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, #DR_SIZE
        bl      arena_alloc
        mov     x22, x0
        mov     w1, #0
        mov     x2, #DR_SIZE
        bl      memset
        str     x21, [x22, #DR_limit]
        mov     x0, x19
        mov     x1, x20
        la      x2, db_keep
        mov     x3, x22
        bl      db_run
        la      x9, ex_stmt             // the column names, as the statement has them
        ldr     x19, [x9]
        ldr     x9, [x19, #ST_kind]
        cmp     x9, #SK_SELECT
        b.ne    8f
        ldr     x20, [x19, #ST_ncol]
        str     x20, [x22, #DR_ncol]
        lsl     x0, x20, #4
        add     x0, x0, #16
        bl      arena_alloc
        str     x0, [x22, #DR_cols]
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    8f
        ldr     x9, [x19, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x9, x21, x10, x9
        ldp     x0, x1, [x9, #RC_name]
        bl      arena_dup
        ldr     x9, [x22, #DR_cols]
        add     x9, x9, x21, lsl #4
        stp     x0, x1, [x9]
        add     x21, x21, #1
        b       1b
8:      mov     x0, x22
        ldr     x1, [x22, #DR_n]
        restore x21, x22
        restore x19, x20
        ret_fn

// DB_select(x0 sql, x1 len) -> x0 = the rows, x1 = how many: DB::select($sql, $bindings)
fn DB_select
        mov     x2, #0
        bl      db_query
        ret_fn

// DB_selectOne(x0 sql, x1 len) -> x0 = the rows, x1 = 1, or 0 when there is none
fn DB_selectOne
        mov     x2, #1
        bl      db_query
        ret_fn

// DB_scalar(x0 sql, x1 len) -> x0 = type, x1 = i, x2 = n: the first column of the first row
// (SV_NULL when there is no row), as DB::scalar() returns it
fn DB_scalar
        mov     x2, #1
        bl      db_query
        ldr     x9, [x0, #DR_ncol]
        cmp     x9, #1
        b.hi    2f
        cbz     x1, 1f
        ldr     x9, [x0, #DR_rows]
        ldr     x9, [x9]
        ldr     x0, [x9, #SV_type]
        ldp     x1, x2, [x9, #SV_i]
        ret_fn
1:      mov     x0, #SV_NULL
        mov     x1, #0
        mov     x2, #0
        ret_fn
2:      lit     x0, x1, "Illuminate\\Database\\MultipleColumnsSelectedException: the query returned more than one column."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

// DB_insert, DB_update, DB_delete(x0 sql, x1 len) -> x0 = rows changed
fn DB_insert
        la      x2, db_none
        mov     x3, #0
        bl      db_run
        ret_fn

fn DB_update
        la      x2, db_none
        mov     x3, #0
        bl      db_run
        ret_fn

fn DB_delete
        la      x2, db_none
        mov     x3, #0
        bl      db_run
        ret_fn

// DB_statement(x0 sql, x1 len) -> x0 = 1: DB::statement($sql, $bindings)
fn DB_statement
        la      x2, db_none
        mov     x3, #0
        bl      db_run
        mov     x0, #1
        ret_fn

// ---------------------------------------------------------------------------------------------
// The rows as JSON
// ---------------------------------------------------------------------------------------------

// db_value_json(x0 value): null, a number or a string
fn db_value_json
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.eq    2f
        cmp     x9, #SV_REAL
        b.eq    3f
        cmp     x9, #SV_TEXT
        b.hs    4f
        out     "null"
        b       9f
2:      ldr     x0, [x19, #SV_i]
        la      x1, db_num
        bl      sv_fmt_int
        mov     x1, x0
        la      x0, db_num
        bl      out_bytes
        b       9f
3:      ldr     d0, [x19, #SV_i]
        la      x0, db_num
        bl      sv_fmt_real
        mov     x1, x0
        la      x0, db_num
        bl      out_bytes
        b       9f
4:      ldp     x0, x1, [x19, #SV_i]
        bl      out_json_str
9:      restore x19, x20
        ret_fn

// db_row_json(x0 result, x1 row): {"column":value,...}
fn db_row_json
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #DR_rows]
        ldr     x20, [x9, x1, lsl #3]
        mov     x21, #0
        mov     w0, #'{'
        bl      out_char
1:      ldr     x9, [x19, #DR_ncol]
        cmp     x21, x9
        b.hs    2f
        cbz     x21, 11f
        mov     w0, #','
        bl      out_char
11:     ldr     x9, [x19, #DR_cols]
        add     x9, x9, x21, lsl #4
        ldp     x0, x1, [x9]
        bl      out_json_str
        mov     w0, #':'
        bl      out_char
        add     x0, x20, x21, lsl #5
        bl      db_value_json
        add     x21, x21, #1
        b       1b
2:      mov     w0, #'}'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// db_json(x0 result): return DB::select(...); -> [{...},{...}]
fn db_json
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
        mov     w0, #'['
        bl      out_char
1:      ldr     x9, [x19, #DR_n]
        cmp     x20, x9
        b.hs    2f
        cbz     x20, 11f
        mov     w0, #','
        bl      out_char
11:     mov     x0, x19
        mov     x1, x20
        bl      db_row_json
        add     x20, x20, #1
        b       1b
2:      mov     w0, #']'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// db_first_json(x0 result): return DB::selectOne(...); -> {...}, or null
fn db_first_json
        ldr     x9, [x0, #DR_n]
        cbz     x9, 1f
        mov     x1, #0
        bl      db_row_json
        ret_fn
1:      out     "null"
        ret_fn

// db_field(x0 result, x1 row, x2 name, x3 len) -> x0 = the value ($row->name), or 0 when the
// result has no such column
fn db_field
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0
1:      ldr     x9, [x19, #DR_ncol]
        cmp     x23, x9
        b.hs    8f
        ldr     x9, [x19, #DR_cols]
        add     x9, x9, x23, lsl #4
        ldp     x0, x1, [x9]
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbnz    x0, 2f
        add     x23, x23, #1
        b       1b
2:      ldr     x9, [x19, #DR_rows]
        ldr     x9, [x9, x20, lsl #3]
        add     x0, x9, x23, lsl #5
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------------------------

// db_savepoint_sql(x0 prefix, x1 len, x2 level) -> x0, x1 = prefix + "trans" + level
fn db_savepoint_sql
        save    x19, x20
        mov     x19, x2
        mov     x2, x1
        mov     x1, x0
        la      x0, db_sql
        bl      sq_append
        lit     x1, x2, "trans"
        bl      sq_append
        mov     x1, x0
        mov     x20, x0
        mov     x0, x19
        bl      u64_to_dec
        add     x1, x20, x0
        la      x0, db_sql
        sub     x1, x1, x0
        restore x19, x20
        ret_fn

// DB_transactionLevel() -> x0
fn DB_transactionLevel
        la      x9, db_level
        ldr     x0, [x9]
        ret_fn

// DB_beginTransaction(): BEGIN, or SAVEPOINT trans<level + 1> inside a transaction
fn DB_beginTransaction
        save    x19, x20
        bl      db_needs_sqlite
        la      x9, db_level
        ldr     x19, [x9]
        cbnz    x19, 1f
        lit     x0, x1, "BEGIN"
        b       2f
1:      lit     x0, x1, "SAVEPOINT "
        add     x2, x19, #1
        bl      db_savepoint_sql
2:      bl      DB_statement
        add     x19, x19, #1
        la      x9, db_level
        str     x19, [x9]
        restore x19, x20
        ret_fn

// DB_commit(): COMMIT at level 1; inside, only the level counts down
fn DB_commit
        save    x19, x20
        bl      db_needs_sqlite
        la      x9, db_level
        ldr     x19, [x9]
        cmp     x19, #1
        b.ne    1f
        lit     x0, x1, "COMMIT"
        bl      DB_statement
1:      subs    x19, x19, #1
        csel    x19, xzr, x19, lo
        la      x9, db_level
        str     x19, [x9]
        restore x19, x20
        ret_fn

// DB_rollBack(): ROLLBACK at level 1, ROLLBACK TO SAVEPOINT trans<level> inside. Nothing at
// level 0.
fn DB_rollBack
        save    x19, x20
        bl      db_needs_sqlite
        la      x9, db_level
        ldr     x19, [x9]
        cbz     x19, 9f
        sub     x19, x19, #1            // the level it goes back to
        cbnz    x19, 1f
        la      x9, tx_open             // PDO::rollBack() only when a transaction is open
        ldr     x9, [x9]
        cbz     x9, 8f
        lit     x0, x1, "ROLLBACK"
        bl      DB_statement
        b       8f
1:      lit     x0, x1, "ROLLBACK TO SAVEPOINT "
        add     x2, x19, #1
        bl      db_savepoint_sql
        bl      DB_statement
8:      la      x9, db_level
        str     x19, [x9]
9:      restore x19, x20
        ret_fn

// db_locked() -> x0 = 1 if the exception in flight is a concurrency error, as
// DetectsConcurrencyErrors sees it on SQLite: "database is locked" or "database table is locked"
fn db_locked
        la      x9, abort_message
        ldp     x0, x1, [x9]
        cbz     x0, 1f
        lit     x2, x3, "is locked"
        bl      memfind
        cmn     x0, #1
        cset    x0, ne
        ret_fn
1:      mov     x0, #0
        ret_fn

// db_catch_back(): the catch DB_transaction found is the one again (x29: its frame)
leaf db_catch_back
        sub     x9, x29, #DT_SIZE
        ldr     x10, [x9, #DT_pc]
        la      x11, catch_pc
        str     x10, [x11]
        ldp     x10, x12, [x9, #DT_sp]
        la      x11, catch_sp
        stp     x10, x12, [x11]
        ldr     x10, [x9, #DT_quiet]
        la      x11, catch_quiet
        str     x10, [x11]
        ret

// DB_transaction(x0 callback, x1 attempts, x2 context) -> x0 = what the callback returned in x0:
// DB::transaction(function () use ($context) { ... }, $attempts). The callback is called with x0
// = context. Its frame and the catch state live on the stack, not in registers: a throw lands
// back here with only sp and x29 restored. The callback must not leave the frame.
fn DB_transaction
        sub     sp, sp, #DT_SIZE        // the state, at x29 - DT_SIZE
        str     x0, [sp, #DT_fn]
        str     x1, [sp, #DT_attempts]
        str     x2, [sp, #DT_ctx]
        mov     x9, #1
        str     x9, [sp, #DT_attempt]
        la      x9, catch_pc
        ldr     x10, [x9]
        str     x10, [sp, #DT_pc]
        la      x9, catch_sp
        ldp     x10, x11, [x9]
        stp     x10, x11, [sp, #DT_sp]
        la      x9, catch_quiet
        ldr     x10, [x9]
        str     x10, [sp, #DT_quiet]
        bl      db_needs_sqlite

.Ldt_attempt:
        bl      DB_beginTransaction
        la      x9, catch_sp            // try {
        mov     x10, sp
        stp     x10, x29, [x9]
        adr     x10, .Ldt_caught
        la      x9, catch_pc
        str     x10, [x9]
        la      x9, catch_quiet         // a dd() in the callback dumps where it lands at last
        mov     x10, #1
        str     x10, [x9]
        ldr     x0, [sp, #DT_ctx]
        ldr     x9, [sp, #DT_fn]
        blr     x9                      //     $callback($this)
        str     x0, [sp, #DT_result]
        la      x9, catch_sp            // } and the commit, in a catch of its own
        mov     x10, sp
        stp     x10, x29, [x9]
        adr     x10, .Ldt_commit_caught
        la      x9, catch_pc
        str     x10, [x9]
        bl      DB_commit
        bl      db_catch_back
        ldr     x0, [sp, #DT_result]
        add     sp, sp, #DT_SIZE
        ldp     x29, x30, [sp], #16
        autiasp
        ret

.Ldt_caught:                            // handleTransactionException()
        bti     j
        bl      db_catch_back
        bl      db_locked
        cbz     x0, 1f
        la      x9, db_level            // a deadlock inside a nested transaction: the outer
        ldr     x10, [x9]               // one has to go
        cmp     x10, #1
        b.ls    1f
        sub     x10, x10, #1
        str     x10, [x9]
        bl      exception_rethrow
1:      bl      DB_rollBack
        bl      db_locked
        cbz     x0, 2f
        ldr     x9, [sp, #DT_attempt]
        ldr     x10, [sp, #DT_attempts]
        cmp     x9, x10
        b.hs    2f
        add     x9, x9, #1
        str     x9, [sp, #DT_attempt]
        b       .Ldt_attempt
2:      bl      exception_rethrow

.Ldt_commit_caught:                     // handleCommitTransactionException()
        bti     j
        bl      db_catch_back
        la      x9, db_level
        ldr     x10, [x9]
        subs    x10, x10, #1
        csel    x10, xzr, x10, lo
        str     x10, [x9]
        bl      db_locked
        cbz     x0, 2b
        ldr     x9, [sp, #DT_attempt]
        ldr     x10, [sp, #DT_attempts]
        cmp     x9, x10
        b.hs    2b
        add     x9, x9, #1
        str     x9, [sp, #DT_attempt]
        b       .Ldt_attempt
