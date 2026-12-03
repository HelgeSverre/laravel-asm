// framework/src/Http/Response.s
//
// Illuminate\Http\Response. The body is the output buffer (out_buf); headers collect in hdr_buf.
//
// A body that fits the 1 MiB buffer leaves with its headers in one writev, with a Content-Length.
// One that outgrows it streams: the first time the buffer fills, the status line and headers go
// out with Transfer-Encoding: chunked, and every full buffer after that is one chunk. As with
// PHP's "headers already sent", headers set after that point are not sent, so middleware sets
// its headers before `next`. HTTP/1.0 has no chunked encoding: the body runs until the server
// closes the connection.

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
        .global stream_state
stream_state:   .skip 8                 // 0 buffered, 1 chunked, 2 until close (HTTP/1.0)
        .global stream_failed
stream_failed:  .skip 8                 // the client is gone or too far behind: close it after
stream_quiet:   .skip 8                 // HEAD or 204: headers only, no body bytes
stream_iov:     .skip 64
chunk_line:     .skip 32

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

// response_head(x0 mode, x1 keepalive) -> x0 = length of the status line and headers, written
// to head_buf. Mode 0: Content-Length; 1: Transfer-Encoding: chunked; 2: neither, and the body
// ends when the connection closes.
fn response_head
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0                 // mode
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
        cbnz    x19, 7f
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
        b       71f
7:      cmp     x19, #1
        b.ne    71f
        lit     x1, x2, "\r\nTransfer-Encoding: chunked"
        mov     x24, x2
        mov     x0, x22
        bl      memcpy
        add     x22, x22, x24
71:     mov     w9, #'\r'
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
        sub     x0, x22, x21
        restore x23, x24
        restore x21, x22
        restore x19, x20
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
        mov     x0, #0                  // with a Content-Length
        bl      response_head
        mov     x10, x0
        la      x21, head_buf
        la      x9, iov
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

// ---------------------------------------------------------------------------------------------
// Streaming: a body larger than the output buffer
// ---------------------------------------------------------------------------------------------

// stream_reset(): every request starts buffered
leaf stream_reset
        la      x9, stream_state
        str     xzr, [x9]
        la      x9, stream_failed
        str     xzr, [x9]
        la      x9, stream_quiet
        str     xzr, [x9]
        ret

// out_spill(): the output buffer is full in the middle of a request. The first time, the status
// line and headers go out; after that, every call sends the buffer as one chunk and empties it.
// STREAM_TEST_ABORT=1 aborts with a 500 right after the first chunk, for the test suite.
fn out_spill
        save    x19, x20
        save    x21, x22
        la      x19, request
        mov     x21, #0                 // 1 if this call starts the stream
        la      x9, stream_state
        ldr     x10, [x9]
        cbnz    x10, 2f
        mov     x21, #1
        ldr     x11, [x19, #REQ_version]
        mov     x10, #1                 // HTTP/1.1: chunked
        cbnz    x11, 1f
        mov     x10, #2                 // HTTP/1.0: no length, and close at the end
        str     xzr, [x19, #REQ_keepalive]
1:      str     x10, [x9]
        ldr     x11, [x19, #REQ_head]   // HEAD, or a 204: nothing after the headers
        la      x12, response
        ldr     x12, [x12, #RES_status]
        cmp     x12, #204
        cset    x12, eq
        orr     x11, x11, x12
        la      x12, stream_quiet
        str     x11, [x12]
        mov     x0, x10
        ldr     x1, [x19, #REQ_keepalive]
        bl      response_head
        la      x9, stream_iov
        la      x10, head_buf
        stp     x10, x0, [x9]
        mov     x0, x9
        mov     x1, #1
        bl      stream_queue
2:      la      x9, out_len
        ldr     x20, [x9]
        mov     x0, #0                  // not the last chunk
        bl      stream_chunk
        la      x9, out_len
        str     xzr, [x9]
        cbz     x21, 9f
        lit     x0, x1, "STREAM_TEST_ABORT"
        mov     x2, #0
        bl      env_int
        cbz     x0, 9f
        abort   500
9:      restore x21, x22
        restore x19, x20
        ret_fn

// stream_end(): the response is complete. Send what is left in the buffer and, when chunked,
// the zero-length chunk that ends the body.
fn stream_end
        mov     x0, #1
        bl      stream_chunk
        la      x9, out_len
        str     xzr, [x9]
        ret_fn

// stream_chunk(x0 last): queue out_buf as a chunk (with the terminating chunk when last)
fn stream_chunk
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, stream_failed
        ldr     x9, [x9]
        cbnz    x9, 9f                  // nobody to send it to
        la      x9, stream_quiet
        ldr     x9, [x9]
        cbnz    x9, 9f
        la      x9, out_len
        ldr     x20, [x9]
        la      x21, stream_iov
        mov     x22, #0                 // iovecs used
        la      x9, stream_state
        ldr     x9, [x9]
        cmp     x9, #1
        b.ne    5f
        cbz     x20, 2f                 // chunked: "<size in hex>\r\n" data "\r\n"
        mov     x0, x20
        la      x1, chunk_line
        bl      hex_line
        la      x9, chunk_line
        stp     x9, x0, [x21]
        la      x9, out_buf
        stp     x9, x20, [x21, #16]
        lit     x9, x10, "\r\n"
        stp     x9, x10, [x21, #32]
        mov     x22, #3
2:      cbz     x19, 8f
        lit     x9, x10, "0\r\n\r\n"
        add     x11, x21, x22, lsl #4
        stp     x9, x10, [x11]
        add     x22, x22, #1
        b       8f
5:      cbz     x20, 8f                 // until close: the bytes as they are
        la      x9, out_buf
        stp     x9, x20, [x21]
        mov     x22, #1
8:      cbz     x22, 9f
        mov     x0, x21
        mov     x1, x22
        bl      stream_queue
9:      restore x21, x22
        restore x19, x20
        ret_fn

// hex_line(x0 n, x1 dst) -> x0 = length of "<n in lower-case hex>\r\n" written to dst. n > 0.
leaf hex_line
        clz     x9, x0
        mov     x10, #63
        sub     x9, x10, x9
        lsr     x9, x9, #2              // the index of the top hex digit
        add     x11, x9, #1             // digits
        la      x12, hex_line_digits
1:      and     x13, x0, #15
        ldrb    w13, [x12, x13]
        strb    w13, [x1, x9]
        lsr     x0, x0, #4
        subs    x9, x9, #1
        b.pl    1b
        mov     w13, #'\r'
        strb    w13, [x1, x11]
        add     x11, x11, #1
        mov     w13, #'\n'
        strb    w13, [x1, x11]
        add     x0, x11, #1
        ret

        .section .rodata
hex_line_digits:
        .ascii  "0123456789abcdef"
