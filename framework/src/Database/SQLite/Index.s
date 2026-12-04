// framework/src/Database/SQLite/Index.s
//
// Index b-trees (fileformat2.html, 1.6). Every cell is a key: a record of the indexed columns
// followed by the rowid. Leaf pages (0x0a) hold keys; interior pages (0x02) hold a left-child
// pointer and a key per cell, plus a right-most pointer, and their keys are entries too, in
// order between the subtrees on either side. With the rowid every key is unique, and rec_cmp
// orders them.
//
//   seek     the first entry at or after a key prefix, then next, in order, through both kinds
//            of page
//   insert   into a leaf. A full page splits around its middle cell, which moves up to the
//            parent; a full root moves into a new child and stays put
//   delete   from a leaf; an entry on an interior page is replaced by its predecessor, the last
//            entry of the subtree on its left. A page left empty is merged away: the parent's
//            key between it and a sibling moves down into the sibling, and an interior page
//            left with no keys does the same one level up. A root with no keys takes in its
//            only child. Every leaf stays at the same depth.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set IX_CELLMAX, 0x5000         // the largest cell: 16 KiB on the page, an overflow link
        .set RCMP_ALL, 40

        .bss
        .balign 16
ix_path:        .skip 8 * (SQ_MAXDEPTH + 2)
ix_idx:         .skip 8 * (SQ_MAXDEPTH + 2)
ix_depth:       .skip 8                 // the leaf level
ix_lvl:         .skip 8                 // the cursor's entry is cell ix_idx[ix_lvl] on that level
ix_upsel:       .skip 8
ix_vals:        .skip SV_SIZE * RCMP_ALL
        .balign 16
ix_cell:        .skip IX_CELLMAX
ix_up:          .skip IX_CELLMAX * 2
ix_pred:        .skip IX_CELLMAX
ix_div:         .skip IX_CELLMAX

        .text

// ix_pg(x0 pgno) -> x0 = the page, x1 = its b-tree header, x2 = cells, x3 = page type
fn ix_pg
        save    x19, x20
        mov     x19, x0
        bl      sq_page
        mov     x20, x0
        mov     x0, x19
        bl      pg_hdroff
        add     x1, x20, x0
        ldrb    w3, [x1]
        cmp     w3, #PG_LEAF_INDEX
        b.eq    1f
        cmp     w3, #PG_INTERIOR_INDEX
        b.ne    .Lix_corrupt
1:      ldbe16  w2, [x1, #3]
        mov     x0, x20
        restore x19, x20
        ret_fn
.Lix_corrupt:
        bl      sq_corrupt

// ix_child(x0 page, x1 header, x2 i) -> x0 = the page under position i of an interior page
fn ix_child
        ldbe16  w9, [x1, #3]
        cmp     x2, x9
        b.hs    1f
        bl      bt_cell
        ldbe32  w0, [x0]
        b       2f
1:      ldbe32  w0, [x1, #8]
2:      cmp     x0, #2
        b.lo    .Lix_corrupt
        ret_fn

// ix_search(x0 page, x1 header, x2 key, x3 keylen, x4 fields, x5 tie) -> x0 = the first cell
// that is not below the key, x1 = 1 if that cell compares equal
fn ix_search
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
        mov     x24, x5
        mov     x25, #0                 // lo
        ldbe16  w26, [x20, #3]          // hi
        mov     x28, #0                 // equal at lo
1:      cmp     x25, x26
        b.hs    9f
        add     x27, x25, x26
        lsr     x27, x27, #1
        mov     x0, x19
        mov     x1, x20
        mov     x2, x27
        bl      bt_cell
        ldrb    w1, [x20]
        mov     x2, #1
        bl      pl_fetch
        mov     x2, x0
        mov     x3, x1
        mov     x0, x21
        mov     x1, x22
        mov     x4, x23
        mov     x5, x24
        bl      rec_cmp
        cmp     x0, #0
        b.le    2f
        add     x25, x27, #1            // key > cell
        b       1b
2:      cset    x28, eq
        mov     x26, x27
        b       1b
9:      mov     x0, x25
        ldbe16  w9, [x20, #3]
        cmp     x25, x9
        csel    x1, x28, xzr, lo
10:     restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------------------------

// ix_settle() -> x0 = 1 if the cursor is on an entry: from the position at ix_lvl, up to the
// first level whose position is a cell
fn ix_settle
        save    x19, x20
        la      x9, ix_lvl
        ldr     x19, [x9]
1:      la      x9, ix_path
        ldr     x0, [x9, x19, lsl #3]
        bl      ix_pg
        la      x9, ix_idx
        ldr     x10, [x9, x19, lsl #3]
        cmp     x10, x2
        b.lo    2f
        cbz     x19, 8f
        sub     x19, x19, #1
        b       1b
2:      la      x9, ix_lvl
        str     x19, [x9]
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// ix_seek(x0 root, x1 key, x2 keylen, x3 fields) -> x0 = 1 if the cursor is on an entry: the
// first whose first `fields` fields are at or after the key's
fn ix_seek
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0                 // level
1:      cmp     x23, #SQ_MAXDEPTH
        b.hs    .Lix_corrupt
        la      x9, ix_path
        str     x19, [x9, x23, lsl #3]
        mov     x0, x19
        bl      ix_pg
        mov     x24, x3
        stp     x0, x1, [sp, #-16]!
        mov     x2, x20
        mov     x3, x21
        mov     x4, x22
        mov     x5, #-1
        bl      ix_search
        la      x9, ix_idx
        str     x0, [x9, x23, lsl #3]
        mov     x2, x0
        ldp     x0, x1, [sp], #16
        cmp     x24, #PG_LEAF_INDEX
        b.eq    2f
        bl      ix_child
        mov     x19, x0
        add     x23, x23, #1
        b       1b
2:      la      x9, ix_depth
        str     x23, [x9]
        la      x9, ix_lvl
        str     x23, [x9]
        bl      ix_settle
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ix_next() -> x0 = 1 if the cursor moved to the next entry, 0 at the end
fn ix_next
        save    x19, x20
        la      x9, ix_lvl
        ldr     x19, [x9]
        la      x9, ix_idx
        ldr     x10, [x9, x19, lsl #3]
        add     x10, x10, #1
        str     x10, [x9, x19, lsl #3]
        la      x9, ix_depth
        ldr     x9, [x9]
        cmp     x19, x9
        b.eq    8f
        la      x9, ix_path             // an interior entry: the leftmost of the subtree after it
        ldr     x0, [x9, x19, lsl #3]
        bl      ix_pg
        la      x9, ix_idx
        ldr     x2, [x9, x19, lsl #3]
        bl      ix_child
1:      add     x19, x19, #1
        cmp     x19, #SQ_MAXDEPTH
        b.hs    .Lix_corrupt
        la      x9, ix_path
        str     x0, [x9, x19, lsl #3]
        la      x9, ix_idx
        str     xzr, [x9, x19, lsl #3]
        bl      ix_pg
        cmp     x3, #PG_LEAF_INDEX
        b.eq    2f
        mov     x2, #0
        bl      ix_child
        b       1b
2:      la      x9, ix_depth
        str     x19, [x9]
        la      x9, ix_lvl
        str     x19, [x9]
8:      bl      ix_settle
        restore x19, x20
        ret_fn

// ix_entry() -> x0 = the cursor's key, x1 = its bytes
fn ix_entry
        la      x9, ix_lvl
        ldr     x10, [x9]
        la      x9, ix_idx
        ldr     x2, [x9, x10, lsl #3]
        la      x9, ix_path
        ldr     x0, [x9, x10, lsl #3]
        str     x2, [sp, #-16]!
        bl      ix_pg
        ldr     x2, [sp], #16
        str     x3, [sp, #-16]!
        bl      bt_cell
        ldr     x1, [sp], #16
        mov     x2, #1
        bl      pl_fetch
        ret_fn

// ix_key_rowid(x0 key, x1 bytes) -> x0 = the rowid: the key's last field
fn ix_key_rowid
        la      x2, ix_vals
        mov     x3, #RCMP_ALL
        bl      rec_decode
        cbz     x0, .Lix_corrupt
        sub     x0, x0, #1
        la      x9, ix_vals
        add     x9, x9, x0, lsl #5
        ldr     x10, [x9, #SV_type]
        cmp     x10, #SV_INT
        b.ne    .Lix_corrupt
        ldr     x0, [x9, #SV_i]
        ret_fn

// ix_conflict(x0 root, x1 key, x2 keylen, x3 fields, x4 rowid) -> x0 = 1 if an entry other than
// rowid's has the same first `fields` fields: what a UNIQUE index forbids
fn ix_conflict
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x1
        mov     x20, x2
        mov     x21, x3
        mov     x22, x4
        bl      ix_seek
        cbz     x0, 8f
1:      bl      ix_entry
        mov     x23, x0
        mov     x24, x1
        mov     x2, x0
        mov     x3, x1
        mov     x0, x19
        mov     x1, x20
        mov     x4, x21
        mov     x5, #0
        bl      rec_cmp
        cbnz    x0, 8f
        mov     x0, x23
        mov     x1, x24
        bl      ix_key_rowid
        cmp     x0, x22
        b.ne    9f
        bl      ix_next
        cbnz    x0, 1b
8:      mov     x0, #0
        b       10f
9:      mov     x0, #1
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Insert
// ---------------------------------------------------------------------------------------------

// ix_put(x0 level, x1 i, x2 cell, x3 len, x4 right): the cell at position i of the page ix_path
// names at that level (an interior page's cell starts with its left child), splitting upwards as
// far as it has to. A nonzero right becomes that page's right-most pointer.
fn ix_put
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x28, x4
.Lput_level:
        la      x9, ix_path
        ldr     x23, [x9, x19, lsl #3]
        mov     x0, x23
        bl      cl_load
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      cl_insert
        cbz     x28, 1f
        la      x9, cl_right
        str     x28, [x9]
        mov     x28, #0
1:      la      x9, cl_type
        ldr     x24, [x9]
        mov     x0, x23
        mov     x1, x24
        bl      pg_capacity
        mov     x25, x0
        mov     x0, #0
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_bytes
        cmp     x0, x25
        b.hi    2f
        mov     x0, x23                 // it fits
        mov     x1, #0
        la      x9, cl_n
        ldr     x2, [x9]
        mov     x3, x24
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        b       .Lput_done
2:      cbnz    x19, .Lput_split
        // the root is full: its cells move to a new page, and the root becomes that page's parent
        mov     x0, x20
        bl      cl_remove
        bl      sq_alloc_page
        mov     x26, x0
        mov     x1, #0
        la      x9, cl_n
        ldr     x2, [x9]
        mov     x3, x24
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        mov     x0, x23
        mov     x1, #0
        mov     x2, #0
        mov     x3, #PG_INTERIOR_INDEX
        mov     x4, x26
        bl      cl_store
        la      x9, ix_depth            // one level deeper: the way down shifts by one
        ldr     x10, [x9]
        add     x11, x10, #1
        str     x11, [x9]
        la      x11, ix_path
        la      x12, ix_idx
3:      ldr     x13, [x11, x10, lsl #3]
        add     x14, x10, #1
        str     x13, [x11, x14, lsl #3]
        ldr     x13, [x12, x10, lsl #3]
        str     x13, [x12, x14, lsl #3]
        cbz     x10, 4f
        sub     x10, x10, #1
        b       3b
4:      str     x26, [x11, #8]
        str     xzr, [x12]
        mov     x19, #1
        b       .Lput_level
.Lput_split:
        la      x9, cl_n
        ldr     x26, [x9]               // cells, the new one included
        mov     x0, #0
        mov     x1, x26
        bl      cl_bytes
        lsr     x27, x0, #1             // half of it
        mov     x9, #1                  // k: the cell that moves up, near the middle
5:      sub     x10, x26, #2
        cmp     x9, x10
        b.hs    6f
        add     x1, x9, #1
        mov     x0, #0
        str     x9, [sp, #-16]!
        bl      cl_bytes
        ldr     x9, [sp], #16
        cmp     x0, x27
        b.hi    6f
        add     x9, x9, #1
        b       5b
6:      mov     x27, x9
7:      add     x0, x27, #1             // both halves must fit
        mov     x1, x26
        bl      cl_bytes
        cmp     x0, x25
        b.ls    8f
        add     x27, x27, #1
        sub     x9, x26, #2
        cmp     x27, x9
        b.hi    .Lput_nofit
        b       7b
8:      mov     x0, #0
        mov     x1, x27
        bl      cl_bytes
        cmp     x0, x25
        b.ls    9f
        sub     x27, x27, #1
        cbz     x27, .Lput_nofit
        b       8b
9:      // the up cell: (this page, as the left half) + cell k's key
        la      x9, ix_upsel
        ldr     x10, [x9]
        eor     x10, x10, #1
        str     x10, [x9]
        mov     x11, #IX_CELLMAX
        la      x21, ix_up
        madd    x21, x10, x11, x21
        mov     x0, x27
        bl      cl_cell                 // x0 = cell k, x1 = its length
        mov     x9, #0                  // the left half's right-most pointer: none on a leaf
        mov     x10, #0                 // bytes before cell k's key
        cmp     x24, #PG_LEAF_INDEX
        b.eq    91f
        ldbe32  w9, [x0]                // cell k's child
        mov     x10, #4
91:     str     x9, [sp, #-16]!
        stbe32  w23, [x21]
        sub     x2, x1, x10
        add     x1, x0, x10
        add     x22, x2, #4             // the up cell's length
        add     x0, x21, #4
        bl      memcpy
        bl      sq_alloc_page           // the right half goes to a new page
        mov     x25, x0
        mov     x1, x27
        add     x1, x1, #1
        mov     x2, x26
        mov     x3, x24
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        ldr     x4, [sp], #16           // the left half stays
        mov     x0, x23
        mov     x1, #0
        mov     x2, x27
        mov     x3, x24
        bl      cl_store
        // the parent's pointer to this page now leads to the new one; the up cell goes before it
        sub     x19, x19, #1
        la      x9, ix_path
        ldr     x26, [x9, x19, lsl #3]
        la      x9, ix_idx
        ldr     x20, [x9, x19, lsl #3]
        mov     x0, x26
        bl      sq_write
        mov     x27, x0
        mov     x0, x26
        bl      pg_hdroff
        add     x1, x27, x0
        ldbe16  w9, [x1, #3]
        cmp     x20, x9
        b.hs    95f
        mov     x0, x27
        mov     x2, x20
        bl      bt_cell
        stbe32  w25, [x0]
        b       .Lput_level
95:     stbe32  w25, [x1, #8]
        b       .Lput_level
.Lput_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lput_nofit:
        sq_error "SQLSTATE[HY000]: General error: an index page split found no division that fits."

// ix_insert(x0 root, x1 key, x2 keylen): add the key
fn ix_insert
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x0, ix_cell
        mov     x1, x20
        mov     x2, x21
        mov     x3, #0
        mov     x4, #1
        bl      pl_cell
        mov     x22, x0
        mov     x23, #0                 // level
1:      cmp     x23, #SQ_MAXDEPTH
        b.hs    .Lix_corrupt
        la      x9, ix_path
        str     x19, [x9, x23, lsl #3]
        mov     x0, x19
        bl      ix_pg
        mov     x24, x3
        stp     x0, x1, [sp, #-16]!
        mov     x2, x20
        mov     x3, x21
        mov     x4, #RCMP_ALL
        mov     x5, #0
        bl      ix_search
        la      x9, ix_idx
        str     x0, [x9, x23, lsl #3]
        mov     x2, x0
        ldp     x0, x1, [sp], #16
        cmp     x24, #PG_LEAF_INDEX
        b.eq    2f
        bl      ix_child
        mov     x19, x0
        add     x23, x23, #1
        b       1b
2:      la      x9, ix_depth
        str     x23, [x9]
        mov     x1, x2
        mov     x0, x23
        la      x2, ix_cell
        mov     x3, x22
        mov     x4, #0
        bl      ix_put
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Delete
// ---------------------------------------------------------------------------------------------

// ix_down_right(x0 level, x1 pgno) -> x0 = the leaf level: from the page at that level down the
// right-most pointers, recording the way in ix_path and ix_idx
fn ix_down_right
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
1:      cmp     x19, #SQ_MAXDEPTH
        b.hs    .Lix_corrupt
        la      x9, ix_path
        str     x20, [x9, x19, lsl #3]
        mov     x0, x20
        bl      ix_pg
        la      x9, ix_idx
        str     x2, [x9, x19, lsl #3]
        cmp     x3, #PG_LEAF_INDEX
        b.eq    2f
        bl      ix_child
        mov     x20, x0
        add     x19, x19, #1
        b       1b
2:      la      x9, ix_depth
        str     x19, [x9]
        mov     x0, x19
        restore x19, x20
        ret_fn

// ix_find(x0 root, x1 key, x2 keylen) -> x0 = the level the key is on (its position in ix_idx),
// or -1
fn ix_find
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0
1:      cmp     x22, #SQ_MAXDEPTH
        b.hs    .Lix_corrupt
        la      x9, ix_path
        str     x19, [x9, x22, lsl #3]
        mov     x0, x19
        bl      ix_pg
        mov     x23, x3
        stp     x0, x1, [sp, #-16]!
        mov     x2, x20
        mov     x3, x21
        mov     x4, #RCMP_ALL
        mov     x5, #0
        bl      ix_search
        la      x9, ix_idx
        str     x0, [x9, x22, lsl #3]
        mov     x2, x0
        mov     x24, x1
        ldp     x0, x1, [sp], #16
        cbnz    x24, 8f
        cmp     x23, #PG_LEAF_INDEX
        b.eq    7f
        bl      ix_child
        mov     x19, x0
        add     x22, x22, #1
        b       1b
7:      mov     x22, #-1
8:      mov     x0, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ix_fix(x0 level): the page at that level (below the root) has no keys left: a leaf with
// none, or an interior page with only its right-most child. Its parent's key next to it moves
// down into a sibling, the page goes, and the parent may be left empty in turn.
fn ix_fix
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
.Lfix_level:
        la      x9, ix_path
        ldr     x20, [x9, x19, lsl #3]  // E, the empty page
        sub     x9, x19, #1
        la      x10, ix_path
        ldr     x21, [x10, x9, lsl #3]  // P, its parent
        la      x10, ix_idx
        ldr     x22, [x10, x9, lsl #3]  // E's position in P
        mov     x0, x20
        bl      ix_pg
        mov     x23, x3                 // E's type
        mov     x28, #0                 // E's only child, if it is an interior page
        cmp     x23, #PG_LEAF_INDEX
        b.eq    1f
        ldbe32  w28, [x1, #8]
1:      mov     x0, x21
        bl      cl_load
        la      x9, cl_n
        ldr     x24, [x9]               // P's keys
        cbz     x24, .Lix_corrupt
        cmp     x22, x24
        b.hs    .Lfix_last
        // E is left of key j: the key goes to the front of the sibling on its right
        mov     x0, x22
        bl      cl_cell
        bl      .Lfix_div
        add     x0, x22, #1
        cmp     x0, x24
        b.lo    2f
        la      x9, cl_right
        ldr     x25, [x9]               // S
        b       3f
2:      bl      cl_cell
        ldbe32  w25, [x0]
3:      mov     x0, x22
        bl      cl_remove
        mov     x0, x21
        mov     x1, #0
        sub     x2, x24, #1
        mov     x3, #PG_INTERIOR_INDEX
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        mov     x0, x20
        bl      sq_free_page
        la      x9, ix_path
        str     x25, [x9, x19, lsl #3]
        mov     x0, x19
        mov     x1, #0
        la      x2, ix_div
        mov     x3, x26
        mov     x4, #0
        bl      ix_put
        b       .Lfix_parent
.Lfix_last:     // E is the right-most child: the last key goes to the end of the sibling on its left
        sub     x0, x24, #1
        bl      cl_cell
        ldbe32  w25, [x0]               // S
        bl      .Lfix_div
        sub     x0, x24, #1
        bl      cl_remove
        mov     x0, x21
        mov     x1, #0
        sub     x2, x24, #1
        mov     x3, #PG_INTERIOR_INDEX
        mov     x4, x25
        bl      cl_store
        mov     x0, x20
        bl      sq_free_page
        sub     x9, x19, #1
        la      x10, ix_idx
        sub     x11, x24, #1
        str     x11, [x10, x9, lsl #3]
        la      x9, ix_path
        str     x25, [x9, x19, lsl #3]
        mov     x0, x25
        bl      ix_pg
        mov     x27, x2                 // after S's last key
        cmp     x23, #PG_LEAF_INDEX
        b.eq    4f
        ldbe32  w9, [x1, #8]            // (S's old right-most child, key), and E's child after it
        la      x10, ix_div
        stbe32  w9, [x10]
4:      mov     x0, x19
        mov     x1, x27
        la      x2, ix_div
        mov     x3, x26
        mov     x4, x28
        bl      ix_put
.Lfix_parent:
        mov     x0, x21
        bl      ix_pg
        cbnz    x2, .Lfix_done
        sub     x19, x19, #1
        cbnz    x19, .Lfix_level
        // the root has no keys: it takes in its only child
        mov     x0, x21
        bl      ix_pg
        ldbe32  w20, [x1, #8]
        mov     x0, x20
        bl      cl_load
        mov     x0, x21
        mov     x1, #0
        la      x9, cl_n
        ldr     x2, [x9]
        la      x9, cl_type
        ldr     x3, [x9]
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        mov     x0, x20
        bl      sq_free_page
.Lfix_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfix_div:      // x0, x1 = P's key cell (child, key): into ix_div as a leaf cell (key) when E is
        // a leaf, or as (E's child, key) when it is not. x26 = its length.
        sub     x2, x1, #4
        add     x1, x0, #4
        la      x0, ix_div
        mov     x26, x2
        cmp     x23, #PG_LEAF_INDEX
        b.eq    1f
        stbe32  w28, [x0]
        add     x0, x0, #4
        add     x26, x26, #4
1:      b       memcpy

// ix_delete(x0 root, x1 key, x2 keylen) -> x0 = 1 if the key was there
fn ix_delete
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      ix_find
        tbnz    x0, #63, .Ldel_none
        mov     x22, x0                 // L
        la      x9, ix_path
        ldr     x23, [x9, x22, lsl #3]  // its page
        la      x9, ix_idx
        ldr     x24, [x9, x22, lsl #3]  // i
        mov     x0, x23
        bl      ix_pg
        mov     x25, x3
        mov     x2, x24
        bl      bt_cell
        mov     x1, x25
        bl      bt_free_overflow
        cmp     x25, #PG_LEAF_INDEX
        b.ne    .Ldel_interior
        mov     x0, x23
        bl      cl_load
        mov     x0, x24
        bl      cl_remove
        la      x9, cl_n
        ldr     x26, [x9]
        mov     x0, x23
        mov     x1, #0
        mov     x2, x26
        mov     x3, #PG_LEAF_INDEX
        mov     x4, #0
        bl      cl_store
        cbnz    x26, .Ldel_one
        cbz     x22, .Ldel_one          // an empty root leaf is an empty index
        la      x9, ix_depth
        str     x22, [x9]
        mov     x0, x22
        bl      ix_fix
        b       .Ldel_one
.Ldel_interior:
        // the predecessor: the last key of the subtree left of key i
        mov     x0, x23
        bl      ix_pg
        mov     x2, x24
        bl      ix_child
        mov     x1, x0
        add     x0, x22, #1
        bl      ix_down_right
        mov     x26, x0                 // the leaf's level
        la      x9, ix_path
        ldr     x27, [x9, x26, lsl #3]  // the leaf
        mov     x0, x27
        bl      cl_load
        la      x9, cl_n
        ldr     x28, [x9]
        cbz     x28, .Lix_corrupt
        sub     x0, x28, #1
        bl      cl_cell                 // the predecessor, kept in ix_pred as an interior cell
        str     x1, [sp, #-16]!
        mov     x2, x1
        mov     x1, x0
        la      x0, ix_pred
        add     x0, x0, #4
        bl      memcpy
        sub     x0, x28, #1
        bl      cl_remove
        sub     x28, x28, #1
        mov     x0, x27
        mov     x1, #0
        mov     x2, x28
        mov     x3, #PG_LEAF_INDEX
        mov     x4, #0
        bl      cl_store
        mov     x0, x23                 // key i gives way to it, keeping key i's child
        bl      cl_load
        mov     x0, x24
        bl      cl_cell
        ldbe32  w9, [x0]
        la      x10, ix_pred
        stbe32  w9, [x10]
        mov     x0, x24
        bl      cl_remove
        mov     x0, x23
        mov     x1, #0
        la      x9, cl_n
        ldr     x2, [x9]
        mov     x3, #PG_INTERIOR_INDEX
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        ldr     x3, [sp], #16
        add     x3, x3, #4
        mov     x0, x22
        mov     x1, x24
        la      x2, ix_pred
        mov     x4, #0
        bl      ix_put
        cbnz    x28, .Ldel_one
        // the leaf it came from is empty: find it again under the predecessor's new place
        la      x0, ix_pred
        add     x0, x0, #4
        mov     x1, #PG_LEAF_INDEX
        mov     x2, #3
        bl      pl_fetch
        mov     x2, x1
        mov     x1, x0
        mov     x0, x19
        bl      ix_find
        tbnz    x0, #63, .Lix_corrupt
        mov     x22, x0
        la      x9, ix_path
        ldr     x0, [x9, x22, lsl #3]
        bl      ix_pg
        la      x9, ix_idx
        ldr     x2, [x9, x22, lsl #3]
        bl      ix_child
        mov     x1, x0
        add     x0, x22, #1
        bl      ix_down_right
        mov     x26, x0
        la      x9, ix_path
        ldr     x0, [x9, x26, lsl #3]
        bl      ix_pg
        cbnz    x2, .Lix_corrupt
        mov     x0, x26
        bl      ix_fix
.Ldel_one:
        mov     x0, #1
        b       9f
.Ldel_none:
        mov     x0, #0
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
