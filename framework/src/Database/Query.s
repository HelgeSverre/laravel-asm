// framework/src/Database/Query.s
//
// The query builder, as far as authentication needs it: where('email', $email)->first().
// On the flat-file driver the table streams through a buffer and the scan stops at the first
// match, so it works at any table size. On SQLite it scans all().

        .include "framework/include/laravel.inc"

        .set QBUF, 0x10000

        .bss
        .balign 16
qbuf:           .skip QBUF

        .text

// q_matches(x0 record, x1 offset, x2 size, x3 value, x4 len) -> x0 = 1 if the string field equals
// value
fn q_matches
        save    x19, x20
        mov     x19, x3
        mov     x20, x4
        bl      record_get
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        restore x19, x20
        ret_fn

// model_first_where(x0 desc, x1 offset, x2 size, x3 value, x4 len) -> x0 = the first record (in
// the arena) whose string field (offset, size) equals value, or 0:
// User::where('email', $email)->first()
fn model_first_where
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
        bl      db_sqlite
        cbz     x9, 10f
        mov     x0, x19                 // SQLite: all(), then the first that matches
        bl      model_all
        mov     x24, x0                 // the record
        mov     x25, x1                 // records left
        ldr     x26, [x19, #MD_size]
1:      cbz     x25, 8f
        mov     x0, x24
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        mov     x4, x23
        bl      q_matches
        cbnz    x0, 2f
        add     x24, x24, x26
        sub     x25, x25, #1
        b       1b
2:      mov     x0, x24
        b       9f

10:     mov     x0, x19                 // flat files: stream the table, as count() does
        mov     x1, #(O_RDONLY | O_CLOEXEC)
        bl      model_open
        mov     x24, x0                 // fd
        ldr     x25, [x19, #MD_size]
        mov     x9, #QBUF
        udiv    x26, x9, x25
        mul     x26, x26, x25           // whole records per read
        mov     x27, #0                 // file offset
11:     mov     x0, x24
        la      x1, qbuf
        mov     x2, x26
        mov     x3, x27
        syscall SYS_pread64
        cmp     x0, #1
        b.lt    18f
        udiv    x28, x0, x25            // whole records in this read
        cbz     x28, 18f                // a torn tail
        udiv    x9, x27, x25
        add     x9, x9, #1              // the id the first one must carry
        madd    x27, x28, x25, x27
        la      x10, qbuf
12:     ldr     x11, [x10, #REC_flags]  // live, and in its own slot, as find() requires
        cmp     x11, #1
        b.ne    13f
        ldr     x11, [x10, #REC_id]
        cmp     x11, x9
        b.ne    13f
        stp     x9, x10, [sp, #-16]!
        mov     x0, x10
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        mov     x4, x23
        bl      q_matches
        ldp     x9, x10, [sp], #16
        cbnz    x0, 14f
13:     add     x10, x10, x25
        add     x9, x9, #1
        subs    x28, x28, #1
        b.ne    12b
        b       11b
14:     mov     x26, x10                // the match, copied out of the buffer
        mov     x0, x25
        bl      arena_alloc
        mov     x27, x0
        mov     x1, x26
        mov     x2, x25
        bl      memcpy
        mov     x0, x24
        syscall SYS_close
        mov     x0, x27
        b       9f
18:     mov     x0, x24
        syscall SYS_close
8:      mov     x0, #0
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
