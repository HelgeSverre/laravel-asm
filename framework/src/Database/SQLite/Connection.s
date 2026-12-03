// framework/src/Database/SQLite/Connection.s
//
// Illuminate\Database\SQLiteConnection: DB_CONNECTION=sqlite sends every Eloquent call here.
// Each call is one transaction: a read takes SHARED for as long as it reads, a write takes
// RESERVED, journals and commits (Pager.s). The schema lives in sqlite_schema on page 1.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set SM_MAXROOTS, 1024
        .set CELL_MAX, 8192

// sqlite_schema as a model: (type, name, tbl_name, rootpage, sql). The struct is ours.
        .set SM_type, 32
        .set SM_name, 40
        .set SM_tbl, 168
        .set SM_root, 296
        .set SM_sql, 304
        .set SM_SQL_MAX, 4096
        .set SM_SIZE, SM_sql + SM_SQL_MAX

        .data
        .balign 8
sm_desc:        .quad 0, 0, 0, 0, 0, SM_SIZE, 5, sm_fields
sm_fields:      .quad 0, 0, SM_type, 8, FT_STRING
                .quad 0, 0, SM_name, 128, FT_STRING
                .quad 0, 0, SM_tbl, 128, FT_STRING
                .quad 0, 0, SM_root, 8, FT_INT
                .quad 0, 0, SM_sql, SM_SQL_MAX, FT_STRING

        .bss
        .balign 16
db_driver:      .skip 8                 // 0 unknown, 1 flat files, 2 sqlite
sm_want:        .skip 16                // the table being looked up
sm_found:       .skip 8                 // its root page
sm_index:       .skip 8                 // 1 if an index is defined on it
sm_nroots:      .skip 8
sm_roots:       .skip 8 * SM_MAXROOTS
sm_cb_desc:     .skip 8                 // walks: the model, where the next row goes, rows left
sm_cb_dst:      .skip 8
sm_cb_left:     .skip 8
sm_count:       .skip 8
        .balign 16
sm_rec:         .skip SM_SIZE
sm_cell:        .skip CELL_MAX
sm_msg:         .skip 512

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

// sq_page_end(x0 page) -> x0 = the end of its usable bytes
fn sq_page_end
        la      x9, sq_usable
        ldr     x9, [x9]
        add     x0, x0, x9
        ret_fn

// ---------------------------------------------------------------------------------------------
// The schema
// ---------------------------------------------------------------------------------------------

// sm_field_is(x0 offset, x1 width, x2 text, x3 len) -> x0 = 1 if sm_rec's field equals the text,
// ignoring ASCII case (identifiers in SQLite are case-insensitive)
fn sm_field_is
        save    x19, x20
        mov     x19, x2
        mov     x20, x3
        la      x9, sm_rec
        add     x0, x9, x0
        str     x0, [sp, #-16]!
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        restore x19, x20
        ret_fn

// sm_lookup_cb(x0 page, x1 header): every sqlite_schema row on the leaf against sm_want
fn sm_lookup_cb
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        str     x0, [sp, #-16]!
        mov     x0, x19
        bl      sq_page_end
        mov     x3, x0
        ldr     x2, [sp], #16
        la      x0, sm_desc
        la      x1, sm_rec
        bl      sq_decode
        mov     x0, #SM_type
        mov     x1, #8
        lit     x2, x3, "table"
        bl      sm_field_is
        cbz     x0, 2f
        mov     x0, #SM_name
        mov     x1, #128
        la      x9, sm_want
        ldp     x2, x3, [x9]
        bl      sm_field_is
        cbz     x0, 5f
        la      x9, sm_rec
        ldr     x9, [x9, #SM_root]
        la      x10, sm_found
        str     x9, [x10]
        b       5f
2:      mov     x0, #SM_type
        mov     x1, #8
        lit     x2, x3, "index"
        bl      sm_field_is
        cbz     x0, 5f
        mov     x0, #SM_tbl
        mov     x1, #128
        la      x9, sm_want
        ldp     x2, x3, [x9]
        bl      sm_field_is
        cbz     x0, 5f
        mov     x9, #1
        la      x10, sm_index
        str     x9, [x10]
5:      add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// sm_lookup(x0 name, x1 len) -> x0 = the table's root page (0: no such table), x1 = 1 if it
// has an index. Inside a transaction.
fn sm_lookup
        la      x9, sm_want
        stp     x0, x1, [x9]
        la      x9, sm_found
        str     xzr, [x9]
        la      x9, sm_index
        str     xzr, [x9]
        la      x9, sq_npages
        ldr     x9, [x9]
        cbz     x9, 1f                  // an empty file has no schema yet
        mov     x0, #1
        la      x1, sm_lookup_cb
        bl      bt_each
1:      la      x9, sm_found
        ldr     x0, [x9]
        la      x9, sm_index
        ldr     x1, [x9]
        ret_fn

// sq_table_root(x0 desc, x1 writing) -> x0 = the model's table's root page. A missing table is
// a 500, and so is a write to a table with an index on it: this driver keeps no indexes.
fn sq_table_root
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldp     x0, x1, [x19, #MD_table]
        bl      sm_lookup
        cbz     x0, 1f
        cmp     x0, #2
        b.lo    .Lsm_corrupt
        cbz     x20, 9f
        cbz     x1, 9f
        la      x0, sm_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: an index is defined on "
        bl      sq_append
        ldp     x1, x2, [x19, #MD_table]
        bl      sq_append
        lit     x1, x2, ", and this driver does not maintain indexes. Writes to it are refused."
        b       2f
1:      la      x0, sm_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: 1 no such table: "
        bl      sq_append
        ldp     x1, x2, [x19, #MD_table]
        bl      sq_append
        lit     x1, x2, ". Did you run `armtisan migrate`?"
2:      bl      sq_append
        la      x1, sm_msg
        sub     x1, x0, x1
        la      x0, sm_msg
        bl      sq_fail
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lsm_corrupt:
        bl      sq_corrupt

// sq_init_database(): page 1 of a new database: the header, and an empty sqlite_schema
fn sq_init_database
        save    x19, x20
        mov     x9, #1
        la      x10, sq_npages
        str     x9, [x10]
        mov     x0, #1
        bl      sq_write
        mov     x19, x0
        la      x1, sq_magic
        mov     x2, #16
        bl      memcpy
        la      x9, sq_pgsz
        ldr     x9, [x9]
        stbe16  w9, [x19, #16]
        mov     w9, #1
        strb    w9, [x19, #18]          // file format versions: legacy, rollback journal
        strb    w9, [x19, #19]
        mov     w9, #64                 // payload fractions
        strb    w9, [x19, #21]
        mov     w9, #32
        strb    w9, [x19, #22]
        strb    w9, [x19, #23]
        mov     w9, #4
        stbe32  w9, [x19, #44]          // schema format 4
        mov     w9, #1
        stbe32  w9, [x19, #56]          // UTF-8
        mov     x0, #1
        mov     x1, #0
        mov     x2, #0
        mov     x3, #PG_LEAF_TABLE
        mov     x4, #0
        bl      cl_store
        restore x19, x20
        ret_fn

// sq_bump_schema(): the schema cookie, so every connection rereads sqlite_schema
fn sq_bump_schema
        mov     x0, #1
        bl      sq_write
        ldbe32  w9, [x0, #40]
        add     w9, w9, #1
        stbe32  w9, [x0, #40]
        ret_fn

// sq_append_ident(x0 dst, x1 name, x2 len) -> x0: "name"
fn sq_append_ident
        save    x19, x20
        mov     w9, #'"'
        strb    w9, [x0], #1
        bl      sq_append
        mov     w9, #'"'
        strb    w9, [x0], #1
        restore x19, x20
        ret_fn

// sm_create_sql(x0 desc) -> x0 = bytes of CREATE TABLE in sm_rec's sql field, as Laravel's
// schema grammar writes it for $table->id(), string() and timestamps()
fn sm_create_sql
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x0, sm_rec
        add     x0, x0, #SM_sql
        lit     x1, x2, "CREATE TABLE "
        bl      sq_append
        ldp     x1, x2, [x19, #MD_table]
        bl      sq_append_ident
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
        bl      sq_append_ident
        ldr     x9, [x20, #FD_offset]
        cmp     x9, #REC_id
        b.ne    3f
        lit     x1, x2, " integer primary key not null"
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
        la      x9, sm_rec
        add     x9, x9, #SM_sql
        sub     x0, x0, x9
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_create_table(x0 desc) -> x0 = 1 if it was created, 0 if it was there already.
// Schema::create(): the root page, then the sqlite_schema row.
fn sqlite_create_table
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x0, #(TX_WRITE | TX_CREATE)
        bl      sq_begin
        la      x9, sq_npages
        ldr     x9, [x9]
        cbnz    x9, 1f
        bl      sq_init_database
1:      ldp     x0, x1, [x19, #MD_table]
        bl      sm_lookup
        cbz     x0, 2f
        bl      sq_end
        mov     x0, #0
        b       9f
2:      bl      sq_alloc_page
        mov     x20, x0
        mov     x1, #0
        mov     x2, #0
        mov     x3, #PG_LEAF_TABLE
        mov     x4, #0
        bl      cl_store
        la      x0, sm_rec
        mov     w1, #0
        mov     x2, #SM_SQL_MAX         // the struct up to the sql
        add     x2, x2, #SM_sql
        bl      memset
        la      x21, sm_rec
        lit     x1, x2, "table"
        add     x0, x21, #SM_type
        bl      memcpy
        ldp     x1, x2, [x19, #MD_table]
        cmp     x2, #127
        b.hi    .Lsm_long
        add     x0, x21, #SM_name
        bl      memcpy
        ldp     x1, x2, [x19, #MD_table]
        add     x0, x21, #SM_tbl
        bl      memcpy
        str     x20, [x21, #SM_root]
        mov     x0, x19
        bl      sm_create_sql
        mov     x0, #1
        bl      bt_max_rowid
        add     x2, x0, #1
        la      x0, sm_desc
        mov     x1, x21
        la      x3, sm_cell
        bl      sq_encode_cell
        mov     x2, x0
        mov     x0, #1
        la      x1, sm_cell
        bl      bt_append
        bl      sq_bump_schema
        bl      sq_commit
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lsm_long:
        sq_error "SQLSTATE[HY000]: General error: the table name is longer than this driver keeps."

// sqlite_table_exists(x0 desc) -> x0 = 1 if the database file exists and has the model's table
fn sqlite_table_exists
        save    x19, x20
        mov     x19, x0
        bl      sq_db_exists
        cbz     x0, 9f
        mov     x0, #0
        bl      sq_begin
        ldp     x0, x1, [x19, #MD_table]
        bl      sm_lookup
        cmp     x0, #0
        cset    x19, ne
        bl      sq_end
        mov     x0, x19
9:      restore x19, x20
        ret_fn

// sm_roots_cb(x0 page, x1 header): collect every root page sqlite_schema names
fn sm_roots_cb
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        str     x0, [sp, #-16]!
        mov     x0, x19
        bl      sq_page_end
        mov     x3, x0
        ldr     x2, [sp], #16
        la      x0, sm_desc
        la      x1, sm_rec
        bl      sq_decode
        la      x9, sm_rec
        ldr     x9, [x9, #SM_root]      // views and triggers have none
        cmp     x9, #2
        b.lt    2f
        la      x10, sm_nroots
        ldr     x11, [x10]
        cmp     x11, #SM_MAXROOTS
        b.hs    .Lsm_many
        la      x12, sm_roots
        str     x9, [x12, x11, lsl #3]
        add     x11, x11, #1
        str     x11, [x10]
2:      add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lsm_many:
        sq_error "SQLSTATE[HY000]: General error: too many tables and indexes to drop in one go."

// sqlite_drop_all(): db:wipe. Every table and index goes, its pages onto the freelist, and
// sqlite_schema is emptied. A missing or empty database has nothing to drop.
fn sqlite_drop_all
        save    x19, x20
        bl      sq_db_exists
        cbz     x0, 9f
        mov     x0, #TX_WRITE
        bl      sq_begin
        la      x9, sq_npages
        ldr     x9, [x9]
        cbz     x9, 8f
        la      x9, sm_nroots
        str     xzr, [x9]
        mov     x0, #1
        la      x1, sm_roots_cb
        bl      bt_each
        mov     x19, #0
1:      la      x9, sm_nroots
        ldr     x9, [x9]
        cmp     x19, x9
        b.hs    2f
        la      x9, sm_roots
        ldr     x0, [x9, x19, lsl #3]
        bl      bt_free_tree
        add     x19, x19, #1
        b       1b
2:      mov     x0, #1                  // sqlite_schema's own pages, all but page 1
        bl      bt_free_tree
        mov     x0, #1
        mov     x1, #0
        mov     x2, #0
        mov     x3, #PG_LEAF_TABLE
        mov     x4, #0
        bl      cl_store
        bl      sq_bump_schema
        bl      sq_commit
        b       9f
8:      bl      sq_end
9:      restore x19, x20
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
        mov     x0, #0
        bl      sq_begin
        mov     x0, x19
        mov     x1, #0
        bl      sq_table_root
        mov     x1, x20
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 8f
        mov     x22, x0
        bl      bt_leaf
        mov     x2, x22
        mov     x22, x0
        bl      bt_cell
        mov     x2, x0
        mov     x0, x22
        str     x2, [sp, #-16]!
        bl      sq_page_end
        mov     x3, x0
        ldr     x2, [sp], #16
        mov     x0, x19
        mov     x1, x21
        bl      sq_decode
        bl      sq_end
        mov     x0, x21
        b       9f
8:      bl      sq_end
        mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// count_cb(x0 page, x1 header)
fn count_cb
        ldbe16  w9, [x1, #3]
        la      x10, sm_count
        ldr     x11, [x10]
        add     x11, x11, x9
        str     x11, [x10]
        ret_fn

// decode_cb(x0 page, x1 header): every row on the leaf into the next records
fn decode_cb
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        la      x9, sm_cb_left
        ldr     x10, [x9]
        cbz     x10, 9f
        sub     x10, x10, #1
        str     x10, [x9]
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        str     x0, [sp, #-16]!
        mov     x0, x19
        bl      sq_page_end
        mov     x3, x0
        ldr     x2, [sp], #16
        la      x9, sm_cb_desc
        ldr     x0, [x9]
        la      x9, sm_cb_dst
        ldr     x1, [x9]
        ldr     x10, [x0, #MD_size]
        add     x10, x1, x10
        str     x10, [x9]
        bl      sq_decode
        add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// sq_rows(x0 root) -> x0 = rows in the table
fn sq_rows
        la      x9, sm_count
        str     xzr, [x9]
        la      x1, count_cb
        bl      bt_each
        la      x9, sm_count
        ldr     x0, [x9]
        ret_fn

// sqlite_count(x0 desc) -> x0 = User::count()
fn sqlite_count
        save    x19, x20
        mov     x19, x0
        mov     x0, #0
        bl      sq_begin
        mov     x0, x19
        mov     x1, #0
        bl      sq_table_root
        bl      sq_rows
        mov     x19, x0
        bl      sq_end
        mov     x0, x19
        restore x19, x20
        ret_fn

// sqlite_all(x0 desc) -> x0 = first record, x1 = count: User::all(), in rowid order
fn sqlite_all
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x0, #0
        bl      sq_begin
        mov     x0, x19
        mov     x1, #0
        bl      sq_table_root
        mov     x20, x0
        bl      sq_rows
        mov     x21, x0
        ldr     x9, [x19, #MD_size]
        mul     x0, x21, x9
        add     x0, x0, #16
        bl      arena_try_alloc
        cbnz    x0, 1f
        bl      sq_end
        abort   507
1:      mov     x22, x0
        la      x9, sm_cb_desc
        str     x19, [x9]
        la      x9, sm_cb_dst
        str     x22, [x9]
        la      x9, sm_cb_left
        str     x21, [x9]
        mov     x0, x20
        la      x1, decode_cb
        bl      bt_each
        la      x9, sm_cb_left
        ldr     x9, [x9]
        sub     x21, x21, x9            // what was really there
        bl      sq_end
        mov     x0, x22
        mov     x1, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_create(x0 desc, x1 record) -> x0 = id. INSERT, with the next rowid after the largest.
fn sqlite_create
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x9, #1
        str     x9, [x20, #REC_flags]
        bl      now
        stp     x0, x0, [x20, #REC_created_at]
        mov     x0, #TX_WRITE
        bl      sq_begin
        mov     x0, x19
        mov     x1, #1
        bl      sq_table_root
        mov     x21, x0
        bl      bt_max_rowid
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    .Lsq_full
        add     x0, x0, #1
        cmp     x0, #1
        mov     x9, #1
        csel    x22, x0, x9, ge
        str     x22, [x20, #REC_id]
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        la      x3, sm_cell
        bl      sq_encode_cell
        mov     x2, x0
        mov     x0, x21
        la      x1, sm_cell
        bl      bt_append
        bl      sq_commit
        mov     x0, x22
        restore x21, x22
        restore x19, x20
        ret_fn
.Lsq_full:
        sq_error "SQLSTATE[HY000]: General error: 13 database or disk is full"

// sq_drop_overflow(x0 root, x1 rowid) -> x0 = 1 if the row is there. Frees its overflow pages,
// before the cell that points at them goes.
fn sq_drop_overflow
        save    x19, x20
        mov     x2, #0
        bl      bt_seek
        mov     x19, x1
        cbz     x1, 9f
        mov     x20, x0
        bl      bt_leaf
        mov     x2, x20
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        bl      bt_free_overflow
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// sqlite_save(x0 desc, x1 record): UPDATE by rowid; touches updated_at. A row that is gone
// stays gone, as an UPDATE of no rows would.
fn sqlite_save
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      now
        str     x0, [x20, #REC_updated_at]
        mov     x0, #TX_WRITE
        bl      sq_begin
        mov     x0, x19
        mov     x1, #1
        bl      sq_table_root
        mov     x21, x0
        ldr     x1, [x20, #REC_id]
        bl      sq_drop_overflow
        cbz     x0, 8f
        mov     x0, x19
        mov     x1, x20
        ldr     x2, [x20, #REC_id]
        la      x3, sm_cell
        bl      sq_encode_cell
        mov     x3, x0
        mov     x0, x21
        ldr     x1, [x20, #REC_id]
        la      x2, sm_cell
        bl      bt_replace
8:      bl      sq_commit
        restore x21, x22
        restore x19, x20
        ret_fn

// sqlite_delete(x0 desc, x1 record): DELETE by rowid. The row is gone, not flagged.
fn sqlite_delete
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x0, #TX_WRITE
        bl      sq_begin
        mov     x0, x19
        mov     x1, #1
        bl      sq_table_root
        mov     x21, x0
        ldr     x1, [x20, #REC_id]
        bl      sq_drop_overflow
        cbz     x0, 8f
        mov     x0, x21
        ldr     x1, [x20, #REC_id]
        bl      bt_delete
8:      bl      sq_commit
        str     xzr, [x20, #REC_flags]
        restore x21, x22
        restore x19, x20
        ret_fn
