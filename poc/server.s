// laravel-asm PoC: Linux AArch64, GNU as, no libc, static ELF.
// Prefork workers, keep-alive, macro-declared routes, assemble-time Content-Length.
        .equ SYS_read, 63
        .equ SYS_close, 57
        .equ SYS_exit, 93
        .equ SYS_socket, 198
        .equ SYS_bind, 200
        .equ SYS_listen, 201
        .equ SYS_accept, 202
        .equ SYS_sendto, 206
        .equ SYS_setsockopt, 208
        .equ SYS_clone, 220
        .equ MSG_NOSIGNAL, 0x4000
        .ifndef WORKERS                 // override: as --defsym WORKERS=64
        .equ WORKERS, 4
        .endif

        .macro syscall nr
        mov     x8, #\nr
        svc     #0
        .endm

// route GET, "/path", handler  -> 24-byte entry {str, len, handler} in section `routes`.
// Matched as a prefix of the request line, e.g. "GET /json ".
        .macro route method, path, handler
        .pushsection .rodata
.Lrs\@: .ascii  "\method \path "
.Lre\@:
        .popsection
        .pushsection routes, "a"
        .balign 8
        .quad   .Lrs\@, .Lre\@ - .Lrs\@, \handler
        .popsection
        .endm

// response name, "200 OK", "text/plain", "body"  -> one contiguous HTTP response blob.
// Content-Length is computed by the assembler (5 zero-padded digits: 1*DIGIT is valid HTTP).
        .macro response name, status, ctype, body
        .pushsection .rodata
\name:  .ascii  "HTTP/1.1 \status\r\nContent-Type: \ctype\r\nContent-Length: "
        .irp    d, 10000, 1000, 100, 10, 1
        .byte   48 + ((.Lbe\@ - .Lb\@) / \d) % 10
        .endr
        .ascii  "\r\nServer: laravel-asm\r\n\r\n"
.Lb\@:  .ascii  "\body"
.Lbe\@:
        .set    \name\()_len, .Lbe\@ - \name
        .popsection
        .endm

// return view(...) — x0 holds the client fd
        .macro send resp
        ldr     x1, =\resp
        ldr     x2, =\resp\()_len
        mov     x3, #MSG_NOSIGNAL
        mov     x4, #0
        mov     x5, #0
        syscall SYS_sendto
        .endm

// ---------------------------------------------------------------- routes/web.s
        route GET, "/",     home
        route GET, "/json", json
        route GET, "/up",   up

// ---------------------------------------------------------------- app/Http/Controllers
        .text
home:   send    welcome
        ret
json:   send    json_resp
        ret
up:     send    up_resp
        ret
not_found:
        send    nf_resp
        ret

        response welcome,   "200 OK", "text/html; charset=utf-8", "<h1>Assembly for Artisans</h1>\n"
        response json_resp, "200 OK", "application/json", "{\"message\":\"Hello, Artisan\",\"framework\":\"laravel-asm\"}"
        response up_resp,   "200 OK", "text/plain", "OK"
        response nf_resp,   "404 Not Found", "text/plain", "404 | NOT FOUND\n"

// ---------------------------------------------------------------- public/index.s
        .global _start
_start:
        mov     x0, #2                  // AF_INET
        mov     x1, #1                  // SOCK_STREAM
        mov     x2, #0
        syscall SYS_socket
        mov     x19, x0
        mov     x1, #1                  // SOL_SOCKET
        mov     x2, #2                  // SO_REUSEADDR
        ldr     x3, =one
        mov     x4, #4
        syscall SYS_setsockopt
        mov     x0, x19
        ldr     x1, =sockaddr
        mov     x2, #16
        syscall SYS_bind
        tbnz    x0, #63, die
        mov     x0, x19
        mov     x1, #128
        syscall SYS_listen

        mov     x24, #WORKERS - 1       // prefork: parent + 3 children share the listen fd
fork:   cbz     x24, accept_loop
        mov     x0, #17                 // SIGCHLD, i.e. fork()
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        syscall SYS_clone
        cbz     x0, accept_loop         // child
        sub     x24, x24, #1
        b       fork

accept_loop:
        mov     x0, x19
        mov     x1, #0
        mov     x2, #0
        syscall SYS_accept
        tbnz    x0, #63, accept_loop
        mov     x20, x0
conn_loop:                              // keep-alive: one request per read()
        mov     x0, x20
        ldr     x1, =buf
        mov     x2, #4096
        syscall SYS_read
        cmp     x0, #0
        b.le    conn_close
        mov     x21, x0
        ldr     x22, =__start_routes
        ldr     x23, =__stop_routes
        ldr     x6, =buf
route_loop:
        cmp     x22, x23
        b.hs    no_route
        ldp     x0, x1, [x22]           // route string, length
        cmp     x1, x21
        b.hi    next_route
        mov     x3, #0
cmp_loop:
        cmp     x3, x1
        b.eq    matched
        ldrb    w4, [x0, x3]
        ldrb    w5, [x6, x3]
        cmp     w4, w5
        b.ne    next_route
        add     x3, x3, #1
        b       cmp_loop
next_route:
        add     x22, x22, #24
        b       route_loop
matched:
        ldr     x9, [x22, #16]
        mov     x0, x20
        blr     x9
        b       conn_loop
no_route:
        mov     x0, x20
        bl      not_found
        b       conn_loop
conn_close:
        mov     x0, x20
        syscall SYS_close
        b       accept_loop
die:
        mov     x0, #1
        syscall SYS_exit

        .data
sockaddr:
        .hword  2                       // AF_INET
        .byte   0x1f, 0x90              // port 8080, network byte order
        .word   0                       // INADDR_ANY
        .quad   0
one:    .word   1
        .bss
buf:    .skip   4096
