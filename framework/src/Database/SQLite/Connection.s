// framework/src/Database/SQLite/Connection.s
//
// Illuminate\Database\SQLiteConnection: with DB_CONNECTION=sqlite every Eloquent call becomes
// the SQL Laravel's query grammar writes for it, run with its bindings by db_statement()
// (Exec.s):
//
//   User::find(1)                    select * from "users" where "users"."id" = ? limit 1
//   User::all()                      select * from "users"
//   User::count()                    select count(*) as aggregate from "users"
//   where('email', $e)->first()      select * from "users" where "email" = ? limit 1
//   User::create([...])              insert into "users" ("name", "email", "password",
//                                    "updated_at", "created_at") values (?, ?, ?, ?, ?)
//   $user->save()                    update "users" set "name" = ?, ..., "updated_at" = ?
//                                    where "id" = ?
//   $user->delete()                  delete from "users" where "id" = ?
//
// Timestamps are bound as 'Y-m-d H:i:s' text, as Laravel binds them. Rows are hydrated by name:
// each result column goes to the model field of that name.
//
// Migrations are SQL too: Schema::create() is CREATE TABLE as the schema grammar writes it, a
// `unique` field adds CREATE UNIQUE INDEX, and migrate:fresh drops every table.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set CN_SQLMAX, 4096
        .set CN_MAXB, 64

// The model sink's context: where hydrated records go
        .set MK_desc, 0
        .set MK_one, 8                  // 1: a single record, at MK_base
        .set MK_base, 16
        .set MK_n, 24
        .set MK_cap, 32                 // records the block has room for
        .set MK_bytes, 40               // the block's size, as the arena rounds it
        .set MK_mapped, 48
        .set MK_map, 56                 // per result column: the model field, or 0
        .set MK_SIZE, MK_map + 8 * SQ_MAXCOL

        .bss
        .balign 16
db_driver:      .skip 8                 // 0 unknown, 1 flat files, 2 sqlite
        .global cn_nb
cn_nb:          .skip 8                 // bindings so far (an abort resets it)
cn_result:      .skip 8
cn_names:       .skip 24                // drop-all: table names (array, count, capacity)
        .balign 16
cn_sql:         .skip CN_SQLMAX
cn_binds:       .skip SV_SIZE * CN_MAXB
cn_text:        .skip 32 * CN_MAXB      // a binding's text, when it has to be made
cn_mk:          .skip MK_SIZE

        .text

// db_sqlite() -> x9 = 1 when DB_CONNECTION=sqlite. Keeps x0-x7, so a model call can ask first.
fn db_sqlite
        la      x9, db_driver
        ldr     x9, [x9]
        cbnz    x9, 1f
        stp     x0, x1, [sp, #-64]!
        stp     x2, x3, [sp, #16]
        stp     x4, x5, [sp, #32]
        stp     x6, x7, [sp, #48]
        lit     x0, x1, "DB_CONNECTION"
        lit     x2, x3, "sqlite"
        bl      env_is
        add     x9, x0, #1
        la      x10, db_driver
        str     x9, [x10]
        ldp     x6, x7, [sp, #48]
        ldp     x4, x5, [sp, #32]
        ldp     x2, x3, [sp, #16]
        ldp     x0, x1, [sp], #64
1:      sub     x9, x9, #1
        ret_fn

// ---------------------------------------------------------------------------------------------
// Building statements
// ---------------------------------------------------------------------------------------------

// cn_ident(x0 cursor, x1 name, x2 len) -> x0: "name"
fn cn_ident
        mov     w9, #'"'
        strb    w9, [x0], #1
        bl      sq_append
        mov     w9, #'"'
        strb    w9, [x0], #1
        ret_fn

// cn_table(x0 cursor, x1 desc) -> x0: the model's table, quoted
fn cn_table
        ldp     x1, x2, [x1, #MD_table]
        bl      cn_ident
        ret_fn

// cn_run(x0 cursor, x1 sink, x2 context) -> x0: the statement in cn_sql, up to the cursor, with
// the bindings made so far
fn cn_run
        mov     x4, x1
        mov     x5, x2
        la      x9, cn_sql
        sub     x1, x0, x9
        mov     x0, x9
        la      x2, cn_binds
        la      x3, cn_nb
        ldr     x3, [x3]
        bl      db_statement
        la      x9, cn_nb
        str     xzr, [x9]
        ret_fn

// cn_bind(x0 type, x1 i, x2 n): the next binding
fn cn_bind
        la      x9, cn_nb
        ldr     x10, [x9]
        cmp     x10, #CN_MAXB
        b.hs    1f
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, cn_binds
        add     x9, x9, x10, lsl #5
        str     x0, [x9, #SV_type]
        stp     x1, x2, [x9, #SV_i]
        ret_fn
1:      sq_error "SQLSTATE[HY000]: General error: the model has more fields than this driver binds."

// cn_bind_field(x0 record, x1 field): the field's value, as Laravel binds it
fn cn_bind_field
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x20, #FD_offset]
        add     x0, x19, x9
        ldr     x9, [x20, #FD_type]
        cmp     x9, #FT_STRING
        b.ne    1f
        ldr     x1, [x20, #FD_size]
        str     x0, [sp, #-16]!
        bl      strnlen
        mov     x2, x0
        ldr     x1, [sp], #16
        mov     x0, #SV_TEXT
        bl      cn_bind
        b       9f
1:      ldr     x1, [x0]
        cmp     x9, #FT_TIMESTAMP
        b.ne    3f
        mov     x0, x1
        bl      cn_bind_time
        b       9f
3:      mov     x0, #SV_INT
        mov     x2, #0
        bl      cn_bind
9:      restore x19, x20
        ret_fn

// cn_bind_time(x0 unix): a timestamp binding: 'Y-m-d H:i:s', or NULL when it was never set
fn cn_bind_time
        save    x19, x20
        cbnz    x0, 1f
        mov     x0, #SV_NULL
        mov     x1, #0
        mov     x2, #0
        bl      cn_bind
        b       9f
1:      la      x9, cn_nb
        ldr     x9, [x9]
        and     x9, x9, #(CN_MAXB - 1)
        la      x10, cn_text
        add     x19, x10, x9, lsl #5
        mov     x1, x19
        bl      sq_fmt_datetime
        mov     x0, #SV_TEXT
        mov     x1, x19
        mov     x2, #19
        bl      cn_bind
9:      restore x19, x20
        ret_fn

// cn_is_key(x0 field) -> x0 = 1 for id, created_at and updated_at, which Eloquent fills itself
leaf cn_is_key
        ldr     x9, [x0, #FD_offset]
        cmp     x9, #REC_HEADER
        cset    x0, lo
        ret

// ---------------------------------------------------------------------------------------------
// Hydrating models
// ---------------------------------------------------------------------------------------------

// mk_begin(x0 desc, x1 record for a single row, or 0 for many): cn_mk, ready
fn mk_begin
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        la      x0, cn_mk
        mov     w1, #0
        mov     x2, #MK_map
        bl      memset
        la      x9, cn_mk
        str     x19, [x9, #MK_desc]
        cbz     x20, 9f
        mov     x10, #1
        str     x10, [x9, #MK_one]
        str     x20, [x9, #MK_base]
9:      restore x19, x20
        ret_fn

// mk_grow(x0 ctx): room for more records. The block grows in place while nothing else has
// been allocated after it, and moves (copied) when something has.
fn mk_grow
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x9, [x19, #MK_desc]
        ldr     x20, [x9, #MD_size]
        ldr     x21, [x19, #MK_cap]
        lsl     x22, x21, #1            // twice as many, or 64 more if that does not fit
        cmp     x22, #64
        mov     x9, #64
        csel    x22, x22, x9, hs
        mov     x24, #0                 // tried the smaller step?
1:      mul     x23, x22, x20
        add     x23, x23, #15
        and     x23, x23, #~15
        ldr     x9, [x19, #MK_base]
        cbz     x9, 3f
        bl      arena_top
        ldr     x9, [x19, #MK_base]
        ldr     x10, [x19, #MK_bytes]
        add     x9, x9, x10
        cmp     x0, x9
        b.ne    3f
        sub     x0, x23, x10            // in place
        bl      arena_try_alloc
        cbz     x0, 5f
        b       4f
3:      mov     x0, x23                 // a new block
        bl      arena_try_alloc
        cbz     x0, 5f
        mov     x21, x0
        ldr     x1, [x19, #MK_base]
        ldr     x2, [x19, #MK_n]
        mul     x2, x2, x20
        bl      memcpy
        str     x21, [x19, #MK_base]
4:      str     x22, [x19, #MK_cap]
        str     x23, [x19, #MK_bytes]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
5:      cbnz    x24, 6f
        mov     x24, #1
        ldr     x22, [x19, #MK_cap]
        add     x22, x22, #64
        b       1b
6:      abort   507

// mk_value(x0 dst, x1 field, x2 value): a column's value into a model field
fn mk_value
        save    x19, x20
        save    x21, x22
        ldr     x9, [x1, #FD_offset]
        add     x19, x0, x9
        ldr     x20, [x1, #FD_size]
        ldr     x21, [x1, #FD_type]
        mov     x22, x2
        ldr     x9, [x22, #SV_type]
        cmp     x21, #FT_STRING
        b.ne    5f
        cbz     x9, 9f                  // NULL: empty
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x0, [x22, #SV_i]
        la      x1, sv_tmp
        bl      sv_fmt_int
        b       2f
1:      cmp     x9, #SV_REAL
        b.ne    3f
        ldr     d0, [x22, #SV_i]
        la      x0, sv_tmp
        bl      sv_fmt_real
2:      mov     x2, x0
        la      x1, sv_tmp
        b       4f
3:      ldp     x1, x2, [x22, #SV_i]    // TEXT or BLOB, cut to the width
4:      cmp     x2, x20
        csel    x2, x2, x20, ls
        mov     x0, x19
        bl      memcpy
        b       9f
5:      cmp     x21, #FT_TIMESTAMP
        b.ne    8f
        mov     x0, #0
        cmp     x9, #SV_TEXT            // a date string; a number is unix seconds
        b.ne    6f
        ldp     x0, x1, [x22, #SV_i]
        cmp     x1, #40
        mov     x9, #40
        csel    x1, x1, x9, ls
        bl      sq_parse_datetime
        b       7f
6:      cmp     x9, #SV_INT
        b.eq    61f
        cmp     x9, #SV_REAL
        b.ne    7f
61:     mov     x0, x22
        bl      sv_to_int
7:      cmp     x0, #0
        csel    x0, x0, xzr, gt
        str     x0, [x19]
        b       9f
8:      mov     x0, x22
        bl      sv_to_int
        str     x0, [x19]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// mk_sink(x0 ctx, x1 values, x2 count, x3 stmt) -> x0 = 1 to stop: a row into a model record
fn mk_sink
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ldr     x23, [x19, #MK_desc]
        ldr     x9, [x19, #MK_mapped]
        cbnz    x9, 4f
        mov     x9, #1                  // which field each result column fills
        str     x9, [x19, #MK_mapped]
        mov     x24, #0
1:      cmp     x24, x21
        b.hs    4f
        add     x9, x19, #MK_map
        str     xzr, [x9, x24, lsl #3]
        ldr     x9, [x22, #ST_cols]
        mov     x10, #RC_SIZE
        madd    x26, x24, x10, x9
        ldr     x25, [x23, #MD_fields]
        mov     x9, #0
2:      ldr     x10, [x23, #MD_nfields]
        cmp     x9, x10
        b.hs    3f
        str     x9, [sp, #-16]!
        ldp     x0, x1, [x25, #FD_name]
        ldp     x2, x3, [x26, #RC_name]
        bl      memieq
        ldr     x9, [sp], #16
        cbnz    x0, 21f
        add     x25, x25, #FD_SIZE
        add     x9, x9, #1
        b       2b
21:     add     x9, x19, #MK_map
        str     x25, [x9, x24, lsl #3]
3:      add     x24, x24, #1
        b       1b
4:      ldr     x9, [x19, #MK_one]      // the record
        cbz     x9, 5f
        ldr     x24, [x19, #MK_base]
        b       6f
5:      ldr     x9, [x19, #MK_n]
        ldr     x10, [x19, #MK_cap]
        cmp     x9, x10
        b.lo    51f
        mov     x0, x19
        bl      mk_grow
51:     ldr     x9, [x19, #MK_n]
        ldr     x10, [x23, #MD_size]
        ldr     x24, [x19, #MK_base]
        madd    x24, x9, x10, x24
6:      mov     x0, x24
        mov     w1, #0
        ldr     x2, [x23, #MD_size]
        bl      memset
        mov     x9, #1
        str     x9, [x24, #REC_flags]
        mov     x25, #0
7:      cmp     x25, x21
        b.hs    8f
        add     x9, x19, #MK_map
        ldr     x1, [x9, x25, lsl #3]
        cbz     x1, 71f
        mov     x0, x24
        add     x2, x20, x25, lsl #5
        bl      mk_value
71:     add     x25, x25, #1
        b       7b
8:      ldr     x9, [x19, #MK_n]
        add     x9, x9, #1
        str     x9, [x19, #MK_n]
        ldr     x0, [x19, #MK_one]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// int_sink(x0 ctx, x1 values, x2 count, x3 stmt) -> x0 = 1: the first column as an integer
fn int_sink
        mov     x0, x1
        bl      sv_to_int
        la      x9, cn_result
        str     x0, [x9]
        mov     x0, #1
        ret_fn

// ---------------------------------------------------------------------------------------------
// Eloquent
// ---------------------------------------------------------------------------------------------

// sqlite_find(x0 desc, x1 id) -> x0 = record (in the arena), or 0
fn sqlite_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #MD_size]
        bl      arena_alloc
        mov     x21, x0
        mov     x0, #SV_INT
        mov     x1, x20
        mov     x2, #0
        bl      cn_bind
        la      x0, cn_sql
        lit     x1, x2, "select * from "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " where "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, ".\"id\" = ? limit 1"
        bl      sq_append
        mov     x22, x0
        mov     x0, x19
        mov     x1, x21
        bl      mk_begin
        mov     x0, x22
        la      x1, mk_sink
        la      x2, cn_mk
        bl      cn_run
        cmp     x0, #0
        csel    x0, x21, xzr, ne
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_first_where(x0 desc, x1 offset, x2 size, x3 value, x4 len) -> x0 = the first record
// whose string field equals the value, or 0: where('email', $value)->first()
fn sqlite_first_where
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x0, #SV_TEXT
        mov     x1, x3
        mov     x2, x4
        bl      cn_bind
        ldr     x21, [x19, #MD_fields]  // the field's name
        ldr     x22, [x19, #MD_nfields]
1:      cbz     x22, 8f
        ldr     x9, [x21, #FD_offset]
        cmp     x9, x20
        b.eq    2f
        add     x21, x21, #FD_SIZE
        sub     x22, x22, #1
        b       1b
2:      ldr     x0, [x19, #MD_size]
        bl      arena_alloc
        mov     x20, x0
        la      x0, cn_sql
        lit     x1, x2, "select * from "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " where "
        bl      sq_append
        ldp     x1, x2, [x21, #FD_name]
        bl      cn_ident
        lit     x1, x2, " = ? limit 1"
        bl      sq_append
        mov     x22, x0
        mov     x0, x19
        mov     x1, x20
        bl      mk_begin
        mov     x0, x22
        la      x1, mk_sink
        la      x2, cn_mk
        bl      cn_run
        cmp     x0, #0
        csel    x0, x20, xzr, ne
        b       9f
8:      la      x9, cn_nb
        str     xzr, [x9]
        mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_all(x0 desc) -> x0 = first record, x1 = count: User::all(), in rowid order
fn sqlite_all
        save    x19, x20
        mov     x19, x0
        mov     x1, #0
        bl      mk_begin
        la      x0, cn_sql
        lit     x1, x2, "select * from "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        la      x1, mk_sink
        la      x2, cn_mk
        bl      cn_run
        la      x9, cn_mk
        ldr     x0, [x9, #MK_base]
        ldr     x1, [x9, #MK_n]
        cbnz    x0, 9f
        mov     x0, #16                 // no rows: still somewhere to point
        bl      arena_alloc
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// sqlite_count(x0 desc) -> x0 = User::count()
fn sqlite_count
        save    x19, x20
        mov     x19, x0
        la      x9, cn_result
        str     xzr, [x9]
        la      x0, cn_sql
        lit     x1, x2, "select count(*) as aggregate from "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        la      x1, int_sink
        mov     x2, #0
        bl      cn_run
        la      x9, cn_result
        ldr     x0, [x9]
        restore x19, x20
        ret_fn

// sqlite_create(x0 desc, x1 record) -> x0 = id: INSERT, the rowid from the database
fn sqlite_create
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x9, #1
        str     x9, [x20, #REC_flags]
        bl      now
        stp     x0, x0, [x20, #REC_created_at]
        la      x0, cn_sql
        lit     x1, x2, "insert into "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " ("
        bl      sq_append
        mov     x23, x0
        ldr     x21, [x19, #MD_fields]  // the model's own fields, then the timestamps
        ldr     x22, [x19, #MD_nfields]
        mov     x24, #0                 // columns so far
1:      cbz     x22, 3f
        mov     x0, x21
        bl      cn_is_key
        cbnz    x0, 2f
        mov     x0, x23
        cbz     x24, 11f
        lit     x1, x2, ", "
        bl      sq_append
11:     ldp     x1, x2, [x21, #FD_name]
        bl      cn_ident
        mov     x23, x0
        add     x24, x24, #1
        mov     x0, x20
        mov     x1, x21
        bl      cn_bind_field
2:      add     x21, x21, #FD_SIZE
        sub     x22, x22, #1
        b       1b
3:      mov     x0, x23
        cbz     x24, 31f
        lit     x1, x2, ", "
        bl      sq_append
31:     lit     x1, x2, "\"updated_at\", \"created_at\") values ("
        bl      sq_append
        mov     x23, x0
        ldr     x0, [x20, #REC_updated_at]
        bl      cn_bind_time
        ldr     x0, [x20, #REC_created_at]
        bl      cn_bind_time
        add     x24, x24, #2
        mov     x0, x23
4:      cbz     x24, 5f
        lit     x1, x2, "?"
        bl      sq_append
        sub     x24, x24, #1
        cbz     x24, 5f
        lit     x1, x2, ", "
        bl      sq_append
        b       4b
5:      mov     w9, #')'
        strb    w9, [x0], #1
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
        la      x9, ex_last
        ldr     x0, [x9]
        str     x0, [x20, #REC_id]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_save(x0 desc, x1 record): UPDATE by id; touches updated_at. A row that is gone stays
// gone, as an UPDATE of no rows does.
fn sqlite_save
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        bl      now
        str     x0, [x20, #REC_updated_at]
        la      x0, cn_sql
        lit     x1, x2, "update "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " set "
        bl      sq_append
        mov     x23, x0
        ldr     x21, [x19, #MD_fields]
        ldr     x22, [x19, #MD_nfields]
1:      cbz     x22, 3f
        mov     x0, x21
        bl      cn_is_key
        cbnz    x0, 2f
        mov     x0, x23
        ldp     x1, x2, [x21, #FD_name]
        bl      cn_ident
        lit     x1, x2, " = ?, "
        bl      sq_append
        mov     x23, x0
        mov     x0, x20
        mov     x1, x21
        bl      cn_bind_field
2:      add     x21, x21, #FD_SIZE
        sub     x22, x22, #1
        b       1b
3:      mov     x0, x23
        lit     x1, x2, "\"updated_at\" = ? where \"id\" = ?"
        bl      sq_append
        mov     x23, x0
        ldr     x0, [x20, #REC_updated_at]
        bl      cn_bind_time
        mov     x0, #SV_INT
        ldr     x1, [x20, #REC_id]
        mov     x2, #0
        bl      cn_bind
        mov     x0, x23
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_delete(x0 desc, x1 record): DELETE by id. The row is gone, not flagged.
fn sqlite_delete
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, #SV_INT
        ldr     x1, [x20, #REC_id]
        mov     x2, #0
        bl      cn_bind
        la      x0, cn_sql
        lit     x1, x2, "delete from "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " where \"id\" = ?"
        bl      sq_append
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
        str     xzr, [x20, #REC_flags]
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Migrations
// ---------------------------------------------------------------------------------------------

// sqlite_table_exists(x0 desc) -> x0 = 1 if the database file exists and has the model's table
fn sqlite_table_exists
        save    x19, x20
        mov     x19, x0
        bl      sq_db_exists
        cbz     x0, 9f
        la      x9, cn_result
        str     xzr, [x9]
        mov     x0, #SV_TEXT
        ldp     x1, x2, [x19, #MD_table]
        bl      cn_bind
        la      x0, cn_sql
        lit     x1, x2, "select count(*) as aggregate from sqlite_schema where type = 'table' and name = ?"
        bl      sq_append
        la      x1, int_sink
        mov     x2, #0
        bl      cn_run
        la      x9, cn_result
        ldr     x0, [x9]
        cmp     x0, #0
        cset    x0, ne
9:      restore x19, x20
        ret_fn

// sqlite_create_table(x0 desc) -> x0 = 1: Schema::create(), as the schema grammar writes it for
// $table->id(), string(), integer() and timestamps(), then each unique() field's index
fn sqlite_create_table
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x0, cn_sql
        lit     x1, x2, "create table "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " ("
        bl      sq_append
        ldr     x20, [x19, #MD_fields]
        mov     x21, #0
1:      ldr     x9, [x19, #MD_nfields]
        cmp     x21, x9
        b.hs    6f
        cbz     x21, 2f
        lit     x1, x2, ", "
        bl      sq_append
2:      ldp     x1, x2, [x20, #FD_name]
        bl      cn_ident
        ldr     x9, [x20, #FD_offset]
        cmp     x9, #REC_id
        b.ne    3f
        lit     x1, x2, " integer primary key autoincrement not null"
        b       5f
3:      ldr     x9, [x20, #FD_type]
        cmp     x9, #FT_STRING
        b.ne    4f
        lit     x1, x2, " varchar not null"
        b       5f
4:      cmp     x9, #FT_TIMESTAMP
        lit     x1, x2, " datetime"
        b.eq    5f
        lit     x1, x2, " integer not null"
5:      bl      sq_append
        add     x20, x20, #FD_SIZE
        add     x21, x21, #1
        b       1b
6:      mov     w9, #')'
        strb    w9, [x0], #1
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
        la      x20, __start_unique_indexes     // $table->string('email')->unique()
        la      x21, __stop_unique_indexes
7:      cmp     x20, x21
        b.hs    9f
        ldr     x9, [x20]
        cmp     x9, x19
        b.ne    8f
        la      x0, cn_sql
        lit     x1, x2, "create unique index \""
        bl      sq_append
        ldp     x1, x2, [x19, #MD_table]
        bl      sq_append
        mov     w9, #'_'
        strb    w9, [x0], #1
        ldp     x1, x2, [x20, #8]
        bl      sq_append
        lit     x1, x2, "_unique\" on "
        bl      sq_append
        mov     x1, x19
        bl      cn_table
        lit     x1, x2, " ("
        bl      sq_append
        ldp     x1, x2, [x20, #8]
        bl      cn_ident
        mov     w9, #')'
        strb    w9, [x0], #1
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
8:      add     x20, x20, #24
        b       7b
9:      mov     x0, #1
        restore x21, x22
        restore x19, x20
        ret_fn
        .weak   __start_unique_indexes  // an application with no unique fields links too
        .weak   __stop_unique_indexes

// name_sink(x0 ctx, x1 values, x2 count, x3 stmt) -> x0 = 0: table names onto cn_names
fn name_sink
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        ldr     x9, [x20, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    9f
        mov     x0, x20
        bl      sv_own
        la      x19, cn_names
        ldp     x9, x10, [x19]
        ldr     x11, [x19, #16]
        cmp     x10, x11
        b.lo    1f
        lsl     x21, x11, #1
        cmp     x21, #32
        mov     x9, #32
        csel    x21, x21, x9, hs
        lsl     x0, x21, #4
        bl      arena_alloc
        mov     x22, x0
        ldp     x1, x2, [x19]
        lsl     x2, x2, #4
        bl      memcpy
        str     x22, [x19]
        str     x21, [x19, #16]
1:      ldp     x9, x10, [x19]
        mov     x11, x20
        add     x9, x9, x10, lsl #4
        ldp     x12, x13, [x11, #SV_i]
        stp     x12, x13, [x9]
        add     x10, x10, #1
        str     x10, [x19, #8]
9:      mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_drop_all(): db:wipe. DROP TABLE for every table; their pages go onto the freelist. A
// missing or empty database has nothing to drop.
fn sqlite_drop_all
        save    x19, x20
        save    x21, x22
        bl      sq_db_exists
        cbz     x0, 9f
        la      x9, cn_names
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        la      x0, cn_sql
        lit     x1, x2, "select name from sqlite_schema where type = 'table'"
        bl      sq_append
        la      x1, name_sink
        mov     x2, #0
        bl      cn_run
        la      x9, cn_names
        ldp     x19, x20, [x9]
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    9f
        add     x22, x19, x21, lsl #4
        ldp     x0, x1, [x22]
        bl      wr_reserved             // sqlite_sequence stays, as SQLite keeps it
        cbnz    x0, 2f
        la      x0, cn_sql
        lit     x1, x2, "drop table if exists "
        bl      sq_append
        ldp     x1, x2, [x22]
        bl      cn_ident
        mov     x1, #0
        mov     x2, #0
        bl      cn_run
2:      add     x21, x21, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn
