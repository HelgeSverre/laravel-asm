// framework/src/Database/SQLite/Cursor.s
//
// Cursors for the general executor (Query.s). Each cursor keeps its own way down the b-tree and
// its own copy of a page per level, so any number of them can be open at once: one per table of
// a join, and more for subqueries run on every row. A level's page is read again only when the
// cursor moves to another page at that level.
//
//   table cursor  first, next, and seek to a rowid (then next, for ranges)
//   index cursor  seek to the first entry at or after a key prefix, then next, in key order
//                 through interior and leaf pages alike, as Index.s walks them
//
// Payloads that continue on overflow pages are assembled in the arena (pl_fetch slot 4), so a
// row stays valid while other cursors move.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set QC_root, 0
        .set QC_depth, 8                // the leaf's level
        .set QC_lvl, 16                 // index cursors: the level of the current entry
        .set QC_valid, 24
        .set QC_pg, 32                  // the page held at each level
        .set QC_idx, 32 + 8 * SQ_MAXDEPTH
        .set QC_buf, 32 + 16 * SQ_MAXDEPTH
        .set QC_SIZE, 32 + 24 * SQ_MAXDEPTH
        .set PL_ARENA, 4

        .text

// qc_new(x0 root) -> x0 = a cursor on the b-tree, for the rest of the statement's execution
fn qc_new
        save    x19, x20
        mov     x19, x0
        mov     x0, #QC_SIZE
        bl      qx_cache_alloc
        mov     x20, x0
        mov     w1, #0
        mov     x2, #QC_SIZE
        bl      memset
        str     x19, [x20, #QC_root]
        mov     x0, x20
        restore x19, x20
        ret_fn

// qc_forget(x0 cursor): every level's page is read again when next wanted (the database may
// have been written since)
leaf qc_forget
        add     x9, x0, #QC_pg
        mov     x10, #SQ_MAXDEPTH
1:      str     xzr, [x9], #8
        subs    x10, x10, #1
        b.ne    1b
        ret

// qc_level(x0 cursor, x1 level, x2 pgno) -> x0 = the page, as the cursor holds it, x1 = its
// b-tree header
fn qc_level
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        cmp     x20, #SQ_MAXDEPTH
        b.hs    .Lqc_corrupt
        add     x9, x19, #QC_buf
        ldr     x22, [x9, x20, lsl #3]
        cbnz    x22, 1f
        la      x9, sq_pgsz
        ldr     x0, [x9]
        bl      qx_cache_alloc
        mov     x22, x0
        add     x9, x19, #QC_buf
        str     x22, [x9, x20, lsl #3]
        add     x9, x19, #QC_pg
        str     xzr, [x9, x20, lsl #3]
1:      add     x9, x19, #QC_pg
        ldr     x10, [x9, x20, lsl #3]
        cmp     x10, x21
        b.eq    2f
        str     x21, [x9, x20, lsl #3]
        mov     x0, x21
        mov     x1, x22
        bl      sq_read
2:      mov     x0, x21
        bl      pg_hdroff
        add     x1, x22, x0
        mov     x0, x22
        restore x21, x22
        restore x19, x20
        ret_fn
.Lqc_corrupt:
        bl      sq_corrupt

// qc_page(x0 cursor, x1 level) -> x0 = the page the cursor holds at the level, x1 = its header
fn qc_page
        add     x9, x0, #QC_buf
        ldr     x10, [x9, x1, lsl #3]
        add     x9, x0, #QC_pg
        ldr     x0, [x9, x1, lsl #3]
        str     x10, [sp, #-16]!
        bl      pg_hdroff
        ldr     x10, [sp], #16
        add     x1, x10, x0
        mov     x0, x10
        ret_fn

// ---------------------------------------------------------------------------------------------
// Table b-trees
// ---------------------------------------------------------------------------------------------

// qc_tdown(x0 cursor, x1 level, x2 pgno, x3 rowid, x4 1 to seek it, 0 for the leftmost leaf)
fn qc_tdown
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
1:      mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        bl      qc_level
        mov     x24, x0
        mov     x25, x1
        ldrb    w26, [x25]
        mov     x0, #0
        cbz     x23, 2f
        mov     x0, x24
        mov     x1, x25
        mov     x2, x22
        bl      bt_lower_bound
2:      add     x9, x19, #QC_idx
        str     x0, [x9, x20, lsl #3]
        cmp     w26, #PG_LEAF_TABLE
        b.eq    5f
        cmp     w26, #PG_INTERIOR_TABLE
        b.ne    .Lqc_corrupt
        ldbe16  w9, [x25, #3]
        cmp     x0, x9
        b.hs    3f
        mov     x2, x0
        mov     x0, x24
        mov     x1, x25
        bl      bt_cell
        ldbe32  w21, [x0]
        b       4f
3:      ldbe32  w21, [x25, #8]
4:      cmp     x21, #2
        b.lo    .Lqc_corrupt
        add     x20, x20, #1
        b       1b
5:      str     x20, [x19, #QC_depth]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_tsettle(x0 cursor) -> x0 = 1 if the cursor is on a row: from the leaf position, on to the
// next leaf when it is past the last cell
fn qc_tsettle
        save    x19, x20
        save    x21, x22
        mov     x19, x0
1:      ldr     x20, [x19, #QC_depth]
        mov     x0, x19
        mov     x1, x20
        bl      qc_page
        ldbe16  w9, [x1, #3]
        add     x10, x19, #QC_idx
        ldr     x11, [x10, x20, lsl #3]
        cmp     x11, x9
        b.lo    8f
2:      cbz     x20, 7f                 // up to a level with a child left
        sub     x20, x20, #1
        mov     x0, x19
        mov     x1, x20
        bl      qc_page
        mov     x21, x0
        mov     x22, x1
        ldbe16  w9, [x22, #3]
        add     x10, x19, #QC_idx
        ldr     x11, [x10, x20, lsl #3]
        cmp     x11, x9
        b.hs    2b                      // all n + 1 children done
        add     x11, x11, #1
        str     x11, [x10, x20, lsl #3]
        cmp     x11, x9
        b.hs    3f
        mov     x0, x21
        mov     x1, x22
        mov     x2, x11
        bl      bt_cell
        ldbe32  w2, [x0]
        b       4f
3:      ldbe32  w2, [x22, #8]
4:      mov     x0, x19
        add     x1, x20, #1
        mov     x3, #0
        mov     x4, #0
        bl      qc_tdown
        b       1b
7:      str     xzr, [x19, #QC_valid]
        mov     x0, #0
        b       9f
8:      mov     x9, #1
        str     x9, [x19, #QC_valid]
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// qc_tfirst(x0 cursor) -> x0 = 1 if the table has a row, the cursor on its first
fn qc_tfirst
        save    x19, x20
        mov     x19, x0
        ldr     x2, [x19, #QC_root]
        mov     x1, #0
        mov     x3, #0
        mov     x4, #0
        bl      qc_tdown
        mov     x0, x19
        bl      qc_tsettle
        restore x19, x20
        ret_fn

// qc_tnext(x0 cursor) -> x0 = 1 if there is another row, the cursor on it
fn qc_tnext
        ldr     x9, [x0, #QC_depth]
        add     x10, x0, #QC_idx
        ldr     x11, [x10, x9, lsl #3]
        add     x11, x11, #1
        str     x11, [x10, x9, lsl #3]
        bl      qc_tsettle
        ret_fn

// qc_tseek(x0 cursor, x1 rowid) -> x0 = 1 if the cursor is on a row: the first whose rowid is
// at least that; x1 = 1 if it is that rowid
fn qc_tseek
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x3, x1
        ldr     x2, [x19, #QC_root]
        mov     x1, #0
        mov     x4, #1
        bl      qc_tdown
        mov     x0, x19
        bl      qc_tsettle
        cbz     x0, 9f
        mov     x0, x19
        bl      qc_trowid
        cmp     x0, x20
        cset    x1, eq
        mov     x0, #1
        restore x19, x20
        ret_fn
9:      mov     x1, #0
        restore x19, x20
        ret_fn

// qc_tcell(x0 cursor) -> x0 = the cell of the current row
fn qc_tcell
        save    x19, x20
        mov     x19, x0
        ldr     x1, [x19, #QC_depth]
        bl      qc_page
        ldr     x9, [x19, #QC_depth]
        add     x10, x19, #QC_idx
        ldr     x2, [x10, x9, lsl #3]
        bl      bt_cell
        restore x19, x20
        ret_fn

// qc_trowid(x0 cursor) -> x0 = the rowid of the current row
fn qc_trowid
        bl      qc_tcell
        mov     x1, #PG_LEAF_TABLE
        bl      cell_key
        ret_fn

// qc_trow(x0 cursor) -> x0 = the current row's record, x1 = its bytes, x2 = its rowid
fn qc_trow
        bl      qc_tcell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #PL_ARENA
        bl      pl_fetch
        ret_fn

// ---------------------------------------------------------------------------------------------
// Index b-trees
// ---------------------------------------------------------------------------------------------

// qc_isettle(x0 cursor) -> x0 = 1 if the cursor is on an entry: from its level, up to the first
// level whose position is a cell
fn qc_isettle
        save    x19, x20
        mov     x19, x0
        ldr     x20, [x19, #QC_lvl]
1:      mov     x0, x19
        mov     x1, x20
        bl      qc_page
        ldbe16  w9, [x1, #3]
        add     x10, x19, #QC_idx
        ldr     x11, [x10, x20, lsl #3]
        cmp     x11, x9
        b.lo    2f
        cbz     x20, 8f
        sub     x20, x20, #1
        b       1b
2:      str     x20, [x19, #QC_lvl]
        mov     x9, #1
        str     x9, [x19, #QC_valid]
        mov     x0, #1
        b       9f
8:      str     xzr, [x19, #QC_valid]
        mov     x0, #0
9:      restore x19, x20
        ret_fn

// qc_iseek(x0 cursor, x1 key, x2 bytes, x3 fields, x4 tie) -> x0 = 1 if the cursor is on an
// entry: the first whose first `fields` fields are at or after the key's (tie -1), or after
// them (tie 1)
fn qc_iseek
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x27, x4
        mov     x23, #0                 // level
        ldr     x24, [x19, #QC_root]
1:      mov     x0, x19
        mov     x1, x23
        mov     x2, x24
        bl      qc_level
        mov     x25, x0
        mov     x26, x1
        ldrb    w9, [x26]
        cmp     w9, #PG_LEAF_INDEX
        b.eq    2f
        cmp     w9, #PG_INTERIOR_INDEX
        b.ne    .Lqc_corrupt
2:      mov     x2, x20
        mov     x3, x21
        mov     x4, x22
        mov     x5, x27
        bl      ix_search
        add     x9, x19, #QC_idx
        str     x0, [x9, x23, lsl #3]
        ldrb    w9, [x26]
        cmp     w9, #PG_LEAF_INDEX
        b.eq    3f
        mov     x2, x0
        mov     x0, x25
        mov     x1, x26
        bl      ix_child
        mov     x24, x0
        add     x23, x23, #1
        b       1b
3:      str     x23, [x19, #QC_depth]
        str     x23, [x19, #QC_lvl]
        mov     x0, x19
        bl      qc_isettle
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_ifirst(x0 cursor) -> x0 = 1 if the index has an entry, the cursor on its first
fn qc_ifirst
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
        ldr     x21, [x19, #QC_root]
1:      mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        bl      qc_level
        add     x9, x19, #QC_idx
        str     xzr, [x9, x20, lsl #3]
        ldrb    w9, [x1]
        cmp     w9, #PG_LEAF_INDEX
        b.eq    2f
        cmp     w9, #PG_INTERIOR_INDEX
        b.ne    .Lqc_corrupt
        mov     x2, #0
        bl      ix_child
        mov     x21, x0
        add     x20, x20, #1
        b       1b
2:      str     x20, [x19, #QC_depth]
        str     x20, [x19, #QC_lvl]
        mov     x0, x19
        bl      qc_isettle
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_inext(x0 cursor) -> x0 = 1 if the cursor moved to the next entry, 0 at the end
fn qc_inext
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x20, [x19, #QC_lvl]
        add     x9, x19, #QC_idx
        ldr     x10, [x9, x20, lsl #3]
        add     x10, x10, #1
        str     x10, [x9, x20, lsl #3]
        ldr     x9, [x19, #QC_depth]
        cmp     x20, x9
        b.eq    8f
        mov     x0, x19                 // an interior entry: the leftmost of the subtree after it
        mov     x1, x20
        bl      qc_page
        add     x9, x19, #QC_idx
        ldr     x2, [x9, x20, lsl #3]
        bl      ix_child
        mov     x21, x0
1:      add     x20, x20, #1
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        bl      qc_level
        add     x9, x19, #QC_idx
        str     xzr, [x9, x20, lsl #3]
        ldrb    w9, [x1]
        cmp     w9, #PG_LEAF_INDEX
        b.eq    2f
        cmp     w9, #PG_INTERIOR_INDEX
        b.ne    .Lqc_corrupt
        mov     x2, #0
        bl      ix_child
        mov     x21, x0
        b       1b
2:      str     x20, [x19, #QC_depth]
        str     x20, [x19, #QC_lvl]
8:      mov     x0, x19
        bl      qc_isettle
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_ientry(x0 cursor) -> x0 = the current entry's key, x1 = its bytes
fn qc_ientry
        save    x19, x20
        mov     x19, x0
        ldr     x1, [x19, #QC_lvl]
        bl      qc_page
        ldr     x9, [x19, #QC_lvl]
        add     x10, x19, #QC_idx
        ldr     x2, [x10, x9, lsl #3]
        ldrb    w20, [x1]
        bl      bt_cell
        mov     x1, x20
        mov     x2, #PL_ARENA
        bl      pl_fetch
        restore x19, x20
        ret_fn
