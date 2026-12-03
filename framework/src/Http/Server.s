// framework/src/Http/Server.s
//
// php artisan serve. One listening socket, a supervisor and N forked workers.
// A worker serves one keep-alive connection at a time; the kernel hands out connections.

        .include "framework/include/laravel.inc"

        .set REQ_BUF_SIZE, 0x10000      // 64 KiB: headers and body together
        .set WORKERS_MAX, 1024

        .bss
        .balign 16
reqbuf:         .skip REQ_BUF_SIZE
sockaddr:       .skip 32
listen_fd:      .skip 8
workers:        .skip 8
port:           .skip 8
wstatus:        .skip 8
deadline:       .skip 8                 // REQUEST_TIMEOUT in generic-timer ticks
pids:           .skip 8 * WORKERS_MAX   // the supervisor's own children, so shutdown signals only them

        .data
        .balign 8
one:            .word 1
zero:           .word 0
recv_timeout:   .quad 5, 0              // idle keep-alive connections are closed after 5 s

        .text

        command "serve", ServeCommand_handle, "Serve the application"

controller ServeCommand_handle
        save    x19, x20
        lit     x0, x1, "PORT"
        mov     x2, #8000
        bl      env_int
        la      x9, port
        str     x0, [x9]
        lit     x0, x1, "WORKERS"
        mov     x2, #64
        bl      env_int
        cmp     x0, #1
        csinc   x0, x0, xzr, hs         // at least one
        mov     x9, #WORKERS_MAX
        cmp     x0, x9
        csel    x0, x0, x9, ls          // and at most WORKERS_MAX
        la      x9, workers
        str     x0, [x9]
        lit     x0, x1, "REQUEST_TIMEOUT" // seconds to deliver a whole request: slowloris gets a 408
        mov     x2, #10
        bl      env_int
        cmp     x0, #1
        csinc   x0, x0, xzr, hs
        mrs     x9, cntfrq_el0
        mul     x0, x0, x9
        la      x9, deadline
        str     x0, [x9]

        bl      server_listen
        tbnz    x0, #63, 9f

        out     "\n   INFO  Server running on [http://localhost:"
        la      x9, port
        ldr     x0, [x9]
        bl      out_u64
        out     "] with "
        la      x9, workers
        ldr     x0, [x9]
        bl      out_u64
        out     " workers.\n\n  Press Ctrl+C to stop the server\n\n"
        mov     x0, #1
        bl      out_flush

        mov     x0, #SIGPIPE
        bl      signal_ignore
        bl      exceptions_install
        mov     x0, #SIGTERM
        la      x1, supervisor_shutdown
        bl      signal_handle
        mov     x0, #SIGINT
        la      x1, supervisor_shutdown
        bl      signal_handle

        la      x9, workers
        ldr     x20, [x9]
        mov     x19, #0
1:      cmp     x19, x20
        b.hs    2f
        mov     x0, x19
        bl      spawn_worker
        add     x19, x19, #1
        b       1b
2:      // supervise: a worker that dies is replaced in its slot
        mov     x0, #-1
        la      x1, wstatus
        mov     x2, #0
        mov     x3, #0
        syscall SYS_wait4
        cmn     x0, #EINTR
        b.eq    2b
        tbnz    x0, #63, 8f             // no children left
        la      x9, pids
        mov     x19, #0
3:      cmp     x19, x20
        b.hs    2b                      // not one of ours
        ldr     x10, [x9, x19, lsl #3]
        cmp     x10, x0
        b.eq    4f
        add     x19, x19, #1
        b       3b
4:      mov     x0, x19
        bl      spawn_worker
        b       2b
8:      mov     x0, #0
        b       10f
9:      out     "\n   ERROR  Failed to listen on port "
        la      x9, port
        ldr     x0, [x9]
        bl      out_u64
        out     ".\n\n"
        mov     x0, #2
        bl      out_flush
        mov     x0, #1
10:     restore x19, x20
        ret_fn

// supervisor_shutdown(signo): stop our workers, then ourselves. Only the pids we forked:
// kill(0) would also reach whoever launched us in the same process group.
fn supervisor_shutdown
        la      x19, pids
        la      x9, workers
        ldr     x20, [x9]
1:      cbz     x20, 2f
        ldr     x0, [x19], #8
        sub     x20, x20, #1
        cmp     x0, #1
        b.le    1b
        mov     x1, #SIGTERM
        syscall SYS_kill
        b       1b
2:      mov     x0, #0
        syscall SYS_exit_group

// server_listen() -> x0 = fd, or negative. [::]:PORT dual-stack, falling back to 0.0.0.0.
fn server_listen
        save    x19, x20
        la      x9, port
        ldr     x20, [x9]
        rev16   w20, w20                // htons
        mov     x0, #AF_INET6
        mov     x1, #SOCK_STREAM
        mov     x2, #0
        syscall SYS_socket
        tbnz    x0, #63, 2f
        mov     x19, x0
        mov     x1, #SOL_SOCKET
        mov     x2, #SO_REUSEADDR
        la      x3, one
        mov     x4, #4
        syscall SYS_setsockopt
        mov     x0, x19
        mov     x1, #IPPROTO_IPV6
        mov     x2, #IPV6_V6ONLY
        la      x3, zero
        mov     x4, #4
        syscall SYS_setsockopt
        la      x1, sockaddr            // sockaddr_in6 { AF_INET6, port, 0, ::, 0 }
        stp     xzr, xzr, [x1]
        stp     xzr, xzr, [x1, #16]
        mov     w9, #AF_INET6
        strh    w9, [x1]
        strh    w20, [x1, #2]
        mov     x0, x19
        mov     x2, #28
        syscall SYS_bind
        tbz     x0, #63, 3f
        mov     x0, x19
        syscall SYS_close
2:      mov     x0, #AF_INET            // no IPv6 here: plain IPv4
        mov     x1, #SOCK_STREAM
        mov     x2, #0
        syscall SYS_socket
        tbnz    x0, #63, 9f
        mov     x19, x0
        mov     x1, #SOL_SOCKET
        mov     x2, #SO_REUSEADDR
        la      x3, one
        mov     x4, #4
        syscall SYS_setsockopt
        la      x1, sockaddr
        stp     xzr, xzr, [x1]
        mov     w9, #AF_INET
        strh    w9, [x1]
        strh    w20, [x1, #2]
        mov     x0, x19
        mov     x2, #16
        syscall SYS_bind
        tbnz    x0, #63, 9f
3:      mov     x0, x19
        mov     x1, #1024
        syscall SYS_listen
        tbnz    x0, #63, 9f
        la      x9, listen_fd
        str     x19, [x9]
        mov     x0, x19
9:      restore x19, x20
        ret_fn

// spawn_worker(x0 slot): fork() and remember the pid in pids[slot]; the child never returns
fn spawn_worker
        mov     x9, x0
        mov     x0, #SIGCHLD
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        syscall SYS_clone
        cbz     x0, 1f
        la      x10, pids
        str     x0, [x10, x9, lsl #3]   // a failed fork stores -errno: shutdown skips it
        ret_fn
1:      mov     x0, #PR_SET_PDEATHSIG   // die with the supervisor
        mov     x1, #SIGKILL
        syscall SYS_prctl
        mov     x0, #SIGTERM
        mov     x1, #SIG_DFL
        bl      signal_handle
        mov     x0, #SIGINT
        mov     x1, #SIG_DFL
        bl      signal_handle
        b       worker_main

// worker_main(): accept, then serve the connection until it closes
fn worker_main
        la      x9, listen_fd
        ldr     x19, [x9]
1:      mov     x0, x19
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        syscall SYS_accept4
        tbnz    x0, #63, 1b
        mov     x20, x0
        mov     x1, #SOL_SOCKET
        mov     x2, #SO_RCVTIMEO
        la      x3, recv_timeout
        mov     x4, #16
        syscall SYS_setsockopt
        mov     x0, x20                 // and a client that stops reading cannot pin the worker
        mov     x1, #SOL_SOCKET
        mov     x2, #SO_SNDTIMEO
        la      x3, recv_timeout
        mov     x4, #16
        syscall SYS_setsockopt
        mov     x0, x20
        mov     x1, #IPPROTO_TCP
        mov     x2, #TCP_NODELAY
        la      x3, one
        mov     x4, #4
        syscall SYS_setsockopt
        mov     x0, x20
        bl      serve_connection
        mov     x0, x20
        syscall SYS_close
        b       1b

// serve_connection(x0 fd): keep-alive loop with partial reads and pipelining
fn serve_connection
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0                 // fd
        la      x20, reqbuf
        mov     x21, #0                 // bytes in the buffer
.Lrequest:
        mrs     x24, cntvct_el0         // the request deadline starts now
        mov     x22, #0                 // scan position for the blank line
.Lscan:
        sub     x9, x21, #3
        cmp     x22, x9
        b.ge    .Lread_head
        ldr     w10, [x20, x22]
        ldr     w11, =0x0a0d0a0d        // "\r\n\r\n"
        cmp     w10, w11
        b.eq    .Lhead
        add     x22, x22, #1
        b       .Lscan
.Lread_head:
        bl      past_deadline
        cbnz    x0, .Ltimeout
        mov     x9, #REQ_BUF_SIZE
        cmp     x21, x9
        b.hs    .Ltoo_large
        mov     x0, x19
        add     x1, x20, x21
        sub     x2, x9, x21
        syscall SYS_read
        cmp     x0, #1
        b.lt    .Lclose
        add     x21, x21, x0
        b       .Lscan
.Lhead:
        add     x22, x22, #4            // head length
        bl      hrtime
        la      x9, request
        str     x0, [x9, #REQ_start_ns]
        str     x19, [x9, #REQ_fd]
        mov     x0, x20
        mov     x1, x22
        bl      request_parse
        cbnz    x0, .Lbad
        la      x9, request
        ldr     x10, [x9, #REQ_body_len]
        add     x23, x22, x10           // total length of this request
        mov     x11, #REQ_BUF_SIZE
        cmp     x23, x11
        b.hi    .Ltoo_large
        add     x12, x20, x22
        str     x12, [x9, #REQ_body]
        cmp     x21, x23                // the body is still to come: answer Expect: 100-continue
        b.hs    .Lbody
        lit     x0, x1, "Expect"
        bl      request_header
        cbz     x0, .Lbody
        lit     x2, x3, "100-continue"
        bl      memieq
        cbz     x0, .Lbody
        mov     x0, x19
        lit     x1, x2, "HTTP/1.1 100 Continue\r\n\r\n"
        syscall SYS_write
.Lbody:
        cmp     x21, x23
        b.hs    .Ldispatch
        bl      past_deadline
        cbnz    x0, .Ltimeout
        mov     x0, x19
        add     x1, x20, x21
        mov     x2, #REQ_BUF_SIZE
        sub     x2, x2, x21
        syscall SYS_read
        cmp     x0, #1
        b.lt    .Lclose
        add     x21, x21, x0
        b       .Lbody
.Ldispatch:
        bl      kernel_handle
        la      x9, request
        ldr     x24, [x9, #REQ_keepalive]
        mov     x0, x19
        mov     x1, x24
        bl      response_send
        tbnz    x0, #63, .Lclose
        cbz     x24, .Lclose
        sub     x2, x21, x23            // keep what the client already sent of the next one
        mov     x21, x2
        cbz     x2, .Lrequest
        mov     x0, x20
        add     x1, x20, x23
        bl      memcpy
        b       .Lrequest
.Ltoo_large:
        mov     x0, #413
        b       .Lerror
.Ltimeout:
        cbz     x21, .Lclose            // an idle keep-alive connection just goes
        mov     x0, #408
        b       .Lerror
.Lbad:
.Lerror:
        mov     x22, x0
        bl      response_reset
        mov     x0, x22
        bl      response_status
        bl      response_text
        mov     x0, x22
        bl      out_u64
        out     " | "
        mov     x0, x22
        bl      status_text
        bl      out_bytes
        mov     w0, #'\n'
        bl      out_char
        mov     x0, x19
        mov     x1, #0
        bl      response_send
.Lclose:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// past_deadline(x24 = counter at the start of the request) -> x0 = 1 once REQUEST_TIMEOUT
// seconds have passed. Reads the generic timer, no syscall. Keeps x1-x8.
leaf past_deadline
        mrs     x9, cntvct_el0
        sub     x9, x9, x24
        la      x10, deadline
        ldr     x10, [x10]
        cmp     x9, x10
        cset    x0, hs
        ret
