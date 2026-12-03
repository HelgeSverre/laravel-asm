// framework/src/Database/SQLite/Record.s
//
// Rows. A table-leaf cell is (payload size, rowid, payload); the payload is a record: a header of
// serial types, then the values (fileformat2.html, 2.1). A payload too big for its page continues
// on a chain of overflow pages.
//
// The driver maps a record onto the model's fixed-width struct column by column: the model's
// fields in declaration order are the table's columns, as its migration created them.
//
//   id          INTEGER PRIMARY KEY: the rowid. Stored as NULL in the record.
//   STRING      text, cut to the field's width (a blob is copied, a number is written out)
//   TIMESTAMP   text 'YYYY-MM-DD HH:MM:SS' in UTC, or NULL. An integer is read as unix seconds.
//   INT         integer

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set RC_MAXCOLS, 64
        .set RC_HDR_MAX, 512

        .bss
        .balign 16
pr_local:       .skip 8                 // the payload's first byte, on the b-tree page
pr_L:           .skip 8                 // bytes on the b-tree page
pr_P:           .skip 8                 // bytes in all
pr_first:       .skip 8                 // the first overflow page, or 0
pr_ov_idx:      .skip 8                 // which overflow page pr_obuf holds (-1: none)
rc_type:        .skip 8 * RC_MAXCOLS
rc_off:         .skip 8 * RC_MAXCOLS
rc_len:         .skip 8 * RC_MAXCOLS
rb_serial:      .skip 8 * RC_MAXCOLS
rb_size:        .skip 8 * RC_MAXCOLS
        .balign 16
rc_tmp:         .skip 64
rc_hdr:         .skip RC_HDR_MAX + 16
pr_obuf:        .skip SQ_MAXPAGE

        .text

// ---------------------------------------------------------------------------------------------
// The payload reader
// ---------------------------------------------------------------------------------------------

// pr_init(x0 cell, x1 page end) -> x0 = rowid. Opens a table-leaf cell's payload for pr_read.
fn pr_init
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x22, x1
        bl      sq_varint
        mov     x20, x0                 // P
        add     x19, x19, x1
        mov     x0, x19
        bl      sq_varint
        mov     x21, x0                 // rowid
        add     x19, x19, x1            // the payload
        mov     x0, x20
        mov     x1, #0
        bl      sq_local
        la      x9, pr_P
        str     x20, [x9]
        la      x9, pr_L
        str     x0, [x9]
        la      x9, pr_local
        str     x19, [x9]
        mov     x10, #0
        add     x11, x19, x0            // the end of the local part
        cmp     x0, x20
        b.hs    1f
        ldbe32  w10, [x11]
        add     x11, x11, #4
        cbz     x10, .Lpr_corrupt
1:      cmp     x11, x22
        b.hi    .Lpr_corrupt
        la      x9, pr_first
        str     x10, [x9]
        mov     x9, #-1
        la      x10, pr_ov_idx
        str     x9, [x10]
        mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpr_corrupt:
        bl      sq_corrupt

// pr_load(x0 k): overflow page k of the chain into pr_obuf
fn pr_load
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, pr_ov_idx
        ldr     x20, [x9]
        cmp     x20, x19
        b.eq    9f
        tbnz    x20, #63, 1f
        cmp     x20, x19
        b.lt    2f
1:      la      x9, pr_first            // start over from the head of the chain
        ldr     x0, [x9]
        la      x1, pr_obuf
        bl      sq_read
        mov     x20, #0
2:      cmp     x20, x19
        b.ge    3f
        la      x9, pr_obuf
        ldbe32  w0, [x9]
        cbz     x0, .Lpr_corrupt
        la      x1, pr_obuf
        bl      sq_read
        add     x20, x20, #1
        b       2b
3:      la      x9, pr_ov_idx
        str     x20, [x9]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// pr_read(x0 dst, x1 offset, x2 n): bytes of the payload, wherever they are
fn pr_read
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        add     x9, x20, x21
        la      x10, pr_P
        ldr     x10, [x10]
        cmp     x9, x10
        b.hi    .Lpr_corrupt
1:      cbz     x21, 9f
        la      x9, pr_L
        ldr     x9, [x9]
        cmp     x20, x9
        b.hs    2f
        sub     x22, x9, x20            // from the b-tree page
        cmp     x22, x21
        csel    x22, x22, x21, ls
        la      x9, pr_local
        ldr     x1, [x9]
        add     x1, x1, x20
        b       3f
2:      sub     x9, x20, x9             // from an overflow page
        la      x10, sq_usable
        ldr     x10, [x10]
        sub     x10, x10, #4
        udiv    x0, x9, x10
        msub    x23, x0, x10, x9        // where in that page
        sub     x22, x10, x23
        cmp     x22, x21
        csel    x22, x22, x21, ls
        bl      pr_load
        la      x1, pr_obuf
        add     x1, x1, #4
        add     x1, x1, x23
3:      mov     x0, x19
        mov     x2, x22
        bl      memcpy
        add     x19, x19, x22
        add     x20, x20, x22
        sub     x21, x21, x22
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The record header
// ---------------------------------------------------------------------------------------------

// serial_size(x0 serial type) -> x0 = bytes of its value, or -1 for the reserved 10 and 11
leaf serial_size
        cmp     x0, #12
        b.lo    1f
        sub     x0, x0, #12
        lsr     x0, x0, #1
        ret
1:      la      x9, serial_sizes
        ldrsb   x0, [x9, x0]
        ret

// rc_parse(x0 columns): the serial type, offset and length of the first columns of the open
// payload. Columns the record does not have (added by ALTER TABLE later) read as NULL.
fn rc_parse
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        cmp     x19, #RC_MAXCOLS
        b.hi    .Lrc_wide
        la      x9, pr_P
        ldr     x20, [x9]
        cbz     x20, .Lrc_corrupt
        mov     x21, #RC_HDR_MAX
        cmp     x20, x21
        csel    x21, x20, x21, lo       // header bytes to look at
        la      x0, rc_hdr
        mov     w1, #0
        mov     x2, #RC_HDR_MAX + 16
        bl      memset
        la      x0, rc_hdr
        mov     x1, #0
        mov     x2, x21
        bl      pr_read
        la      x0, rc_hdr
        bl      sq_varint
        mov     x22, x0                 // header size
        mov     x23, x1                 // position in the header
        cmp     x22, x23
        b.lo    .Lrc_corrupt
        cmp     x22, x20
        b.hi    .Lrc_corrupt
        cmp     x22, x21
        csel    x21, x22, x21, lo       // the header ends here (or as far as we read)
        mov     x24, x22                // where the values start
        mov     x25, #0                 // column
1:      cmp     x25, x19
        b.hs    5f
        cmp     x23, x21
        b.lo    2f
        mov     x0, #0                  // past the header: NULL
        mov     x26, #0
        b       4f
2:      la      x0, rc_hdr
        add     x0, x0, x23
        bl      sq_varint
        add     x23, x23, x1
        cmp     x23, x21
        b.hi    .Lrc_corrupt
        mov     x26, x0
        bl      serial_size
        tbnz    x0, #63, .Lrc_corrupt
        mov     x9, x0
        mov     x0, x26
        mov     x26, x9
4:      la      x9, rc_type
        str     x0, [x9, x25, lsl #3]
        la      x9, rc_off
        str     x24, [x9, x25, lsl #3]
        la      x9, rc_len
        str     x26, [x9, x25, lsl #3]
        add     x24, x24, x26
        add     x25, x25, #1
        b       1b
5:      cmp     x24, x20
        b.hi    .Lrc_corrupt
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrc_corrupt:
        bl      sq_corrupt
.Lrc_wide:
        sq_error "SQLSTATE[HY000]: General error: the model has more columns than the driver maps."

// rc_int(x0 column) -> x0 = the column as an integer: integers as they are, a float truncated,
// decimal text parsed, anything else 0
fn rc_int
        save    x19, x20
        save    x21, x22
        la      x9, rc_type
        ldr     x19, [x9, x0, lsl #3]
        la      x9, rc_off
        ldr     x20, [x9, x0, lsl #3]
        la      x9, rc_len
        ldr     x21, [x9, x0, lsl #3]
        cmp     x19, #8
        b.eq    .Lri_zero
        cmp     x19, #9
        b.eq    .Lri_one
        cbz     x19, .Lri_zero
        cmp     x19, #7
        b.hi    .Lri_text
        la      x0, rc_tmp
        mov     x1, x20
        mov     x2, x21
        bl      pr_read
        la      x9, rc_tmp
        ldrsb   x0, [x9]                // big-endian, sign-extended from the first byte
        mov     x10, #1
1:      cmp     x10, x21
        b.hs    2f
        ldrb    w11, [x9, x10]
        orr     x0, x11, x0, lsl #8
        add     x10, x10, #1
        b       1b
2:      cmp     x19, #7
        b.ne    9f
        fmov    d0, x0                  // a REAL
        fcvtzs  x0, d0
        b       9f
.Lri_text:
        tbz     x19, #0, .Lri_zero      // a blob
        cmp     x21, #24
        b.hi    .Lri_zero
        la      x0, rc_tmp
        mov     x1, x20
        mov     x2, x21
        bl      pr_read
        la      x0, rc_tmp
        mov     x1, x21
        mov     x22, #0                 // negative?
        cbz     x1, .Lri_zero
        ldrb    w9, [x0]
        cmp     w9, #'-'
        b.ne    3f
        mov     x22, #1
        add     x0, x0, #1
        sub     x1, x1, #1
3:      bl      dec_to_u64
        cbz     x1, .Lri_zero
        cbz     x22, 9f
        neg     x0, x0
        b       9f
.Lri_one:
        mov     x0, #1
        b       9f
.Lri_zero:
        mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rc_time(x0 column) -> x0 = unix seconds: datetime text, or a number of seconds; else 0
fn rc_time
        save    x19, x20
        mov     x19, x0
        la      x9, rc_type
        ldr     x20, [x9, x19, lsl #3]
        cmp     x20, #13
        b.lo    1f
        tbz     x20, #0, 8f             // a blob
        la      x9, rc_len
        ldr     x2, [x9, x19, lsl #3]
        cmp     x2, #40
        mov     x9, #40
        csel    x2, x2, x9, ls
        str     x2, [sp, #-16]!
        la      x9, rc_off
        ldr     x1, [x9, x19, lsl #3]
        la      x0, rc_tmp
        bl      pr_read
        ldr     x1, [sp], #16
        la      x0, rc_tmp
        bl      sq_parse_datetime
        b       2f
1:      mov     x0, x19
        bl      rc_int
2:      cmp     x0, #0
        csel    x0, x0, xzr, gt
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// rc_string(x0 column, x1 dst, x2 width): text or a blob, cut to the width; a number, written out
fn rc_string
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x9, rc_type
        ldr     x22, [x9, x19, lsl #3]
        cmp     x22, #12
        b.lo    1f
        la      x9, rc_len
        ldr     x2, [x9, x19, lsl #3]
        cmp     x2, x21
        csel    x2, x2, x21, ls
        la      x9, rc_off
        ldr     x1, [x9, x19, lsl #3]
        mov     x0, x20
        bl      pr_read
        b       9f
1:      cbz     x22, 9f                 // NULL
        cmp     x22, #7
        b.eq    9f                      // a REAL: left empty
        mov     x0, x19
        bl      rc_int
        la      x1, rc_tmp
        mov     x22, #0
        tbz     x0, #63, 2f
        mov     w9, #'-'
        strb    w9, [x1], #1
        mov     x22, #1
        neg     x0, x0
2:      bl      u64_to_dec
        add     x2, x0, x22
        cmp     x2, x21
        csel    x2, x2, x21, ls
        mov     x0, x20
        la      x1, rc_tmp
        bl      memcpy
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Rows in and out
// ---------------------------------------------------------------------------------------------

// sq_decode(x0 desc, x1 dst, x2 cell, x3 page end): a table-leaf cell into a model record
fn sq_decode
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x0, x20
        mov     w1, #0
        ldr     x2, [x19, #MD_size]
        bl      memset
        mov     x0, x21
        mov     x1, x22
        bl      pr_init
        mov     x9, #1
        stp     x9, x0, [x20, #REC_flags]
        ldr     x0, [x19, #MD_nfields]
        bl      rc_parse
        ldr     x21, [x19, #MD_fields]
        mov     x22, #0
1:      ldr     x9, [x19, #MD_nfields]
        cmp     x22, x9
        b.hs    9f
        ldr     x23, [x21, #FD_offset]
        cmp     x23, #REC_id
        b.eq    5f                      // the rowid
        ldr     x9, [x21, #FD_type]
        cmp     x9, #FT_STRING
        b.ne    2f
        mov     x0, x22
        add     x1, x20, x23
        ldr     x2, [x21, #FD_size]
        bl      rc_string
        b       5f
2:      cmp     x9, #FT_TIMESTAMP
        b.ne    3f
        mov     x0, x22
        bl      rc_time
        str     x0, [x20, x23]
        b       5f
3:      mov     x0, x22
        bl      rc_int
        str     x0, [x20, x23]
5:      add     x21, x21, #FD_SIZE
        add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// int_serial(x0 value) -> x0 = serial type, x1 = bytes: the smallest that holds it
leaf int_serial
        cmp     x0, #0
        b.ne    1f
        mov     x0, #8
        mov     x1, #0
        ret
1:      cmp     x0, #1
        b.ne    2f
        mov     x0, #9
        mov     x1, #0
        ret
2:      la      x9, int_widths
        mov     x10, #0
3:      ldrb    w11, [x9, x10]
        cmp     x11, #8
        b.eq    4f
        lsl     x12, x11, #3
        sub     x12, x12, #1
        asr     x13, x0, x12            // nothing but sign bits from here up: it fits
        cmn     x13, #1
        b.eq    4f
        cbz     x13, 4f
        add     x10, x10, #1
        b       3b
4:      add     x0, x10, #1
        mov     x1, x11
        ret

// sq_encode_cell(x0 desc, x1 record, x2 rowid, x3 dst) -> x0 = length of the table-leaf cell
fn sq_encode_cell
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x27, x3
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ldr     x9, [x19, #MD_nfields]
        cmp     x9, #RC_MAXCOLS
        b.hi    .Lrc_wide
        ldr     x23, [x19, #MD_fields]
        mov     x24, #0                 // column
        mov     x25, #0                 // header bytes, the size varint aside
        mov     x26, #0                 // value bytes
1:      ldr     x9, [x19, #MD_nfields]
        cmp     x24, x9
        b.hs    6f
        ldr     x10, [x23, #FD_offset]
        ldr     x11, [x23, #FD_type]
        mov     x0, #0                  // NULL
        mov     x1, #0
        cmp     x10, #REC_id
        b.eq    5f
        cmp     x11, #FT_STRING
        b.ne    2f
        add     x0, x20, x10
        ldr     x1, [x23, #FD_size]
        bl      strnlen
        mov     x1, x0
        lsl     x0, x0, #1
        add     x0, x0, #13
        b       5f
2:      ldr     x12, [x20, x10]
        cmp     x11, #FT_TIMESTAMP
        b.ne    3f
        cbz     x12, 5f
        mov     x0, #(13 + 2 * 19)
        mov     x1, #19
        b       5f
3:      mov     x0, x12
        bl      int_serial
5:      la      x9, rb_serial
        str     x0, [x9, x24, lsl #3]
        la      x9, rb_size
        str     x1, [x9, x24, lsl #3]
        add     x26, x26, x1
        bl      sq_varintlen
        add     x25, x25, x0
        add     x23, x23, #FD_SIZE
        add     x24, x24, #1
        b       1b
6:      add     x25, x25, #1            // the header's own size
        cmp     x25, #127
        b.ls    7f
        add     x25, x25, #1
7:      add     x26, x26, x25           // P
        mov     x0, x26                 // the cell and its pointer take at most half a leaf, so a
        bl      sq_varintlen            // split always has a way to put it next to its neighbours
        mov     x23, x0
        mov     x0, x21
        bl      sq_varintlen
        add     x9, x23, x0
        add     x9, x9, x26
        add     x9, x9, #2
        la      x10, sq_usable
        ldr     x10, [x10]
        sub     x10, x10, #8
        cmp     x9, x10, lsr #1
        b.hi    .Lrc_overflow
        mov     x0, x22                 // the cell: P, rowid, then the record
        mov     x1, x26
        bl      sq_putvarint
        add     x22, x22, x0
        mov     x0, x22
        mov     x1, x21
        bl      sq_putvarint
        add     x22, x22, x0
        mov     x0, x22
        mov     x1, x25
        bl      sq_putvarint
        add     x22, x22, x0
        mov     x24, #0
8:      ldr     x9, [x19, #MD_nfields]
        cmp     x24, x9
        b.hs    10f
        mov     x0, x22
        la      x9, rb_serial
        ldr     x1, [x9, x24, lsl #3]
        bl      sq_putvarint
        add     x22, x22, x0
        add     x24, x24, #1
        b       8b
10:     ldr     x23, [x19, #MD_fields]
        mov     x24, #0
11:     ldr     x9, [x19, #MD_nfields]
        cmp     x24, x9
        b.hs    20f
        la      x9, rb_size
        ldr     x25, [x9, x24, lsl #3]
        cbz     x25, 19f
        ldr     x10, [x23, #FD_offset]
        ldr     x11, [x23, #FD_type]
        cmp     x11, #FT_STRING
        b.ne    12f
        mov     x0, x22
        add     x1, x20, x10
        mov     x2, x25
        bl      memcpy
        b       18f
12:     ldr     x0, [x20, x10]
        cmp     x11, #FT_TIMESTAMP
        b.ne    13f
        mov     x1, x22
        bl      sq_fmt_datetime
        b       18f
13:     mov     x9, x25                 // big-endian, the low bytes
14:     sub     x9, x9, #1
        strb    w0, [x22, x9]
        lsr     x0, x0, #8
        cbnz    x9, 14b
18:     add     x22, x22, x25
19:     add     x23, x23, #FD_SIZE
        add     x24, x24, #1
        b       11b
20:     sub     x0, x22, x27
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lrc_overflow:
        sq_error "SQLSTATE[HY000]: General error: the row takes more than half a page. This driver reads overflow pages but does not write them."

// ---------------------------------------------------------------------------------------------
// Dates: 'YYYY-MM-DD HH:MM:SS', the way Laravel stores them in SQLite
// ---------------------------------------------------------------------------------------------

// put_digits(x0 value, x1 dst, x2 count): zero-padded decimal
leaf put_digits
        mov     x9, #10
1:      sub     x2, x2, #1
        udiv    x10, x0, x9
        msub    x11, x10, x9, x0
        add     w11, w11, #'0'
        strb    w11, [x1, x2]
        mov     x0, x10
        cbnz    x2, 1b
        ret

// sq_fmt_datetime(x0 unix, x1 dst): nineteen bytes
fn sq_fmt_datetime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x1
        ldr     x9, =253402300799       // 9999-12-31 23:59:59
        cmp     x0, x9
        csel    x0, x0, x9, ls
        bl      civil
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x1, x19
        mov     x2, #4
        bl      put_digits
        mov     x0, x20
        add     x1, x19, #5
        mov     x2, #2
        bl      put_digits
        mov     x0, x21
        add     x1, x19, #8
        mov     x2, #2
        bl      put_digits
        mov     x0, x22
        add     x1, x19, #11
        mov     x2, #2
        bl      put_digits
        mov     x0, x23
        add     x1, x19, #14
        mov     x2, #2
        bl      put_digits
        mov     x0, x24
        add     x1, x19, #17
        mov     x2, #2
        bl      put_digits
        mov     w9, #'-'
        strb    w9, [x19, #4]
        strb    w9, [x19, #7]
        mov     w9, #' '
        strb    w9, [x19, #10]
        mov     w9, #':'
        strb    w9, [x19, #13]
        strb    w9, [x19, #16]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// digits(x0 p, x1 n) -> x0 = value, or -1 unless all n bytes are digits
leaf digits
        mov     x9, #0
        mov     x11, #10
1:      cbz     x1, 2f
        ldrb    w10, [x0], #1
        sub     w10, w10, #'0'
        cmp     w10, #9
        b.hi    3f
        madd    x9, x9, x11, x10
        sub     x1, x1, #1
        b       1b
2:      mov     x0, x9
        ret
3:      mov     x0, #-1
        ret

// sq_parse_datetime(x0 p, x1 len) -> x0 = unix seconds, or 0 if it is not
// YYYY-MM-DD[( |T)HH:MM[:SS[.fraction]]], what SQLite's date functions call a time string
fn sq_parse_datetime
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #10
        b.lo    .Lpd_no
        ldrb    w9, [x19, #4]
        cmp     w9, #'-'
        b.ne    .Lpd_no
        ldrb    w9, [x19, #7]
        cmp     w9, #'-'
        b.ne    .Lpd_no
        mov     x0, x19
        mov     x1, #4
        bl      digits
        mov     x21, x0                 // year
        add     x0, x19, #5
        mov     x1, #2
        bl      digits
        mov     x22, x0                 // month
        add     x0, x19, #8
        mov     x1, #2
        bl      digits
        mov     x23, x0                 // day
        cmp     x21, #1
        b.lt    .Lpd_no
        sub     x9, x22, #1
        cmp     x9, #11
        b.hi    .Lpd_no
        sub     x9, x23, #1
        cmp     x9, #30
        b.hi    .Lpd_no
        mov     x24, #0                 // seconds into the day
        cmp     x20, #16
        b.lo    1f
        ldrb    w9, [x19, #10]
        cmp     w9, #' '
        mov     w10, #'T'
        ccmp    w9, w10, #4, ne
        b.ne    1f
        ldrb    w9, [x19, #13]
        cmp     w9, #':'
        b.ne    .Lpd_no
        add     x0, x19, #11
        mov     x1, #2
        bl      digits
        cmp     x0, #23
        b.hi    .Lpd_no                 // -1 is huge, unsigned
        mov     x9, #3600
        mul     x24, x0, x9
        add     x0, x19, #14
        mov     x1, #2
        bl      digits
        cmp     x0, #59
        b.hi    .Lpd_no
        mov     x9, #60
        madd    x24, x0, x9, x24
        cmp     x20, #19
        b.lo    1f
        ldrb    w9, [x19, #16]
        cmp     w9, #':'
        b.ne    1f
        add     x0, x19, #17
        mov     x1, #2
        bl      digits
        cmp     x0, #59
        b.hi    .Lpd_no
        add     x24, x24, x0
1:      cmp     x22, #2                 // days_from_civil
        cset    x9, ls
        sub     x21, x21, x9            // y -= m <= 2
        mov     x9, #400
        udiv    x10, x21, x9            // era
        msub    x11, x10, x9, x21       // yoe
        sub     x12, x22, #3
        add     x13, x22, #9
        cmp     x22, #2
        csel    x12, x13, x12, ls
        mov     x9, #153
        mov     x13, #2
        madd    x12, x12, x9, x13
        mov     x9, #5
        udiv    x12, x12, x9
        add     x12, x12, x23
        sub     x12, x12, #1            // doy
        mov     x9, #365
        mul     x13, x11, x9
        add     x13, x13, x11, lsr #2
        mov     x9, #100
        udiv    x14, x11, x9
        sub     x13, x13, x14
        add     x13, x13, x12           // doe
        ldr     x9, =146097
        mul     x10, x10, x9
        add     x10, x10, x13
        ldr     x9, =719468
        sub     x10, x10, x9            // days since 1970-01-01
        ldr     x9, =86400
        madd    x0, x10, x9, x24
        b       9f
.Lpd_no:
        mov     x0, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

        .section .rodata
serial_sizes:   .byte 0, 1, 2, 3, 4, 6, 8, 8, 0, 0, -1, -1
int_widths:     .byte 1, 2, 3, 4, 6, 8
