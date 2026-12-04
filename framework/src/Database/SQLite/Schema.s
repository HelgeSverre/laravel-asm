// framework/src/Database/SQLite/Schema.s
//
// The schema: sqlite_schema's CREATE statements parsed into tables, columns and indexes, as
// sqlite3InitOne does. A worker keeps them from one statement to the next while the file is the
// one it opened (sq_epoch) and the schema cookie at header offset 40 is unchanged: every
// CREATE and DROP, ours or another process's, bumps the cookie.
//
// What this driver cannot keep up to date is marked rather than refused outright, so the rest
// of the database stays usable:
//
//   read-only   triggers, STRICT, ON CONFLICT clauses other than ABORT, collations other than
//               BINARY, CHECK constraints the expression parser does not read, and indexes that
//               are partial, on expressions, DESC or with another collation
//   unusable    WITHOUT ROWID, generated columns, virtual tables, and definitions it cannot parse
//
// Payloads larger than their page continue on overflow pages: pl_fetch assembles them for
// reading and pl_cell writes them.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set SC_MAXENT, 4096
        .set PL_STATIC, 0x10000
        .set PD_used, 8

        .data
        .balign 8
// sqlite_schema itself (fileformat2.html, 2.6), for SELECT ... FROM sqlite_schema
        .global sc_master_tb
sc_master_tb:
        .quad   sc_n_schema, 13, 1, 5, sc_master_cols, -1, TBF_READONLY | TBF_SYSTEM
        .quad   sc_why_system, sc_why_system_len, 0, 0, 0, 0
        .quad   0, 0, 0, 0, 0, 0, 0             // no foreign keys, CHECKs or PRIMARY KEY
sc_master_cols:
        .quad   sc_n_type, 4, AFF_TEXT, 0, 0, 0, 0, 0, 0, 0, 0, sc_t_text, 4, 0, 0, 1
        .quad   sc_n_name, 4, AFF_TEXT, 0, 0, 0, 0, 0, 0, 0, 0, sc_t_text, 4, 0, 0, 1
        .quad   sc_n_tbl, 8, AFF_TEXT, 0, 0, 0, 0, 0, 0, 0, 0, sc_t_text, 4, 0, 0, 1
        .quad   sc_n_root, 8, AFF_INTEGER, 0, 0, 0, 0, 0, 0, 0, 0, sc_t_int, 3, 0, 0, 1
        .quad   sc_n_sql, 3, AFF_TEXT, 0, 0, 0, 0, 0, 0, 0, 0, sc_t_text, 4, 0, 0, 1

        .section .rodata
sc_n_schema:    .ascii "sqlite_schema"
sc_n_type:      .ascii "type"
sc_n_name:      .ascii "name"
sc_n_tbl:       .ascii "tbl_name"
sc_n_root:      .ascii "rootpage"
sc_n_sql:       .ascii "sql"
sc_t_text:      .ascii "text"
sc_t_int:       .ascii "int"
sc_why_system:  .ascii "sqlite_schema"
        .set sc_why_system_len, . - sc_why_system

        .bss
        .balign 16
        .global sc_tables, sc_seq, sc_nent, sc_ent
sc_valid:       .skip 8
sc_key:         .skip 16                // the schema cookie and sq_epoch it was read at
sc_tables:      .skip 8                 // the first table; TB_next links the rest
sc_seq:         .skip 8                 // sqlite_sequence, if there is one
sc_nent:        .skip 8
sc_vals:        .skip SV_SIZE * 8
        .balign 16
sc_ent:         .skip SE_SIZE * SC_MAXENT
pl_page:        .skip SQ_MAXPAGE
        .balign 16
pl_bufs:        .skip PL_STATIC * 4

        .text

// ---------------------------------------------------------------------------------------------
// Payloads
// ---------------------------------------------------------------------------------------------

// pl_fetch(x0 cell, x1 page type, x2 slot) -> x0 = the payload, x1 = its bytes, x2 = the rowid
// (table leaves). A payload with overflow pages is assembled in buffer `slot` (0 for rows, 1 for
// index entries, 2 for the schema, 3 for a key being deleted), or in the arena when it is larger
// or the slot is 4 (Cursor.s: rows that must stay put while other cursors move).
fn pl_fetch
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0                 // bytes before the payload size
        cmp     x20, #PG_INTERIOR_INDEX
        b.ne    1f
        mov     x22, #4
1:      add     x0, x19, x22
        bl      sq_varint
        add     x22, x22, x1
        mov     x23, x0                 // P
        mov     x24, #0
        cmp     x20, #PG_LEAF_TABLE
        b.ne    2f
        add     x0, x19, x22
        bl      sq_varint
        add     x22, x22, x1
        mov     x24, x0                 // the rowid
2:      add     x19, x19, x22           // the payload
        mov     x0, x23
        and     x1, x20, #1
        eor     x1, x1, #1
        bl      sq_local
        cmp     x0, x23
        b.hs    .Lpl_local
        mov     x25, x0                 // bytes on the page
        cmp     x21, #4                 // slot 4: the general executor's rows, in the arena
        b.hs    3f
        mov     x9, #PL_STATIC
        cmp     x23, x9
        b.hi    3f
        la      x26, pl_bufs
        add     x26, x26, x21, lsl #16
        b       4f
3:      mov     x0, x23
        bl      arena_alloc
        mov     x26, x0
4:      mov     x0, x26
        mov     x1, x19
        mov     x2, x25
        bl      memcpy
        ldbe32  w20, [x19, x25]         // the first overflow page
        mov     x22, x25                // bytes assembled
5:      cmp     x22, x23
        b.hs    6f
        cbz     x20, .Lpl_corrupt
        mov     x0, x20
        la      x1, pl_page
        bl      sq_read
        la      x9, sq_usable
        ldr     x9, [x9]
        sub     x9, x9, #4
        sub     x2, x23, x22
        cmp     x2, x9
        csel    x2, x9, x2, hi
        add     x0, x26, x22
        add     x22, x22, x2
        la      x1, pl_page
        add     x1, x1, #4
        bl      memcpy
        la      x9, pl_page
        ldbe32  w20, [x9]
        b       5b
6:      mov     x19, x26
.Lpl_local:
        mov     x0, x19
        mov     x1, x23
        mov     x2, x24
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpl_corrupt:
        bl      sq_corrupt

// pl_cell(x0 dst, x1 payload, x2 P, x3 rowid, x4 1 for an index cell) -> x0 = the cell's length.
// A table-leaf cell is (P, rowid, payload), an index-leaf cell (P, payload); what does not fit
// on the page continues on overflow pages, which are written here.
fn pl_cell
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x0, x19
        mov     x1, x21
        bl      sq_putvarint
        mov     x24, x0                 // the cell's length so far
        cbnz    x23, 1f
        add     x0, x19, x24
        mov     x1, x22
        bl      sq_putvarint
        add     x24, x24, x0
1:      mov     x0, x21
        mov     x1, x23
        bl      sq_local
        mov     x25, x0                 // bytes on the page
        add     x0, x19, x24
        mov     x1, x20
        mov     x2, x25
        bl      memcpy
        add     x24, x24, x25
        cmp     x25, x21
        b.hs    9f
        add     x26, x19, x24           // where the next page's number goes
        add     x24, x24, #4
        mov     x27, x25                // bytes written
2:      cmp     x27, x21
        b.hs    9f
        bl      sq_alloc_page
        mov     x28, x0
        stbe32  w28, [x26]
        bl      sq_write
        mov     x26, x0
        str     wzr, [x26]              // the last page links to 0
        la      x9, sq_usable
        ldr     x9, [x9]
        sub     x9, x9, #4
        sub     x2, x21, x27
        cmp     x2, x9
        csel    x2, x9, x2, hi
        add     x0, x26, #4
        add     x1, x20, x27
        add     x27, x27, x2
        bl      memcpy
        b       2b
9:      mov     x0, x24
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The cache
// ---------------------------------------------------------------------------------------------

// sc_invalidate(): read the schema again before the next statement (after our own DDL)
fn sc_invalidate
        la      x9, sc_valid
        str     xzr, [x9]
        ret_fn

// sc_check(): inside a transaction. The schema as the file has it now, reread if it changed.
fn sc_check
        la      x9, sq_npages
        ldr     x9, [x9]
        mov     x10, #-1                // an empty file has no schema
        cbz     x9, 1f
        la      x11, sq_hdr
        ldbe32  w10, [x11, #40]
1:      la      x11, sq_epoch
        ldr     x11, [x11]
        la      x12, sc_valid
        ldr     x13, [x12]
        cbz     x13, 2f
        la      x12, sc_key
        ldp     x13, x14, [x12]
        cmp     x10, x13
        ccmp    x11, x14, #0, eq
        b.ne    2f
        ret_fn
2:      stp     x10, x11, [sp, #-16]!
        bl      sc_reload
        ldp     x10, x11, [sp], #16
        la      x12, sc_key
        stp     x10, x11, [x12]
        mov     x9, #1
        la      x12, sc_valid
        str     x9, [x12]
        ret_fn

// sc_collect_cb(x0 page, x1 header): every sqlite_schema row on the leaf into sc_ent
fn sc_collect_cb
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        la      x9, sc_nent
        ldr     x23, [x9]
        cmp     x23, #SC_MAXENT
        b.hs    .Lsc_many
        add     x10, x23, #1
        str     x10, [x9]
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x23, x23, x10, x9       // the entry
        mov     x0, x23
        mov     w1, #0
        mov     x2, #SE_SIZE
        bl      memset
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #2
        bl      pl_fetch
        str     x2, [x23, #SE_rowid]
        stp     x0, x1, [sp, #-16]!
        la      x0, sc_vals
        mov     w1, #0
        mov     x2, #(SV_SIZE * 5)
        bl      memset
        ldp     x0, x1, [sp], #16
        la      x2, sc_vals
        mov     x3, #5
        bl      rec_decode
        la      x24, sc_vals
        ldr     x9, [x24, #SV_type]     // type
        cmp     x9, #SV_TEXT
        b.ne    5f
        ldp     x0, x1, [x24, #SV_i]
        lit     x2, x3, "table"
        bl      memeq
        mov     x9, #1
        cbnz    x0, 2f
        ldp     x0, x1, [x24, #SV_i]
        lit     x2, x3, "index"
        bl      memeq
        mov     x9, #2
        cbnz    x0, 2f
        ldp     x0, x1, [x24, #SV_i]
        lit     x2, x3, "trigger"
        bl      memeq
        mov     x9, #3
        cbnz    x0, 2f
        mov     x9, #4
2:      str     x9, [x23, #SE_type]
        add     x0, x24, #SV_SIZE       // name
        add     x1, x23, #SE_name
        bl      .Lsc_text
        add     x0, x24, #(SV_SIZE * 2) // tbl_name
        add     x1, x23, #SE_tbl
        bl      .Lsc_text
        add     x0, x24, #(SV_SIZE * 4) // sql
        add     x1, x23, #SE_sql
        bl      .Lsc_text
        ldr     x9, [x24, #(SV_SIZE * 3 + SV_type)]
        cmp     x9, #SV_INT
        b.ne    5f
        ldr     x9, [x24, #(SV_SIZE * 3 + SV_i)]
        str     x9, [x23, #SE_root]
5:      add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lsc_text:      // x0 a value, x1 where (pointer, length) go: TEXT copied into the schema pool
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        str     x1, [sp, #16]
        ldr     x9, [x0, #SV_type]
        cmp     x9, #SV_TEXT
        b.ne    1f
        ldp     x0, x1, [x0, #SV_i]
        bl      px_dup
        ldr     x9, [sp, #16]
        stp     x0, x1, [x9]
1:      ldp     x29, x30, [sp], #32
        ret
.Lsc_many:
        sq_error "SQLSTATE[HY000]: General error: the schema has more objects than this driver reads."

// sc_restrict(x0 table, x1 flag, x2 why, x3 len): restrict the table, keeping the first reason
fn sc_restrict
        ldr     x9, [x0, #TB_flags]
        orr     x9, x9, x1
        str     x9, [x0, #TB_flags]
        ldr     x9, [x0, #TB_why]
        cbnz    x9, 1f
        stp     x2, x3, [x0, #TB_why]
1:      ret_fn

// sc_reload(): read sqlite_schema. The statements cached so far point into the old schema, so
// they go too.
fn sc_reload
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        la      x9, sc_valid
        str     xzr, [x9]
        bl      st_cache_clear
        la      x0, pd_schema
        str     xzr, [x0, #PD_used]
        bl      px_pool_set
        la      x9, sc_tables
        str     xzr, [x9]
        la      x9, sc_seq
        str     xzr, [x9]
        la      x9, sc_nent
        str     xzr, [x9]
        la      x9, sq_npages
        ldr     x9, [x9]
        cbz     x9, .Lsr_done
        mov     x0, #1
        la      x1, sc_collect_cb
        bl      bt_each

        // the tables
        mov     x19, #0
.Lsr_tables:
        la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x19, x9
        b.hs    .Lsr_indexes
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x20, x19, x10, x9
        ldr     x9, [x20, #SE_type]
        cmp     x9, #1
        b.ne    .Lsr_tnext
        mov     x9, #1
        la      x10, px_lenient
        str     x9, [x10]
        la      x0, px_jmp
        bl      px_setjmp
        cbnz    x0, .Lsr_tbad
        ldp     x0, x1, [x20, #SE_sql]
        cbz     x0, .Lsr_tbad
        bl      px_statement
        ldr     x9, [x0, #ST_kind]
        cmp     x9, #SK_CREATE_TABLE
        b.ne    .Lsr_tbad
        ldr     x21, [x0, #ST_def]
        mov     x0, x21                 // defaults, as a short record reads them (Alter.s)
        bl      al_defaults
        b       .Lsr_tok
.Lsr_tbad:
        la      x10, px_lenient
        str     xzr, [x10]
        mov     x0, #TB_SIZE
        bl      px_alloc
        mov     x21, x0
        mov     x9, #-1
        str     x9, [x21, #TB_ipk]
        mov     x0, x21
        mov     x1, #TBF_UNUSABLE
        lit     x2, x3, "a definition this driver does not read"
        bl      sc_restrict
.Lsr_tok:
        la      x10, px_lenient
        str     xzr, [x10]
        ldp     x9, x10, [x20, #SE_name]
        stp     x9, x10, [x21, #TB_name]
        ldr     x9, [x20, #SE_root]
        str     x9, [x21, #TB_root]
        cmp     x9, #2
        b.hs    1f
        mov     x0, x21
        mov     x1, #TBF_UNUSABLE
        lit     x2, x3, "a virtual table"
        bl      sc_restrict
1:      la      x9, sc_tables
        ldr     x10, [x9]
        str     x10, [x21, #TB_next]
        str     x21, [x9]
        ldp     x0, x1, [x21, #TB_name]
        lit     x2, x3, "sqlite_sequence"
        bl      memieq
        cbz     x0, .Lsr_tnext
        la      x9, sc_seq
        str     x21, [x9]
.Lsr_tnext:
        add     x19, x19, #1
        b       .Lsr_tables

        // the indexes, and the triggers
.Lsr_indexes:
        mov     x19, #0
.Lsr_iloop:
        la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x19, x9
        b.hs    .Lsr_done
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x20, x19, x10, x9
        ldr     x9, [x20, #SE_type]
        cmp     x9, #3
        b.ne    1f
        ldp     x0, x1, [x20, #SE_tbl]  // a trigger: the table is read-only
        bl      sc_table
        cbz     x0, .Lsr_inext
        mov     x1, #TBF_READONLY
        lit     x2, x3, "a trigger"
        bl      sc_restrict
        b       .Lsr_inext
1:      cmp     x9, #2
        b.ne    .Lsr_inext
        ldp     x0, x1, [x20, #SE_tbl]
        bl      sc_table
        cbz     x0, .Lsr_inext
        mov     x22, x0                 // the table
        ldr     x9, [x20, #SE_sql]
        cbz     x9, .Lsr_auto
        mov     x9, #1
        la      x10, px_lenient
        str     x9, [x10]
        la      x0, px_jmp
        bl      px_setjmp
        cbnz    x0, .Lsr_ibad
        ldp     x0, x1, [x20, #SE_sql]
        bl      px_statement
        ldr     x9, [x0, #ST_kind]
        cmp     x9, #SK_CREATE_INDEX
        b.ne    .Lsr_ibad
        mov     x23, x0                 // the statement
        ldr     x21, [x0, #ST_def]      // the index
        ldr     x24, [x23, #ST_ncol]
        cmp     x24, #SQ_MAXIDXCOL
        b.hi    .Lsr_iunknown
        str     x24, [x21, #IX_ncols]
        mov     x25, #0
2:      cmp     x25, x24                // its columns, by name
        b.hs    .Lsr_iok
        ldr     x26, [x23, #ST_cols]
        add     x26, x26, x25, lsl #4
        ldp     x0, x1, [x26]
        cbz     x0, .Lsr_iunknown       // an expression
        mov     x2, x22
        bl      sc_column
        tbnz    x0, #63, .Lsr_iunknown
        add     x9, x21, #IX_cols
        str     x0, [x9, x25, lsl #3]
        add     x25, x25, #1
        b       2b
.Lsr_iunknown:
        ldr     x9, [x21, #IX_flags]
        orr     x9, x9, #IXF_UNKNOWN
        str     x9, [x21, #IX_flags]
        b       .Lsr_iok
.Lsr_ibad:
        mov     x0, #IX_SIZE
        bl      px_alloc
        mov     x21, x0
        mov     x9, #IXF_UNKNOWN
        str     x9, [x21, #IX_flags]
        b       .Lsr_iok
.Lsr_auto:      // sqlite_autoindex_<table>_<N>: the table's Nth UNIQUE or PRIMARY KEY constraint
        mov     x0, #IX_SIZE
        bl      px_alloc
        mov     x21, x0
        mov     x9, #1
        str     x9, [x21, #IX_unique]
        ldp     x9, x10, [x20, #SE_name]
        mov     x11, #0                 // N, read backwards from the end
        mov     x12, #1
3:      cbz     x10, 4f
        sub     x10, x10, #1
        ldrb    w13, [x9, x10]
        sub     w13, w13, #'0'
        cmp     w13, #9
        b.hi    4f
        madd    x11, x13, x12, x11
        mov     x14, #10
        mul     x12, x12, x14
        b       3b
4:      cbz     x11, .Lsr_iunknown
        ldr     x9, [x22, #TB_nuq]
        cmp     x11, x9
        b.hi    .Lsr_iunknown
        sub     x11, x11, #1
        ldr     x9, [x22, #TB_uq]
        mov     x10, #UQ_SIZE
        madd    x9, x11, x10, x9
        ldr     x10, [x9]
        str     x10, [x21, #IX_ncols]
        add     x0, x21, #IX_cols
        add     x1, x9, #8
        lsl     x2, x10, #3
        bl      memcpy
.Lsr_iok:
        la      x10, px_lenient
        str     xzr, [x10]
        ldp     x9, x10, [x20, #SE_name]
        stp     x9, x10, [x21, #IX_name]
        ldr     x9, [x20, #SE_root]
        str     x9, [x21, #IX_root]
        cmp     x9, #2
        b.hs    5f
        ldr     x9, [x21, #IX_flags]
        orr     x9, x9, #IXF_UNKNOWN
        str     x9, [x21, #IX_flags]
5:      str     x22, [x21, #IX_table]
        str     xzr, [x21, #IX_next]
        add     x9, x22, #TB_index      // last in the table's list
6:      ldr     x10, [x9]
        cbz     x10, 7f
        add     x9, x10, #IX_next
        b       6b
7:      str     x21, [x9]
        ldr     x9, [x21, #IX_flags]
        cbz     x9, .Lsr_inext
        mov     x0, x22
        mov     x1, #TBF_READONLY
        lit     x2, x3, "an index this driver cannot maintain"
        bl      sc_restrict
.Lsr_inext:
        add     x19, x19, #1
        b       .Lsr_iloop

.Lsr_done:
        la      x10, px_lenient
        str     xzr, [x10]
        bl      fk_link                 // each foreign key onto its parent's list (Constraint.s)
        la      x0, pd_stmt
        bl      px_pool_set
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Lookups
// ---------------------------------------------------------------------------------------------

// sc_column(x0 name, x1 len, x2 table) -> x0 = the column's number, or -1
fn sc_column
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0
1:      ldr     x9, [x21, #TB_ncols]
        cmp     x22, x9
        b.hs    8f
        ldr     x9, [x21, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x22, x10, x9
        ldp     x0, x1, [x9, #CO_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 9f
        add     x22, x22, #1
        b       1b
8:      mov     x22, #-1
9:      mov     x0, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sc_table(x0 name, x1 len) -> x0 = the table (any case), or 0
fn sc_table
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "sqlite_schema"
        bl      memieq
        cbnz    x0, 1f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "sqlite_master"
        bl      memieq
        cbz     x0, 2f
1:      la      x0, sc_master_tb
        b       9f
2:      la      x21, sc_tables
        ldr     x21, [x21]
3:      cbz     x21, 8f
        ldp     x0, x1, [x21, #TB_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 4f
        ldr     x21, [x21, #TB_next]
        b       3b
4:      mov     x0, x21
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// sc_index(x0 name, x1 len) -> x0 = the index (any case), or 0; x1 = its table
fn sc_index
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, sc_tables
        ldr     x21, [x21]
1:      cbz     x21, 8f
        ldr     x22, [x21, #TB_index]
2:      cbz     x22, 3f
        ldp     x0, x1, [x22, #IX_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 4f
        ldr     x22, [x22, #IX_next]
        b       2b
3:      ldr     x21, [x21, #TB_next]
        b       1b
4:      mov     x0, x22
        mov     x1, x21
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn
