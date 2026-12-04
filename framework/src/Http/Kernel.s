// framework/src/Http/Kernel.s
//
// Illuminate\Foundation\Http\Kernel. handle() sends the request through the middleware
// pipeline. Each middleware is a stack frame; `next` is a bl; the onion is the frame chain.

        .include "framework/include/laravel.inc"

        .set PIPE_MAX, 32

        .bss
        .balign 8
pipeline:       .skip PIPE_MAX * 8
pipe_idx:       .skip 8
        .global abort_sp
abort_sp:       .skip 8
        .global in_request
in_request:     .skip 8

        .text

// kernel_handle(): the request is parsed; build the response into `response` and out_buf.
// While in_request is set, a full out_buf streams out instead of being cut off.
// Saves every callee-saved register: an abort (udf) lands back here via abort_sp.
fn kernel_handle
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        la      x9, abort_sp
        mov     x10, sp
        str     x10, [x9]
        la      x9, in_request
        mov     x10, #1
        str     x10, [x9]

        bl      response_reset
        bl      stream_reset
        bl      arena_reset
        bl      view_reset
        bl      session_reset
        bl      auth_reset
        bl      method_override

        bl      router_match
        cbnz    x0, 1f
        cmp     x1, #405
        b.eq    2f
        abort   404
2:      abort   405

1:      mov     x19, x0                 // pipeline: kernel, group, route, controller
        la      x20, pipeline
        mov     x21, #0
        la      x0, kernel_middleware
        bl      pipe_push_list
        ldr     x9, [x19, #RT_group]
        ldr     x0, [x9, #GR_mw]
        bl      pipe_push_list
        ldr     x0, [x19, #RT_mw]
        bl      pipe_push_list
        ldr     x9, [x19, #RT_handler]
        str     x9, [x20, x21, lsl #3]
        add     x21, x21, #1
        str     xzr, [x20, x21, lsl #3]
        la      x9, pipe_idx
        str     xzr, [x9]
        bl      pipeline_next           // a body past 1 MiB has started streaming (out_spill)

        .global kernel_handle_done
kernel_handle_done:
        bl      db_request_end          // a transaction left open is rolled back (Txn.s)
        la      x9, in_request
        str     xzr, [x9]
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// pipe_push_list(x0 list): append a NUL-terminated list to the pipeline (x20 base, x21 count)
leaf pipe_push_list
1:      ldr     x9, [x0], #8
        cbz     x9, 2f
        cmp     x21, #PIPE_MAX - 2
        b.hs    2f
        str     x9, [x20, x21, lsl #3]
        add     x21, x21, #1
        b       1b
2:      ret

// pipeline_next(): $next($request). Calls the next middleware, or the controller.
//
// The controller, last in the pipeline, is entered with a br from x12 rather than a blr: once
// BTI is enforced, only a `bti j` (the controller macro's first instruction) accepts that branch.
// A route that leads anywhere else is a Branch Target exception, which the exception handler
// renders as 403. Middleware keeps the blr: it starts with paciasp, as every fn does.
fn pipeline_next
        la      x9, pipe_idx
        ldr     x10, [x9]
        la      x11, pipeline
        ldr     x12, [x11, x10, lsl #3]
        cbz     x12, 1f
        add     x10, x10, #1
        str     x10, [x9]
        ldr     x13, [x11, x10, lsl #3]
        cbz     x13, 2f                 // nothing after it: the controller
        blr     x12
1:      ret_fn
2:      adr     x30, 1b                 // where the controller's ret comes back to
        br      x12

// method_override(): <input name="_method" value="DELETE"> on a POST
fn method_override
        save    x19, x20
        lit     x0, x1, "POST"
        bl      request_method_is
        cbz     x0, 1f
        input   "_method"
        cbz     x0, 1f
        cmp     x1, #8
        b.hi    1f
        mov     x19, x0                 // upper-case in place (it lives in the arena)
        mov     x20, x1
        mov     x9, #0
2:      cmp     x9, x20
        b.hs    3f
        ldrb    w10, [x19, x9]
        sub     w11, w10, #'a'
        cmp     w11, #25
        b.hi    4f
        sub     w10, w10, #32
        strb    w10, [x19, x9]
4:      add     x9, x9, #1
        b       2b
3:      la      x9, request
        str     x19, [x9, #REQ_method]
        str     x20, [x9, #REQ_method_len]
1:      restore x19, x20
        ret_fn
