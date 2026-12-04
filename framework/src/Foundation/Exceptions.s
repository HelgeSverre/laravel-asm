// framework/src/Foundation/Exceptions.s
//
// Illuminate\Foundation\Exceptions\Handler, as signal handlers.
//
//   abort(404)  ->  udf #404  ->  SIGILL. The handler reads the immediate out of the faulting
//                                 instruction: the status code is in the machine code.
//   dd()        ->  brk #0xdd ->  SIGTRAP. Dumps the register file and walks the frame chain.
//   a bad load  ->  SIGSEGV   ->  500, with the faulting address.
//   a br that lands on anything but a landing pad, with BTI enforced -> SIGILL -> 403. The
//                                 router enters controllers that way (Kernel.s): a route that
//                                 leads anywhere but a controller is forbidden by the CPU.
//
// In a request, the handler renders the error page and lands back in kernel_handle by
// resetting sp to abort_sp: a longjmp, without the jmp_buf. Code that wants to survive a throw
// of its own (queue:work, around each job) sets catch_pc, catch_sp and catch_fp: the handler
// lands there instead, with the status in x0, and clears catch_pc. That is the try/catch. A
// catch that keeps the previous catch_* aside and puts them back can nest, and throw the
// exception on with exception_rethrow (DB::transaction does).

        .include "framework/include/laravel.inc"

        .set UC_REGS, 184               // ucontext -> uc_mcontext.regs[0]
        .set UC_SP, 432
        .set UC_PC, 440
        .set UC_PSTATE, 448
        .set UC_CTX_SIZE, 464
        .set SI_ADDR, 16

        .set KIND_UDF, 1
        .set KIND_DD, 2
        .set KIND_ILL, 3
        .set KIND_SEGV, 4
        .set KIND_BTI, 5

        .bss
        .balign 8
sigact:         .skip 32
in_exception:   .skip 8
exc_kind:       .skip 8
exc_status:     .skip 8
exc_pc:         .skip 8
exc_addr:       .skip 8
exc_uctx:       .skip 8
        .global abort_message
abort_message:  .skip 16                // (ptr, len) shown on the error page
        .global abort_field
abort_field:    .skip 16                // (ptr, len) the field that failed validation
        .global catch_pc
catch_pc:       .skip 8                 // where a throw lands, or 0 for the default handling
        .global catch_sp
catch_sp:       .skip 8                 // the stack pointer it lands with
        .global catch_fp
catch_fp:       .skip 8                 // and the frame pointer: right after catch_sp, for one ldp
        .global catch_quiet
catch_quiet:    .skip 8                 // 1: a dd() that lands in the catch is not dumped there
        .balign 16
exc_ctx:        .skip UC_CTX_SIZE       // the ucontext up to the registers' end, copied

        .text

// exceptions_install(): route SIGILL, SIGTRAP, SIGSEGV, SIGBUS and SIGFPE to the handler
fn exceptions_install
        save    x19, x20
        la      x19, sigact
        la      x9, exception_handler
        str     x9, [x19]
        mov     x9, #SA_NODEFER
        orr     x9, x9, #SA_SIGINFO
        str     x9, [x19, #8]
        str     xzr, [x19, #16]
        str     xzr, [x19, #24]
        la      x20, handled_signals
1:      ldrb    w0, [x20], #1
        cbz     w0, 2f
        mov     x1, x19
        mov     x2, #0
        mov     x3, #8
        syscall SYS_rt_sigaction
        b       1b
2:      restore x19, x20
        ret_fn

// signal_ignore(x0 signo)
fn signal_ignore
        sub     sp, sp, #32
        mov     x9, #SIG_IGN
        stp     x9, xzr, [sp]
        stp     xzr, xzr, [sp, #16]
        mov     x1, sp
        mov     x2, #0
        mov     x3, #8
        syscall SYS_rt_sigaction
        add     sp, sp, #32
        ret_fn

// signal_handle(x0 signo, x1 handler)
fn signal_handle
        sub     sp, sp, #32
        stp     x1, xzr, [sp]
        stp     xzr, xzr, [sp, #16]
        mov     x1, sp
        mov     x2, #0
        mov     x3, #8
        syscall SYS_rt_sigaction
        add     sp, sp, #32
        ret_fn

// fail_validation(x0 field, x1 flen, x2 message, x3 mlen): $validator->fails() -> 422
fn fail_validation
        la      x9, abort_field
        stp     x0, x1, [x9]
        la      x9, abort_message
        stp     x2, x3, [x9]
        abort   422

// exception_handler(x0 signo, x1 siginfo, x2 ucontext). Never returns.
fn exception_handler
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x22, in_exception
        ldr     x9, [x22]
        cbnz    x9, .Ldouble_fault
        mov     x9, #1
        str     x9, [x22]

        ldr     x23, [x21, #UC_PC]
        la      x9, exc_pc
        str     x23, [x9]
        ldr     x9, [x20, #SI_ADDR]
        la      x10, exc_addr
        str     x9, [x10]
        la      x0, exc_ctx             // the registers, kept: a rethrow may dump them later,
        mov     x1, x21                 // after this frame is gone
        mov     x2, #UC_CTX_SIZE
        bl      memcpy
        la      x9, exc_uctx
        la      x10, exc_ctx
        str     x10, [x9]

        mov     x24, #500               // status
        mov     x25, #KIND_SEGV
        cmp     x19, #SIGTRAP
        b.ne    1f
        mov     x24, #200
        mov     x25, #KIND_DD
        b       3f
1:      cmp     x19, #SIGILL
        b.ne    3f
        mov     x25, #KIND_ILL
        ldr     w9, [x23]               // the faulting instruction
        lsr     w10, w9, #16
        cbnz    w10, 2f                 // udf #imm16 is 0x0000xxxx
        and     w24, w9, #0xffff
        mov     x25, #KIND_UDF
        b       3f
2:      ldr     x9, [x21, #UC_PSTATE]   // PSTATE.BTYPE as the exception found it: not 0 means an
        ubfx    x9, x9, #10, #2         // indirect branch had just landed here, on an instruction
        cbz     x9, 3f                  // that is not a landing pad. A Branch Target exception.
        mov     x24, #403
        mov     x25, #KIND_BTI
        lit     x0, x1, "This action is unauthorized."
        la      x9, abort_message
        stp     x0, x1, [x9]
3:      la      x9, exc_status
        str     x24, [x9]
        la      x9, exc_kind
        str     x25, [x9]

.Lthrow:                                // x24 the status, x25 the kind (exception_rethrow too)
        la      x9, catch_pc            // no lock or half-written journal outlives the request;
        ldr     x0, [x9]                // a transaction that a catch takes the throw into stays
        cmp     x0, #0
        cset    x0, ne
        bl      sqlite_abort_cleanup

        la      x9, catch_pc            // inside a try: land there
        ldr     x26, [x9]
        cbz     x26, 12f
        str     xzr, [x9]               // a catch takes one throw
        la      x9, catch_quiet
        ldr     x10, [x9]
        str     xzr, [x9]
        cmp     x25, #KIND_DD           // dd() still dumps, to stdout, unless the catch only
        b.ne    11f                     // cleans up and throws on (DB::transaction)
        cbnz    x10, 11f
        bl      render_dump_text
        mov     x0, #1
        bl      out_flush
11:     la      x9, in_exception
        str     xzr, [x9]
        la      x9, catch_sp
        ldp     x10, x29, [x9]
        mov     sp, x10
        mov     x0, x24
        br      x26

12:     la      x9, in_request
        ldr     x9, [x9]
        cbz     x9, .Lconsole
        la      x9, stream_state        // the status line is already out: it cannot change now
        ldr     x9, [x9]
        cbnz    x9, .Lmid_stream

        // ---- in a request: render the error and land in kernel_handle ----
        bl      out_reset
        mov     x0, x24
        bl      response_status
        cmp     x25, #KIND_DD
        b.ne    4f
        bl      response_html
        bl      render_dd_html
        b       .Lland
4:      bl      request_expects_json
        cbz     x0, 5f
        bl      response_json
        bl      render_error_json
        b       .Lland
5:      cmp     x25, #KIND_UDF          // web validation: back() with errors and old input
        b.ne    6f
        cmp     x24, #422
        b.ne    6f
        bl      session_validation_redirect
        cbnz    x0, .Lland
6:      bl      response_html
        bl      render_error_html
.Lland:
        la      x9, in_exception
        str     xzr, [x9]
        la      x9, abort_message
        stp     xzr, xzr, [x9]
        la      x9, abort_field
        stp     xzr, xzr, [x9]
        la      x9, abort_sp
        ldr     x9, [x9]
        mov     sp, x9
        b       kernel_handle_done

.Lmid_stream:                           // cut the body off: no last chunk, and the connection closes
        la      x9, stream_failed
        mov     x10, #1
        str     x10, [x9]
        bl      out_reset
        b       .Lland

        // ---- in a console command: print and exit ----
.Lconsole:
        cmp     x25, #KIND_DD
        b.ne    6f
        bl      render_dump_text
        mov     x0, #1
        bl      out_flush
        mov     x0, #0
        syscall SYS_exit_group
6:      out     "\n   ERROR  "
        la      x9, abort_message       // the message first, as artisan prints an exception's
        ldp     x0, x1, [x9]
        cbz     x0, 61f
        bl      out_bytes
        out     "\n\n   "
61:     bl      render_summary_text
        out     "\n\n"
        mov     x0, #2
        bl      out_flush
        mov     x0, #1
        syscall SYS_exit_group

.Ldouble_fault:                         // the error page itself faulted
        la      x9, in_request
        ldr     x9, [x9]
        cbz     x9, 7f
        la      x9, stream_state
        ldr     x9, [x9]
        cbnz    x9, .Lmid_stream
        bl      out_reset
        mov     x0, #500
        bl      response_status
        bl      response_text
        out     "500 | SERVER ERROR (double fault)\n"
        b       .Lland
7:      mov     x0, #70
        syscall SYS_exit_group

// exception_rethrow(): throw; inside a catch. The exception that landed there goes on as it was,
// status, kind and registers, to the catch the code had before it set its own, or to the
// default handling. Never returns.
fn exception_rethrow
        la      x9, in_exception
        mov     x10, #1
        str     x10, [x9]
        la      x9, exc_status
        ldr     x24, [x9]
        la      x9, exc_kind
        ldr     x25, [x9]
        b       .Lthrow

// out_flush(x0 fd): write out_buf to fd, then empty it
fn out_flush
        save    x19, x20
        mov     x19, x0
        la      x20, out_buf
        la      x9, out_len
        ldr     x2, [x9]
1:      cbz     x2, 2f
        mov     x0, x19
        mov     x1, x20
        str     x2, [sp, #-16]!
        syscall SYS_write
        ldr     x2, [sp], #16
        cmp     x0, #1
        b.lt    2f
        add     x20, x20, x0
        sub     x2, x2, x0
        b       1b
2:      bl      out_reset
        restore x19, x20
        ret_fn

// arm_exception(x0 status) -> x0, x1: what the CPU would have called it
fn arm_exception
        la      x9, arm_table
1:      ldr     x10, [x9]
        cbz     x10, 2f
        cmp     x10, x0
        b.eq    2f
        add     x9, x9, #24
        b       1b
2:      ldp     x0, x1, [x9, #8]
        ret_fn

// render_summary_text(): "udf #404 at UserController_show+0x2c"
fn render_summary_text
        save    x19, x20
        la      x9, exc_kind
        ldr     x19, [x9]
        cmp     x19, #KIND_UDF
        b.ne    1f
        out     "udf #"
        la      x9, exc_status
        ldr     x0, [x9]
        bl      out_u64
        b       4f
1:      cmp     x19, #KIND_DD
        b.ne    2f
        out     "brk #0xdd"
        b       4f
2:      cmp     x19, #KIND_ILL
        b.ne    21f
        out     "undefined instruction"
        b       4f
21:     cmp     x19, #KIND_BTI
        b.ne    3f
        out     "branch target exception"
        b       4f
3:      out     "data abort on "
        la      x9, exc_addr
        ldr     x0, [x9]
        bl      out_hex64
4:      out     " at "
        la      x9, exc_pc
        ldr     x0, [x9]
        bl      out_symbol
        restore x19, x20
        ret_fn

// render_error_html(): Laravel's minimal error page, with the exception class it really was
fn render_error_html
        save    x19, x20
        la      x9, exc_status
        ldr     x19, [x9]
        out     "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>"
        mov     x0, x19
        bl      status_text
        bl      out_html
        out     "</title>\n<style>body{margin:0;font-family:ui-sans-serif,system-ui,sans-serif;background:#f7fafc;color:#1a202c}.wrap{min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center}.row{display:flex;align-items:center}.code{font-size:1.125rem;padding:0 1rem;border-right:1px solid #a0aec0;letter-spacing:.05em}.msg{font-size:1.125rem;padding-left:1rem;text-transform:uppercase;letter-spacing:.05em}.exc{margin-top:2rem;font:.8rem ui-monospace,monospace;color:#718096}.detail{margin-top:.5rem;font-size:.95rem;color:#4a5568}@media (prefers-color-scheme:dark){body{background:#111827;color:#e5e7eb}.exc{color:#9ca3af}.detail{color:#d1d5db}}</style>\n</head>\n<body>\n<div class=\"wrap\">\n<div class=\"row\"><div class=\"code\">"
        mov     x0, x19
        bl      out_u64
        out     "</div><div class=\"msg\">"
        mov     x0, x19
        bl      status_text
        bl      out_html
        out     "</div></div>\n"
        bl      app_debug               // production: the status, and a 4xx message, nothing else
        mov     x20, x0
        la      x9, abort_message
        ldp     x0, x1, [x9]
        cbz     x0, 1f
        cmp     x19, #500
        ccmp    x20, #0, #0, hs         // a 5xx message only with APP_DEBUG
        b.eq    1f
        out     "<div class=\"detail\">"
        la      x9, abort_message
        ldp     x0, x1, [x9]
        bl      out_html
        out     "</div>\n"
1:      cbz     x20, 2f
        out     "<div class=\"exc\">"
        bl      render_summary_text
        out     " &middot; "
        mov     x0, x19
        bl      arm_exception
        bl      out_html
        out     "</div>\n"
2:      out     "</div>\n</body>\n</html>\n"
        restore x19, x20
        ret_fn

// render_error_json(): {"message":"Not Found","exception":"udf #404","file":"...","trace":[...]}
fn render_error_json
        save    x19, x20
        la      x9, exc_status
        ldr     x19, [x9]
        out     "{\"message\":"
        bl      app_debug               // like Laravel: a 5xx says "Server Error" outside debug
        cbnz    x0, 4f
        cmp     x19, #500
        b.hs    5f
4:      la      x9, abort_message
        ldp     x0, x1, [x9]
        cbnz    x0, 1f
5:      mov     x0, x19
        bl      status_text
1:      bl      out_json_str
        la      x9, abort_field
        ldp     x0, x1, [x9]
        cbz     x0, 2f
        out     ",\"errors\":{"
        la      x9, abort_field
        ldp     x0, x1, [x9]
        bl      out_json_str
        out     ":["
        la      x9, abort_message
        ldp     x0, x1, [x9]
        bl      out_json_str
        out     "]}"
2:      bl      app_debug
        cbz     x0, 3f
        out     ",\"exception\":\""
        bl      render_summary_text
        out     "\",\"arm\":"
        mov     x0, x19
        bl      arm_exception
        bl      out_json_str
3:      out     "}"
        restore x19, x20
        ret_fn

// render_dd_html(): dd(), dark like Symfony's VarDumper
fn render_dd_html
        out     "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<title>dd()</title>\n<style>body{margin:0;background:#18171b;color:#ff8400;font:13px/1.5 ui-monospace,Menlo,monospace}pre{margin:0;padding:1rem;white-space:pre-wrap}</style>\n</head>\n<body>\n<pre class=\"sf-dump\">"
        bl      render_dump_text
        out     "</pre>\n</body>\n</html>\n"
        ret_fn

// render_dump_text(): the register file and the frame chain
fn render_dump_text
        save    x19, x20
        save    x21, x22
        la      x9, exc_uctx
        ldr     x19, [x9]
        out     "dd() "
        bl      render_summary_text
        out     "\n\n"
        mov     x20, #0
1:      cmp     x20, #31                // x0..x30, four to a row
        b.hs    3f
        cmp     x20, #10
        b.hs    2f
        mov     w0, #' '
        bl      out_char
2:      mov     w0, #'x'
        bl      out_char
        mov     x0, x20
        bl      out_u64
        mov     w0, #' '
        bl      out_char
        add     x9, x19, #UC_REGS
        ldr     x0, [x9, x20, lsl #3]
        bl      out_hex64
        add     x20, x20, #1
        and     x9, x20, #3
        cbnz    x9, 21f
        mov     w0, #'\n'
        bl      out_char
        b       1b
21:     out     "   "
        b       1b
3:      out     "\n sp "
        ldr     x0, [x19, #UC_SP]
        bl      out_hex64
        out     "    pc "
        ldr     x0, [x19, #UC_PC]
        bl      out_hex64
        out     "    pstate "
        ldr     x0, [x19, #UC_PSTATE]
        bl      out_hex64
        out     "\n\nBacktrace (x29 frame chain):\n  #0  "
        ldr     x0, [x19, #UC_PC]
        bl      out_symbol
        mov     w0, #'\n'
        bl      out_char
        add     x9, x19, #UC_REGS
        ldr     x21, [x9, #29 * 8]      // fp
        ldr     x22, [x19, #UC_SP]
        mov     x20, #1
4:      cbz     x21, 9f
        cmp     x20, #24
        b.hs    9f
        tst     x21, #15
        b.ne    9f
        cmp     x21, x22                // frames only grow upward
        b.lo    9f
        out     "  #"
        mov     x0, x20
        bl      out_u64
        out     "  "
        ldr     x0, [x21, #8]           // saved lr
        and     x0, x0, #0xffffffffffff // strip a PAC signature, if the CPU added one
        sub     x0, x0, #4              // the bl, not the instruction after it
        bl      out_symbol
        mov     w0, #'\n'
        bl      out_char
        mov     x22, x21
        ldr     x21, [x21]
        add     x20, x20, #1
        b       4b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// out_symbol(x0 address): "UserController_show+0x2c", from the table the build links in
fn out_symbol
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, symtab_count
        ldr     x20, [x9]
        la      x21, symtab
        mov     x22, #0                 // best entry
1:      cbz     x20, 2f
        ldr     x9, [x21]
        cmp     x9, x19
        b.hi    2f
        mov     x22, x21
        add     x21, x21, #24
        sub     x20, x20, #1
        b       1b
2:      cbz     x22, 3f
        ldp     x0, x1, [x22, #8]
        bl      out_bytes
        ldr     x9, [x22]
        subs    x20, x19, x9
        b.eq    4f
        out     "+0x"
        mov     x0, x20                 // short hex offset
        mov     x21, #60
5:      lsr     x9, x0, x21
        cbnz    x9, 6f
        subs    x21, x21, #4
        b.ne    5b
6:      lsr     x9, x20, x21
        and     x9, x9, #15
        la      x10, hex_lc
        ldrb    w0, [x10, x9]
        bl      out_char
        subs    x21, x21, #4
        b.pl    6b
        b       4f
3:      mov     x0, x19
        bl      out_hex64
4:      restore x21, x22
        restore x19, x20
        ret_fn

        .section .rodata
handled_signals:
        .byte   SIGILL, SIGTRAP, SIGSEGV, SIGBUS, SIGFPE, 0
hex_lc: .ascii  "0123456789abcdef"
        .balign 8
arm_table:
        .macro  armexc code, text
        .pushsection .rodata.lit, "a"
.La\@:  .ascii  "\text"
.Lae\@:
        .popsection
        .quad   \code, .La\@, .Lae\@ - .La\@
        .endm
        armexc  200, "Breakpoint Instruction exception (EC 0x3C)"
        armexc  401, "Pointer Authentication failure (EC 0x1C)"
        armexc  403, "Branch Target exception (EC 0x0D)"
        armexc  404, "Data Abort, translation fault, level 3 (EC 0x24)"
        armexc  405, "Undefined Instruction (EC 0x00)"
        armexc  419, "Pointer Authentication failure: the CSRF token did not authenticate (EC 0x1C)"
        armexc  422, "SP Alignment fault (EC 0x26)"
        armexc  429, "WFE: wait for event"
        armexc  500, "SError interrupt (EC 0x2F)"
        armexc  503, "WFI: wait for interrupt"
        armexc  507, "Arena exhausted: 4 MiB per request ought to be enough"
        .quad   0
        .pushsection .rodata.lit, "a"
.Ldefault_exc:
        .ascii  "Undefined Instruction (EC 0x00)"
.Ldefault_exc_end:
        .popsection
        .quad   .Ldefault_exc, .Ldefault_exc_end - .Ldefault_exc
