// framework/src/Http/Response.s
//
// Illuminate\Http\Response. The body is the output buffer (out_buf); headers collect in hdr_buf.

        .include "framework/include/laravel.inc"

        .set HDR_CAP, 8192

        .bss
        .balign 16
        .global response
response:       .skip 64
        .global hdr_buf
hdr_buf:        .skip HDR_CAP                   // the session rewrites its cookie here on regenerate()
head_buf:       .skip HDR_CAP + 512
iov:            .skip 32
send_sent:      .skip 8                 // bytes the last short write got out

        .text

fn response_reset
        la      x9, response
        mov     x10, #200
        str     x10, [x9, #RES_status]
        str     xzr, [x9, #RES_hdr_len]
        bl      response_html
        bl      out_reset
        ret_fn

fn response_status
        la      x9, response
        str     x0, [x9, #RES_status]
        ret_fn

fn response_html
        lit     x0, x1, "text/html; charset=utf-8"
        bl      response_content_type
        ret_fn

fn response_json
        lit     x0, x1, "application/json"
        bl      response_content_type
        ret_fn

fn response_text
        lit     x0, x1, "text/plain; charset=utf-8"
        bl      response_content_type
        ret_fn

fn response_content_type
        la      x9, response
        str     x0, [x9, #RES_ctype]
        str     x1, [x9, #RES_ctype_len]
        ret_fn

// response_header(x0 name, x1 nlen, x2 value, x3 vlen): "name: value\r\n"
fn response_header
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        bl      header_safe             // a CR or LF would start a header of its own: drop it
        cbz     x0, 1f
        mov     x0, x21
        mov     x1, x22
        bl      header_safe
        cbz     x0, 1f
        la      x9, response
        ldr     x10, [x9, #RES_hdr_len]
        add     x11, x10, x20
        add     x11, x11, x22
        add     x11, x11, #4
        mov     x12, #HDR_CAP
        cmp     x11, x12
        b.hi    1f                      // no room: drop it
        str     x11, [x9, #RES_hdr_len]
        la      x0, hdr_buf
        add     x0, x0, x10
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        add     x0, x0, x20
        mov     w9, #':'
        strb    w9, [x0], #1
        mov     w9, #' '
        strb    w9, [x0], #1
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        add     x0, x0, x22
        mov     w9, #'\r'
        strb    w9, [x0], #1
        mov     w9, #'\n'
        strb    w9, [x0], #1
1:      restore x21, x22
        restore x19, x20
        ret_fn

// header_safe(x0 p, x1 n) -> x0 = 1 if there is no control character but HTAB in it
leaf header_safe
1:      cbz     x1, 9f
        ldrb    w9, [x0], #1
        sub     x1, x1, #1
        cmp     w9, #'\t'
        b.eq    1b
        cmp     w9, #0x20
        b.lo    8f
        cmp     w9, #0x7f
        b.ne    1b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// response_redirect(x0 url, x1 len): redirect($url), 302. An unusable URL redirects home.
fn response_redirect
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #2048
        b.hi    1f
        bl      header_safe
        cbnz    x0, 2f
1:      lit     x19, x20, "/"
2:      mov     x0, #302
        bl      response_status
        lit     x0, x1, "Location"
        mov     x2, x19
        mov     x3, x20
        bl      response_header
        restore x19, x20
        ret_fn

// status_text(x0 code) -> x0, x1 = reason phrase
fn status_text
        la      x9, status_table
1:      ldr     x10, [x9]
        cbz     x10, 2f
        cmp     x10, x0
        b.eq    3f
        add     x9, x9, #24
        b       1b
2:      lit     x0, x1, "Unknown"
        ret_fn
3:      ldp     x0, x1, [x9, #8]
        ret_fn

// response_send(x0 fd, x1 keepalive) -> x0 = 0 when all of it went out, 1 when the socket
// took only part (x1 = bytes left: response_copy_rest saves them), negative on an error.
// One writev: status line + headers in head_buf, the body straight from out_buf.
fn response_send
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x21, head_buf
        mov     x22, x21                // cursor
        lit     x1, x2, "HTTP/1.1 "
        mov     x0, x22
        bl      memcpy
        add     x22, x22, #9
        la      x23, response
        ldr     x0, [x23, #RES_status]
        mov     x1, x22
        bl      u64_to_dec
        add     x22, x22, x0
        mov     w9, #' '
        strb    w9, [x22], #1
        ldr     x0, [x23, #RES_status]
        bl      status_text
        mov     x2, x1
        mov     x1, x0
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
        ldr     x9, [x23, #RES_status]  // a 204 has no body and no headers that describe one
        cmp     x9, #204
        b.ne    5f
        la      x9, out_len
        str     xzr, [x9]
        mov     w9, #'\r'
        strb    w9, [x22], #1
        mov     w9, #'\n'
        strb    w9, [x22], #1
        b       6f
5:      lit     x1, x2, "\r\nContent-Type: "
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
        ldr     x1, [x23, #RES_ctype]
        ldr     x2, [x23, #RES_ctype_len]
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
        lit     x1, x2, "\r\nContent-Length: "
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
        la      x9, out_len
        ldr     x0, [x9]
        mov     x1, x22
        bl      u64_to_dec
        add     x22, x22, x0
        mov     w9, #'\r'
        strb    w9, [x22], #1
        mov     w9, #'\n'
        strb    w9, [x22], #1
6:      cbnz    x20, 1f
        lit     x1, x2, "Connection: close\r\n"
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
1:      la      x1, hdr_buf             // headers set by the app
        ldr     x2, [x23, #RES_hdr_len]
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
        mov     w9, #'\r'
        strb    w9, [x22], #1
        mov     w9, #'\n'
        strb    w9, [x22], #1

        la      x9, iov
        sub     x10, x22, x21
        stp     x21, x10, [x9]
        la      x11, out_buf
        la      x12, out_len
        ldr     x12, [x12]
        la      x13, request            // HEAD: headers only
        ldr     x13, [x13, #REQ_head]
        cmp     x13, #0
        csel    x12, x12, xzr, eq
        stp     x11, x12, [x9, #16]
        add     x23, x10, x12           // total to send
        mov     x0, x19
        mov     x1, x9
        mov     x2, #2
        syscall SYS_writev
        cmn     x0, #EAGAIN             // the socket took nothing yet
        b.ne    1f
        mov     x0, #0
1:      tbnz    x0, #63, 9f
        cmp     x0, x23
        b.eq    8f
        // a short write on a non-blocking socket: the caller keeps the rest (response_copy_rest)
        la      x9, send_sent
        str     x0, [x9]
        sub     x1, x23, x0
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

        .section .rodata
        .balign 8
status_table:
        .macro  reason code, text
        .pushsection .rodata.lit, "a"
.Lr\@:  .ascii  "\text"
.Lre\@:
        .popsection
        .quad   \code, .Lr\@, .Lre\@ - .Lr\@
        .endm
        reason  200, "OK"
        reason  201, "Created"
        reason  204, "No Content"
        reason  301, "Moved Permanently"
        reason  302, "Found"
        reason  303, "See Other"
        reason  400, "Bad Request"
        reason  401, "Unauthorized"
        reason  403, "Forbidden"
        reason  404, "Not Found"
        reason  405, "Method Not Allowed"
        reason  408, "Request Timeout"
        reason  411, "Length Required"
        reason  413, "Content Too Large"
        reason  418, "I'm a teapot"
        reason  419, "Page Expired"
        reason  422, "Unprocessable Content"
        reason  429, "Too Many Requests"
        reason  431, "Request Header Fields Too Large"
        reason  500, "Internal Server Error"
        reason  501, "Not Implemented"
        reason  503, "Service Unavailable"
        reason  507, "Insufficient Storage"
        .quad   0

// response_copy_rest(x0 dst): copy what the last response_send could not send to dst
fn response_copy_rest
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, send_sent
        ldr     x20, [x9]
        la      x9, iov
        ldp     x10, x11, [x9]          // the head
        cmp     x20, x11
        b.hs    1f
        add     x1, x10, x20
        sub     x2, x11, x20
        mov     x21, x2
        mov     x0, x19
        bl      memcpy
        add     x19, x19, x21
        mov     x20, #0                 // all of the body is left
        b       2f
1:      sub     x20, x20, x11           // part of the body went out
2:      la      x9, iov
        ldp     x1, x2, [x9, #16]
        add     x1, x1, x20
        sub     x2, x2, x20
        mov     x0, x19
        bl      memcpy
        restore x21, x22
        restore x19, x20
        ret_fn
