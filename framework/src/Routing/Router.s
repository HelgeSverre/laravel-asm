// framework/src/Routing/Router.s
//
// Illuminate\Routing\Router. Routes live in section `routes`; the linker hands us
// __start_routes and __stop_routes, so routes/web.s never has to register anything.

        .include "framework/include/laravel.inc"

        .set ALLOW_MAX, 120

        .bss
allow_buf:      .skip 128

        .text

// allow_add(x0 route, x1 len) -> x0 = len: append the route's method to allow_buf, ", "-separated
fn allow_add
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldp     x21, x22, [x19, #RT_method]
        add     x9, x20, x22
        add     x9, x9, #8              // ", " and ", HEAD"
        cmp     x9, #ALLOW_MAX
        b.hi    9f
        la      x9, allow_buf
        cbz     x20, 1f
        mov     w10, #','
        strb    w10, [x9, x20]
        add     x20, x20, #1
        mov     w10, #' '
        strb    w10, [x9, x20]
        add     x20, x20, #1
1:      add     x0, x9, x20
        mov     x1, x21
        mov     x2, x22
        add     x20, x20, x22
        bl      memcpy
        ldrb    w9, [x21]               // GET also answers HEAD
        cmp     w9, #'G'
        b.ne    9f
        la      x0, allow_buf
        add     x0, x0, x20
        lit     x1, x2, ", HEAD"
        add     x20, x20, x2
        bl      memcpy
9:      mov     x0, x20
        restore x21, x22
        restore x19, x20
        ret_fn

// route_matches(x0 pattern, x1 plen, x2 path, x3 len) -> x0 = 1 on a match.
// "{name}" captures one path segment into request params.
fn route_matches
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        add     x20, x0, x1             // pattern end
        mov     x21, x2
        add     x22, x2, x3             // path end
        la      x23, request
        str     xzr, [x23, #REQ_nparams]
1:      cmp     x19, x20
        b.hs    8f
        ldrb    w9, [x19]
        cmp     w9, #'{'
        b.eq    3f
        cmp     x21, x22
        b.hs    9f
        ldrb    w10, [x21]
        cmp     w9, w10
        b.ne    9f
        add     x19, x19, #1
        add     x21, x21, #1
        b       1b
3:      add     x24, x19, #1            // parameter name
        mov     x0, x24
        sub     x1, x20, x24
        mov     w2, #'}'
        bl      memchr
        tbnz    x0, #63, 9f
        mov     x25, x0                 // name length
        add     x19, x24, x0
        add     x19, x19, #1
        mov     x26, x21                // segment: up to '/' or the end
4:      cmp     x21, x22
        b.hs    5f
        ldrb    w10, [x21]
        cmp     w10, #'/'
        b.eq    5f
        add     x21, x21, #1
        b       4b
5:      cmp     x21, x26
        b.eq    9f                      // empty segment
        ldr     x9, [x23, #REQ_nparams]
        cmp     x9, #REQ_MAX_PARAMS
        b.hs    1b
        add     x10, x23, #REQ_params
        add     x10, x10, x9, lsl #5
        stp     x24, x25, [x10]
        sub     x11, x21, x26
        stp     x26, x11, [x10, #16]
        add     x9, x9, #1
        str     x9, [x23, #REQ_nparams]
        b       1b
8:      cmp     x21, x22
        cset    x0, eq
        b       10f
9:      mov     x0, #0
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// route_method_matches(x0 route) -> x0 = 1. GET routes also answer HEAD.
fn route_method_matches
        save    x19, x20
        mov     x19, x0
        la      x20, request
        ldr     x0, [x19, #RT_method]
        ldr     x1, [x19, #RT_method_len]
        ldr     x2, [x20, #REQ_method]
        ldr     x3, [x20, #REQ_method_len]
        bl      memeq
        cbnz    x0, 1f
        ldr     x9, [x20, #REQ_head]
        cbz     x9, 1f
        ldr     x0, [x19, #RT_method]
        ldr     x1, [x19, #RT_method_len]
        lit     x2, x3, "GET"
        bl      memeq
1:      restore x19, x20
        ret_fn

// router_match() -> x0 = route, or 0 with x1 = 404 / 405
fn router_match
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        la      x9, request
        ldr     x21, [x9, #REQ_path]
        ldr     x22, [x9, #REQ_path_len]
        cmp     x22, #1                 // /users/ is /users
        b.ls    1f
        sub     x10, x22, #1
        ldrb    w11, [x21, x10]
        cmp     w11, #'/'
        b.ne    1f
        mov     x22, x10
1:      la      x19, __start_routes
        la      x20, __stop_routes
        mov     x26, #404
        mov     x25, #0                 // bytes in allow_buf
2:      cmp     x19, x20
        b.hs    8f
        ldr     x23, [x19, #RT_group]
        ldr     x0, [x23, #GR_prefix]
        ldr     x24, [x23, #GR_prefix_len]
        cmp     x24, x22                // the group prefix, e.g. /api
        b.hi    7f
        mov     x1, x24
        mov     x2, x21
        mov     x3, x24
        bl      memeq
        cbz     x0, 7f
        add     x2, x21, x24            // the rest; "" means "/"
        sub     x3, x22, x24
        cbnz    x3, 3f
        lit     x2, x3, "/"
3:      ldr     x0, [x19, #RT_path]
        ldr     x1, [x19, #RT_path_len]
        bl      route_matches
        cbz     x0, 7f
        mov     x0, x19
        bl      route_method_matches
        cbnz    x0, 9f
        mov     x26, #405
        mov     x0, x19
        mov     x1, x25
        bl      allow_add
        mov     x25, x0
7:      add     x19, x19, #RT_SIZE
        b       2b
8:      cmp     x26, #405               // a 405 says what the path does answer to
        b.ne    81f
        lit     x0, x1, "Allow"
        la      x2, allow_buf
        mov     x3, x25
        bl      response_header
81:     mov     x0, #0
        mov     x1, x26
        b       10f
9:      mov     x0, x19
        la      x9, request
        str     x19, [x9, #REQ_route]
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// route_param(x0 name, x1 len) -> x0 value (0 if absent), x1 length, URL-decoded
fn route_param
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, request
        ldr     x22, [x21, #REQ_nparams]
        add     x21, x21, #REQ_params
1:      cbz     x22, 8f
        ldp     x0, x1, [x21]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 2f
        add     x21, x21, #32
        sub     x22, x22, #1
        b       1b
2:      ldp     x19, x20, [x21, #16]
        add     x0, x20, #1
        bl      arena_alloc
        mov     x21, x0
        mov     x1, x19
        mov     x2, x20
        bl      url_decode
        mov     x1, x0
        mov     x0, x21
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// route_find(x0 name, x1 len) -> x0 = route with that name, or 0
fn route_find
        save    x19, x20
        save    x21, x22
        mov     x21, x0
        mov     x22, x1
        la      x19, __start_routes
        la      x20, __stop_routes
1:      cmp     x19, x20
        b.hs    8f
        ldr     x0, [x19, #RT_name]
        ldr     x1, [x19, #RT_name_len]
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbnz    x0, 2f
        add     x19, x19, #RT_SIZE
        b       1b
2:      mov     x0, x19
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// route_url(x0 name, x1 len, x2 param, x3 plen) -> x0, x1 = route('users.show', $user).
// Every {placeholder} gets the one parameter. Unknown names abort with 500.
fn route_url
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x21, x2
        mov     x22, x3
        bl      route_find
        cbnz    x0, 1f
        abort   500
1:      mov     x19, x0
        ldr     x9, [x19, #RT_group]
        ldr     x10, [x9, #GR_prefix_len]
        ldr     x11, [x19, #RT_path_len]
        add     x0, x10, x11
        add     x0, x0, x22
        add     x0, x0, #8
        bl      arena_alloc
        mov     x20, x0                 // start
        mov     x23, x0                 // cursor
        ldr     x9, [x19, #RT_group]
        ldr     x1, [x9, #GR_prefix]
        ldr     x2, [x9, #GR_prefix_len]
        mov     x24, x2
        bl      memcpy
        add     x23, x23, x24
        ldr     x9, [x19, #RT_path]     // copy the pattern, substituting {..}
        ldr     x10, [x19, #RT_path_len]
        add     x10, x9, x10
2:      cmp     x9, x10
        b.hs    5f
        ldrb    w11, [x9], #1
        cmp     w11, #'{'
        b.ne    4f
3:      cmp     x9, x10                 // skip to the '}'
        b.hs    5f
        ldrb    w11, [x9], #1
        cmp     w11, #'}'
        b.ne    3b
        stp     x9, x10, [sp, #-16]!
        mov     x0, x23
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        ldp     x9, x10, [sp], #16
        add     x23, x23, x22
        b       2b
4:      strb    w11, [x23], #1
        b       2b
5:      mov     x0, x20
        sub     x1, x23, x20
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// The framework's own routes. Laravel 11: ->withRouting(health: '/up')
// ---------------------------------------------------------------------------------------------

        .pushsection .rodata.groups, "a"
        .balign 8
        .global group_none
group_none:
        .quad   0, 0, empty_mw, none_name, 0
empty_mw:
        .quad   0
none_name:
        .popsection

        get     "/up", HealthController_up, health

controller HealthController_up
        lit     x0, x1, "text/html; charset=utf-8"
        bl      response_content_type
        out     "<!DOCTYPE html><html><head><title>laravel-asm</title></head><body><p>Application up</p></body></html>\n"
        ret_fn
