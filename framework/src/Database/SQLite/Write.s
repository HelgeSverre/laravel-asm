// framework/src/Database/SQLite/Write.s
//
// INSERT, UPDATE and DELETE, with their indexes, and the DDL: CREATE TABLE, CREATE INDEX, DROP
// TABLE, DROP INDEX.
//
// Every index of the table changes with its rows, in SQLite's index record format: the indexed
// columns, then the rowid. A row is checked in full before anything is written: NOT NULL, the
// rowid's uniqueness, then each UNIQUE index, newest first (a key with a NULL in it is never a
// duplicate). A failed check aborts the statement, and the transaction's pages are dropped
// unwritten.
//
// AUTOINCREMENT keeps the largest rowid a table ever had in sqlite_sequence, as SQLite does, so
// a rowid is never handed out twice. The DDL writes sqlite_schema rows as SQLite would, its
// CREATE text included, and bumps the schema cookie so that every connection reads the schema
// again.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set WR_RECMAX, 0x10000
        .set WR_KEYMAX, 0x10000

        .bss
        .balign 16
wr_ix:          .skip 8                 // CREATE INDEX: the index being filled
wr_seqname:     .skip 16                // the table sqlite_sequence is searched for
wr_seqfound:    .skip 16                // its seq and the row's rowid
wr_mode:        .skip 8                 // sqlite_schema rows to delete: 1 a table's, 2 an index's
wr_want:        .skip 16
wr_now:         .skip 24
        .balign 16
wr_sv:          .skip SV_SIZE * 8
wr_kv:          .skip SV_SIZE * (SQ_MAXIDXCOL + 1)
        .global wr_vals
wr_vals:        .skip SV_SIZE * (SQ_MAXCOL + 1)
wr_rid:         .skip SV_SIZE
wr_rec:         .skip WR_RECMAX
wr_cbuf:        .skip WR_RECMAX + 64
wr_knew:        .skip WR_KEYMAX
wr_kold:        .skip WR_KEYMAX
wr_old:         .skip WR_RECMAX
wr_sql:         .skip WR_RECMAX

        .text

// ---------------------------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------------------------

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

// sq_bump_schema(): the schema cookie, so every connection reads sqlite_schema again
fn sq_bump_schema
        mov     x0, #1
        bl      sq_write
        ldbe32  w9, [x0, #40]
        add     w9, w9, #1
        stbe32  w9, [x0, #40]
        ret_fn

// wr_new_tree(x0 page type) -> x0 = the root page of a new, empty b-tree
fn wr_new_tree
        save    x19, x20
        mov     x19, x0
        bl      sq_alloc_page
        mov     x20, x0
        mov     x1, #0
        mov     x2, #0
        mov     x3, x19
        mov     x4, #0
        bl      cl_store
        mov     x0, x20
        restore x19, x20
        ret_fn

// wr_cell(x0 values, x1 count, x2 rowid) -> x0 = a table-leaf cell for the record, x1 = bytes.
// Overflow pages, when it needs them, are written now.
fn wr_cell
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      rec_size
        mov     x9, #WR_RECMAX
        cmp     x0, x9
        la      x22, wr_rec
        b.ls    1f
        bl      arena_alloc
        mov     x22, x0
1:      mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      rec_encode
        mov     x2, x0
        la      x0, wr_cbuf
        mov     x1, x22
        mov     x3, x21
        mov     x4, #0
        bl      pl_cell
        mov     x1, x0
        la      x0, wr_cbuf
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_put(x0 root, x1 rowid, x2 cell, x3 bytes): the cell where its rowid belongs
fn wr_put
        save    x19, x20
        mov     x19, x2
        mov     x20, x3
        mov     x2, #0
        bl      bt_seek
        mov     x1, x0
        la      x9, bt_depth
        ldr     x0, [x9]
        mov     x2, x19
        mov     x3, x20
        bl      bt_insert_at
        restore x19, x20
        ret_fn

// wr_drop_overflow(x0 root, x1 rowid): free the row's overflow pages, before its cell goes
fn wr_drop_overflow
        save    x19, x20
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 9f
        mov     x19, x0
        bl      bt_leaf
        mov     x2, x19
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        bl      bt_free_overflow
9:      restore x19, x20
        ret_fn

// ex_ixkey(x0 index, x1 values, x2 rowid, x3 buffer) -> x0 = the row's key in the index, x1 =
// bytes, x2 = 1 if a key column is NULL. The INTEGER PRIMARY KEY column is the rowid.
fn ex_ixkey
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ldr     x23, [x19, #IX_ncols]
        ldr     x9, [x19, #IX_table]
        ldr     x24, [x9, #TB_ipk]
        mov     x25, #0
        mov     x26, #0                 // a NULL?
1:      cmp     x25, x23
        b.hs    3f
        la      x0, wr_kv
        add     x0, x0, x25, lsl #5
        add     x9, x19, #IX_cols
        ldr     x9, [x9, x25, lsl #3]
        cmp     x9, x24
        b.ne    2f
        mov     x10, #SV_INT
        stp     x10, x21, [x0]
        stp     xzr, xzr, [x0, #16]
        b       21f
2:      add     x1, x20, x9, lsl #5
        svcopy  x0, x1
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_NULL
        csinc   x26, x26, xzr, ne
21:     add     x25, x25, #1
        b       1b
3:      la      x0, wr_kv
        add     x0, x0, x23, lsl #5
        mov     x10, #SV_INT
        stp     x10, x21, [x0]
        stp     xzr, xzr, [x0, #16]
        la      x0, wr_kv
        add     x1, x23, #1
        bl      rec_size
        mov     x9, #WR_KEYMAX
        cmp     x0, x9
        b.ls    4f
        bl      arena_alloc
        mov     x22, x0
4:      la      x0, wr_kv
        add     x1, x23, #1
        mov     x2, x22
        bl      rec_encode
        mov     x1, x0
        mov     x0, x22
        cmp     x26, #0
        cset    x2, ne
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_constraint(x0 kind, x1 len, x2 table, x3 slots, x4 count): "SQLSTATE[23000]: Integrity
// constraint violation: 19 <kind> constraint failed: t.a, t.b". Never returns.
fn wr_constraint
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[23000]: Integrity constraint violation: 19 "
        bl      sq_append
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        lit     x1, x2, " constraint failed: "
        bl      sq_append
        mov     x24, #0
1:      cmp     x24, x23
        b.hs    3f
        cbz     x24, 2f
        lit     x1, x2, ", "
        bl      sq_append
2:      ldp     x1, x2, [x21, #TB_name]
        cmp     x2, #200
        mov     x9, #200
        csel    x2, x2, x9, ls
        bl      sq_append
        mov     w9, #'.'
        strb    w9, [x0], #1
        mov     x19, x0
        ldr     x0, [x22, x24, lsl #3]
        mov     x1, x21
        bl      rs_colname
        cmp     x1, #200
        mov     x9, #200
        csel    x2, x1, x9, ls
        mov     x1, x0
        mov     x0, x19
        bl      sq_append
        add     x24, x24, #1
        b       1b
3:      la      x1, px_msg
        sub     x1, x0, x1
        la      x0, px_msg
        bl      sq_fail

// wr_check(x0 table, x1 values, x2 rowid, x3 the row's rowid now (INSERT: the same), x4 1 to
// check that the rowid is free): affinity, then NOT NULL, the rowid, and every UNIQUE index.
// The INTEGER PRIMARY KEY is stored as NULL: the rowid is its value.
fn wr_check
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, #0
1:      ldr     x9, [x19, #TB_ncols]
        cmp     x24, x9
        b.hs    4f
        add     x25, x20, x24, lsl #5
        ldr     x9, [x19, #TB_ipk]
        cmp     x24, x9
        b.ne    2f
        svnull  x25
        b       3f
2:      ldr     x9, [x19, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x26, x24, x10, x9
        mov     x0, x25
        ldr     x1, [x26, #CO_aff]
        bl      sv_affinity_store
        ldr     x9, [x26, #CO_notnull]
        cbz     x9, 3f
        ldr     x9, [x25, #SV_type]
        cbnz    x9, 3f
        str     x24, [sp, #-16]!
        lit     x0, x1, "NOT NULL"
        mov     x2, x19
        mov     x3, sp
        mov     x4, #1
        bl      wr_constraint
3:      add     x24, x24, #1
        b       1b
4:      ldr     x9, [x19, #TB_nchk]     // CHECK constraints (Constraint.s)
        cbz     x9, 41f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        bl      ck_row
41:     cbz     x23, 5f                 // the rowid
        ldr     x0, [x19, #TB_root]
        mov     x1, x21
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 5f
        ldr     x9, [x19, #TB_ipk]
        ldr     x10, [x19, #TB_ncols]
        tst     x9, x9
        csel    x9, x10, x9, mi
        str     x9, [sp, #-16]!
        lit     x0, x1, "UNIQUE"
        mov     x2, x19
        mov     x3, sp
        mov     x4, #1
        bl      wr_constraint
5:      mov     x0, x19                 // each UNIQUE index, newest first, as SQLite checks them
        bl      wr_ix_count
        mov     x25, x0
6:      cbz     x25, 9f
        sub     x25, x25, #1
        mov     x0, x19
        mov     x1, x25
        bl      wr_ix_at
        mov     x24, x0
        ldr     x9, [x24, #IX_unique]
        cbz     x9, 6b
        mov     x0, x24
        mov     x1, x20
        mov     x2, x21
        la      x3, wr_knew
        bl      ex_ixkey
        cbnz    x2, 6b
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x24, #IX_root]
        ldr     x3, [x24, #IX_ncols]
        mov     x4, x22
        bl      ix_conflict
        cbz     x0, 6b
        lit     x0, x1, "UNIQUE"
        mov     x2, x19
        add     x3, x24, #IX_cols
        ldr     x4, [x24, #IX_ncols]
        bl      wr_constraint
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_ix_count(x0 table) -> x0 = its indexes
leaf wr_ix_count
        ldr     x9, [x0, #TB_index]
        mov     x0, #0
1:      cbz     x9, 9f
        add     x0, x0, #1
        ldr     x9, [x9, #IX_next]
        b       1b
9:      ret

// wr_ix_at(x0 table, x1 n) -> x0 = its index n, oldest first (the schema's order). SQLite keeps
// them newest first, and checks UNIQUE constraints in that order.
leaf wr_ix_at
        ldr     x0, [x0, #TB_index]
1:      cbz     x1, 9f
        ldr     x0, [x0, #IX_next]
        sub     x1, x1, #1
        b       1b
9:      ret

// wr_index_add(x0 table, x1 values, x2 rowid): the row's key into every index
fn wr_index_add
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        mov     x21, x2
        ldr     x19, [x0, #TB_index]
1:      cbz     x19, 9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        la      x3, wr_knew
        bl      ex_ixkey
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x19, #IX_root]
        bl      ix_insert
        ldr     x19, [x19, #IX_next]
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// wr_index_remove(x0 table, x1 values, x2 rowid): the row's key out of every index. A key that
// is not there means the index and the table disagree.
fn wr_index_remove
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        mov     x21, x2
        ldr     x19, [x0, #TB_index]
1:      cbz     x19, 9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        la      x3, wr_kold
        bl      ex_ixkey
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x19, #IX_root]
        bl      ix_delete
        cbz     x0, 8f
        ldr     x19, [x19, #IX_next]
        b       1b
8:      bl      sq_corrupt
9:      restore x21, x22
        restore x19, x20
        ret_fn

// wr_mustbeint(x0 value) -> x0: a rowid given in SQL must be an integer (OP_MustBeInt)
fn wr_mustbeint
        save    x19, x20
        mov     x19, x0
        mov     x1, #AFF_NUMERIC
        bl      sv_affinity_cmp
        mov     x0, x19
        bl      sv_real_to_int
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        b.ne    1f
        ldr     x0, [x19, #SV_i]
        restore x19, x20
        ret_fn
1:      bl      ex_mismatch

// wr_full(): no rowid is left
fn wr_full
        sq_error "SQLSTATE[HY000]: General error: 13 database or disk is full"

// ---------------------------------------------------------------------------------------------
// sqlite_sequence
// ---------------------------------------------------------------------------------------------

// wr_seq_cb(x0 page, x1 header): looks for wr_seqname's row
fn wr_seq_cb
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
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #2
        bl      pl_fetch
        str     x2, [sp, #-16]!
        la      x2, wr_sv
        mov     x3, #2
        bl      rec_decode
        ldr     x9, [sp], #16
        cmp     x0, #2
        b.lo    2f
        la      x10, wr_sv
        ldr     x11, [x10, #SV_type]
        cmp     x11, #SV_TEXT
        b.ne    2f
        str     x9, [sp, #-16]!
        ldp     x0, x1, [x10, #SV_i]
        la      x9, wr_seqname
        ldp     x2, x3, [x9]
        bl      memeq
        ldr     x9, [sp], #16
        cbz     x0, 2f
        str     x9, [sp, #-16]!
        la      x0, wr_sv
        add     x0, x0, #SV_SIZE
        bl      sv_to_int
        ldr     x9, [sp], #16
        la      x10, wr_seqfound
        stp     x0, x9, [x10]
        mov     x9, #1
        la      x10, bt_stop
        str     x9, [x10]
        b       9f
2:      add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// wr_seq_find(x0 table) -> x0 = its seq in sqlite_sequence (0 when it has no row), x1 = the
// row's rowid (0: none)
fn wr_seq_find
        la      x9, wr_seqfound
        stp     xzr, xzr, [x9]
        la      x9, sc_seq
        ldr     x9, [x9]
        cbz     x9, 9f
        ldp     x10, x11, [x0, #TB_name]
        la      x12, wr_seqname
        stp     x10, x11, [x12]
        ldr     x0, [x9, #TB_root]
        la      x1, wr_seq_cb
        bl      bt_each
9:      la      x9, wr_seqfound
        ldp     x0, x1, [x9]
        ret_fn

// wr_seq_put(x0 table, x1 seq, x2 the row's rowid, or 0 to add one)
fn wr_seq_put
        save    x19, x20
        save    x21, x22
        la      x9, sc_seq
        ldr     x19, [x9]
        cbz     x19, 9f
        mov     x20, x2
        la      x9, wr_sv
        mov     x10, #SV_TEXT
        str     x10, [x9, #SV_type]
        ldp     x10, x11, [x0, #TB_name]
        stp     x10, x11, [x9, #SV_i]
        mov     x10, #SV_INT
        stp     x10, x1, [x9, #SV_SIZE]
        stp     xzr, xzr, [x9, #(SV_SIZE + 16)]
        cbnz    x20, 1f
        ldr     x0, [x19, #TB_root]
        bl      bt_max_rowid
        add     x21, x0, #1
        la      x0, wr_sv
        mov     x1, #2
        mov     x2, x21
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        ldr     x0, [x19, #TB_root]
        mov     x1, x21
        bl      wr_put
        b       9f
1:      ldr     x0, [x19, #TB_root]
        mov     x1, x20
        bl      wr_drop_overflow
        la      x0, wr_sv
        mov     x1, #2
        mov     x2, x20
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        ldr     x0, [x19, #TB_root]
        mov     x1, x20
        bl      bt_replace
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// INSERT, UPDATE, DELETE
// ---------------------------------------------------------------------------------------------

// wr_defaults(x0 table): every column's DEFAULT into wr_vals
fn wr_defaults
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
1:      ldr     x9, [x19, #TB_ncols]
        cmp     x20, x9
        b.hs    9f
        la      x21, wr_vals
        add     x21, x21, x20, lsl #5
        ldr     x9, [x19, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x22, x20, x10, x9
        ldr     x9, [x22, #CO_dkind]
        cbnz    x9, 2f
        svnull  x21
        b       8f
2:      cmp     x9, #1
        b.ne    3f
        add     x1, x22, #CO_dval
        svcopy  x21, x1
        b       8f
3:      cmp     x9, #DK_EXPR            // an expression: evaluated for each row
        b.ne    31f
        ldr     x0, [x22, #CO_dval + SV_i]
        mov     x1, x21
        bl      ex_eval
        b       8f
31:     str     x9, [sp, #-16]!         // CURRENT_TIMESTAMP, CURRENT_DATE, CURRENT_TIME: UTC
        bl      now
        la      x1, wr_now
        bl      sq_fmt_datetime
        ldr     x9, [sp], #16
        la      x10, wr_now
        mov     x11, #19
        cmp     x9, #2
        b.eq    4f
        mov     x11, #10
        cmp     x9, #3
        b.eq    4f
        add     x10, x10, #11
        mov     x11, #8
4:      mov     x9, #SV_TEXT
        str     x9, [x21, #SV_type]
        stp     x10, x11, [x21, #SV_i]
8:      add     x20, x20, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ex_insert(x0 stmt) -> x0 = rows inserted. Without a rowid, a row gets one more than the
// largest there is (and, with AUTOINCREMENT, than the largest there ever was).
fn ex_insert
        ldr     x9, [x0, #ST_ins]       // OR, SELECT, DEFAULT VALUES, ON CONFLICT (Upsert.s)
        cbz     x9, 0f
        bl      up_insert
        ret_fn
0:      save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        ldr     x20, [x19, #ST_table]
        la      x9, ex_tb
        str     x20, [x9]
        ldr     x21, [x20, #TB_ncols]
        mov     x27, #0                 // AUTOINCREMENT: the largest rowid so far
        mov     x28, #0                 // and its sqlite_sequence row
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_AUTOINC
        b.eq    1f
        mov     x0, x20
        bl      wr_seq_find
        mov     x27, x0
        mov     x28, x1
1:      mov     x22, #0                 // the row
.Lins_row:
        ldr     x9, [x19, #ST_nrows]
        cmp     x22, x9
        b.hs    .Lins_done
        mov     x0, x20
        bl      wr_defaults
        ldr     x9, [x19, #ST_rows]
        ldr     x25, [x9, x22, lsl #3]
        ldr     x26, [x19, #ST_ilist]
        mov     x23, #0                 // a rowid given?
        mov     x24, #0
2:      ldr     x9, [x19, #ST_nvals]
        cmp     x24, x9
        b.hs    4f
        ldr     x0, [x25, x24, lsl #3]
        la      x1, wr_rid
        ldr     x9, [x26, x24, lsl #3]
        cmp     x9, x21
        b.eq    21f                     // rowid, oid or _rowid_
        la      x1, wr_vals
        add     x1, x1, x9, lsl #5
        ldr     x10, [x20, #TB_ipk]
        cmp     x9, x10
        b.ne    22f
21:     mov     x23, #1
22:     str     x1, [sp, #-16]!
        bl      ex_eval
        ldr     x1, [sp], #16
        la      x9, wr_rid              // the INTEGER PRIMARY KEY is the rowid too
        cmp     x1, x9
        b.eq    3f
        ldr     x9, [x26, x24, lsl #3]
        ldr     x10, [x20, #TB_ipk]
        cmp     x9, x10
        b.ne    3f
        la      x0, wr_rid
        svcopy  x0, x1
3:      add     x24, x24, #1
        b       2b
4:      cbz     x23, 5f                 // the rowid
        la      x0, wr_rid
        ldr     x9, [x0, #SV_type]
        cbz     x9, 5f                  // NULL: as if there were none
        bl      wr_mustbeint
        mov     x24, x0
        mov     x26, #1                 // check that it is free
        b       6f
5:      ldr     x0, [x20, #TB_root]
        bl      bt_max_rowid
        cmp     x0, x27
        csel    x0, x0, x27, ge
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    .Lins_full
        add     x24, x0, #1
        mov     x26, #0
6:      mov     x0, x20
        la      x1, wr_vals
        mov     x2, x24
        mov     x3, x24
        mov     x4, x26
        bl      wr_check
        ldr     x9, [x20, #TB_nfk]      // foreign keys, its own or other tables' (Constraint.s)
        ldr     x10, [x20, #TB_refs]
        orr     x9, x9, x10
        cbz     x9, 61f
        mov     x0, x20
        la      x1, wr_vals
        mov     x2, x24
        bl      fk_insert
61:     la      x0, wr_vals
        mov     x1, x21
        mov     x2, x24
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        ldr     x0, [x20, #TB_root]
        mov     x1, x24
        bl      wr_put
        mov     x0, x20
        la      x1, wr_vals
        mov     x2, x24
        bl      wr_index_add
        la      x9, ex_last
        str     x24, [x9]
        cmp     x24, x27
        csel    x27, x24, x27, gt
        add     x22, x22, #1
        b       .Lins_row
.Lins_done:
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_AUTOINC
        b.eq    7f
        mov     x0, x20
        mov     x1, x27
        mov     x2, x28
        bl      wr_seq_put
7:      mov     x0, x22
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lins_full:
        bl      wr_full

// ex_update(x0 stmt) -> x0 = rows updated (matched, as sqlite3_changes() counts them)
fn ex_update
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        bl      ex_rowids
        b       .Lupd_start

// ex_update_rows(x0 stmt, x1 rowids, x2 count) -> x0 = count: the statement's assignments on
// those rows (a foreign key's ON DELETE or ON UPDATE action, Constraint.s)
fn ex_update_rows
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x0, x1
        mov     x1, x2
.Lupd_start:
        ldr     x20, [x19, #ST_table]
        ldr     x21, [x20, #TB_ncols]
        mov     x22, x0
        mov     x23, x1
        mov     x27, #0
.Lupd_row:
        cmp     x27, x23
        b.hs    .Lupd_done
        ldr     x24, [x22, x27, lsl #3] // the rowid
        ldr     x0, [x20, #TB_root]     // the row as it is, copied: the pages are about to change
        mov     x1, x24
        mov     x2, #0
        bl      bt_seek
        cbz     x1, .Lupd_next
        mov     x25, x0
        bl      bt_leaf
        mov     x2, x25
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        mov     x25, x1
        mov     x9, #WR_RECMAX
        cmp     x1, x9
        la      x26, wr_old
        b.ls    1f
        stp     x0, x1, [sp, #-16]!
        mov     x0, x1
        bl      arena_alloc
        mov     x26, x0
        ldp     x0, x1, [sp], #16
1:      mov     x1, x0
        mov     x0, x26
        mov     x2, x25
        bl      memcpy
        mov     x0, x26
        mov     x1, x25
        mov     x2, x24
        mov     x3, x20
        bl      ex_load
        la      x0, wr_vals             // the new row starts as the old one
        la      x1, ex_row
        add     x2, x21, #1
        lsl     x2, x2, #5
        bl      memcpy
        la      x0, wr_rid
        svnull  x0
        mov     x25, #0                 // every assignment, against the old row
        mov     x26, #0                 // the rowid assigned?
2:      ldr     x9, [x19, #ST_ncol]
        cmp     x25, x9
        b.hs    4f
        ldr     x9, [x19, #ST_cols]
        add     x9, x9, x25, lsl #5
        ldr     x0, [x9, #AS_expr]
        ldr     x10, [x9, #AS_slot]
        la      x1, wr_vals
        add     x1, x1, x10, lsl #5
        cmp     x10, x21
        b.eq    21f
        ldr     x11, [x20, #TB_ipk]
        cmp     x10, x11
        b.ne    22f
21:     la      x1, wr_rid
        mov     x26, #1
22:     bl      ex_eval
        add     x25, x25, #1
        b       2b
4:      mov     x25, x24                // the new rowid
        cbz     x26, 5f
        la      x0, wr_rid
        bl      wr_mustbeint
        mov     x25, x0
5:      mov     x0, x20
        la      x1, wr_vals
        mov     x2, x25
        mov     x3, x24
        cmp     x25, x24
        cset    x4, ne
        bl      wr_check
        ldr     x9, [x20, #TB_nfk]      // foreign keys (Constraint.s)
        ldr     x10, [x20, #TB_refs]
        orr     x9, x9, x10
        cbz     x9, 51f
        mov     x0, x20
        la      x1, ex_row
        mov     x2, x24
        la      x3, wr_vals
        mov     x4, x25
        mov     x5, x19
        bl      fk_update
51:     ldr     x26, [x20, #TB_index]   // the indexes whose key changed
6:      cbz     x26, 8f
        mov     x0, x26
        la      x1, ex_row
        mov     x2, x24
        la      x3, wr_kold
        bl      ex_ixkey
        stp     x0, x1, [sp, #-16]!
        mov     x0, x26
        la      x1, wr_vals
        mov     x2, x25
        la      x3, wr_knew
        bl      ex_ixkey
        mov     x28, x0
        mov     x9, x1
        ldp     x0, x1, [sp], #16
        stp     x9, xzr, [sp, #-16]!
        mov     x2, x28
        mov     x3, x9
        bl      sv_memcmp
        cbz     x0, 7f
        mov     x0, x26
        la      x1, ex_row
        mov     x2, x24
        la      x3, wr_kold
        bl      ex_ixkey
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x26, #IX_root]
        bl      ix_delete
        cbz     x0, .Lupd_corrupt
        ldr     x2, [sp]
        mov     x1, x28
        ldr     x0, [x26, #IX_root]
        bl      ix_insert
7:      add     sp, sp, #16
        ldr     x26, [x26, #IX_next]
        b       6b
8:      ldr     x0, [x20, #TB_root]     // the row itself
        mov     x1, x24
        bl      wr_drop_overflow
        la      x0, wr_vals
        mov     x1, x21
        mov     x2, x25
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        cmp     x25, x24
        b.ne    9f
        ldr     x0, [x20, #TB_root]
        mov     x1, x24
        bl      bt_replace
        b       .Lupd_next
9:      stp     x2, x3, [sp, #-16]!
        ldr     x0, [x20, #TB_root]
        mov     x1, x24
        bl      bt_delete
        ldp     x2, x3, [sp], #16
        ldr     x0, [x20, #TB_root]
        mov     x1, x25
        bl      wr_put
.Lupd_next:
        la      x9, fk_hold             // its foreign keys' actions, now that it is written
        ldr     x9, [x9]
        cbz     x9, 55f
        bl      fk_after
55:     add     x27, x27, #1
        b       .Lupd_row
.Lupd_done:
        mov     x0, x23
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lupd_corrupt:
        bl      sq_corrupt

// ex_delete(x0 stmt) -> x0 = rows deleted
fn ex_delete
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #ST_table]
        bl      ex_rowids
        mov     x21, x0
        mov     x22, x1
        b       .Ldel_start

// ex_delete_rows(x0 table, x1 rowids, x2 count) -> x0 = count: those rows deleted (a foreign
// key's ON DELETE CASCADE, Constraint.s)
fn ex_delete_rows
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x20, x0
        mov     x21, x1
        mov     x22, x2
.Ldel_start:
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    9f
        ldr     x24, [x21, x23, lsl #3]
        mov     x0, x20
        mov     x1, x24
        bl      ex_fetch
        cbz     x0, 2f
        ldr     x9, [x20, #TB_nfk]      // foreign keys (Constraint.s)
        ldr     x10, [x20, #TB_refs]
        orr     x9, x9, x10
        cbz     x9, 11f
        mov     x0, x20
        la      x1, ex_row
        mov     x2, x24
        bl      fk_delete
11:     mov     x0, x20
        la      x1, ex_row
        mov     x2, x24
        bl      wr_index_remove
        ldr     x0, [x20, #TB_root]
        mov     x1, x24
        bl      wr_drop_overflow
        ldr     x0, [x20, #TB_root]
        mov     x1, x24
        bl      bt_delete
        la      x9, fk_hold             // its foreign keys' actions, now that it is gone
        ldr     x9, [x9]
        cbz     x9, 2f
        bl      fk_after
2:      add     x23, x23, #1
        b       1b
9:      mov     x0, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// sqlite_schema
// ---------------------------------------------------------------------------------------------

// wr_schema_add(x0 type, x1 tlen, x2 name, x3 nlen, x4 table, x5 tablelen, x6 root, x7 sql (0:
// NULL)) and the SQL's length in wr_want+8: a row in sqlite_schema
fn wr_schema_add
        save    x19, x20
        la      x9, wr_sv
        mov     x10, #SV_TEXT
        str     x10, [x9, #SV_type]
        stp     x0, x1, [x9, #SV_i]
        str     x10, [x9, #(SV_SIZE + SV_type)]
        stp     x2, x3, [x9, #(SV_SIZE + SV_i)]
        str     x10, [x9, #(2 * SV_SIZE + SV_type)]
        stp     x4, x5, [x9, #(2 * SV_SIZE + SV_i)]
        mov     x10, #SV_INT
        stp     x10, x6, [x9, #(3 * SV_SIZE)]
        add     x11, x9, #(4 * SV_SIZE)
        svnull  x11
        cbz     x7, 1f
        mov     x10, #SV_TEXT
        str     x10, [x11, #SV_type]
        la      x12, wr_want
        ldr     x12, [x12, #8]
        stp     x7, x12, [x11, #SV_i]
1:      mov     x0, #1
        bl      bt_max_rowid
        add     x19, x0, #1
        la      x0, wr_sv
        mov     x1, #5
        mov     x2, x19
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        mov     x0, #1
        mov     x1, x19
        bl      wr_put
        restore x19, x20
        ret_fn

// wr_schema_cb(x0 page, x1 header): the sqlite_schema rows wr_mode and wr_want pick, onto ex_rvec
fn wr_schema_cb
        save    x19, x20
        save    x21, x22
        save    x23, x24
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
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #2
        bl      pl_fetch
        mov     x23, x2
        la      x2, wr_sv
        mov     x3, #3
        bl      rec_decode
        cmp     x0, #3
        b.lo    8f
        la      x24, wr_sv
        la      x9, wr_mode
        ldr     x9, [x9]
        cmp     x9, #1
        b.ne    2f
        add     x24, x24, #(2 * SV_SIZE) // a table's rows: by tbl_name
        b       3f
2:      ldr     x9, [x24, #SV_type]     // an index's row: type 'index', by name
        cmp     x9, #SV_TEXT
        b.ne    8f
        ldp     x0, x1, [x24, #SV_i]
        lit     x2, x3, "index"
        bl      memeq
        cbz     x0, 8f
        add     x24, x24, #SV_SIZE
3:      ldr     x9, [x24, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    8f
        ldp     x0, x1, [x24, #SV_i]
        la      x9, wr_want
        ldp     x2, x3, [x9]
        bl      memieq
        cbz     x0, 8f
        mov     x0, x23
        bl      ex_rv_push
8:      add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_schema_remove(x0 mode, x1 name, x2 len): delete a table's rows (1) or an index's (2)
fn wr_schema_remove
        save    x19, x20
        save    x21, x22
        la      x9, wr_mode
        str     x0, [x9]
        la      x9, wr_want
        stp     x1, x2, [x9]
        la      x9, ex_rvec
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        mov     x0, #1
        la      x1, wr_schema_cb
        bl      bt_each
        la      x9, ex_rvec
        ldp     x19, x20, [x9]
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    9f
        ldr     x22, [x19, x21, lsl #3]
        mov     x0, #1
        mov     x1, x22
        bl      wr_drop_overflow
        mov     x0, #1
        mov     x1, x22
        bl      bt_delete
        add     x21, x21, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// wr_reserved(x0 name, x1 len) -> x0 = 1 for names that start with sqlite_
fn wr_reserved
        cmp     x1, #7
        b.lo    8f
        mov     x1, #7
        lit     x2, x3, "sqlite_"
        bl      memieq
        ret_fn
8:      mov     x0, #0
        ret_fn

// wr_written(x0 stmt) -> x0, x1 = the object's name as the statement wrote it, quotes and all,
// for the messages SQLite words with the token (%T)
fn wr_written
        save    x19, x20
        ldr     x19, [x0, #ST_text]
        mov     x20, x19
1:      ldrb    w9, [x20]
        cmp     w9, #'"'
        b.eq    2f
        cmp     w9, #'`'
        b.eq    2f
        cmp     w9, #'\''
        b.eq    2f
        cmp     w9, #'['
        b.ne    5f
        mov     w9, #']'
2:      add     x20, x20, #1            // a quoted name, doubled quotes inside
3:      ldrb    w10, [x20]
        cbz     w10, 7f
        add     x20, x20, #1
        cmp     w10, w9
        b.ne    3b
        ldrb    w10, [x20]
        cmp     w10, w9
        b.ne    7f
        cmp     w9, #']'
        b.eq    7f
        add     x20, x20, #1
        b       3b
5:      ldrb    w0, [x20]               // a bare name
        bl      px_idchar
        cbz     x0, 7f
        add     x20, x20, #1
        b       5b
7:      ldrb    w9, [x20]               // main."users": the part after the dot
        cmp     w9, #'.'
        b.ne    8f
        add     x20, x20, #1
        mov     x19, x20
        b       1b
8:      mov     x0, x19
        sub     x1, x20, x19
        restore x19, x20
        ret_fn

// wr_sqltext(x0 prefix, x1 plen, x2 stmt) -> x0 = prefix + the statement from its name on, the
// text sqlite_schema keeps; its length goes to wr_want+8
fn wr_sqltext
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x21, #ST_tlen]
        add     x0, x20, x9
        la      x9, wr_want
        str     x0, [x9, #8]
        mov     x9, #WR_RECMAX
        cmp     x0, x9
        la      x22, wr_sql
        b.ls    1f
        bl      arena_alloc
        mov     x22, x0
1:      mov     x0, x22
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        ldr     x1, [x21, #ST_text]
        ldr     x2, [x21, #ST_tlen]
        bl      sq_append
        mov     x0, x22
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// DDL
// ---------------------------------------------------------------------------------------------

// ex_ddl(x0 stmt) -> x0 = 0
fn ex_ddl
        ldr     x9, [x0, #ST_kind]
        cmp     x9, #SK_CREATE_TABLE
        b.ne    1f
        bl      wr_create_table
        b       9f
1:      cmp     x9, #SK_CREATE_INDEX
        b.ne    2f
        bl      wr_create_index
        b       9f
2:      cmp     x9, #SK_DROP_TABLE
        b.ne    3f
        bl      wr_drop_table
        b       9f
3:      cmp     x9, #SK_ALTER
        b.ne    4f
        bl      ex_alter                // ALTER TABLE (Alter.s)
        b       9f
4:      bl      wr_drop_index
9:      mov     x0, #0
        ret_fn

// wr_reserved_fail(x0 name, x1 len)
fn wr_reserved_fail
        mov     x2, x0
        mov     x3, x1
        lit     x0, x1, "object name reserved for internal use: "
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3

// wr_create_table(x0 stmt): the root page, the sqlite_schema row, a root page and a row for
// every UNIQUE or PRIMARY KEY constraint (sqlite_autoindex_T_N), and sqlite_sequence for the
// first AUTOINCREMENT table
fn wr_create_table
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #ST_def]
        la      x9, sq_npages
        ldr     x9, [x9]
        cbnz    x9, 1f
        bl      sq_init_database
1:      ldp     x0, x1, [x19, #ST_name]
        bl      wr_reserved
        cbz     x0, 2f
        ldp     x0, x1, [x19, #ST_name]
        bl      wr_reserved_fail
2:      ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        cbz     x0, 3f
        ldr     x9, [x19, #ST_ifx]
        cbnz    x9, 9f
        mov     x0, x19
        bl      wr_written
        mov     x2, x0
        mov     x3, x1
        lit     x0, x1, "table "
        lit     x4, x5, " already exists"
        bl      ex_fail3
3:      ldp     x0, x1, [x19, #ST_name]
        bl      sc_index
        cbz     x0, 4f
        lit     x0, x1, "there is already an index named "
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
4:      ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.eq    5f
        lit     x0, x1, "this driver cannot create "
        ldp     x2, x3, [x19, #ST_name]
        lit     x4, x5, ": it would not be able to read it"
        bl      ex_refuse3
5:      mov     x0, #PG_LEAF_TABLE
        bl      wr_new_tree
        mov     x21, x0
        lit     x0, x1, "CREATE TABLE "
        mov     x2, x19
        bl      wr_sqltext
        mov     x7, x0
        lit     x0, x1, "table"
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, x2
        mov     x5, x3
        mov     x6, x21
        bl      wr_schema_add
        mov     x22, #0                 // sqlite_autoindex_<table>_<N>
6:      ldr     x9, [x20, #TB_nuq]
        cmp     x22, x9
        b.hs    7f
        mov     x0, #PG_LEAF_INDEX
        bl      wr_new_tree
        mov     x21, x0
        la      x0, wr_sql
        lit     x1, x2, "sqlite_autoindex_"
        bl      sq_append
        ldp     x1, x2, [x19, #ST_name]
        bl      sq_append
        mov     w9, #'_'
        strb    w9, [x0], #1
        mov     x23, x0
        add     x0, x22, #1
        mov     x1, x23
        bl      u64_to_dec
        add     x3, x23, x0
        la      x2, wr_sql
        sub     x3, x3, x2
        lit     x0, x1, "index"
        ldp     x4, x5, [x19, #ST_name]
        mov     x6, x21
        mov     x7, #0
        bl      wr_schema_add
        add     x22, x22, #1
        b       6b
7:      ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_AUTOINC
        b.eq    8f
        la      x9, sc_seq
        ldr     x9, [x9]
        cbnz    x9, 8f
        mov     x0, #PG_LEAF_TABLE
        bl      wr_new_tree
        mov     x21, x0
        lit     x7, x9, "CREATE TABLE sqlite_sequence(name,seq)"
        la      x10, wr_want
        str     x9, [x10, #8]
        lit     x0, x1, "table"
        lit     x2, x3, "sqlite_sequence"
        mov     x4, x2
        mov     x5, x3
        mov     x6, x21
        bl      wr_schema_add
8:      bl      sq_bump_schema
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_ix_fill_cb(x0 page, x1 header): CREATE INDEX: every row of the table into wr_ix
fn wr_ix_fill_cb
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
        la      x9, wr_ix
        ldr     x23, [x9]
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        mov     x24, x2
        ldr     x3, [x23, #IX_table]
        bl      ex_load
        mov     x0, x23
        la      x1, ex_row
        mov     x2, x24
        la      x3, wr_knew
        bl      ex_ixkey
        stp     x0, x1, [sp, #-16]!
        ldr     x9, [x23, #IX_unique]
        cbz     x9, 2f
        cbnz    x2, 2f
        mov     x2, x1
        mov     x1, x0
        ldr     x0, [x23, #IX_root]
        ldr     x3, [x23, #IX_ncols]
        mov     x4, x24
        bl      ix_conflict
        cbz     x0, 2f
        lit     x0, x1, "UNIQUE"
        ldr     x2, [x23, #IX_table]
        add     x3, x23, #IX_cols
        ldr     x4, [x23, #IX_ncols]
        bl      wr_constraint
2:      ldp     x1, x2, [sp], #16
        ldr     x0, [x23, #IX_root]
        bl      ix_insert
        add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// wr_create_index(x0 stmt): the root page, every row's key, and the sqlite_schema row
fn wr_create_index
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x20, [x19, #ST_def]
        ldp     x0, x1, [x19, #ST_onname]
        bl      sc_table
        mov     x21, x0
        cbnz    x21, 1f
        lit     x0, x1, "no such table: main."
        ldp     x2, x3, [x19, #ST_onname]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
1:      ldp     x0, x1, [x19, #ST_name]
        bl      wr_reserved
        cbz     x0, 2f
        ldp     x0, x1, [x19, #ST_name]
        bl      wr_reserved_fail
2:      ldp     x0, x1, [x19, #ST_name]
        bl      sc_index
        cbz     x0, 3f
        ldr     x9, [x19, #ST_ifx]
        cbnz    x9, 9f
        lit     x0, x1, "index "
        ldp     x2, x3, [x19, #ST_name]
        lit     x4, x5, " already exists"
        bl      ex_fail3
3:      ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        cbz     x0, 4f
        lit     x0, x1, "there is already a table named "
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
4:      ldr     x9, [x21, #TB_flags]
        tst     x9, #TBF_SYSTEM
        b.eq    41f
        lit     x0, x1, "table sqlite_master may not be indexed"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
41:     tst     x9, #TBF_UNUSABLE
        b.ne    .Lci_refuse
        ldr     x9, [x20, #IX_flags]
        cbnz    x9, .Lci_refuse
        ldr     x22, [x19, #ST_ncol]
        cmp     x22, #SQ_MAXIDXCOL
        b.hi    .Lci_refuse
        str     x22, [x20, #IX_ncols]
        str     x21, [x20, #IX_table]
        mov     x23, #0
5:      cmp     x23, x22
        b.hs    6f
        ldr     x9, [x19, #ST_cols]
        add     x24, x9, x23, lsl #4
        ldp     x0, x1, [x24]
        mov     x2, x21
        bl      sc_column
        tbnz    x0, #63, .Lci_nocol
        add     x9, x20, #IX_cols
        str     x0, [x9, x23, lsl #3]
        ldr     x9, [x21, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x0, x10, x9
        ldr     x9, [x9, #CO_coll]
        cbnz    x9, .Lci_refuse
        add     x23, x23, #1
        b       5b
6:      mov     x0, #PG_LEAF_INDEX
        bl      wr_new_tree
        str     x0, [x20, #IX_root]
        mov     x23, x0
        la      x9, wr_ix
        str     x20, [x9]
        ldr     x0, [x21, #TB_root]
        la      x1, wr_ix_fill_cb
        bl      bt_each
        lit     x0, x1, "CREATE INDEX "
        ldr     x9, [x20, #IX_unique]
        cbz     x9, 7f
        lit     x0, x1, "CREATE UNIQUE INDEX "
7:      mov     x2, x19
        bl      wr_sqltext
        mov     x7, x0
        lit     x0, x1, "index"
        ldp     x2, x3, [x19, #ST_name]
        ldp     x4, x5, [x21, #TB_name]
        mov     x6, x23
        bl      wr_schema_add
        bl      sq_bump_schema
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lci_nocol:
        lit     x0, x1, "no such column: "
        ldp     x2, x3, [x24]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
.Lci_refuse:
        lit     x0, x1, "this driver cannot keep "
        ldp     x2, x3, [x19, #ST_name]
        lit     x4, x5, " up to date: an index must be on plain columns, ascending, with the BINARY collation and no WHERE"
        bl      ex_refuse3

// wr_drop_table(x0 stmt): its pages and its indexes' onto the freelist, its sqlite_schema rows
// (indexes and triggers too) and its sqlite_sequence row gone
fn wr_drop_table
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        mov     x20, x0
        cbnz    x20, 1f
        ldr     x9, [x19, #ST_ifx]
        cbnz    x9, 9f
        lit     x0, x1, "no such table: "
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
1:      ldp     x0, x1, [x20, #TB_name]
        bl      wr_reserved
        cbz     x0, 2f
        lit     x0, x1, "table "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, " may not be dropped"
        bl      ex_fail3
2:      ldr     x0, [x20, #TB_root]
        cmp     x0, #2
        b.lo    3f
        bl      bt_free_tree
3:      ldr     x21, [x20, #TB_index]
4:      cbz     x21, 5f
        ldr     x0, [x21, #IX_root]
        cmp     x0, #2
        b.lo    41f
        bl      bt_free_tree
41:     ldr     x21, [x21, #IX_next]
        b       4b
5:      mov     x0, #1
        ldp     x1, x2, [x20, #TB_name]
        bl      wr_schema_remove
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_AUTOINC
        b.eq    6f
        mov     x0, x20
        bl      wr_seq_find
        cbz     x1, 6f
        la      x9, sc_seq
        ldr     x9, [x9]
        ldr     x0, [x9, #TB_root]
        bl      bt_delete
6:      bl      sq_bump_schema
9:      restore x21, x22
        restore x19, x20
        ret_fn

// wr_drop_index(x0 stmt)
fn wr_drop_index
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldp     x0, x1, [x19, #ST_name]
        bl      sc_index
        mov     x20, x0
        cbnz    x20, 1f
        ldr     x9, [x19, #ST_ifx]
        cbnz    x9, 9f
        lit     x0, x1, "no such index: "
        ldp     x2, x3, [x19, #ST_name]
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
1:      ldp     x0, x1, [x20, #IX_name]
        cmp     x1, #17
        b.lo    2f
        mov     x1, #17
        lit     x2, x3, "sqlite_autoindex_"
        bl      memieq
        cbz     x0, 2f
        lit     x0, x1, "index associated with UNIQUE or PRIMARY KEY constraint cannot be dropped"
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x5, #0
        bl      ex_fail3
2:      ldr     x0, [x20, #IX_root]
        cmp     x0, #2
        b.lo    3f
        bl      bt_free_tree
3:      mov     x0, #2
        ldp     x1, x2, [x20, #IX_name]
        bl      wr_schema_remove
        bl      sq_bump_schema
9:      restore x21, x22
        restore x19, x20
        ret_fn
