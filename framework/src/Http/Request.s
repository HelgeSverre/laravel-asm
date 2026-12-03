// framework/src/Http/Request.s
//
// Illuminate\Http\Request. Parsed in place: every field points into the read buffer.

        .include "framework/include/laravel.inc"

        .bss
        .balign 16
        .global request
request:        .skip REQ_SIZE

        .text

// request_parse(x0 buf, x1 head_len) -> x0 = 0, or the status code to answer with (400, 501).
// head_len includes the blank line. Fills `request`; REQ_body_len holds Content-Length.
fn request_parse
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0                 // cursor
        add     x20, x0, x1             // end of head
        la      x21, request
        str     xzr, [x21, #REQ_nheaders]
        str     xzr, [x21, #REQ_nparams]
        str     xzr, [x21, #REQ_body_len]
        str     xzr, [x21, #REQ_query_len]
        str     xzr, [x21, #REQ_head]
        mov     x25, #-1                // Connection header: -1 none, 0 close, 1 keep-alive

        // METHOD SP
        mov     x0, x19
        sub     x1, x20, x19
        mov     w2, #' '
        bl      memchr
        cmp     x0, #1
        b.lt    .Lbad
        str     x19, [x21, #REQ_method]
        str     x0, [x21, #REQ_method_len]
        cmp     x0, #4
        b.ne    1f
        ldr     w9, [x19]
        ldr     w10, =0x44414548        // "HEAD"
        cmp     w9, w10
        b.ne    1f
        mov     x9, #1
        str     x9, [x21, #REQ_head]
1:      add     x19, x19, x0
        add     x19, x19, #1

        // request-target SP
        mov     x0, x19
        sub     x1, x20, x19
        mov     w2, #' '
        bl      memchr
        cmp     x0, #1
        b.lt    .Lbad
        mov     x22, x0                 // target length
        str     x19, [x21, #REQ_path]
        str     x22, [x21, #REQ_path_len]
        mov     x0, x19                 // split off ?query
        mov     x1, x22
        mov     w2, #'?'
        bl      memchr
        tbnz    x0, #63, 2f
        str     x0, [x21, #REQ_path_len]
        add     x9, x19, x0
        add     x9, x9, #1
        str     x9, [x21, #REQ_query]
        sub     x10, x22, x0
        sub     x10, x10, #1
        str     x10, [x21, #REQ_query_len]
2:      add     x19, x19, x22
        add     x19, x19, #1

        // HTTP-version CRLF
        mov     x0, x19
        sub     x1, x20, x19
        mov     w2, #'\r'
        bl      memchr
        cmp     x0, #8
        b.ne    .Lbad
        ldrb    w9, [x19, #7]           // HTTP/1.x
        cmp     w9, #'1'
        cset    x9, eq
        str     x9, [x21, #REQ_version]
        add     x19, x19, #10

        // header-field CRLF ... CRLF
.Lheader:
        sub     x9, x20, x19
        cmp     x9, #2
        b.lo    .Ldone
        ldrb    w9, [x19]
        cmp     w9, #'\r'
        b.eq    .Ldone
        mov     x0, x19
        sub     x1, x20, x19
        mov     w2, #'\r'
        bl      memchr
        tbnz    x0, #63, .Lbad
        add     x23, x19, x0            // end of line
        mov     x0, x19
        sub     x1, x23, x19
        mov     w2, #':'
        bl      memchr
        cmp     x0, #1
        b.lt    .Lbad
        mov     x24, x0                 // name length
        add     x26, x19, x0
        add     x26, x26, #1            // value start
3:      cmp     x26, x23                // trim leading whitespace
        b.hs    4f
        ldrb    w9, [x26]
        cmp     w9, #' '
        b.eq    31f
        cmp     w9, #'\t'
        b.ne    4f
31:     add     x26, x26, #1
        b       3b
4:      mov     x10, x23                // trim trailing whitespace
5:      cmp     x10, x26
        b.ls    6f
        ldrb    w9, [x10, #-1]
        cmp     w9, #' '
        b.ne    6f
        sub     x10, x10, #1
        b       5b
6:      sub     x22, x10, x26           // value length
        ldr     x9, [x21, #REQ_nheaders]
        cmp     x9, #REQ_MAX_HEADERS
        b.hs    7f
        add     x10, x21, #REQ_headers
        add     x10, x10, x9, lsl #5
        stp     x19, x24, [x10]
        stp     x26, x22, [x10, #16]
        add     x9, x9, #1
        str     x9, [x21, #REQ_nheaders]
7:      // Content-Length
        mov     x0, x19
        mov     x1, x24
        lit     x2, x3, "content-length"
        bl      memieq
        cbz     x0, 8f
        mov     x0, x26
        mov     x1, x22
        bl      dec_to_u64
        cbz     x1, .Lbad
        str     x0, [x21, #REQ_body_len]
        b       .Lnext
8:      // Connection
        mov     x0, x19
        mov     x1, x24
        lit     x2, x3, "connection"
        bl      memieq
        cbz     x0, 9f
        mov     x0, x26
        mov     x1, x22
        lit     x2, x3, "close"
        bl      memieq
        mov     x25, #0
        cbnz    x0, .Lnext
        mov     x25, #1
        b       .Lnext
9:      // Transfer-Encoding: we do not do chunked
        mov     x0, x19
        mov     x1, x24
        lit     x2, x3, "transfer-encoding"
        bl      memieq
        cbz     x0, .Lnext
        mov     x0, #501
        b       .Lout
.Lnext:
        add     x19, x23, #2
        b       .Lheader

.Ldone:
        ldr     x9, [x21, #REQ_version] // keep-alive: HTTP/1.1 unless "close", 1.0 only if asked
        cmp     x25, #-1
        csel    x9, x9, x25, eq
        str     x9, [x21, #REQ_keepalive]
        mov     x0, #0
        b       .Lout
.Lbad:
        mov     x0, #400
.Lout:
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// request_header(x0 name, x1 len) -> x0 value (0 if absent), x1 length. Case-insensitive.
fn request_header
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, request
        ldr     x22, [x21, #REQ_nheaders]
        add     x21, x21, #REQ_headers
1:      cbz     x22, 3f
        ldp     x0, x1, [x21]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbnz    x0, 2f
        add     x21, x21, #32
        sub     x22, x22, #1
        b       1b
2:      ldp     x0, x1, [x21, #16]
        b       4f
3:      mov     x0, #0
        mov     x1, #0
4:      restore x21, x22
        restore x19, x20
        ret_fn

// request_header_contains(x0 name, x1 len, x2 needle, x3 nlen) -> x0 = 1 if the header contains it
fn request_header_contains
        save    x19, x20
        mov     x19, x2
        mov     x20, x3
        bl      request_header
        cbz     x0, 1f
        mov     x2, x19
        mov     x3, x20
        bl      memfind
        cmn     x0, #1
        cset    x0, ne
1:      restore x19, x20
        ret_fn

// request_cookie(x0 name, x1 len) -> x0 value (0 if absent), x1 length
fn request_cookie
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        lit     x0, x1, "cookie"
        bl      request_header
        cbz     x0, 9f
        mov     x21, x0                 // cursor
        add     x22, x0, x1             // end
1:      cmp     x21, x22                // skip separators
        b.hs    9f
        ldrb    w9, [x21]
        cmp     w9, #' '
        b.eq    2f
        cmp     w9, #';'
        b.ne    3f
2:      add     x21, x21, #1
        b       1b
3:      mov     x0, x21                 // find '='
        sub     x1, x22, x21
        mov     w2, #'='
        bl      memchr
        tbnz    x0, #63, 9f
        mov     x23, x0
        add     x24, x21, x0
        add     x24, x24, #1            // value start
        mov     x0, x24                 // value end: ';' or end
        sub     x1, x22, x24
        mov     w2, #';'
        bl      memchr
        sub     x9, x22, x24
        tbz     x0, #63, 4f
        mov     x0, x9
4:      mov     x25, x0
        mov     x0, x21
        mov     x1, x23
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 5f
        add     x21, x24, x25
        b       1b
5:      mov     x0, x24
        mov     x1, x25
        b       10f
9:      mov     x0, #0
        mov     x1, #0
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// form_find(x0 data, x1 len, x2 key, x3 klen) -> x0 raw value (0 if absent), x1 length.
// For a=1&b=2 strings: query strings and urlencoded bodies.
fn form_find
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        add     x20, x0, x1
        mov     x21, x2
        mov     x22, x3
1:      cmp     x19, x20
        b.hs    9f
        mov     x0, x19                 // pair end
        sub     x1, x20, x19
        mov     w2, #'&'
        bl      memchr
        sub     x9, x20, x19
        tbz     x0, #63, 2f
        mov     x0, x9
2:      mov     x23, x0                 // pair length
        mov     x0, x19
        mov     x1, x23
        mov     w2, #'='
        bl      memchr
        tbnz    x0, #63, 3f
        mov     x24, x0                 // key length
        mov     x0, x19
        mov     x1, x24
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbz     x0, 3f
        add     x0, x19, x24
        add     x0, x0, #1
        sub     x1, x23, x24
        sub     x1, x1, #1
        b       10f
3:      add     x19, x19, x23
        add     x19, x19, #1
        b       1b
9:      mov     x0, #0
        mov     x1, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// json_find(x0 body, x1 len, x2 key, x3 klen) -> x0 value (0 if absent), x1 length.
// Flat objects only: finds "key" then the string or bare value after the colon.
// String values are unescaped into the arena (\" \\ \/ \n \t; \u is passed through).
fn json_find
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        add     x20, x0, x1
        mov     x21, x2
        mov     x22, x3
1:      mov     x0, x19                 // next quote
        sub     x1, x20, x19
        mov     w2, #'"'
        bl      memchr
        tbnz    x0, #63, 9f
        add     x19, x19, x0
        add     x19, x19, #1            // key start
        mov     x0, x19
        sub     x1, x20, x19
        mov     w2, #'"'
        bl      memchr
        tbnz    x0, #63, 9f
        mov     x23, x0                 // key length
        add     x24, x19, x0
        add     x24, x24, #1            // after the closing quote
        mov     x0, x19
        mov     x1, x23
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        mov     x19, x24
        cbz     x0, 1b
14:     cmp     x19, x20                // a key is followed by a colon
        b.hs    9f
        ldrb    w9, [x19]
        cmp     w9, #' '
        b.ne    15f
        add     x19, x19, #1
        b       14b
15:     cmp     w9, #':'
        b.ne    1b
        add     x19, x19, #1
2:      cmp     x19, x20                // skip to the value
        b.hs    9f
        ldrb    w9, [x19]
        cmp     w9, #' '
        b.ne    4f
        add     x19, x19, #1
        b       2b
4:      cmp     w9, #'"'
        b.eq    5f
        mov     x23, x19                // bare value: up to , } or space
6:      cmp     x19, x20
        b.hs    7f
        ldrb    w9, [x19]
        cmp     w9, #','
        b.eq    7f
        cmp     w9, #'}'
        b.eq    7f
        cmp     w9, #' '
        b.eq    7f
        add     x19, x19, #1
        b       6b
7:      mov     x0, x23
        sub     x1, x19, x23
        b       10f
5:      add     x19, x19, #1            // string value: unescape into the arena
        sub     x0, x20, x19
        bl      arena_alloc
        mov     x23, x0
        mov     x24, x0
8:      cmp     x19, x20
        b.hs    9f
        ldrb    w9, [x19], #1
        cmp     w9, #'"'
        b.eq    11f
        cmp     w9, #'\\'
        b.ne    12f
        ldrb    w9, [x19], #1
        cmp     w9, #'n'
        b.ne    13f
        mov     w9, #'\n'
13:     cmp     w9, #'t'
        b.ne    12f
        mov     w9, #'\t'
12:     strb    w9, [x24], #1
        b       8b
11:     mov     x0, x23
        sub     x1, x24, x23
        b       10f
9:      mov     x0, #0
        mov     x1, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// request_is_json() -> x0 = 1 when the body is JSON
fn request_is_json
        lit     x0, x1, "content-type"
        lit     x2, x3, "json"
        bl      request_header_contains
        ret_fn

// request_input(x0 key, x1 klen) -> x0 value (0 if absent), x1 length, URL-decoded.
// $request->input(): the body first (urlencoded or JSON), then the query string.
fn request_input
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, request
        ldr     x1, [x21, #REQ_body_len]
        cbz     x1, 2f
        bl      request_is_json
        cbz     x0, 1f
        ldr     x0, [x21, #REQ_body]
        ldr     x1, [x21, #REQ_body_len]
        mov     x2, x19
        mov     x3, x20
        bl      json_find
        cbnz    x0, 9f
        b       2f
1:      ldr     x0, [x21, #REQ_body]
        ldr     x1, [x21, #REQ_body_len]
        mov     x2, x19
        mov     x3, x20
        bl      form_find
        cbnz    x0, 3f
2:      ldr     x0, [x21, #REQ_query]
        ldr     x1, [x21, #REQ_query_len]
        cbz     x1, 8f
        mov     x2, x19
        mov     x3, x20
        bl      form_find
        cbz     x0, 8f
3:      mov     x21, x0                 // decode into the arena
        mov     x22, x1
        mov     x0, x1
        add     x0, x0, #1
        bl      arena_alloc
        mov     x19, x0
        mov     x1, x21
        mov     x2, x22
        bl      url_decode
        mov     x1, x0
        mov     x0, x19
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// request_method_is(x0 method, x1 len) -> x0 = 1 if the (overridden) method matches
fn request_method_is
        mov     x2, x0
        mov     x3, x1
        la      x9, request
        ldr     x0, [x9, #REQ_method]
        ldr     x1, [x9, #REQ_method_len]
        bl      memeq
        ret_fn

// request_expects_json() -> x0 = 1 for /api/* or Accept: application/json
fn request_expects_json
        la      x9, request
        ldr     x0, [x9, #REQ_path]
        ldr     x1, [x9, #REQ_path_len]
        cmp     x1, #4
        b.lo    1f
        ldr     w10, [x0]
        ldr     w11, =0x6970612f        // "/api"
        cmp     w10, w11
        b.ne    1f
        cmp     x1, #4
        b.eq    2f
        ldrb    w10, [x0, #4]
        cmp     w10, #'/'
        b.eq    2f
1:      lit     x0, x1, "accept"
        lit     x2, x3, "json"
        bl      request_header_contains
        ret_fn
2:      mov     x0, #1
        ret_fn
