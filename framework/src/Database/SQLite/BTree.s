// framework/src/Database/SQLite/BTree.s
//
// Table b-trees (fileformat2.html, 1.6): leaf pages (0x0d) hold the rows, interior pages (0x05)
// hold a left-child pointer and a key per cell plus a right-most pointer. Page 1 is the root of
// sqlite_schema and keeps its b-tree header at offset 100.
//
// Every change to a page goes through a cell list: the page's cells as (pointer, length) over a
// snapshot, edited in memory and written back defragmented, so no page ever carries freeblocks.
//
//   insert  into a leaf; a full page splits in two and the right half goes to a new page, whose
//           divider goes up to the parent. A full root moves into a new child and stays put.
//           Appends split as SQLite's balance_quick does: the new row alone on the new page.
//   delete  removes the cell. An emptied leaf leaves its parent; an interior page left with no
//           cells borrows from a sibling or merges into it, and a root with no cells absorbs
//           its only child. Every leaf stays at the same depth.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .bss
        .balign 16
        .global bt_path, bt_idx, bt_depth, cl_n, cl_type, cl_right, bt_stop
bt_path:        .skip 8 * (SQ_MAXDEPTH + 2)     // the way down: a page per level, root first
bt_idx:         .skip 8 * (SQ_MAXDEPTH + 2)     // the child position taken at each interior level
bt_depth:       .skip 8                         // the leaf's level
bt_stop:        .skip 8                         // a bt_each callback sets it to end the walk
cl_n:           .skip 8
cl_type:        .skip 8
cl_right:       .skip 8
bt_div:         .skip 32                        // a divider cell on its way up
lv_pg:          .skip 8 * SQ_MAXDEPTH           // walks: the page and next child at each level
lv_i:           .skip 8 * SQ_MAXDEPTH
        .balign 16
cl_snap:        .skip SQ_MAXPAGE
cl_ent:         .skip 16 * SQ_CL_MAX
        .global lv_buf
lv_buf:         .skip SQ_MAXPAGE * SQ_MAXDEPTH

        .text

// ---------------------------------------------------------------------------------------------
// Varints: big-endian, seven bits a byte with the high bit for "more", the ninth byte whole
// ---------------------------------------------------------------------------------------------

// sq_varint(x0 p) -> x0 = value, x1 = bytes
leaf sq_varint
        mov     x9, #0
        mov     x10, #0
1:      ldrb    w11, [x0, x10]
        add     x10, x10, #1
        cmp     x10, #9
        b.eq    2f
        and     w12, w11, #0x7f
        orr     x9, x12, x9, lsl #7
        tbnz    w11, #7, 1b
        b       3f
2:      orr     x9, x11, x9, lsl #8
3:      mov     x0, x9
        mov     x1, x10
        ret

// sq_putvarint(x0 dst, x1 value) -> x0 = bytes written
leaf sq_putvarint
        lsr     x9, x1, #56
        cbnz    x9, 4f
        mov     x10, x1
        mov     x11, #0
1:      add     x11, x11, #1
        lsr     x10, x10, #7
        cbnz    x10, 1b
        mov     x12, x11
        mov     x10, x1
        mov     w13, #0                 // the last byte has no continuation bit
2:      sub     x12, x12, #1
        and     w14, w10, #0x7f
        orr     w14, w14, w13
        strb    w14, [x0, x12]
        mov     w13, #0x80
        lsr     x10, x10, #7
        cbnz    x12, 2b
        mov     x0, x11
        ret
4:      strb    w1, [x0, #8]
        lsr     x10, x1, #8
        mov     x12, #8
5:      sub     x12, x12, #1
        and     w14, w10, #0x7f
        orr     w14, w14, #0x80
        strb    w14, [x0, x12]
        lsr     x10, x10, #7
        cbnz    x12, 5b
        mov     x0, #9
        ret

// sq_varintlen(x0 value) -> x0 = bytes
leaf sq_varintlen
        lsr     x9, x0, #56
        cbnz    x9, 2f
        mov     x9, #0
1:      add     x9, x9, #1
        lsr     x0, x0, #7
        cbnz    x0, 1b
        mov     x0, x9
        ret
2:      mov     x0, #9
        ret

// ---------------------------------------------------------------------------------------------
// Cells
// ---------------------------------------------------------------------------------------------

// pg_hdroff(x0 pgno) -> x0 = where the b-tree header starts: 100 on page 1, 0 elsewhere
leaf pg_hdroff
        cmp     x0, #1
        mov     x0, #100
        csel    x0, x0, xzr, eq
        ret

// pg_capacity(x0 pgno, x1 type) -> x0 = bytes for cells and their pointers
leaf pg_capacity
        cmp     x0, #1
        mov     x9, #100
        csel    x9, x9, xzr, eq
        la      x10, sq_usable
        ldr     x10, [x10]
        sub     x0, x10, x9
        tst     x1, #8
        mov     x9, #12
        mov     x10, #8
        csel    x9, x10, x9, ne
        sub     x0, x0, x9
        ret

// sq_local(x0 P, x1 is_index) -> x0 = how much of a P-byte payload stays on the b-tree page
leaf sq_local
        la      x9, sq_usable
        ldr     x9, [x9]                // U
        sub     x10, x9, #12
        mov     x13, #255
        cbz     x1, 1f
        lsl     x11, x10, #6
        udiv    x11, x11, x13
        sub     x11, x11, #23           // X = ((U-12)*64/255)-23 for index pages
        b       2f
1:      sub     x11, x9, #35            // X = U-35 for table leaves
2:      cmp     x0, x11
        b.ls    9f
        lsl     x12, x10, #5
        udiv    x12, x12, x13
        sub     x12, x12, #23           // M = ((U-12)*32/255)-23
        sub     x14, x0, x12
        sub     x15, x9, #4
        udiv    x16, x14, x15
        msub    x14, x16, x15, x14
        add     x14, x14, x12           // K = M+((P-M)%(U-4))
        cmp     x14, x11
        csel    x0, x14, x12, ls
9:      ret

// sq_cellsize(x0 cell, x1 type) -> x0 = bytes the cell takes on its page (at least 4)
fn sq_cellsize
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #PG_INTERIOR_TABLE
        b.ne    1f
        add     x0, x19, #4
        bl      sq_varint
        add     x0, x1, #4
        b       9f
1:      mov     x21, #0                 // bytes before the payload
        cmp     x20, #PG_INTERIOR_INDEX
        b.ne    2f
        mov     x21, #4
2:      add     x0, x19, x21
        bl      sq_varint
        add     x21, x21, x1
        mov     x22, x0                 // P
        cmp     x20, #PG_LEAF_TABLE
        b.ne    3f
        add     x0, x19, x21
        bl      sq_varint               // the rowid
        add     x21, x21, x1
3:      mov     x0, x22
        and     x1, x20, #1
        eor     x1, x1, #1              // even types are index pages
        bl      sq_local
        add     x21, x21, x0
        cmp     x0, x22
        b.hs    4f
        add     x21, x21, #4            // the first overflow page
4:      cmp     x21, #4
        mov     x0, #4
        csel    x0, x21, x0, hs
9:      restore x21, x22
        restore x19, x20
        ret_fn

// bt_cell(x0 page, x1 header, x2 i) -> x0 = cell i. An offset outside the page is corruption.
fn bt_cell
        ldrb    w9, [x1]
        mov     x10, #12
        tst     w9, #8
        mov     x11, #8
        csel    x10, x11, x10, ne
        add     x10, x1, x10
        ldbe16  w11, [x10, x2, lsl #1]
        la      x12, sq_usable
        ldr     x12, [x12]
        sub     x12, x12, #4
        cmp     x11, x12
        b.hi    1f
        cmp     x11, #8
        b.lo    1f
        add     x0, x0, x11
        ret_fn
1:      bl      sq_corrupt

// cell_key(x0 cell, x1 type) -> x0 = the integer key of a table b-tree cell
fn cell_key
        cmp     x1, #PG_INTERIOR_TABLE
        b.ne    1f
        add     x0, x0, #4
        bl      sq_varint
        ret_fn
1:      str     x0, [sp, #-16]!
        bl      sq_varint               // past the payload size
        ldr     x0, [sp], #16
        add     x0, x0, x1
        bl      sq_varint
        ret_fn

// bt_put_divider(x0 dst, x1 child, x2 key) -> x0 = length of the interior cell (child, key)
fn bt_put_divider
        save    x19, x20
        mov     x19, x0
        stbe32  w1, [x19]
        add     x0, x19, #4
        mov     x1, x2
        bl      sq_putvarint
        add     x0, x0, #4
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The cell list: one page's cells, edited in memory
// ---------------------------------------------------------------------------------------------

// cl_load(x0 pgno): snapshot the page and list its cells, checking every offset and size
fn cl_load
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        bl      sq_page
        mov     x1, x0
        la      x0, cl_snap
        la      x9, sq_pgsz
        ldr     x2, [x9]
        bl      memcpy
        mov     x0, x19
        bl      pg_hdroff
        mov     x20, x0
        la      x21, cl_snap
        add     x22, x21, x20           // b-tree header
        ldrb    w23, [x22]
        cmp     w23, #PG_INTERIOR_INDEX
        b.eq    1f
        cmp     w23, #PG_INTERIOR_TABLE
        b.eq    1f
        cmp     w23, #PG_LEAF_INDEX
        b.eq    1f
        cmp     w23, #PG_LEAF_TABLE
        b.ne    .Lcl_corrupt
1:      la      x9, cl_type
        str     x23, [x9]
        mov     x24, #12
        tst     w23, #8
        b.eq    2f
        mov     x24, #8
2:      mov     x9, #0
        cmp     x24, #12
        b.ne    3f
        ldbe32  w9, [x22, #8]
3:      la      x10, cl_right
        str     x9, [x10]
        ldbe16  w25, [x22, #3]          // cells
        add     x9, x20, x24
        add     x26, x9, x25, lsl #1    // the end of the pointer array
        la      x10, sq_usable
        ldr     x10, [x10]
        cmp     x26, x10
        b.hi    .Lcl_corrupt
        la      x10, cl_n
        str     x25, [x10]
        add     x22, x22, x24           // the pointer array
        mov     x19, #0
4:      cmp     x19, x25
        b.hs    9f
        ldbe16  w20, [x22, x19, lsl #1]
        cmp     x20, x26
        b.lo    .Lcl_corrupt
        la      x10, sq_usable
        ldr     x10, [x10]
        cmp     x20, x10
        b.hs    .Lcl_corrupt
        add     x0, x21, x20
        mov     x1, x23
        bl      sq_cellsize
        add     x9, x20, x0
        la      x10, sq_usable
        ldr     x10, [x10]
        cmp     x9, x10
        b.hi    .Lcl_corrupt
        la      x10, cl_ent
        add     x10, x10, x19, lsl #4
        add     x11, x21, x20
        stp     x11, x0, [x10]
        add     x19, x19, #1
        b       4b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lcl_corrupt:
        bl      sq_corrupt

// cl_insert(x0 i, x1 cell, x2 len)
leaf cl_insert
        la      x9, cl_n
        ldr     x10, [x9]
        la      x11, cl_ent
        mov     x12, x10
1:      cmp     x12, x0
        b.ls    2f
        sub     x13, x12, #1
        add     x14, x11, x13, lsl #4
        ldp     x15, x16, [x14]
        stp     x15, x16, [x14, #16]
        sub     x12, x12, #1
        b       1b
2:      add     x14, x11, x0, lsl #4
        stp     x1, x2, [x14]
        add     x10, x10, #1
        str     x10, [x9]
        ret

// cl_remove(x0 i)
leaf cl_remove
        la      x9, cl_n
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        la      x11, cl_ent
1:      cmp     x0, x10
        b.hs    2f
        add     x14, x11, x0, lsl #4
        ldp     x15, x16, [x14, #16]
        stp     x15, x16, [x14]
        add     x0, x0, #1
        b       1b
2:      ret

// cl_cell(x0 i) -> x0 = pointer, x1 = length
leaf cl_cell
        la      x9, cl_ent
        add     x9, x9, x0, lsl #4
        ldp     x0, x1, [x9]
        ret

// cl_bytes(x0 from, x1 to) -> x0 = bytes the cells and their pointers need
leaf cl_bytes
        la      x9, cl_ent
        mov     x10, #0
1:      cmp     x0, x1
        b.hs    2f
        add     x11, x9, x0, lsl #4
        ldr     x11, [x11, #8]
        add     x10, x10, x11
        add     x10, x10, #2
        add     x0, x0, #1
        b       1b
2:      mov     x0, x10
        ret

// cl_store(x0 pgno, x1 from, x2 to, x3 type, x4 right): cells [from, to) become the whole page,
// packed against the end, the space between zeroed. Page 1 keeps its first 100 bytes.
fn cl_store
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x0, x20
        mov     x1, x21
        bl      cl_bytes
        mov     x24, x0
        mov     x0, x19
        mov     x1, x22
        bl      pg_capacity
        cmp     x24, x0
        b.ls    1f
        sq_error "SQLSTATE[HY000]: General error: a b-tree split chose cells that do not fit on the page."
1:      mov     x0, x19
        bl      sq_write
        mov     x24, x0
        mov     x0, x19
        bl      pg_hdroff
        add     x25, x24, x0            // b-tree header
        mov     x26, #12
        tst     x22, #8
        b.eq    2f
        mov     x26, #8
2:      add     x26, x25, x26           // pointer array
        la      x9, sq_usable
        ldr     x9, [x9]
        add     x19, x24, x9            // content cursor, moving down from the end
        sub     x9, x21, x20
        stp     x9, x26, [sp, #-16]!
3:      cmp     x20, x21
        b.hs    4f
        la      x9, cl_ent
        add     x9, x9, x20, lsl #4
        ldp     x1, x2, [x9]
        sub     x19, x19, x2
        mov     x0, x19
        bl      memcpy
        sub     x9, x19, x24
        stbe16  w9, [x26]
        add     x26, x26, #2
        add     x20, x20, #1
        b       3b
4:      ldp     x9, x10, [sp], #16
        strb    w22, [x25]
        strh    wzr, [x25, #1]          // no freeblocks
        stbe16  w9, [x25, #3]
        sub     x11, x19, x24           // where the content starts; 65536 is stored as 0
        stbe16  w11, [x25, #5]
        strb    wzr, [x25, #7]          // no fragments
        tst     x22, #8
        b.ne    5f
        stbe32  w23, [x25, #8]
5:      mov     x0, x26
        mov     w1, #0
        sub     x2, x19, x26
        bl      memset
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Search
// ---------------------------------------------------------------------------------------------

// bt_lower_bound(x0 page, x1 header, x2 key) -> x0 = the first cell whose key is >= key
fn bt_lower_bound
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0                 // lo
        ldbe16  w23, [x20, #3]          // hi
1:      cmp     x22, x23
        b.hs    9f
        add     x24, x22, x23
        lsr     x24, x24, #1
        mov     x0, x19
        mov     x1, x20
        mov     x2, x24
        bl      bt_cell
        ldrb    w1, [x20]
        bl      cell_key
        cmp     x0, x21
        b.ge    2f
        add     x22, x24, #1
        b       1b
2:      mov     x23, x24
        b       1b
9:      mov     x0, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// bt_seek(x0 root, x1 rowid, x2 rightmost) -> x0 = position in the leaf, x1 = 1 if the cell
// there is that rowid. Records the way down in bt_path, bt_idx and bt_depth.
fn bt_seek
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0                 // level
1:      cmp     x22, #SQ_MAXDEPTH
        b.hs    .Lbt_corrupt
        la      x9, bt_path
        str     x19, [x9, x22, lsl #3]
        mov     x0, x19
        bl      sq_page
        mov     x23, x0
        mov     x0, x19
        bl      pg_hdroff
        add     x24, x23, x0
        ldrb    w25, [x24]
        ldbe16  w26, [x24, #3]
        cmp     w25, #PG_LEAF_TABLE
        b.eq    5f
        cmp     w25, #PG_INTERIOR_TABLE
        b.ne    .Lbt_corrupt
        mov     x0, x26                 // the right-most pointer
        cbnz    x21, 2f
        mov     x0, x23
        mov     x1, x24
        mov     x2, x20
        bl      bt_lower_bound
2:      la      x9, bt_idx
        str     x0, [x9, x22, lsl #3]
        cmp     x0, x26
        b.hs    3f
        mov     x2, x0
        mov     x0, x23
        mov     x1, x24
        bl      bt_cell
        ldbe32  w19, [x0]
        b       4f
3:      ldbe32  w19, [x24, #8]
4:      cmp     x19, #2
        b.lo    .Lbt_corrupt
        add     x22, x22, #1
        b       1b
5:      la      x9, bt_depth
        str     x22, [x9]
        mov     x0, x26
        mov     x1, #0
        cbnz    x21, 9f
        mov     x0, x23
        mov     x1, x24
        mov     x2, x20
        bl      bt_lower_bound
        mov     x21, x0
        mov     x1, #0
        cmp     x21, x26
        b.hs    8f
        mov     x0, x23
        mov     x1, x24
        mov     x2, x21
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        bl      cell_key
        cmp     x0, x20
        cset    x1, eq
8:      mov     x0, x21
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lbt_corrupt:
        bl      sq_corrupt

// bt_leaf() -> x0 = the leaf bt_seek stopped at, x1 = its header
fn bt_leaf
        save    x19, x20
        la      x9, bt_depth
        ldr     x9, [x9]
        la      x10, bt_path
        ldr     x19, [x10, x9, lsl #3]
        mov     x0, x19
        bl      sq_page
        mov     x20, x0
        mov     x0, x19
        bl      pg_hdroff
        add     x1, x20, x0
        mov     x0, x20
        restore x19, x20
        ret_fn

// bt_max_rowid(x0 root) -> x0 = the largest rowid in the table, or 0 when it is empty
fn bt_max_rowid
        save    x19, x20
        mov     x1, #0
        mov     x2, #1
        bl      bt_seek
        cbz     x0, 9f
        sub     x19, x0, #1
        bl      bt_leaf
        mov     x2, x19
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        bl      cell_key
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Insert
// ---------------------------------------------------------------------------------------------

// bt_insert_at(x0 level, x1 i, x2 cell, x3 len): put the cell at position i of the page bt_path
// names at that level, splitting upwards as far as it has to
fn bt_insert_at
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0                 // level
        mov     x20, x1                 // position
        mov     x21, x2                 // cell
        mov     x22, x3                 // length
1:      la      x9, bt_path
        ldr     x23, [x9, x19, lsl #3]  // the page
        mov     x0, x23
        bl      cl_load
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      cl_insert
        la      x9, cl_type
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
        b       9f
2:      cbnz    x19, 4f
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
        mov     x3, #PG_INTERIOR_TABLE
        mov     x4, x26
        bl      cl_store
        la      x9, bt_depth            // one level deeper: shift the way down by one
        ldr     x10, [x9]
        add     x11, x10, #1
        str     x11, [x9]
        la      x11, bt_path
        la      x12, bt_idx
3:      ldr     x13, [x11, x10, lsl #3]
        add     x14, x10, #1
        str     x13, [x11, x14, lsl #3]
        ldr     x13, [x12, x10, lsl #3]
        str     x13, [x12, x14, lsl #3]
        cbz     x10, 31f
        sub     x10, x10, #1
        b       3b
31:     str     x26, [x11, #8]          // bt_path[1] = the new page
        str     xzr, [x12]              // the root's only child is its right-most
        mov     x19, #1
        b       1b
4:      // split a non-root page; the left part stays, the right part moves to a new page
        la      x9, cl_n
        ldr     x26, [x9]               // cells, the new one included
        tst     x24, #8
        b.eq    6f
        sub     x9, x26, #1             // a leaf
        mov     x27, x9                 // appended: the new row alone goes right
        cmp     x20, x9
        b.eq    5f
        mov     x0, #0
        add     x1, x20, #1
        bl      cl_bytes
        add     x27, x20, #1            // the cells before it and the new one, if they fit
        cmp     x0, x25
        b.ls    5f
        mov     x27, x20                // else the new one and the cells after it
5:      sub     x0, x27, #1
        bl      cl_cell
        mov     x1, #PG_LEAF_TABLE
        bl      cell_key
        mov     x28, x0                 // divider: the largest rowid on the left
        bl      sq_alloc_page
        mov     x25, x0
        mov     x1, x27
        mov     x2, x26
        mov     x3, x24
        mov     x4, #0
        bl      cl_store
        mov     x0, x23
        mov     x1, #0
        mov     x2, x27
        mov     x3, x24
        mov     x4, #0
        bl      cl_store
        b       8f
6:      sub     x9, x26, #1             // an interior page: one cell moves up
        sub     x27, x26, #2            // appended: promote the cell before it
        cmp     x20, x9
        b.eq    7f
        mov     x27, x20                // else promote the new cell, clamped to leave both halves a cell
        cmp     x27, #1
        mov     x10, #1
        csel    x27, x10, x27, lo
        sub     x10, x26, #2
        cmp     x27, x10
        csel    x27, x10, x27, hi
7:      mov     x0, x27
        bl      cl_cell
        ldbe32  w9, [x0]
        str     x9, [sp, #-16]!         // its child becomes the left half's right-most pointer
        mov     x1, #PG_INTERIOR_TABLE
        bl      cell_key
        mov     x28, x0
        bl      sq_alloc_page
        mov     x25, x0
        add     x1, x27, #1
        mov     x2, x26
        mov     x3, x24
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        ldr     x4, [sp], #16
        mov     x0, x23
        mov     x1, #0
        mov     x2, x27
        mov     x3, x24
        bl      cl_store
8:      // the parent's pointer to this page now leads to the new one; the divider goes before it
        sub     x19, x19, #1
        la      x9, bt_path
        ldr     x26, [x9, x19, lsl #3]
        la      x9, bt_idx
        ldr     x20, [x9, x19, lsl #3]
        mov     x0, x26
        bl      sq_write
        mov     x27, x0
        mov     x0, x26
        bl      pg_hdroff
        add     x1, x27, x0
        ldbe16  w9, [x1, #3]
        cmp     x20, x9
        b.hs    81f
        mov     x0, x27
        mov     x2, x20
        bl      bt_cell
        stbe32  w25, [x0]
        b       82f
81:     stbe32  w25, [x1, #8]
82:     la      x0, bt_div
        mov     x1, x23
        mov     x2, x28
        bl      bt_put_divider
        mov     x22, x0
        la      x21, bt_div
        b       1b
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// bt_append(x0 root, x1 cell, x2 len): the cell after the last one (its rowid is the largest)
fn bt_append
        save    x19, x20
        mov     x19, x1
        mov     x20, x2
        mov     x1, #0
        mov     x2, #1
        bl      bt_seek
        mov     x1, x0
        la      x9, bt_depth
        ldr     x0, [x9]
        mov     x2, x19
        mov     x3, x20
        bl      bt_insert_at
        restore x19, x20
        ret_fn

// bt_replace(x0 root, x1 rowid, x2 cell, x3 len) -> x0 = 1 if the row was there to replace
fn bt_replace
        save    x19, x20
        save    x21, x22
        mov     x20, x2
        mov     x21, x3
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 8f
        mov     x22, x0
        la      x9, bt_depth
        ldr     x9, [x9]
        la      x10, bt_path
        ldr     x19, [x10, x9, lsl #3]
        mov     x0, x19
        bl      cl_load
        mov     x0, x22
        bl      cl_remove
        mov     x0, x19
        mov     x1, #0
        la      x9, cl_n
        ldr     x2, [x9]
        mov     x3, #PG_LEAF_TABLE
        mov     x4, #0
        bl      cl_store
        la      x9, bt_depth
        ldr     x0, [x9]
        mov     x1, x22
        mov     x2, x20
        mov     x3, x21
        bl      bt_insert_at
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Delete
// ---------------------------------------------------------------------------------------------

// pg_right(x0 pgno) -> x0 = an interior page's right-most pointer
fn pg_right
        save    x19, x20
        mov     x19, x0
        bl      sq_page
        mov     x20, x0
        mov     x0, x19
        bl      pg_hdroff
        add     x9, x20, x0
        ldbe32  w0, [x9, #8]
        restore x19, x20
        ret_fn

// cl_store_interior(x0 pgno, x1 cells): the whole list as an interior page, right-most from cl_right
fn cl_store_interior
        mov     x2, x1
        mov     x1, #0
        mov     x3, #PG_INTERIOR_TABLE
        la      x9, cl_right
        ldr     x4, [x9]
        bl      cl_store
        ret_fn

// bt_delete(x0 root, x1 rowid) -> x0 = 1 if the row was there
fn bt_delete
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x2, #0
        bl      bt_seek
        cbz     x1, .Ldel_none
        mov     x20, x0                 // the cell
        la      x9, bt_depth
        ldr     x21, [x9]
        la      x9, bt_path
        ldr     x19, [x9, x21, lsl #3]  // the leaf
        mov     x0, x19
        bl      cl_load
        mov     x0, x20
        bl      cl_remove
        la      x9, cl_n
        ldr     x22, [x9]
        mov     x0, x19
        mov     x1, #0
        mov     x2, x22
        mov     x3, #PG_LEAF_TABLE
        mov     x4, #0
        bl      cl_store
        cbnz    x22, .Ldel_done
        cbz     x21, .Ldel_done         // an empty root leaf is an empty table
        // the leaf is empty: it leaves its parent
        mov     x0, x19
        bl      sq_free_page
        sub     x21, x21, #1
        la      x9, bt_path
        ldr     x19, [x9, x21, lsl #3]  // the parent
        la      x9, bt_idx
        ldr     x20, [x9, x21, lsl #3]
        mov     x0, x19
        bl      cl_load
        la      x9, cl_n
        ldr     x22, [x9]
        cbz     x22, .Ldel_corrupt
        cmp     x20, x22
        b.lo    1f
        sub     x0, x22, #1             // it was the right-most: the last cell's child takes over
        bl      cl_cell
        ldbe32  w9, [x0]
        la      x10, cl_right
        str     x9, [x10]
        sub     x20, x22, #1
1:      mov     x0, x20
        bl      cl_remove
        sub     x22, x22, #1
        mov     x0, x19
        mov     x1, x22
        bl      cl_store_interior
        cbnz    x22, .Ldel_done
        // x21: the level of an interior page with no cells and one child
.Ldel_fix:
        la      x9, bt_path
        ldr     x19, [x9, x21, lsl #3]  // P
        mov     x0, x19
        bl      pg_right
        mov     x20, x0                 // C, its only child
        cbnz    x21, 2f
        // the root: it takes its child's cells, and the tree is one level shorter
        mov     x0, x20
        bl      cl_load
        mov     x0, #0
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_bytes
        mov     x22, x0
        mov     x0, x19
        la      x9, cl_type
        ldr     x1, [x9]
        bl      pg_capacity
        cmp     x22, x0
        b.hi    .Ldel_done              // page 1 has 100 bytes less: leave it be
        mov     x0, x19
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
        b       .Ldel_done
2:      sub     x9, x21, #1
        la      x10, bt_path
        ldr     x23, [x10, x9, lsl #3]  // GP
        la      x10, bt_idx
        ldr     x24, [x10, x9, lsl #3]  // P's position in GP
        mov     x0, x23
        bl      cl_load
        la      x9, cl_n
        ldr     x25, [x9]               // GP's cells
        cbz     x24, .Ldel_right
        // P has a left sibling S, separated by K
        sub     x0, x24, #1
        bl      cl_cell
        ldbe32  w26, [x0]               // S
        mov     x1, #PG_INTERIOR_TABLE
        bl      cell_key
        mov     x27, x0                 // K
        mov     x0, x26
        bl      cl_load
        la      x9, cl_right
        ldr     x1, [x9]                // S's right-most child moves under the cell (child, K)
        la      x0, bt_div
        mov     x2, x27
        bl      bt_put_divider
        mov     x28, x0
        mov     x0, #0
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_bytes
        add     x22, x0, x28
        add     x22, x22, #2
        mov     x0, x26
        mov     x1, #PG_INTERIOR_TABLE
        bl      pg_capacity
        cmp     x22, x0
        b.hi    3f
        // merge: S gets (S.right, K) and P's child as its right-most; P goes
        la      x9, cl_n
        ldr     x0, [x9]
        la      x1, bt_div
        mov     x2, x28
        bl      cl_insert
        la      x9, cl_right
        str     x20, [x9]
        mov     x0, x26
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_store_interior
        mov     x0, x19
        bl      sq_free_page
        mov     x0, x23                 // GP: S takes P's place, K's cell goes
        bl      cl_load
        cmp     x24, x25
        b.hs    21f
        mov     x0, x24
        bl      cl_cell
        stbe32  w26, [x0]
        b       22f
21:     la      x9, cl_right
        str     x26, [x9]
22:     sub     x0, x24, #1
        bl      cl_remove
        sub     x25, x25, #1
        mov     x0, x23
        mov     x1, x25
        bl      cl_store_interior
        cbnz    x25, .Ldel_done
        sub     x21, x21, #1
        b       .Ldel_fix
3:      // borrow: S's last child crosses over to P
        la      x9, cl_n
        ldr     x25, [x9]
        sub     x0, x25, #1
        bl      cl_cell
        ldbe32  w9, [x0]
        str     x9, [sp, #-16]!         // S's new right-most
        mov     x1, #PG_INTERIOR_TABLE
        bl      cell_key
        mov     x27, x0                 // its key: the new separator
        sub     x0, x25, #1
        bl      cl_remove
        ldr     x9, [sp], #16
        la      x10, cl_right
        str     x9, [x10]
        mov     x0, x26
        sub     x1, x25, #1
        bl      cl_store_interior
        la      x9, cl_n                // P: the cell (S's old right-most, K), and C
        str     xzr, [x9]
        mov     x0, #0
        la      x1, bt_div
        mov     x2, x28
        bl      cl_insert
        la      x9, cl_right
        str     x20, [x9]
        mov     x0, x19
        mov     x1, #1
        bl      cl_store_interior
        mov     x0, x23                 // GP: the separator becomes S's new largest key
        bl      cl_load
        sub     x0, x24, #1
        bl      cl_remove
        mov     x0, x23
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_store_interior
        la      x0, bt_div
        mov     x1, x26
        mov     x2, x27
        bl      bt_put_divider
        mov     x3, x0
        sub     x0, x21, #1
        sub     x1, x24, #1
        la      x2, bt_div
        bl      bt_insert_at
        b       .Ldel_done
.Ldel_right:
        // P is GP's first child: its right sibling S, separated by K
        mov     x0, #0
        bl      cl_cell
        mov     x1, #PG_INTERIOR_TABLE
        bl      cell_key
        mov     x27, x0                 // K
        la      x9, cl_right
        ldr     x26, [x9]
        cmp     x25, #1
        b.ls    4f
        mov     x0, #1
        bl      cl_cell
        ldbe32  w26, [x0]               // S
4:      mov     x0, x26
        bl      cl_load
        la      x0, bt_div
        mov     x1, x20
        mov     x2, x27
        bl      bt_put_divider
        mov     x28, x0
        mov     x0, #0
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_bytes
        add     x22, x0, x28
        add     x22, x22, #2
        mov     x0, x26
        mov     x1, #PG_INTERIOR_TABLE
        bl      pg_capacity
        cmp     x22, x0
        b.hi    5f
        // merge: S gets (C, K) in front; P goes, and so does its cell in GP
        mov     x0, #0
        la      x1, bt_div
        mov     x2, x28
        bl      cl_insert
        mov     x0, x26
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_store_interior
        mov     x0, x19
        bl      sq_free_page
        mov     x0, x23
        bl      cl_load
        mov     x0, #0
        bl      cl_remove
        sub     x25, x25, #1
        mov     x0, x23
        mov     x1, x25
        bl      cl_store_interior
        cbnz    x25, .Ldel_done
        sub     x21, x21, #1
        b       .Ldel_fix
5:      // borrow: S's first child crosses over to P
        mov     x0, #0
        bl      cl_cell
        ldbe32  w9, [x0]
        str     x9, [sp, #-16]!         // P's new right-most
        mov     x1, #PG_INTERIOR_TABLE
        bl      cell_key
        mov     x27, x0                 // the new separator
        mov     x0, #0
        bl      cl_remove
        mov     x0, x26
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_store_interior
        la      x9, cl_n                // P: the cell (C, K), and S's old first child
        str     xzr, [x9]
        mov     x0, #0
        la      x1, bt_div
        mov     x2, x28
        bl      cl_insert
        ldr     x9, [sp], #16
        la      x10, cl_right
        str     x9, [x10]
        mov     x0, x19
        mov     x1, #1
        bl      cl_store_interior
        mov     x0, x23
        bl      cl_load
        mov     x0, #0
        bl      cl_remove
        mov     x0, x23
        la      x9, cl_n
        ldr     x1, [x9]
        bl      cl_store_interior
        la      x0, bt_div
        mov     x1, x19
        mov     x2, x27
        bl      bt_put_divider
        mov     x3, x0
        sub     x0, x21, #1
        mov     x1, #0
        la      x2, bt_div
        bl      bt_insert_at
.Ldel_done:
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
.Ldel_corrupt:
        bl      sq_corrupt

// ---------------------------------------------------------------------------------------------
// Walks
// ---------------------------------------------------------------------------------------------

// lv_page(x0 level) -> x0 = the level's buffer, x1 = its b-tree header
fn lv_page
        la      x9, lv_buf
        lsl     x10, x0, #16
        add     x9, x9, x10
        la      x10, lv_pg
        ldr     x10, [x10, x0, lsl #3]
        mov     x0, x9
        cmp     x10, #1
        mov     x11, #100
        csel    x11, x11, xzr, eq
        add     x1, x9, x11
        ret_fn

// lv_enter(x0 level, x1 pgno): read the page into the level's buffer
fn lv_enter
        cmp     x0, #SQ_MAXDEPTH
        b.hs    1f
        la      x9, lv_pg
        str     x1, [x9, x0, lsl #3]
        la      x9, lv_i
        str     xzr, [x9, x0, lsl #3]
        la      x9, lv_buf
        lsl     x10, x0, #16
        add     x9, x9, x10
        mov     x0, x1
        mov     x1, x9
        bl      sq_read
        ret_fn
1:      bl      sq_corrupt

// bt_each(x0 root, x1 callback): callback(x0 page, x1 header) for every leaf of a table b-tree,
// left to right, until a callback sets bt_stop. The callback may read pages but not start
// another walk.
fn bt_each
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x1
        mov     x1, x0
        mov     x0, #0
        mov     x20, #0
        bl      lv_enter
1:      mov     x0, x20
        bl      lv_page
        mov     x21, x0
        mov     x22, x1
        ldrb    w9, [x22]
        cmp     w9, #PG_LEAF_TABLE
        b.ne    2f
        mov     x0, x21
        mov     x1, x22
        blr     x19
        la      x9, bt_stop
        ldr     x10, [x9]
        cbz     x10, 5f
        str     xzr, [x9]
        b       9f
2:      cmp     w9, #PG_INTERIOR_TABLE
        b.ne    .Lbt_corrupt
        ldbe16  w23, [x22, #3]
        la      x9, lv_i
        ldr     x24, [x9, x20, lsl #3]
        cmp     x24, x23
        b.hi    5f                      // all n + 1 children done
        add     x10, x24, #1
        str     x10, [x9, x20, lsl #3]
        b.eq    3f
        mov     x0, x21
        mov     x1, x22
        mov     x2, x24
        bl      bt_cell
        ldbe32  w1, [x0]
        b       4f
3:      ldbe32  w1, [x22, #8]
4:      add     x20, x20, #1
        mov     x0, x20
        bl      lv_enter
        b       1b
5:      cbz     x20, 9f
        sub     x20, x20, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// bt_free_overflow(x0 cell, x1 type): put a cell's overflow chain on the freelist
fn bt_free_overflow
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // bytes before the payload
        cmp     x20, #PG_INTERIOR_INDEX
        b.ne    1f
        mov     x21, #4
1:      add     x0, x19, x21
        bl      sq_varint
        add     x21, x21, x1
        mov     x22, x0                 // P
        cmp     x20, #PG_LEAF_TABLE
        b.ne    2f
        add     x0, x19, x21
        bl      sq_varint
        add     x21, x21, x1
2:      mov     x0, x22
        and     x1, x20, #1
        eor     x1, x1, #1
        bl      sq_local
        cmp     x0, x22
        b.hs    9f
        add     x9, x19, x21
        ldbe32  w19, [x9, x0]           // the first overflow page
        sub     x22, x22, x0            // bytes out there
        la      x9, sq_usable
        ldr     x9, [x9]
        sub     x9, x9, #4
        add     x22, x22, x9
        sub     x22, x22, #1
        udiv    x22, x22, x9            // pages in the chain
3:      cbz     x22, 9f
        mov     x0, x19
        bl      sq_read_u32
        mov     x20, x0
        mov     x0, x19
        bl      sq_free_page
        mov     x19, x20
        sub     x22, x22, #1
        b       3b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// bt_free_tree(x0 root): every page of a b-tree, table or index, onto the freelist, overflow
// chains included. Page 1 is emptied by the caller, never freed.
fn bt_free_tree
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x1, x0
        mov     x0, #0
        mov     x20, #0
        bl      lv_enter
1:      mov     x0, x20
        bl      lv_page
        mov     x21, x0
        mov     x22, x1
        ldrb    w23, [x22]
        cmp     w23, #PG_INTERIOR_INDEX
        b.eq    2f
        cmp     w23, #PG_INTERIOR_TABLE
        b.eq    2f
        cmp     w23, #PG_LEAF_INDEX
        b.eq    2f
        cmp     w23, #PG_LEAF_TABLE
        b.ne    .Lbt_corrupt
2:      la      x9, lv_i
        ldr     x24, [x9, x20, lsl #3]
        cbnz    x24, 4f
        cmp     w23, #PG_INTERIOR_TABLE // first visit: the cells' overflow chains
        b.eq    4f
        ldbe16  w19, [x22, #3]
3:      cbz     x19, 4f
        sub     x19, x19, #1
        mov     x0, x21
        mov     x1, x22
        mov     x2, x19
        bl      bt_cell
        mov     x1, x23
        bl      bt_free_overflow
        b       3b
4:      tst     w23, #8
        b.ne    6f                      // a leaf: done with it
        ldbe16  w9, [x22, #3]
        cmp     x24, x9
        b.hi    6f
        la      x10, lv_i
        add     x11, x24, #1
        str     x11, [x10, x20, lsl #3]
        b.eq    5f
        mov     x0, x21
        mov     x1, x22
        mov     x2, x24
        bl      bt_cell
        ldbe32  w1, [x0]
        b       51f
5:      ldbe32  w1, [x22, #8]
51:     add     x20, x20, #1
        mov     x0, x20
        bl      lv_enter
        b       1b
6:      la      x9, lv_pg
        ldr     x0, [x9, x20, lsl #3]
        cmp     x0, #1
        b.eq    7f
        bl      sq_free_page
7:      cbz     x20, 9f
        sub     x20, x20, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
