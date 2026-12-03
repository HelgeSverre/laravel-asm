// framework/src/Session/Session.s
//
// The file session driver. One fixed-size file per visitor in storage/framework/sessions/,
// named after the 128-bit id in the laravel_asm_session cookie:
//
//   0     _token       40 hex characters from getrandom(2)
//   40    login_web    the authenticated user's id; 0 for a guest
//   64    slots        4 x 512: key length, flags, value length, key[32], value[464]
//
// A slot holds flash data or, with SLOT_PUT, a value put() in the session until it is pulled.
// Flash data written during a request is available to the next one only: on load, the stored
// slots move to session_prev (what session('status') reads) and the file is written back
// without the flash. Every change is written to the file at once, so an abort (udf) later in
// the request loses nothing.

        .include "framework/include/laravel.inc"

        .set TOKEN_LEN, 40
        .set SESS_LOGIN, 40
        .set SESS_SLOTS, 64
        .set SLOT_klen, 0               // a word
        .set SLOT_flags, 4              // a word
        .set SLOT_vlen, 8
        .set SLOT_key, 16
        .set SLOT_KEY_MAX, 32
        .set SLOT_val, 48
        .set SLOT_VAL_MAX, 464
        .set SLOT_SIZE, 512
        .set SLOT_PUT, 1                // stays until pulled, instead of for one request
        .set NSLOTS, 4
        .set SESS_SIZE, SESS_SLOTS + NSLOTS * SLOT_SIZE

        .set ID_LEN, 32
        .set DIR_LEN, 27                // "storage/framework/sessions/"
        .set LIFETIME, 7200             // config('session.lifetime'): 120 minutes, in seconds
        .set ST_mtime, 88               // struct stat on arm64
        .set DENTS_SIZE, 4096
        .set COOKIE_ID_AT, 32           // "Set-Cookie: laravel_asm_session=" comes before the id

        .bss
        .balign 16
session_active: .skip 8
session_fresh:  .skip 8                 // the id was made during this request: never sent
cookie_at:      .skip 8                 // where the id sits in the response headers, or -1
session_path:   .skip 64                // storage/framework/sessions/<id>\0
session_data:   .skip SESS_SIZE
session_prev:   .skip NSLOTS * SLOT_SIZE
random_buf:     .skip 32
cookie_buf:     .skip 128
sess_stat:      .skip 128
dents:          .skip DENTS_SIZE

        .text

leaf session_reset
        la      x9, session_active
        str     xzr, [x9]
        la      x9, session_fresh
        str     xzr, [x9]
        la      x9, cookie_at
        mov     x10, #-1
        str     x10, [x9]
        ret

// session_token() -> x0, x1 = csrf_token(). Empty outside the web middleware group.
leaf session_token
        la      x0, session_data
        la      x9, session_active
        ldr     x9, [x9]
        cmp     x9, #0
        mov     x1, #TOKEN_LEN
        csel    x1, x1, xzr, ne
        ret

// session_auth_id() -> x0 = the logged-in user's id, 0 for a guest or without a session
leaf session_auth_id
        la      x9, session_active
        ldr     x9, [x9]
        mov     x0, #0
        cbz     x9, 1f
        la      x9, session_data
        ldr     x0, [x9, #SESS_LOGIN]
1:      ret

// session_auth_set(x0 id): $session->put('login_web_...', $id), in memory. The caller migrates
// the session next, so the id is only ever written under a new session id.
leaf session_auth_set
        la      x9, session_data
        str     x0, [x9, #SESS_LOGIN]
        ret

// random_hex(x0 dst, x1 bytes): 2 * bytes hex characters from the kernel's CSPRNG
fn random_hex
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        la      x0, random_buf
        mov     x1, x20
        mov     x2, #0
        syscall SYS_getrandom
        cmp     x0, x20
        b.eq    1f
        abort   500
1:      mov     x0, x19
        la      x1, random_buf
        mov     x2, x20
        bl      hex_encode
        restore x19, x20
        ret_fn

// is_session_id(x0 p, x1 len) -> x0 = 1 for exactly 32 lowercase hex digits. This check is
// what keeps the cookie from naming any other file.
leaf is_session_id
        cmp     x1, #ID_LEN
        b.ne    8f
1:      cbz     x1, 9f
        ldrb    w9, [x0], #1
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    2f
        sub     w10, w9, #'a'
        cmp     w10, #5
        b.hi    8f
2:      sub     x1, x1, #1
        b       1b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// set_path(x0 id): session_path = storage/framework/sessions/<id>
fn set_path
        mov     x1, x0
        la      x0, session_path
        add     x0, x0, #DIR_LEN
        mov     x2, #ID_LEN
        bl      memcpy
        la      x0, session_path
        la      x1, sessions_dir
        mov     x2, #DIR_LEN
        bl      memcpy
        la      x0, session_path
        strb    wzr, [x0, #DIR_LEN + ID_LEN]
        ret_fn

// session_save(): write the whole session file
fn session_save
        save    x19, x20
        mov     x0, #AT_FDCWD
        la      x1, session_path
        mov     x2, #(O_WRONLY | O_CREAT | O_TRUNC)
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0600
        syscall SYS_openat
        tbnz    x0, #63, 9f
        mov     x19, x0
        la      x1, session_data
        ldr     x2, =SESS_SIZE
        syscall SYS_write
        mov     x0, x19
        syscall SYS_close
9:      restore x19, x20
        ret_fn

// session_load() -> x0 = 1 if session_path held a whole session
fn session_load
        save    x19, x20
        mov     x0, #AT_FDCWD
        la      x1, session_path
        mov     x2, #O_RDONLY
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 8f
        mov     x19, x0
        la      x1, sess_stat           // expired sessions read as missing, as in Laravel's file handler
        syscall SYS_fstat
        mov     x20, #0
        tbnz    x0, #63, 7f
        bl      now
        la      x9, sess_stat
        ldr     x9, [x9, #ST_mtime]
        sub     x0, x0, x9
        mov     x9, #LIFETIME
        cmp     x0, x9
        b.gt    7f
        mov     x0, x19
        la      x1, session_data
        ldr     x2, =SESS_SIZE
        mov     x3, #0
        syscall SYS_pread64
        mov     x20, x0
7:      mov     x0, x19
        syscall SYS_close
        ldr     x9, =SESS_SIZE
        cmp     x20, x9
        b.ne    8f
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// session_gc(): Laravel's lottery. SESSION_LOTTERY requests in 100 (default 2) sweep the
// directory and unlink every session file untouched for longer than the lifetime.
fn session_gc
        save    x19, x20
        save    x21, x22
        save    x23, x24
        lit     x0, x1, "SESSION_LOTTERY"
        mov     x2, #2
        bl      env_int
        mov     x19, x0
        la      x0, random_buf
        mov     x1, #2
        mov     x2, #0
        syscall SYS_getrandom
        cmp     x0, #2
        b.ne    9f
        la      x9, random_buf
        ldrh    w9, [x9]
        mov     w10, #100
        udiv    w11, w9, w10
        msub    w9, w11, w10, w9        // 0..99
        cmp     x9, x19
        b.hs    9f
        bl      now
        mov     x20, x0
        mov     x0, #AT_FDCWD
        la      x1, sessions_dir_z
        mov     x2, #(O_RDONLY | O_DIRECTORY)
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 9f
        mov     x21, x0
1:      mov     x0, x21                 // a page of entries
        la      x1, dents
        mov     x2, #DENTS_SIZE
        syscall SYS_getdents64
        cmp     x0, #1
        b.lt    8f
        la      x22, dents
        add     x23, x22, x0
2:      cmp     x22, x23
        b.hs    1b
        add     x24, x22, #19           // d_name
        mov     x0, x24
        mov     x1, #ID_LEN + 1
        bl      strnlen
        mov     x1, x0
        mov     x0, x24
        bl      is_session_id           // only files the driver itself named
        cbz     x0, 3f
        mov     x0, x21
        mov     x1, x24
        la      x2, sess_stat
        mov     x3, #0x100              // AT_SYMLINK_NOFOLLOW
        syscall SYS_newfstatat
        tbnz    x0, #63, 3f
        la      x9, sess_stat
        ldr     x9, [x9, #ST_mtime]
        sub     x9, x20, x9
        mov     x10, #LIFETIME
        cmp     x9, x10
        b.le    3f
        mov     x0, x21
        mov     x1, x24
        mov     x2, #0
        syscall SYS_unlinkat
3:      ldrh    w9, [x22, #16]          // d_reclen
        add     x22, x22, x9
        b       2b
8:      mov     x0, x21
        syscall SYS_close
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// session_start(): StartSession's work. Loads or creates the session and sets the cookie.
fn session_start
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "laravel_asm_session"
        bl      request_cookie
        cbz     x0, 1f
        mov     x19, x0
        bl      is_session_id
        cbz     x0, 1f
        mov     x0, x19
        bl      set_path
        bl      session_load
        cbnz    x0, 2f

1:      la      x0, cookie_buf          // a new session: fresh id, fresh token, no flash
        mov     x1, #ID_LEN / 2
        bl      random_hex
        la      x0, cookie_buf
        bl      set_path
        la      x0, session_data
        mov     x1, #0
        ldr     x2, =SESS_SIZE
        bl      memset
        la      x0, session_data
        mov     x1, #TOKEN_LEN / 2
        bl      random_hex
        la      x0, session_prev
        mov     x1, #0
        mov     x2, #NSLOTS * SLOT_SIZE
        bl      memset
        la      x9, session_fresh
        mov     x10, #1
        str     x10, [x9]
        bl      session_save
        b       4f

2:      la      x0, session_prev        // age the flash data
        la      x1, session_data
        add     x1, x1, #SESS_SLOTS
        mov     x2, #NSLOTS * SLOT_SIZE
        bl      memcpy
        mov     x19, #0                 // anything to clear?
        la      x20, session_data
        add     x20, x20, #SESS_SLOTS
        mov     x21, #NSLOTS
3:      ldr     w9, [x20, #SLOT_klen]
        cbz     w9, 31f
        ldr     w9, [x20, #SLOT_flags]
        tbnz    w9, #0, 31f             // SLOT_PUT: kept until pulled
        mov     x0, x20
        mov     x1, #0
        mov     x2, #SLOT_SIZE
        bl      memset
        mov     x19, #1
31:     add     x20, x20, #SLOT_SIZE
        subs    x21, x21, #1
        b.ne    3b
        cbz     x19, 4f
        bl      session_save

4:      la      x9, session_active
        mov     x10, #1
        str     x10, [x9]
        la      x19, cookie_buf         // laravel_asm_session=<id>; Max-Age=7200; ...
        mov     x0, x19
        lit     x1, x2, "laravel_asm_session="
        mov     x20, x2
        bl      memcpy
        add     x0, x19, x20
        la      x1, session_path
        add     x1, x1, #DIR_LEN
        mov     x2, #ID_LEN
        bl      memcpy
        add     x20, x20, #ID_LEN
        add     x0, x19, x20
        lit     x1, x2, "; Max-Age=7200; path=/; httponly; samesite=lax"
        add     x20, x20, x2
        bl      memcpy
        la      x9, response            // remember where the id lands, for regenerate()
        ldr     x21, [x9, #RES_hdr_len]
        lit     x0, x1, "Set-Cookie"
        mov     x2, x19
        mov     x3, x20
        bl      response_header
        la      x9, response
        ldr     x9, [x9, #RES_hdr_len]
        cmp     x9, x21
        b.eq    5f                      // the header did not fit
        add     x21, x21, #COOKIE_ID_AT
        la      x9, cookie_at
        str     x21, [x9]
5:      restore x21, x22
        restore x19, x20
        ret_fn

// session_migrate(x0 destroy): $session->migrate($destroy). The session moves to a new id; the
// data stays. With destroy, or when the old id was never sent to the browser, the old file is
// deleted. The Set-Cookie header already written is rewritten with the new id.
fn session_migrate
        save    x19, x20
        mov     x19, x0
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 9f
        la      x9, session_fresh
        ldr     x9, [x9]
        orr     x19, x19, x9
        cbz     x19, 1f
        mov     x0, #AT_FDCWD
        la      x1, session_path
        mov     x2, #0
        syscall SYS_unlinkat
1:      la      x0, cookie_buf
        mov     x1, #ID_LEN / 2
        bl      random_hex
        la      x0, cookie_buf
        bl      set_path
        la      x9, session_fresh
        mov     x10, #1
        str     x10, [x9]
        bl      session_save
        la      x9, cookie_at
        ldr     x9, [x9]
        tbnz    x9, #63, 9f
        la      x0, hdr_buf
        add     x0, x0, x9
        la      x1, session_path
        add     x1, x1, #DIR_LEN
        mov     x2, #ID_LEN
        bl      memcpy
9:      restore x19, x20
        ret_fn

// session_regenerate_token(): $session->regenerateToken()
fn session_regenerate_token
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 1f
        la      x0, session_data
        mov     x1, #TOKEN_LEN / 2
        bl      random_hex
        bl      session_save
1:      ret_fn

// session_regenerate(): $session->regenerate(). A new id and a new CSRF token, same data.
fn session_regenerate
        mov     x0, #0
        bl      session_migrate
        bl      session_regenerate_token
        ret_fn

// session_invalidate(): $session->invalidate(). Forgets everything, the login and the CSRF
// token included (a fresh token is drawn at once), and moves to a new id, deleting the old file.
fn session_invalidate
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 1f
        la      x0, session_data
        mov     x1, #0
        ldr     x2, =SESS_SIZE
        bl      memset
        la      x0, session_prev
        mov     x1, #0
        mov     x2, #NSLOTS * SLOT_SIZE
        bl      memset
        la      x0, session_data
        mov     x1, #TOKEN_LEN / 2
        bl      random_hex
        mov     x0, #1
        bl      session_migrate
1:      ret_fn

// slot_find(x0 slots, x1 key, x2 klen) -> x0 = the slot holding key, or 0
fn slot_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, #NSLOTS
1:      ldr     w1, [x19, #SLOT_klen]
        cbz     w1, 2f
        add     x0, x19, #SLOT_key
        mov     x2, x20
        mov     x3, x21
        bl      memeq
        cbnz    x0, 8f
2:      add     x19, x19, #SLOT_SIZE
        subs    x22, x22, #1
        b.ne    1b
        mov     x0, #0
        b       9f
8:      mov     x0, x19
9:      restore x21, x22
        restore x19, x20
        ret_fn

// session_set(x0 key, x1 klen, x2 value, x3 vlen, x4 flags): the slot with this key, else the
// first free one. A full session drops the value, like a full cache line.
fn session_set
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 9f
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x24, x4
        cmp     x20, #SLOT_KEY_MAX
        b.hi    9f
        cmp     x22, #SLOT_VAL_MAX
        mov     x9, #SLOT_VAL_MAX
        csel    x22, x22, x9, ls
        la      x0, session_data
        add     x0, x0, #SESS_SLOTS
        mov     x1, x19
        mov     x2, x20
        bl      slot_find
        mov     x23, x0
        cbnz    x23, 3f
        la      x23, session_data       // no slot has it yet: the first free one
        add     x23, x23, #SESS_SLOTS
        mov     x9, #NSLOTS
1:      ldr     w10, [x23, #SLOT_klen]
        cbz     w10, 3f
        add     x23, x23, #SLOT_SIZE
        subs    x9, x9, #1
        b.ne    1b
        b       9f
3:      str     w20, [x23, #SLOT_klen]
        str     w24, [x23, #SLOT_flags]
        str     x22, [x23, #SLOT_vlen]
        add     x0, x23, #SLOT_key
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        add     x0, x23, #SLOT_val
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        bl      session_save
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// session_flash(x0 key, x1 klen, x2 value, x3 vlen): session()->flash('key', 'value')
fn session_flash
        mov     x4, #0
        bl      session_set
        ret_fn

// session_put(x0 key, x1 klen, x2 value, x3 vlen): session()->put('key', 'value'), kept until
// session_pull takes it
fn session_put
        mov     x4, #SLOT_PUT
        bl      session_set
        ret_fn

// session_pull(x0 key, x1 klen) -> x0 value (0 if absent), x1 length: session()->pull('key').
// The value is copied into the arena and the key forgotten.
fn session_pull
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 8f
        la      x0, session_data
        add     x0, x0, #SESS_SLOTS
        mov     x1, x19
        mov     x2, x20
        bl      slot_find
        cbz     x0, 8f
        mov     x21, x0
        add     x0, x21, #SLOT_val
        ldr     x1, [x21, #SLOT_vlen]
        bl      arena_dup
        mov     x22, x1
        mov     x19, x0                 // the value now
        mov     x0, x21
        mov     x1, #0
        mov     x2, #SLOT_SIZE
        bl      memset
        bl      session_save
        mov     x0, x19
        mov     x1, x22
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// session_flash_get(x0 key, x1 klen) -> x0 value (0 if absent), x1 length: session('key')
fn session_flash_get
        save    x19, x20
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 8f
        mov     x2, x1
        mov     x1, x0
        la      x0, session_prev
        bl      slot_find
        cbz     x0, 8f
        mov     x9, x0
        add     x0, x9, #SLOT_val
        ldr     x1, [x9, #SLOT_vlen]
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// session_old(x0 key, x1 klen) -> x0, x1 = old('key'), from the flashed form body
fn session_old
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        lit     x0, x1, "_old"
        bl      session_flash_get
        cbz     x0, 9f
        mov     x2, x19
        mov     x3, x20
        bl      form_find
        cbz     x0, 9f
        mov     x21, x0
        mov     x22, x1
        mov     x0, x22
        bl      arena_alloc
        mov     x19, x0
        mov     x1, x21
        mov     x2, x22
        bl      url_decode
        mov     x1, x0
        mov     x0, x19
9:      restore x21, x22
        restore x19, x20
        ret_fn

// session_validation_redirect() -> x0 = 1 if handled. A failed validation on a web route
// redirects back with the error and the old input, as ValidationException does. Password
// inputs are not flashed ($dontFlash).
fn session_validation_redirect
        save    x19, x20
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 8f
        la      x9, abort_message
        ldp     x2, x3, [x9]
        lit     x0, x1, "error"
        bl      session_flash
        la      x9, abort_field
        ldp     x2, x3, [x9]
        lit     x0, x1, "error_field"
        bl      session_flash
        bl      request_is_json
        cbnz    x0, 1f
        la      x9, request
        ldr     x0, [x9, #REQ_body]
        ldr     x1, [x9, #REQ_body_len]
        bl      form_without_passwords
        mov     x2, x0
        mov     x3, x1
        lit     x0, x1, "_old"
        bl      session_flash
1:      lit     x0, x1, "Referer"       // back()
        bl      request_header
        cbnz    x0, 2f
        lit     x0, x1, "/"
2:      bl      response_redirect
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Middleware
// ---------------------------------------------------------------------------------------------

middleware StartSession
        bl      session_start
        next
        bl      session_gc
        ret_fn

// VerifyCsrfToken: every state-changing request must echo the session's _token, as a form
// field or an X-CSRF-TOKEN header. Compared in constant time; a mismatch is udf #419.
middleware VerifyCsrfToken
        save    x19, x20
        lit     x0, x1, "GET"
        bl      request_method_is
        cbnz    x0, 8f
        lit     x0, x1, "HEAD"
        bl      request_method_is
        cbnz    x0, 8f
        lit     x0, x1, "OPTIONS"
        bl      request_method_is
        cbnz    x0, 8f
        input   "_token"
        cbnz    x0, 1f
        lit     x0, x1, "X-CSRF-TOKEN"
        bl      request_header
        cbz     x0, 7f
1:      cmp     x1, #TOKEN_LEN
        b.ne    7f
        la      x9, session_active
        ldr     x9, [x9]
        cbz     x9, 7f
        la      x2, session_data
        mov     w3, #0                  // OR of every XOR: no early exit
        mov     x4, #TOKEN_LEN
2:      ldrb    w5, [x0], #1
        ldrb    w6, [x2], #1
        eor     w5, w5, w6
        orr     w3, w3, w5
        subs    x4, x4, #1
        b.ne    2b
        cbz     w3, 8f
7:      abort   419
8:      next
        restore x19, x20
        ret_fn

        .section .rodata
sessions_dir:
        .ascii  "storage/framework/sessions/"
sessions_dir_z:
        .asciz  "storage/framework/sessions"
