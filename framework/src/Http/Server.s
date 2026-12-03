// framework/src/Http/Server.s
//
// php artisan serve. One listening socket, a supervisor and N forked workers, one per CPU by
// default. Each worker is an epoll event loop over many keep-alive connections, so a busy
// worker never sleeps between requests: no context switch per request.

        .include "framework/include/laravel.inc"

        .set REQ_BUF_SIZE, 0x10000      // 64 KiB per connection: headers and body together
        .set WORKERS_MAX, 1024
        .set CONN_MAX, 1024             // connections per worker; fds at or above it are refused
        .set NEVENTS, 128
        .set ACCEPT_BURST, 64           // accepts per wake-up, so one worker can't take them all
        .set IDLE_SECONDS, 5            // keep-alive and stalled writes
        .set PENDING_MAX, 0x4000000     // 64 MiB of unsent response per connection, then close it
        .set PENDING_MIN, 0x100000      // a streamed response's first pending buffer

        // per-connection state, indexed by fd
        .set C_len, 0                   // bytes in the connection's buffer
        .set C_start, 8                 // counter when the current request began arriving, or 0
        .set C_seen, 16                 // counter at the last read or write progress
        .set C_out, 24                  // unsent response bytes (mmap), or 0
        .set C_out_len, 32
        .set C_out_off, 40
        .set C_flags, 48
        .set C_out_cap, 56              // bytes mapped at C_out
        .set C_SIZE, 64
        .set CF_OPEN, 1
        .set CF_CLOSE_AFTER, 2          // close once the pending output is flushed
        .set CF_CONTINUED, 4            // 100 Continue already sent for this request
        .set LISTEN_TAG, -1             // epoll data for the listening socket

        .bss
        .balign 16
events:         .skip 16 * NEVENTS      // struct epoll_event is 16 bytes on arm64 (not packed)
conns:          .skip C_SIZE * CONN_MAX
conn_bufs:      .skip REQ_BUF_SIZE * CONN_MAX // virtual: a page is only backed once a request touches it
sockaddr:       .skip 32
epfd:           .skip 8
max_fd:         .skip 8
idle_ticks:     .skip 8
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

        .text

        command "serve", ServeCommand_handle, "Serve the application"

controller ServeCommand_handle
        save    x19, x20
        lit     x0, x1, "PORT"
        mov     x2, #8000
        bl      env_int
        la      x9, port
        str     x0, [x9]
        bl      cpu_count               // default: one event loop per CPU
        mov     x2, x0
        lit     x0, x1, "WORKERS"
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
        mrs     x9, cntfrq_el0
        mov     x10, #IDLE_SECONDS
        mul     x9, x9, x10
        la      x10, idle_ticks
        str     x9, [x10]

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
        mov     x1, #(SOCK_STREAM | SOCK_NONBLOCK)
        orr     x1, x1, #SOCK_CLOEXEC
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
        mov     x1, #(SOCK_STREAM | SOCK_NONBLOCK)
        orr     x1, x1, #SOCK_CLOEXEC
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

// cpu_count() -> x0 = the CPUs this process may run on, at least 1
fn cpu_count
        sub     sp, sp, #128
        mov     x0, #0
        mov     x1, #128
        mov     x2, sp
        syscall SYS_sched_getaffinity
        mov     x9, #0
        cmp     x0, #1
        b.lt    3f
        mov     x10, sp
        add     x11, sp, x0
1:      cmp     x10, x11
        b.hs    3f
        ldrb    w12, [x10], #1
2:      cbz     w12, 1b
        sub     w13, w12, #1
        and     w12, w12, w13
        add     x9, x9, #1
        b       2b
3:      cmp     x9, #1
        csinc   x0, x9, xzr, hs
        add     sp, sp, #128
        str     x0, [sp, #-16]!
        bl      cgroup_cpus             // a --cpus quota caps it, as Go's GOMAXPROCS does
        ldr     x9, [sp], #16
        cbz     x0, 4f
        cmp     x0, x9
        csel    x9, x0, x9, lo
4:      mov     x0, x9
        ret_fn

// cgroup_cpus() -> x0 = ceil(quota / period) from /sys/fs/cgroup/cpu.max, or 0 for no limit
fn cgroup_cpus
        save    x19, x20
        sub     sp, sp, #64
        mov     x0, #AT_FDCWD
        lit     x1, x2, "/sys/fs/cgroup/cpu.max\0"
        mov     x2, #O_RDONLY
        mov     x3, #0
        syscall SYS_openat
        mov     x19, #0
        tbnz    x0, #63, 9f
        mov     x20, x0
        mov     x1, sp
        mov     x2, #63
        syscall SYS_read
        mov     x9, x0
        mov     x0, x20
        syscall SYS_close
        cmp     x9, #3
        b.lt    9f
        mov     x0, sp                  // "max 100000" or "150000 100000"
        mov     x1, x9
        mov     w2, #' '
        bl      memchr
        cmp     x0, #1
        b.lt    9f
        mov     x20, x0                 // where the period starts, less one
        mov     x0, sp
        mov     x1, x20
        bl      dec_to_u64
        cbz     x1, 9f                  // "max": no quota
        mov     x19, x0
        add     x0, sp, x20
        add     x0, x0, #1
        mov     x1, #0                  // the period: digits up to the newline
1:      ldrb    w9, [x0, x1]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    2f
        add     x1, x1, #1
        b       1b
2:      bl      dec_to_u64
        cbz     x1, 8f
        cbz     x0, 8f
        add     x19, x19, x0
        sub     x19, x19, #1
        udiv    x19, x19, x0            // round up
        b       9f
8:      mov     x19, #0
9:      mov     x0, x19
        add     sp, sp, #64
        restore x19, x20
        ret_fn

// worker_main(): the event loop. Never returns. Callee-saved registers are ours to keep.
fn worker_main
        mov     x0, #SOCK_CLOEXEC       // EPOLL_CLOEXEC
        syscall SYS_epoll_create1
        tbnz    x0, #63, 9f
        mov     x19, x0
        la      x9, epfd
        str     x19, [x9]
        la      x9, listen_fd           // EPOLLEXCLUSIVE: one worker wakes per new connection
        ldr     x20, [x9]
        mov     x0, #EPOLLIN
        orr     x0, x0, #EPOLLEXCLUSIVE
        mov     x1, x20
        mov     x2, #LISTEN_TAG
        bl      ep_add
        mrs     x24, cntvct_el0         // the last timeout sweep
1:      mov     x0, x19
        la      x1, events
        mov     x2, #NEVENTS
        mov     x3, #1000               // wake at least once a second for the sweep
        mov     x4, #0
        mov     x5, #8
        syscall SYS_epoll_pwait
        mov     x22, x0
        cmp     x22, #1
        b.lt    5f
        la      x21, events
        mov     x23, #0
2:      cmp     x23, x22
        b.hs    5f
        add     x9, x21, x23, lsl #4
        ldr     w25, [x9]               // events
        ldr     x26, [x9, #8]           // data: the fd
        add     x23, x23, #1
        cmn     x26, #1
        b.ne    3f
        bl      accept_ready
        b       2b
3:      mov     x0, x26
        bl      conn_of
        ldr     x9, [x0, #C_flags]
        tbz     x9, #0, 2b              // closed earlier in this batch
        ldr     x9, [x0, #C_out]
        cbz     x9, 4f
        mov     w9, #(EPOLLOUT | EPOLLERR | EPOLLHUP)
        tst     w25, w9
        b.eq    2b
        mov     x0, x26
        bl      conn_writable
        b       2b
4:      mov     w9, #(EPOLLIN | EPOLLERR | EPOLLHUP)
        tst     w25, w9
        b.eq    2b
        mov     x0, x26
        bl      conn_readable
        b       2b
5:      mrs     x9, cntvct_el0          // once a second: timeouts
        sub     x10, x9, x24
        mrs     x11, cntfrq_el0
        cmp     x10, x11
        b.lo    1b
        mov     x24, x9
        bl      sweep
        b       1b
9:      mov     x0, #1
        syscall SYS_exit_group

// conn_of(x0 fd) -> x0 = its state. Leaf-safe: touches x9 only.
leaf conn_of
        la      x9, conns
        add     x0, x9, x0, lsl #6
        ret

// buf_of(x0 fd) -> x0 = its 64 KiB buffer
leaf buf_of
        la      x9, conn_bufs
        add     x0, x9, x0, lsl #16
        ret

// ep_add(x0 events, x1 fd, x2 data) / ep_mod: epoll_ctl with a stack epoll_event
fn ep_add
        mov     x3, #EPOLL_CTL_ADD
        b       ep_ctl
fn ep_mod
        mov     x3, #EPOLL_CTL_MOD
ep_ctl:
        sub     sp, sp, #16
        str     w0, [sp]
        str     x2, [sp, #8]
        la      x9, epfd
        ldr     x0, [x9]
        mov     x2, x1
        mov     x1, x3
        mov     x3, sp
        syscall SYS_epoll_ctl
        add     sp, sp, #16
        ret_fn

// accept_ready(): take what is waiting on the listening socket
fn accept_ready
        save    x19, x20
        save    x21, x22
        la      x9, listen_fd
        ldr     x19, [x9]
        mov     x20, #ACCEPT_BURST
1:      cbz     x20, 9f
        sub     x20, x20, #1
        mov     x0, x19
        mov     x1, #0
        mov     x2, #0
        mov     x3, #SOCK_NONBLOCK
        orr     x3, x3, #SOCK_CLOEXEC
        syscall SYS_accept4
        cmn     x0, #EINTR
        b.eq    1b
        tbnz    x0, #63, 9f             // EAGAIN: another worker got there first, or none left
        mov     x21, x0
        cmp     x21, #CONN_MAX
        b.lo    2f
        syscall SYS_close               // past the table: refuse
        b       1b
2:      mov     x0, x21
        mov     x1, #IPPROTO_TCP
        mov     x2, #TCP_NODELAY
        la      x3, one
        mov     x4, #4
        syscall SYS_setsockopt
        mov     x0, x21
        bl      conn_of
        mov     x22, x0
        stp     xzr, xzr, [x22, #C_len]
        stp     xzr, xzr, [x22, #C_out]
        stp     xzr, xzr, [x22, #C_out_off]
        mrs     x9, cntvct_el0
        str     x9, [x22, #C_seen]
        mov     x9, #CF_OPEN
        str     x9, [x22, #C_flags]
        la      x9, max_fd
        ldr     x10, [x9]
        cmp     x21, x10
        csel    x10, x21, x10, hi
        str     x10, [x9]
        mov     x0, #EPOLLIN
        mov     x1, x21
        mov     x2, x21
        bl      ep_add
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// conn_close(x0 fd): forget the connection. close() also takes it out of the epoll set.
fn conn_close
        save    x19, x20
        mov     x19, x0
        bl      conn_of
        mov     x20, x0
        ldr     x0, [x20, #C_out]
        cbz     x0, 1f
        ldr     x1, [x20, #C_out_cap]
        syscall SYS_munmap
1:      stp     xzr, xzr, [x20, #C_len]
        stp     xzr, xzr, [x20, #C_out]
        stp     xzr, xzr, [x20, #C_out_off]
        mov     x0, x19
        syscall SYS_close
        restore x19, x20
        ret_fn

// conn_readable(x0 fd): read what has arrived, then serve every complete request in it
fn conn_readable
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        bl      conn_of
        mov     x20, x0
        mov     x0, x19
        bl      buf_of
        ldr     x21, [x20, #C_len]
        mov     x2, #REQ_BUF_SIZE
        subs    x2, x2, x21
        b.ls    8f                      // full, and conn_process already refused it
        add     x1, x0, x21
        mov     x0, x19
        syscall SYS_read
        cmn     x0, #EAGAIN
        b.eq    9f
        cmp     x0, #1
        b.lt    8f                      // EOF or error
        mrs     x9, cntvct_el0
        str     x9, [x20, #C_seen]
        cbnz    x21, 1f
        str     x9, [x20, #C_start]     // the first byte of a new request
1:      add     x21, x21, x0
        str     x21, [x20, #C_len]
        mov     x0, x19
        bl      conn_process
        b       9f
8:      mov     x0, x19
        bl      conn_close
9:      restore x21, x22
        restore x19, x20
        ret_fn

// find_head(x0 buf, x1 len) -> x0 = length of the head including its blank line, or 0
leaf find_head
        mov     x9, #0
        ldr     w11, =0x0a0d0a0d        // "\r\n\r\n"
1:      sub     x10, x1, #3
        cmp     x9, x10
        b.ge    8f
        ldr     w10, [x0, x9]
        cmp     w10, w11
        b.eq    2f
        add     x9, x9, #1
        b       1b
2:      add     x0, x9, #4
        ret
8:      mov     x0, #0
        ret

// conn_process(x0 fd): serve every complete request in the buffer, oldest first
fn conn_process
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        bl      conn_of
        mov     x20, x0
        mov     x0, x19
        bl      buf_of
        mov     x21, x0
.Lnext_request:
        ldr     x22, [x20, #C_len]
        cbnz    x22, 1f
        str     xzr, [x20, #C_start]
        b       .Lidle
1:      mov     x0, x21
        mov     x1, x22
        bl      find_head
        mov     x23, x0                 // head length
        cbnz    x23, 2f
        mov     x9, #REQ_BUF_SIZE       // no blank line yet
        cmp     x22, x9
        b.hs    .Ltoo_large
        b       .Lincomplete
2:      bl      hrtime
        la      x9, request
        str     x0, [x9, #REQ_start_ns]
        str     x19, [x9, #REQ_fd]
        mov     x0, x21
        mov     x1, x23
        bl      request_parse
        cbnz    x0, .Lerror
        la      x9, request
        ldr     x10, [x9, #REQ_body_len]
        add     x24, x23, x10           // the whole request
        mov     x11, #REQ_BUF_SIZE
        cmp     x24, x11
        b.hi    .Ltoo_large
        add     x12, x21, x23
        str     x12, [x9, #REQ_body]
        cmp     x22, x24
        b.hs    .Ldispatch
        ldr     x9, [x20, #C_flags]     // the body is still to come: Expect: 100-continue
        tbnz    x9, #2, .Lincomplete
        orr     x9, x9, #CF_CONTINUED
        str     x9, [x20, #C_flags]
        lit     x0, x1, "Expect"
        bl      request_header
        cbz     x0, .Lincomplete
        lit     x2, x3, "100-continue"
        bl      memieq
        cbz     x0, .Lincomplete
        mov     x0, x19
        lit     x1, x2, "HTTP/1.1 100 Continue\r\n\r\n"
        syscall SYS_write
        b       .Lincomplete
.Ldispatch:
        bl      kernel_handle
        la      x9, request
        ldr     x23, [x9, #REQ_keepalive]
        mov     x0, x19
        mov     x1, x23
        bl      conn_respond            // -> 0 sent, 1 pending, negative on error
        tbnz    x0, #63, .Lclose
        mov     x9, x0
        sub     x2, x22, x24            // keep what the client already sent of the next one
        str     x2, [x20, #C_len]
        ldr     x10, [x20, #C_flags]
        and     x10, x10, #~CF_CONTINUED
        str     x10, [x20, #C_flags]
        mrs     x11, cntvct_el0
        cmp     x2, #0
        csel    x11, x11, xzr, ne
        str     x11, [x20, #C_start]
        cbz     x2, 3f
        mov     x0, x21
        add     x1, x21, x24
        stp     x9, x10, [sp, #-16]!
        bl      memcpy                  // forward copy: safe while dst < src
        ldp     x9, x10, [sp], #16
3:      cbnz    x23, 4f                 // Connection: close
        cbz     x9, .Lclose
        orr     x10, x10, #CF_CLOSE_AFTER
        str     x10, [x20, #C_flags]
        b       .Lidle
4:      cbnz    x9, .Lidle              // pending: the rest waits for EPOLLOUT
        b       .Lnext_request
.Lincomplete:
        mrs     x9, cntvct_el0          // slowloris: the whole request has REQUEST_TIMEOUT
        ldr     x10, [x20, #C_start]
        sub     x9, x9, x10
        la      x10, deadline
        ldr     x10, [x10]
        cmp     x9, x10
        b.lo    .Lidle
        mov     x0, #408
        b       .Lerror
.Ltoo_large:
        mov     x0, #413
.Lerror:
        mov     x1, x0
        mov     x0, x19
        bl      send_error
.Lclose:
        mov     x0, x19
        bl      conn_close
.Lidle:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// conn_respond(x0 fd, x1 keepalive) -> x0 = 0 sent, 1 pending, negative on error.
// What the socket would not take now is copied out of the shared buffers and sent on EPOLLOUT.
fn conn_respond
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, stream_state
        ldr     x9, [x9]
        cbnz    x9, .Lstreamed
        bl      response_send           // -> x0, and x1 = bytes left when pending
        cmp     x0, #1
        b.ne    9f
        mov     x21, x1
        mov     x0, #0
        mov     x1, x21
        mov     x2, #(PROT_READ | PROT_WRITE)
        mov     x3, #(MAP_PRIVATE | MAP_ANONYMOUS)
        mov     x4, #-1
        mov     x5, #0
        syscall SYS_mmap
        tbnz    x0, #63, 9f
        mov     x22, x0
        bl      response_copy_rest
        mov     x0, x19
        bl      conn_of
        mov     x20, x0
        str     x22, [x20, #C_out]
        str     x21, [x20, #C_out_len]
        str     xzr, [x20, #C_out_off]
        str     x21, [x20, #C_out_cap]
.Lwait_writable:
        mrs     x9, cntvct_el0
        str     x9, [x20, #C_seen]
        mov     x0, #EPOLLOUT
        mov     x1, x19
        mov     x2, x19
        bl      ep_mod
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn
.Lstreamed:                             // the head and the first chunks are already out or queued
        bl      stream_end
        la      x9, stream_failed
        ldr     x10, [x9]
        bl      stream_reset
        mov     x0, #-1
        cbnz    x10, 9b                 // the stream broke off: close the connection
        mov     x0, x19
        bl      conn_of
        mov     x20, x0
        ldr     x9, [x20, #C_out]
        mov     x0, #0
        cbz     x9, 9b
        b       .Lwait_writable

// stream_queue(x0 iov, x1 iovcnt): send bytes of a streamed response on the request's
// connection, behind anything still pending. What the socket will not take now is kept in the
// connection's pending output, which grows up to PENDING_MAX. Past that, or on a write error,
// the stream has failed: the rest of the response is dropped and the connection closed after.
fn stream_queue
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x9, stream_failed
        ldr     x9, [x9]
        cbnz    x9, 9f
        la      x9, request
        ldr     x21, [x9, #REQ_fd]
        mov     x0, x21
        bl      conn_of
        mov     x22, x0
        mov     x23, #0                 // bytes of these iovecs already sent
        ldr     x9, [x22, #C_out]
        cbz     x9, 2f
        mov     x0, x21                 // pending first, in order
        bl      pending_drain
        tbnz    x0, #63, 8f
        cbnz    x0, 5f                  // still pending: these go behind it
2:      mov     x0, x21
        mov     x1, x19
        mov     x2, x20
        syscall SYS_writev
        cmn     x0, #EAGAIN
        b.ne    3f
        mov     x0, #0
3:      tbnz    x0, #63, 8f
        mov     x23, x0
        mov     x9, #0                  // all of it?
        mov     x10, #0
4:      cmp     x9, x20
        b.hs    41f
        add     x11, x19, x9, lsl #4
        ldr     x11, [x11, #8]
        add     x10, x10, x11
        add     x9, x9, #1
        b       4b
41:     cmp     x23, x10
        b.hs    9f
5:      mov     x0, x22
        mov     x1, x19
        mov     x2, x20
        mov     x3, x23
        bl      pending_append
        cbz     x0, 9f
8:      la      x9, stream_failed
        mov     x10, #1
        str     x10, [x9]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// pending_drain(x0 fd) -> x0 = 0 when the pending output is all sent (and unmapped), 1 when
// some is left, negative on an error
fn pending_drain
        save    x19, x20
        mov     x19, x0
        bl      conn_of
        mov     x20, x0
        ldr     x1, [x20, #C_out]
        ldr     x9, [x20, #C_out_off]
        ldr     x2, [x20, #C_out_len]
        add     x1, x1, x9
        sub     x2, x2, x9
        mov     x0, x19
        syscall SYS_write
        cmn     x0, #EAGAIN
        b.eq    7f
        tbnz    x0, #63, 9f
        ldr     x9, [x20, #C_out_off]
        add     x9, x9, x0
        str     x9, [x20, #C_out_off]
        mrs     x10, cntvct_el0
        str     x10, [x20, #C_seen]
        ldr     x10, [x20, #C_out_len]
        cmp     x9, x10
        b.lo    7f
        ldr     x0, [x20, #C_out]       // all sent
        ldr     x1, [x20, #C_out_cap]
        syscall SYS_munmap
        str     xzr, [x20, #C_out]
        mov     x0, #0
        b       9f
7:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// pending_append(x0 conn, x1 iov, x2 iovcnt, x3 skip) -> x0 = 0, or 1 when it would pass
// PENDING_MAX or no memory is left. Appends the iovecs' bytes, less the first `skip`.
fn pending_append
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x9, #0                  // x23 = bytes to add
        mov     x23, #0
1:      cmp     x9, x21
        b.hs    2f
        add     x10, x20, x9, lsl #4
        ldr     x10, [x10, #8]
        add     x23, x23, x10
        add     x9, x9, #1
        b       1b
2:      sub     x23, x23, x22
        ldr     x0, [x19, #C_out]
        cbnz    x0, 4f
        mov     x24, #PENDING_MIN       // a fresh buffer
        cmp     x23, x24
        csel    x24, x23, x24, hi
        mov     x9, #PENDING_MAX
        cmp     x24, x9
        b.hi    8f
        mov     x0, #0
        mov     x1, x24
        mov     x2, #(PROT_READ | PROT_WRITE)
        mov     x3, #(MAP_PRIVATE | MAP_ANONYMOUS)
        mov     x4, #-1
        mov     x5, #0
        syscall SYS_mmap
        tbnz    x0, #63, 8f
        str     x0, [x19, #C_out]
        str     xzr, [x19, #C_out_len]
        str     xzr, [x19, #C_out_off]
        str     x24, [x19, #C_out_cap]
        b       6f
4:      ldr     x9, [x19, #C_out_off]   // drop what has been sent, keep the rest at the start
        cbz     x9, 5f
        ldr     x10, [x19, #C_out_len]
        sub     x2, x10, x9
        str     x2, [x19, #C_out_len]
        str     xzr, [x19, #C_out_off]
        add     x1, x0, x9
        bl      memcpy                  // forward: safe while dst < src
5:      ldr     x10, [x19, #C_out_len]
        add     x10, x10, x23           // needed
        ldr     x1, [x19, #C_out_cap]
        cmp     x10, x1
        b.ls    6f
        lsl     x2, x1, #1              // double it, or more if that is not enough
        cmp     x2, x10
        csel    x2, x2, x10, hs
        mov     x9, #PENDING_MAX
        cmp     x2, x9
        b.hi    8f
        mov     x24, x2
        ldr     x0, [x19, #C_out]
        mov     x3, #MREMAP_MAYMOVE
        syscall SYS_mremap
        tbnz    x0, #63, 8f
        str     x0, [x19, #C_out]
        str     x24, [x19, #C_out_cap]
6:      ldr     x24, [x19, #C_out]      // copy the iovecs in, skipping what was sent
        ldr     x9, [x19, #C_out_len]
        add     x24, x24, x9
        add     x9, x9, x23
        str     x9, [x19, #C_out_len]
7:      cbz     x21, 9f
        ldp     x1, x2, [x20], #16
        sub     x21, x21, #1
        cmp     x22, x2
        b.lo    71f
        sub     x22, x22, x2            // all of this one went out already
        b       7b
71:     add     x1, x1, x22
        sub     x2, x2, x22
        mov     x22, #0
        mov     x0, x24
        add     x24, x24, x2
        bl      memcpy
        b       7b
8:      mov     x0, #1
        b       91f
9:      mov     x0, #0
91:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// conn_writable(x0 fd): push out pending bytes; once done, go back to reading
fn conn_writable
        save    x19, x20
        mov     x19, x0
        bl      conn_of
        mov     x20, x0
        mov     x0, x19
        bl      pending_drain
        tbnz    x0, #63, 8f
        cbnz    x0, 9f                  // more to go
        ldr     x9, [x20, #C_flags]
        tbnz    x9, #1, 8f              // CF_CLOSE_AFTER
        mov     x0, #EPOLLIN
        mov     x1, x19
        mov     x2, x19
        bl      ep_mod
        mov     x0, x19                 // requests that queued up behind the big one
        bl      conn_process
        b       9f
8:      mov     x0, x19
        bl      conn_close
9:      restore x19, x20
        ret_fn

// send_error(x0 fd, x1 status): "413 | Content Too Large", best effort, Connection: close
fn send_error
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      response_reset
        mov     x0, x20
        bl      response_status
        bl      response_text
        mov     x0, x20
        bl      out_u64
        out     " | "
        mov     x0, x20
        bl      status_text
        bl      out_bytes
        mov     w0, #'\n'
        bl      out_char
        mov     x0, x19
        mov     x1, #0
        bl      response_send
        restore x19, x20
        ret_fn

// sweep(): close idle keep-alive connections and stalled writers, and 408 the slowloris
fn sweep
        save    x19, x20
        save    x21, x22
        mrs     x21, cntvct_el0
        mov     x19, #0
1:      la      x9, max_fd
        ldr     x9, [x9]
        cmp     x19, x9
        b.hi    9f
        mov     x0, x19
        bl      conn_of
        mov     x20, x0
        ldr     x9, [x20, #C_flags]
        tbz     x9, #0, 8f
        ldr     x9, [x20, #C_out]
        ldr     x10, [x20, #C_len]
        cbnz    x9, 2f
        cbnz    x10, 3f
2:      ldr     x9, [x20, #C_seen]      // idle, or a reader that stopped reading
        sub     x9, x21, x9
        la      x10, idle_ticks
        ldr     x10, [x10]
        cmp     x9, x10
        b.lo    8f
        mov     x0, x19
        bl      conn_close
        b       8f
3:      ldr     x9, [x20, #C_start]     // a request still arriving
        sub     x9, x21, x9
        la      x10, deadline
        ldr     x10, [x10]
        cmp     x9, x10
        b.lo    8f
        mov     x0, x19
        mov     x1, #408
        bl      send_error
        mov     x0, x19
        bl      conn_close
8:      add     x19, x19, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn
