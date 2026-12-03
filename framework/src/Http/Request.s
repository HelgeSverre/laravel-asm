// framework/src/Http/Request.s
//
// Illuminate\Http\Request. Parsed in place: every field points into the read buffer.

        .include "framework/include/laravel.inc"

        .bss
        .balign 16
        .global request
request:        .skip REQ_SIZE

        .text

// head_is_clean(x0 p, x1 end) -> x0 = 1 if every line ends in CRLF, there are no bare CRs or
// LFs, no control characters but HTAB, and no folded (obs-fold) header lines.
leaf head_is_clean
1:      cmp     x0, x1
        b.hs    9f
        ldrb    w9, [x0], #1
        cmp     w9, #'\r'
        b.eq    2f
        cmp     w9, #'\t'
        b.eq    1b
        cmp     w9, #0x20
        b.lo    8f                      // a bare LF, NUL or other control character
        cmp     w9, #0x7f
        b.eq    8f
        b       1b
2:      cmp     x0, x1                  // CR must be followed by LF
        b.hs    8f
        ldrb    w9, [x0], #1
        cmp     w9, #'\n'
        b.ne    8f
        cmp     x0, x1                  // and the next line must not start with whitespace
        b.hs    9f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.eq    8f
        cmp     w9, #'\t'
        b.eq    8f
        b       1b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// contains_ci(x0 p, x1 n, x2 needle, x3 nlen) -> x0 = 1 if p contains needle, ignoring case
fn contains_ci
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
1:      cmp     x20, x22
        b.lo    8f
        mov     x0, x19
        mov     x1, x22
        mov     x2, x21
        mov     x3, x22
        bl      memieq
        cbnz    x0, 9f
        add     x19, x19, #1
        sub     x20, x20, #1
        b       1b
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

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
        mov     x9, #-1                 // no Content-Length yet
        str     x9, [x21, #REQ_body_len]
        mov     x25, #-1                // Connection header: -1 none, 0 close, 1 keep-alive
        mov     x0, x19
        mov     x1, x20
        bl      head_is_clean
        cbz     x0, .Lbad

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
        mov     x0, x19                 // HTTP/1.0 or HTTP/1.1, nothing else
        mov     x1, #7
        lit     x2, x3, "HTTP/1."
        bl      memeq
        cbz     x0, .Lbad
        ldrb    w9, [x19, #7]
        sub     w10, w9, #'0'
        cmp     w10, #1
        b.hi    .Lbad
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
        mov     x9, #0                  // no whitespace in a field name (RFC 9112 5.1)
32:     cmp     x9, x24
        b.hs    33f
        ldrb    w10, [x19, x9]
        cmp     w10, #' '
        b.eq    .Lbad
        cmp     w10, #'\t'
        b.eq    .Lbad
        add     x9, x9, #1
        b       32b
33:     add     x26, x19, x0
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
        b.lo    34f
        mov     x0, #431                // Request Header Fields Too Large
        b       .Lout
34:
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
        ldr     x9, [x21, #REQ_body_len] // a second Content-Length is a smuggling attempt
        cmn     x9, #1
        b.ne    .Lbad
        str     x0, [x21, #REQ_body_len]
        b       .Lnext
8:      // Connection
        mov     x0, x19
        mov     x1, x24
        lit     x2, x3, "connection"
        bl      memieq
        cbz     x0, 9f
        mov     x0, x26                 // "keep-alive, close" closes
        mov     x1, x22
        lit     x2, x3, "close"
        bl      contains_ci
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
        mov     x22, #0                 // Host: HTTP/1.1 needs exactly one, 1.0 at most one
        ldr     x23, [x21, #REQ_nheaders] // (RFC 9112 3.2)
        add     x24, x21, #REQ_headers
41:     cbz     x23, 42f
        ldp     x0, x1, [x24]
        lit     x2, x3, "host"
        bl      memieq
        add     x22, x22, x0
        add     x24, x24, #32
        sub     x23, x23, #1
        b       41b
42:     cmp     x22, #1
        b.hi    .Lbad
        ldr     x9, [x21, #REQ_version]
        cbz     x9, 43f
        cbz     x22, .Lbad
43:     ldr     x9, [x21, #REQ_body_len] // no Content-Length: no body
        cmn     x9, #1
        csel    x9, xzr, x9, eq
        str     x9, [x21, #REQ_body_len]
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

// js_ws(x0 p, x1 end) -> x0 = the first byte that is not JSON whitespace
leaf js_ws
1:      cmp     x0, x1
        b.hs    2f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.eq    3f
        cmp     w9, #'\t'
        b.eq    3f
        cmp     w9, #'\n'
        b.eq    3f
        cmp     w9, #'\r'
        b.ne    2f
3:      add     x0, x0, #1
        b       1b
2:      ret

// js_string_end(x0 p, after the opening quote, x1 end) -> x0 = the closing quote, or 0
leaf js_string_end
1:      cmp     x0, x1
        b.hs    8f
        ldrb    w9, [x0]
        cmp     w9, #'"'
        b.eq    9f
        cmp     w9, #'\\'
        b.ne    2f
        add     x0, x0, #1              // skip the escaped character
2:      add     x0, x0, #1
        b       1b
8:      mov     x0, #0
9:      ret

// js_skip_value(x0 p, x1 end) -> x0 = just past the value (a string, object, array or bare
// literal), or 0 if the input ends first
fn js_skip_value
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // nesting depth
1:      cmp     x19, x20
        b.hs    8f
        ldrb    w9, [x19]
        cmp     w9, #'"'
        b.ne    2f
        add     x0, x19, #1
        mov     x1, x20
        bl      js_string_end
        cbz     x0, 8f
        add     x19, x0, #1
        cbz     x21, 9f                 // a top-level string is the whole value
        b       1b
2:      cmp     w9, #'{'
        b.eq    3f
        cmp     w9, #'['
        b.ne    4f
3:      add     x21, x21, #1
        add     x19, x19, #1
        b       1b
4:      cmp     w9, #'}'
        b.eq    5f
        cmp     w9, #']'
        b.ne    6f
5:      cbz     x21, 9f                 // ends a bare literal; not ours to consume
        sub     x21, x21, #1
        add     x19, x19, #1
        cbz     x21, 9f
        b       1b
6:      cbnz    x21, 7f
        cmp     w9, #','                // a bare literal ends at , or whitespace
        b.eq    9f
        cmp     w9, #' '
        b.eq    9f
        cmp     w9, #'\t'
        b.eq    9f
        cmp     w9, #'\n'
        b.eq    9f
        cmp     w9, #'\r'
        b.eq    9f
7:      add     x19, x19, #1
        b       1b
8:      mov     x0, #0
        b       10f
9:      mov     x0, x19
10:     restore x21, x22
        restore x19, x20
        ret_fn

// js_hex4(x0 p) -> x0 = the value of four hex digits, or -1
leaf js_hex4
        mov     x10, #0
        mov     x11, #4
1:      ldrb    w9, [x0], #1
        sub     w12, w9, #'0'
        cmp     w12, #9
        b.ls    2f
        orr     w9, w9, #0x20
        sub     w12, w9, #'a'
        cmp     w12, #5
        b.hi    8f
        add     w12, w12, #10
2:      lsl     x10, x10, #4
        orr     x10, x10, x12
        subs    x11, x11, #1
        b.ne    1b
        mov     x0, x10
        ret
8:      mov     x0, #-1
        ret

// js_unescape(x0 p, x1 end) -> x0, x1 = the string's contents, unescaped into the arena.
// \uXXXX becomes UTF-8, so \u0000 is a real NUL byte (and validation turns it away).
fn js_unescape
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        sub     x0, x20, x19
        add     x0, x0, #4
        bl      arena_alloc
        mov     x21, x0
        mov     x22, x0
1:      cmp     x19, x20
        b.hs    9f
        ldrb    w9, [x19], #1
        cmp     w9, #'\\'
        b.ne    7f
        cmp     x19, x20
        b.hs    9f
        ldrb    w9, [x19], #1
        mov     w10, #'\n'
        cmp     w9, #'n'
        csel    w9, w10, w9, eq
        mov     w10, #'\t'
        cmp     w9, #'t'
        csel    w9, w10, w9, eq
        mov     w10, #'\r'
        cmp     w9, #'r'
        csel    w9, w10, w9, eq
        mov     w10, #8
        cmp     w9, #'b'
        csel    w9, w10, w9, eq
        mov     w10, #12
        cmp     w9, #'f'
        csel    w9, w10, w9, eq
        cmp     w9, #'u'
        b.ne    7f
        sub     x10, x20, x19
        cmp     x10, #4
        b.lo    9f
        mov     x0, x19
        bl      js_hex4
        tbnz    x0, #63, 9f
        add     x19, x19, #4
        cmp     x0, #0x80
        b.hs    2f
        strb    w0, [x22], #1
        b       1b
2:      cmp     x0, #0x800
        b.hs    3f
        lsr     w9, w0, #6
        orr     w9, w9, #0xc0
        strb    w9, [x22], #1
        and     w9, w0, #0x3f
        orr     w9, w9, #0x80
        strb    w9, [x22], #1
        b       1b
3:      lsr     w9, w0, #12
        orr     w9, w9, #0xe0
        strb    w9, [x22], #1
        lsr     w9, w0, #6
        and     w9, w9, #0x3f
        orr     w9, w9, #0x80
        strb    w9, [x22], #1
        and     w9, w0, #0x3f
        orr     w9, w9, #0x80
        strb    w9, [x22], #1
        b       1b
7:      strb    w9, [x22], #1
        b       1b
9:      mov     x0, x21
        sub     x1, x22, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// json_find(x0 body, x1 len, x2 key, x3 klen) -> x0 value (0 if absent), x1 length.
// The top-level object only, as $request->input() sees it: nested keys don't count, the last
// duplicate wins (as json_decode does), and null, objects and arrays are not string input.
fn json_find
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        add     x20, x0, x1
        mov     x21, x2
        mov     x22, x3
        mov     x25, #0                 // the match: 0 none, 1 string, 2 bare literal
        mov     x0, x19
        mov     x1, x20
        bl      js_ws
        mov     x19, x0
        cmp     x19, x20
        b.hs    .Ljnone
        ldrb    w9, [x19]
        cmp     w9, #'{'
        b.ne    .Ljnone
        add     x19, x19, #1
.Ljmember:
        mov     x0, x19
        mov     x1, x20
        bl      js_ws
        mov     x19, x0
        cmp     x19, x20
        b.hs    .Ljnone
        ldrb    w9, [x19]
        cmp     w9, #'}'
        b.eq    .Ljend
        cmp     w9, #'"'
        b.ne    .Ljnone
        add     x26, x19, #1            // the key
        mov     x0, x26
        mov     x1, x20
        bl      js_string_end
        cbz     x0, .Ljnone
        mov     x19, x0
        mov     x0, x26
        sub     x1, x19, x26
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        mov     x26, x0                 // 1 if it is ours
        add     x0, x19, #1
        mov     x1, x20
        bl      js_ws
        mov     x19, x0
        cmp     x19, x20
        b.hs    .Ljnone
        ldrb    w9, [x19]
        cmp     w9, #':'
        b.ne    .Ljnone
        add     x0, x19, #1
        mov     x1, x20
        bl      js_ws
        mov     x19, x0
        mov     x1, x20
        bl      js_skip_value
        cbz     x0, .Ljnone
        cmp     x0, x19
        b.ls    .Ljnone                 // no value at all
        cbz     x26, 1f
        mov     x23, x19
        mov     x24, x0
        mov     x25, #2
        ldrb    w9, [x19]
        cmp     w9, #'"'
        b.ne    1f
        mov     x25, #1
1:      mov     x1, x20
        bl      js_ws
        mov     x19, x0
        cmp     x19, x20
        b.hs    .Ljnone
        ldrb    w9, [x19]
        cmp     w9, #','
        b.ne    2f
        add     x19, x19, #1
        b       .Ljmember
2:      cmp     w9, #'}'
        b.ne    .Ljnone
.Ljend:
        cmp     x25, #1
        b.eq    .Ljstring
        cmp     x25, #2
        b.ne    .Ljnone
        ldrb    w9, [x23]
        cmp     w9, #'{'
        b.eq    .Ljnone
        cmp     w9, #'['
        b.eq    .Ljnone
        mov     x0, x23
        sub     x1, x24, x23
        lit     x2, x3, "null"
        bl      memeq
        cbnz    x0, .Ljnone
        mov     x0, x23
        sub     x1, x24, x23
        b       .Ljout
.Ljstring:
        add     x0, x23, #1
        sub     x1, x24, #1
        bl      js_unescape
        b       .Ljout
.Ljnone:
        mov     x0, #0
        mov     x1, #0
.Ljout:
        restore x25, x26
        restore x23, x24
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

// input_is_password(x0 key, x1 len) -> x0 = 1 for password, password_confirmation and
// current_password. TrimStrings leaves these as typed, and they are never flashed back as old
// input (the exception handler's $dontFlash).
fn input_is_password
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "password"
        bl      memeq
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "password_confirmation"
        bl      memeq
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "current_password"
        bl      memeq
9:      restore x19, x20
        ret_fn

// form_without_passwords(x0 data, x1 len) -> x0, x1 = the urlencoded data, copied into the arena
// without its password inputs: $request->except($dontFlash)
fn form_without_passwords
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0                 // cursor
        add     x20, x0, x1             // end
        mov     x0, x1
        bl      arena_alloc
        mov     x21, x0                 // the copy
        mov     x22, x0                 // where the next pair goes
1:      cmp     x19, x20
        b.hs    9f
        mov     x0, x19                 // the pair ends at '&' or the end
        sub     x1, x20, x19
        mov     w2, #'&'
        bl      memchr
        sub     x9, x20, x19
        tbz     x0, #63, 2f
        mov     x0, x9
2:      mov     x23, x0
        mov     x0, x19                 // its key ends at '='
        mov     x1, x23
        mov     w2, #'='
        bl      memchr
        tbz     x0, #63, 3f
        mov     x0, x23
3:      mov     x1, x0
        mov     x0, x19
        bl      input_is_password
        cbnz    x0, 5f
        cmp     x22, x21
        b.eq    4f
        mov     w9, #'&'
        strb    w9, [x22], #1
4:      mov     x0, x22
        mov     x1, x19
        mov     x2, x23
        bl      memcpy
        add     x22, x22, x23
5:      add     x19, x19, x23
        add     x19, x19, #1
        b       1b
9:      mov     x0, x21
        sub     x1, x22, x21
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

        .bss
        .balign 8
peer_addr:      .skip 32                // struct sockaddr_in6 is 28 bytes
peer_len:       .skip 8
        .text

// request_ip() -> x0, x1 = $request->ip(), as text in the arena (x1 = 0 if the socket has no
// peer). An IPv4 client of the dual-stack socket arrives as ::ffff:a.b.c.d and reads a.b.c.d;
// other IPv6 addresses are written as eight groups, without :: shortening.
fn request_ip
        save    x19, x20
        save    x21, x22
        la      x9, request
        ldr     x0, [x9, #REQ_fd]
        la      x1, peer_addr
        la      x2, peer_len
        mov     w9, #32
        str     w9, [x2]
        syscall SYS_getpeername
        mov     x19, #0
        mov     x20, #0
        tbnz    x0, #63, 9f
        mov     x0, #48
        bl      arena_alloc
        mov     x19, x0                 // the text
        mov     x20, x0                 // its cursor
        la      x21, peer_addr
        ldrh    w9, [x21]               // sa_family
        cmp     w9, #AF_INET
        b.ne    1f
        add     x22, x21, #4            // sin_addr
        b       3f
1:      cmp     w9, #AF_INET6
        b.ne    8f
        ldr     x9, [x21, #8]           // ::ffff:a.b.c.d? Ten zero bytes, then ff ff
        ldrh    w10, [x21, #16]
        orr     x9, x9, x10
        cbnz    x9, 5f
        ldrh    w10, [x21, #18]
        mov     w11, #0xffff
        cmp     w10, w11
        b.ne    5f
        add     x22, x21, #20
3:      mov     x21, #0                 // a.b.c.d
4:      ldrb    w0, [x22, x21]
        mov     x1, x20
        bl      u64_to_dec
        add     x20, x20, x0
        add     x21, x21, #1
        cmp     x21, #4
        b.hs    8f
        mov     w9, #'.'
        strb    w9, [x20], #1
        b       4b
5:      add     x22, x21, #8            // sin6_addr: eight big-endian groups
        mov     x21, #0
6:      ldrh    w10, [x22, x21, lsl #1]
        rev16   w10, w10
        mov     w11, #12                // hex, without leading zeros
        mov     w12, #0                 // a digit written yet?
7:      lsr     w13, w10, w11
        and     w13, w13, #15
        orr     w12, w12, w13
        cmp     w11, #0
        ccmp    w12, #0, #0, ne         // a leading zero, unless it is the last digit
        b.eq    71f
        add     w14, w13, #'0'
        add     w15, w13, #('a' - 10)
        cmp     w13, #10
        csel    w13, w14, w15, lo
        strb    w13, [x20], #1
71:     subs    w11, w11, #4
        b.pl    7b
        add     x21, x21, #1
        cmp     x21, #8
        b.hs    8f
        mov     w13, #':'
        strb    w13, [x20], #1
        b       6b
8:      sub     x20, x20, x19
9:      mov     x0, x19
        mov     x1, x20
        restore x21, x22
        restore x19, x20
        ret_fn
