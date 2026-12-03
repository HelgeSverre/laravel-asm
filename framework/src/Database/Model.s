// framework/src/Database/Model.s
//
// Eloquent. One file per table, fixed-width records, record n at (n - 1) * size.
// find() is one pread on a file the worker keeps open. all() is one read. Writes take an flock.
// Deletes clear a flag byte: every delete is a soft delete, and the bytes stay where they were.
//
// With DB_CONNECTION=sqlite each call goes to the SQLite driver instead (SQLite/Connection.s),
// which reads and writes the same structs.

        .include "framework/include/laravel.inc"

        .set COUNT_BUF, 0x10000
        .set READERS, 64                // models with a kept read fd; any beyond open per find
        .set ST_nlink, 20               // struct stat on arm64, a u32

        .bss
        .balign 16
statbuf:        .skip 128
count_buf:      .skip COUNT_BUF
readers:        .skip 8 * READERS       // fd + 1 per model, by its index in the models section

        .text

// model_open(x0 desc, x1 flags) -> x0 = fd. A missing table aborts with 500 and a hint.
fn model_open
        save    x19, x20
        mov     x19, x0
        mov     x2, x1
        mov     x0, #AT_FDCWD
        ldr     x1, [x19, #MD_path]
        mov     x3, #0644
        syscall SYS_openat
        tbz     x0, #63, 1f
        lit     x0, x1, "Base table or view not found. Did you run `armtisan migrate`?"
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
1:      restore x19, x20
        ret_fn

// model_reader(x0 desc) -> x0 = fd to read the table, x1 = 1 if the caller must close it.
// find() runs on most requests, so each worker keeps one read-only fd per table instead of an
// openat and a close every time. migrate:fresh unlinks the file: a kept fd whose file has no
// links left is closed and the table opened again, so a dropped table is never served.
fn model_reader
        save    x19, x20
        mov     x19, x0
        la      x9, __start_models
        sub     x9, x19, x9
        mov     x10, #MD_SIZE
        udiv    x9, x9, x10
        cmp     x9, #READERS
        b.hs    8f
        la      x20, readers
        add     x20, x20, x9, lsl #3
        ldr     x0, [x20]
        cbz     x0, 2f
        sub     x0, x0, #1
        la      x1, statbuf
        syscall SYS_fstat
        tbnz    x0, #63, 1f
        la      x9, statbuf
        ldr     w9, [x9, #ST_nlink]
        cbz     w9, 1f
        ldr     x0, [x20]
        sub     x0, x0, #1
        mov     x1, #0
        b       9f
1:      ldr     x0, [x20]
        sub     x0, x0, #1
        syscall SYS_close
        str     xzr, [x20]
2:      mov     x0, x19
        mov     x1, #(O_RDONLY | O_CLOEXEC)
        bl      model_open              // a missing table aborts here, with nothing kept
        add     x9, x0, #1
        str     x9, [x20]
        mov     x1, #0
        b       9f
8:      mov     x0, x19
        mov     x1, #O_RDONLY
        bl      model_open
        mov     x1, #1
9:      restore x19, x20
        ret_fn

// model_find(x0 desc, x1 id) -> x0 = record (in the arena), or 0. User::find($id)
fn model_find
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_find
        ret_fn
0:
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        cbz     x20, 8f
        lsr     x9, x20, #32            // ids are below 2^32, so (id - 1) * size cannot wrap
        cbnz    x9, 8f
        ldr     x0, [x19, #MD_size]     // allocate before opening: an abort must not leak the fd
        bl      arena_alloc
        mov     x22, x0
        mov     x0, x19
        bl      model_reader
        mov     x21, x0
        mov     x23, x1
        mov     x1, x22
        ldr     x2, [x19, #MD_size]
        sub     x3, x20, #1
        mul     x3, x3, x2
        syscall SYS_pread64
        mov     x24, x0                 // bytes read
        cbz     x23, 1f
        mov     x0, x21
        syscall SYS_close
1:      ldr     x9, [x19, #MD_size]
        cmp     x24, x9
        b.ne    8f
        ldr     x9, [x22, #REC_flags]
        cmp     x9, #1
        b.ne    8f
        ldr     x9, [x22, #REC_id]      // the slot must hold the record it claims to be
        cmp     x9, x20
        b.ne    8f
        mov     x0, x22
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// model_find_or_fail(x0 desc, x1 id) -> x0 = record. User::findOrFail($id): udf #404
fn model_find_or_fail
        bl      model_find
        cbnz    x0, 1f
        abort   404
1:      ret_fn

// model_all(x0 desc) -> x0 = first record, x1 = count. User::all(), deleted rows skipped.
fn model_all
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_all
        ret_fn
0:
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x1, #O_RDONLY
        bl      model_open
        mov     x20, x0
        la      x1, statbuf
        syscall SYS_fstat
        la      x9, statbuf
        ldr     x21, [x9, #48]          // st_size
        add     x0, x21, #16
        bl      arena_try_alloc
        mov     x22, x0
        cbnz    x22, 7f
        mov     x0, x20                 // too big for the arena: close, then 507
        syscall SYS_close
        abort   507
7:
        mov     x23, #0                 // bytes read
1:      cmp     x23, x21
        b.hs    2f
        mov     x0, x20
        add     x1, x22, x23
        sub     x2, x21, x23
        mov     x3, x23
        syscall SYS_pread64
        cmp     x0, #1
        b.lt    2f
        add     x23, x23, x0
        b       1b
2:      mov     x0, x20
        syscall SYS_close
        ldr     x9, [x19, #MD_size]     // compact: live records to the front
        udiv    x10, x23, x9            // records in the file
        mov     x11, x22                // read cursor
        mov     x12, x22                // write cursor
        mov     x24, #0                 // live count
        mov     x14, #1                 // the id the slot must carry
3:      cbz     x10, 6f
        ldr     x13, [x11, #REC_flags]
        cmp     x13, #1
        b.ne    5f
        ldr     x13, [x11, #REC_id]     // like find(): a slot holding another id is not a user
        cmp     x13, x14
        b.ne    5f
        cmp     x11, x12
        b.eq    4f
        mov     x0, x12
        mov     x1, x11
        mov     x2, x9
        stp     x9, x10, [sp, #-16]!
        stp     x11, x12, [sp, #-16]!
        str     x14, [sp, #-16]!
        bl      memcpy
        ldr     x14, [sp], #16
        ldp     x11, x12, [sp], #16
        ldp     x9, x10, [sp], #16
4:      add     x12, x12, x9
        add     x24, x24, #1
5:      add     x11, x11, x9
        add     x14, x14, #1
        sub     x10, x10, #1
        b       3b
6:      mov     x0, x22
        mov     x1, x24
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// model_create(x0 desc, x1 record) -> x0 = id. User::create([...]): an append, under flock.
fn model_create
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_create
        ret_fn
0:
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x1, #(O_RDWR | O_CREAT)
        bl      model_open
        mov     x21, x0
        mov     x1, #LOCK_EX
        syscall SYS_flock
        mov     x0, x21
        la      x1, statbuf
        syscall SYS_fstat
        la      x9, statbuf
        ldr     x22, [x9, #48]          // st_size
        ldr     x9, [x19, #MD_size]
        udiv    x10, x22, x9            // whole records; a torn tail is overwritten
        mul     x22, x10, x9
        add     x10, x10, #1            // the new id
        mov     x11, #1
        stp     x11, x10, [x20, #REC_flags]
        bl      now
        stp     x0, x0, [x20, #REC_created_at]
        mov     x0, x21
        mov     x1, x20
        ldr     x2, [x19, #MD_size]
        mov     x3, x22
        syscall SYS_pwrite64
        mov     x0, x21
        mov     x1, #LOCK_UN
        syscall SYS_flock
        mov     x0, x21
        syscall SYS_close
        ldr     x0, [x20, #REC_id]
        restore x21, x22
        restore x19, x20
        ret_fn

// model_save(x0 desc, x1 record): $user->save() for an existing record; touches updated_at
fn model_save
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_save
        ret_fn
0:
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x1, #O_RDWR
        bl      model_open
        mov     x21, x0
        mov     x1, #LOCK_EX
        syscall SYS_flock
        bl      now
        str     x0, [x20, #REC_updated_at]
        mov     x0, x21
        mov     x1, x20
        ldr     x2, [x19, #MD_size]
        ldr     x3, [x20, #REC_id]
        sub     x3, x3, #1
        mul     x3, x3, x2
        syscall SYS_pwrite64
        mov     x0, x21
        mov     x1, #LOCK_UN
        syscall SYS_flock
        mov     x0, x21
        syscall SYS_close
        restore x21, x22
        restore x19, x20
        ret_fn

// model_delete(x0 desc, x1 record): $user->delete(). Clears the flag; the bytes remain.
fn model_delete
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_delete
        ret_fn
0:
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        str     xzr, [x20, #REC_flags]
        mov     x0, x19
        mov     x1, x20
        bl      model_save
        restore x19, x20
        ret_fn

// model_count(x0 desc) -> x0 = User::count(). Streams the table through count_buf: no arena,
// so it works at any size. Counts what all() would return.
fn model_count
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_count
        ret_fn
0:
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x1, #O_RDONLY
        bl      model_open
        mov     x20, x0                 // fd
        ldr     x21, [x19, #MD_size]
        mov     x9, #COUNT_BUF
        udiv    x22, x9, x21
        mul     x22, x22, x21           // whole records per read
        mov     x23, #0                 // file offset
        mov     x24, #0                 // live count
1:      mov     x0, x20
        la      x1, count_buf
        mov     x2, x22
        mov     x3, x23
        syscall SYS_pread64
        cmp     x0, #1
        b.lt    9f
        udiv    x10, x0, x21            // whole records in this read
        cbz     x10, 9f                 // a torn tail
        udiv    x11, x23, x21
        add     x11, x11, #1            // the id the first one must carry
        madd    x23, x10, x21, x23
        la      x12, count_buf
2:      ldr     x13, [x12, #REC_flags]
        cmp     x13, #1
        b.ne    3f
        ldr     x13, [x12, #REC_id]
        cmp     x13, x11
        cinc    x24, x24, eq
3:      add     x12, x12, x21
        add     x11, x11, #1
        subs    x10, x10, #1
        b.ne    2b
        b       1b
9:      mov     x0, x20
        syscall SYS_close
        mov     x0, x24
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// model_new(x0 desc) -> x0 = a zeroed record in the arena: new User
fn model_new
        save    x19, x20
        ldr     x19, [x0, #MD_size]
        mov     x0, x19
        bl      arena_alloc
        mov     x9, #0
1:      cmp     x9, x19
        b.hs    2f
        str     xzr, [x0, x9]
        add     x9, x9, #8
        b       1b
2:      restore x19, x20
        ret_fn

// record_set(x0 record, x1 offset, x2 size, x3 value, x4 len): copy, truncate, zero-pad
leaf record_set
        add     x0, x0, x1
        cmp     x4, x2
        csel    x4, x4, x2, ls
        mov     x9, #0
1:      cmp     x9, x4
        b.hs    2f
        ldrb    w10, [x3, x9]
        strb    w10, [x0, x9]
        add     x9, x9, #1
        b       1b
2:      cmp     x9, x2
        b.hs    3f
        strb    wzr, [x0, x9]
        add     x9, x9, #1
        b       2b
3:      ret

// record_get(x0 record, x1 offset, x2 size) -> x0, x1 = the string field
fn record_get
        add     x0, x0, x1
        str     x0, [sp, #-16]!
        mov     x1, x2
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
        ret_fn

// model_field(x0 desc, x1 name, x2 len) -> x0 = field descriptor, or 0
fn model_field
        save    x19, x20
        save    x21, x22
        mov     x21, x1
        mov     x22, x2
        ldr     x19, [x0, #MD_fields]
        ldr     x20, [x0, #MD_nfields]
1:      cbz     x20, 8f
        ldp     x0, x1, [x19, #FD_name]
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbnz    x0, 2f
        add     x19, x19, #FD_SIZE
        sub     x20, x20, #1
        b       1b
2:      mov     x0, x19
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// out_field(x0 record, x1 field, x2 json): echo one attribute, as HTML-safe text or as JSON
fn out_field
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x20, #FD_type]
        ldr     x10, [x20, #FD_offset]
        cmp     x9, #FT_STRING
        b.eq    2f
        cmp     x9, #FT_TIMESTAMP
        b.eq    3f
        ldr     x0, [x19, x10]          // FT_INT
        bl      out_u64
        b       9f
2:      mov     x0, x19
        mov     x1, x10
        ldr     x2, [x20, #FD_size]
        bl      record_get
        cbnz    x21, 21f
        bl      out_html
        b       9f
21:     bl      out_json_str
        b       9f
3:      ldr     x0, [x19, x10]
        cbz     x0, 32f                 // NULL: nothing in HTML, null in JSON
        cbnz    x21, 31f
        bl      out_datetime
        b       9f
31:     bl      out_iso8601
        b       9f
32:     cbz     x21, 9f
        out     "null"
9:      restore x21, x22
        restore x19, x20
        ret_fn

// model_json(x0 desc, x1 record): return $user; -> {"id":1,"name":"...",...}. Fields marked
// hidden are left out, as $hidden leaves them out of toArray() and toJson().
fn model_json
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x1
        ldr     x20, [x0, #MD_fields]
        ldr     x21, [x0, #MD_nfields]
        ldr     x23, [x0, #MD_hidden]
        mov     x22, #0
        mov     x24, #0                 // attributes written so far
        mov     w0, #'{'
        bl      out_char
1:      cmp     x22, x21
        b.hs    2f
        lsr     x9, x23, x22
        tbnz    x9, #0, 12f
        cbz     x24, 11f
        mov     w0, #','
        bl      out_char
11:     ldp     x0, x1, [x20, #FD_name]
        bl      out_json_str
        mov     w0, #':'
        bl      out_char
        mov     x0, x19
        mov     x1, x20
        mov     x2, #1
        bl      out_field
        add     x24, x24, #1
12:     add     x20, x20, #FD_SIZE
        add     x22, x22, #1
        b       1b
2:      mov     w0, #'}'
        bl      out_char
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// collection_json(x0 desc, x1 first, x2 count): return User::all(); -> [{...},{...}]
fn collection_json
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #0
        mov     w0, #'['
        bl      out_char
1:      cmp     x22, x21
        b.hs    2f
        cbz     x22, 11f
        mov     w0, #','
        bl      out_char
11:     mov     x0, x19
        mov     x1, x20
        bl      model_json
        ldr     x9, [x19, #MD_size]
        add     x20, x20, x9
        add     x22, x22, #1
        b       1b
2:      mov     w0, #']'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Validation. $request->validate([...]) one rule at a time; a failure is udf #422.
// ---------------------------------------------------------------------------------------------

// validation_fail(x0 field, x1 flen, x2 before, x3 blen, x4 after, x5 alen):
// message = before + field + after
fn validation_fail
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        add     x0, x20, x22
        add     x0, x0, x24
        bl      arena_alloc
        mov     x25, x0
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        add     x0, x25, x22
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        add     x0, x25, x22
        add     x0, x0, x20
        mov     x1, x23
        mov     x2, x24
        bl      memcpy
        mov     x0, x19
        mov     x1, x20
        mov     x2, x25
        add     x3, x20, x22
        add     x3, x3, x24
        bl      fail_validation

// validate_required(x0 field, x1 flen) -> x0, x1 = the input, trimmed. 'name' => 'required|string'
// TrimStrings and ConvertEmptyStringsToNull are folded in: whitespace alone is missing. As in
// Laravel, TrimStrings leaves password fields alone (input_is_password).
fn validate_required
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      request_input
        cbz     x0, 8f
        mov     x21, x0
        mov     x22, x1
        mov     x0, x19
        mov     x1, x20
        bl      input_is_password
        mov     x9, x0
        mov     x0, x21
        add     x1, x21, x22
        cbz     x9, 1f
        cmp     x1, x0                  // not trimmed, but "" is still missing
        b.eq    8f
        b       3f
1:      cmp     x0, x1                  // trim
        b.hs    8f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.hi    2f
        add     x0, x0, #1
        b       1b
2:      ldrb    w9, [x1, #-1]
        cmp     w9, #' '
        b.hi    3f
        sub     x1, x1, #1
        b       2b
3:      sub     x1, x1, x0
        mov     x21, x0
        mov     x22, x1
        mov     w2, #0                  // a NUL byte would end the stored string early
        bl      memchr
        tbz     x0, #63, 7f
        mov     x0, x21
        mov     x1, x22
        restore x21, x22
        restore x19, x20
        ret_fn
7:      mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "The "
        lit     x4, x5, " field must be a string."
        bl      validation_fail
8:      mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "The "
        lit     x4, x5, " field is required."
        bl      validation_fail

// validate_email(x0 value, x1 len, x2 field, x3 flen): 'email' => 'email'. One @, something on
// both sides of it, no whitespace or control characters, and a domain that doesn't start or
// end with a dot.
fn validate_email
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x9, #0                  // index
        mov     x10, #-1                // where the @ is
1:      cmp     x9, x20
        b.hs    3f
        ldrb    w11, [x19, x9]
        cmp     w11, #' '
        b.ls    8f
        cmp     w11, #0x7f
        b.eq    8f
        cmp     w11, #'@'
        b.ne    2f
        cmn     x10, #1
        b.ne    8f                      // a second @
        mov     x10, x9
2:      add     x9, x9, #1
        b       1b
3:      cmp     x10, #1                 // something before the @
        b.lt    8f
        add     x9, x10, #1             // something after it
        cmp     x9, x20
        b.hs    8f
        ldrb    w11, [x19, x9]
        cmp     w11, #'.'
        b.eq    8f
        sub     x9, x20, #1
        ldrb    w11, [x19, x9]
        cmp     w11, #'.'
        b.eq    8f
        restore x21, x22
        restore x19, x20
        ret_fn
8:      mov     x0, x21
        mov     x1, x22
        lit     x2, x3, "The "
        lit     x4, x5, " field must be a valid email address."
        bl      validation_fail

// validate_max(x0 len, x1 max, x2 field, x3 flen): 'name' => 'max:64'
fn validate_max
        cmp     x0, x1
        b.hi    1f
        ret_fn
1:      mov     x0, x2
        mov     x1, x3
        lit     x2, x3, "The "
        lit     x4, x5, " field is too long. It has to fit in its fixed-width column."
        bl      validation_fail
