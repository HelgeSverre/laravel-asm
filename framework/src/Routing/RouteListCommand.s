// framework/src/Routing/RouteListCommand.s
//
// php artisan route:list. Reads the `routes` section the route macros filled at link time,
// sorts by URI and prints Laravel's dotted layout. After each action: the handler's first
// instruction as the router's br sees it, `bti j` for a controller, and in red anything else,
// which the CPU refuses to enter once BTI is enforced (Http/Kernel.s).

        .include "framework/include/laravel.inc"

        .set WIDTH, 100
        .set ROW_SIZE, 24               // route, uri, uri_len
        .set ROWS_MAX, 128
        .set INSN_BTI_J, 0xd503249f
        .set INSN_BTI_JC, 0xd50324df

        .bss
        .balign 8
rows:   .skip ROW_SIZE * ROWS_MAX

        .text

        command "route:list", RouteListCommand_handle, "List all registered routes"

// cmp_str(x0 a, x1 alen, x2 b, x3 blen) -> x0 < 0, 0, > 0
leaf cmp_str
        cmp     x1, x3
        csel    x9, x1, x3, lo
1:      cbz     x9, 2f
        ldrb    w10, [x0], #1
        ldrb    w11, [x2], #1
        subs    w12, w10, w11
        b.ne    3f
        sub     x9, x9, #1
        b       1b
2:      sub     x0, x1, x3
        ret
3:      sxtw    x0, w12
        ret

// route_uri(x0 route) -> x0, x1 = "users/{user}": the group prefix and path, no leading slash
fn route_uri
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #RT_group]
        ldr     x10, [x9, #GR_prefix_len]
        ldr     x11, [x19, #RT_path_len]
        add     x0, x10, x11
        bl      arena_alloc
        mov     x20, x0
        ldr     x9, [x19, #RT_group]
        ldr     x1, [x9, #GR_prefix]
        ldr     x21, [x9, #GR_prefix_len]
        mov     x2, x21
        bl      memcpy
        add     x0, x20, x21
        ldr     x1, [x19, #RT_path]
        ldr     x22, [x19, #RT_path_len]
        mov     x2, x22
        bl      memcpy
        add     x1, x21, x22
        mov     x0, x20
        cmp     x1, #1
        b.ls    9f
        ldrb    w9, [x0]
        cmp     w9, #'/'
        b.ne    9f
        add     x0, x0, #1
        sub     x1, x1, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// out_action(x0 hname, x1 len): Api_UserController_index -> Api\UserController@index
fn out_action
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x1                 // the last underscore
1:      cbz     x21, 2f
        sub     x21, x21, #1
        ldrb    w9, [x19, x21]
        cmp     w9, #'_'
        b.ne    1b
        b       3f
2:      mov     x21, x20                // none
3:      mov     x22, #0
4:      cmp     x22, x20
        b.hs    9f
        ldrb    w0, [x19, x22]
        cmp     w0, #'_'
        b.ne    5f
        mov     w0, #'\\'
        cmp     x22, x21
        b.ne    5f
        mov     w0, #'@'
5:      bl      out_char
        add     x22, x22, #1
        b       4b
9:      restore x21, x22
        restore x19, x20
        ret_fn

controller RouteListCommand_handle
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28

        la      x19, __start_routes     // collect
        la      x20, __stop_routes
        la      x21, rows
        mov     x22, #0
1:      cmp     x19, x20
        b.hs    2f
        cmp     x22, #ROWS_MAX
        b.hs    2f
        mov     x0, x19
        bl      route_uri
        mov     x9, #ROW_SIZE
        madd    x9, x22, x9, x21
        str     x19, [x9]
        stp     x0, x1, [x9, #8]
        add     x22, x22, #1
        add     x19, x19, #RT_SIZE
        b       1b

2:      mov     x23, #1                 // insertion sort by URI, then method
3:      cmp     x23, x22
        b.hs    6f
        mov     x24, x23
4:      cbz     x24, 5f
        mov     x9, #ROW_SIZE
        madd    x25, x24, x9, x21       // row j
        sub     x26, x25, #ROW_SIZE     // row j-1
        ldp     x0, x1, [x26, #8]
        ldp     x2, x3, [x25, #8]
        bl      cmp_str
        cmp     x0, #0
        b.lt    5f
        b.gt    41f
        ldr     x9, [x26]               // same URI: GET before POST before DELETE
        ldr     x10, [x25]
        ldp     x0, x1, [x9, #RT_method]
        ldp     x2, x3, [x10, #RT_method]
        bl      method_rank
        mov     x27, x0
        mov     x0, x2
        mov     x1, x3
        bl      method_rank
        cmp     x27, x0
        b.ls    5f
41:     ldp     x9, x10, [x26]          // swap
        ldr     x11, [x26, #16]
        ldp     x12, x13, [x25]
        ldr     x14, [x25, #16]
        stp     x12, x13, [x26]
        str     x14, [x26, #16]
        stp     x9, x10, [x25]
        str     x11, [x25, #16]
        sub     x24, x24, #1
        b       4b
5:      add     x23, x23, #1
        b       3b

6:      mov     w0, #'\n'               // print
        bl      out_char
        mov     x23, #0
7:      cmp     x23, x22
        b.hs    8f
        mov     x9, #ROW_SIZE
        madd    x24, x23, x9, x21
        ldr     x25, [x24]              // the route
        out     "  "
        ldp     x0, x1, [x25, #RT_method]
        bl      out_method              // -> x0 = visible width
        mov     x9, #11
        sub     x0, x9, x0
        bl      out_spaces
        ldp     x0, x1, [x24, #8]
        bl      out_uri
        ldr     x9, [x25, #RT_handler]  // x28: 1 if the handler is a landing pad for a br
        ldr     w9, [x9]
        ldr     w10, =INSN_BTI_J
        ldr     w11, =INSN_BTI_JC
        cmp     w9, w10
        ccmp    w9, w11, #4, ne
        cset    x28, eq
        ldr     x26, [x24, #16]         // used: 2 + 11 + uri + 1 + dots + 1 + name + 3 + action
        ldr     x9, [x25, #RT_name_len] //       + 2 + "bti j" or "no bti j"
        add     x26, x26, x9
        ldr     x9, [x25, #RT_hname_len]
        add     x26, x26, x9
        add     x26, x26, #(2 + 11 + 1 + 1 + 3 + 2 + 8)
        lsl     x9, x28, #1             // "bti j" is 3 shorter
        add     x9, x9, x28
        sub     x26, x26, x9
        ldr     x9, [x25, #RT_name_len]
        cbnz    x9, 70f
        sub     x26, x26, #3            // an unnamed route: the action alone, no " › "
70:     mov     x27, #WIDTH
        subs    x27, x27, x26
        b.gt    71f
        mov     x27, #1
71:     out     " \033[90m"
72:     mov     w0, #'.'
        bl      out_char
        subs    x27, x27, #1
        b.ne    72b
        out     "\033[0m "
        ldr     x1, [x25, #RT_name_len]
        cbz     x1, 73f
        ldr     x0, [x25, #RT_name]
        bl      out_bytes
        out     " \033[90m›\033[0m "
73:     ldr     x0, [x25, #RT_hname]
        ldr     x1, [x25, #RT_hname_len]
        bl      out_action
        cbz     x28, 74f
        out     "  \033[90mbti j\033[0m\n"
        b       75f
74:     out     "  \033[31mno bti j\033[0m\n"
75:
        add     x23, x23, #1
        b       7b

8:      mov     x0, #(WIDTH - 19)       // right-aligned, like Laravel
        bl      out_spaces
        out     "\033[34mShowing ["
        mov     x0, x22
        bl      out_u64
        out     "] routes\033[0m\n\n"
        mov     x0, #0
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// method_rank(x0 method, x1 len) -> x0. Keeps x2, x3.
fn method_rank
        stp     x2, x3, [sp, #-16]!
        ldrb    w9, [x0]
        mov     x0, #0
        cmp     w9, #'G'
        b.eq    1f
        mov     x0, #1
        cmp     w9, #'P'
        b.eq    1f
        mov     x0, #2
1:      ldp     x2, x3, [sp], #16
        ret_fn

// out_method(x0 method, x1 len) -> x0 = columns used. GET also answers HEAD.
fn out_method
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        ldrb    w9, [x19]
        cmp     w9, #'G'
        b.ne    1f
        out     "\033[34mGET\033[90m|HEAD\033[0m"
        mov     x0, #8
        b       9f
1:      cmp     w9, #'D'
        b.ne    2f
        out     "\033[31m"
        b       3f
2:      out     "\033[33m"
3:      mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "\033[0m"
        mov     x0, x20
9:      restore x19, x20
        ret_fn

// out_uri(x0 uri, x1 len): {parameters} in yellow
fn out_uri
        save    x19, x20
        mov     x19, x0
        add     x20, x0, x1
1:      cmp     x19, x20
        b.hs    9f
        ldrb    w0, [x19], #1
        cmp     w0, #'{'
        b.ne    2f
        out     "\033[33m{"
        b       1b
2:      cmp     w0, #'}'
        b.ne    3f
        out     "}\033[0m"
        b       1b
3:      bl      out_char
        b       1b
9:      restore x19, x20
        ret_fn
