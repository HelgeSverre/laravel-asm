// framework/src/View/Blade.s
//
// The Blade engine. Templates are embedded verbatim (.incbin, see tools/views.sh) and
// interpreted on every render: no compiled cache, because there is nothing to compile to.
//
//   {{ $expr }}  {!! $expr !!}  {{-- comment --}}  @@ escapes
//   @extends @section @endsection @yield @include
//   @if @else @endif  @foreach @endforeach  @forelse @empty @endforelse
//   @auth @else @endauth  @guest @else @endguest
//   @csrf @method @json @dd
//
// Expressions: $var, $var->attribute, $loop->iteration|index|count|first|last, 'strings',
// numbers, csrf_token(), count($c), route('name', $param), session('key'), config('app.name'),
// now(), elapsed(), auth()->check()|guest()|id()|user(), auth()->user()->attribute.
// In @if, a leading ! negates.

        .include "framework/include/laravel.inc"

        .set VT_NULL, 0
        .set VT_FIELD, 5                // a = record, b = field descriptor
        .set VT_LOOP, 6                 // a = index, b = count
        .set VT_NOW, 7
        .set VT_ELAPSED, 8

        .set VAR_SIZE, 48               // name, name_len, type, a, b, c
        .set VAR_MAX, 64
        .set SEC_SIZE, 40               // name, name_len, ptr, len, literal
        .set SEC_MAX, 16

        .bss
        .balign 8
vars:           .skip VAR_SIZE * VAR_MAX
nvars:          .skip 8
sections:       .skip SEC_SIZE * SEC_MAX
nsections:      .skip 8

        .text

leaf view_reset
        la      x9, nvars
        str     xzr, [x9]
        la      x9, nsections
        str     xzr, [x9]
        ret

// view_share(x0 name, x1 len, x2 type, x3 a, x4 b, x5 c): view(...)->with('name', $value)
leaf view_share
        la      x9, nvars
        ldr     x10, [x9]
        cmp     x10, #VAR_MAX
        b.hs    1f
        mov     x11, #VAR_SIZE
        la      x12, vars
        madd    x12, x10, x11, x12
        stp     x0, x1, [x12]
        stp     x2, x3, [x12, #16]
        stp     x4, x5, [x12, #32]
        add     x10, x10, #1
        str     x10, [x9]
1:      ret

// view_lookup(x0 name, x1 len) -> x0 = variable entry, or 0. The newest binding wins.
fn view_lookup
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, nvars
        ldr     x21, [x9]
1:      cbz     x21, 8f
        sub     x21, x21, #1
        mov     x9, #VAR_SIZE
        la      x22, vars
        madd    x22, x21, x9, x22
        ldp     x0, x1, [x22]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 1b
        mov     x0, x22
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// view_find(x0 name, x1 len) -> x0 = src, x1 = len. A missing view aborts with 500.
fn view_find
        save    x19, x20
        save    x21, x22
        mov     x21, x0
        mov     x22, x1
        la      x19, __start_views
        la      x20, __stop_views
1:      cmp     x19, x20
        b.hs    8f
        ldp     x0, x1, [x19, #VW_name]
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbnz    x0, 2f
        add     x19, x19, #VW_SIZE
        b       1b
2:      ldp     x0, x1, [x19, #VW_src]
        restore x21, x22
        restore x19, x20
        ret_fn
8:      lit     x0, x1, "View not found."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

// view_render(x0 name, x1 len): return view('name');
fn view_render
        bl      view_find
        bl      render_template
        ret_fn

// ---------------------------------------------------------------------------------------------
// Scanning helpers
// ---------------------------------------------------------------------------------------------

// skip_ws(x0 p, x1 end) -> x0
leaf skip_ws
1:      cmp     x0, x1
        b.hs    2f
        ldrb    w9, [x0]
        cmp     w9, #' '
        b.eq    3f
        cmp     w9, #'\n'
        b.eq    3f
        cmp     w9, #'\t'
        b.eq    3f
        cmp     w9, #'\r'
        b.ne    2f
3:      add     x0, x0, #1
        b       1b
2:      ret

// ident_len(x0 p, x1 end) -> x0 = length of [A-Za-z0-9_.] at p
leaf ident_len
        mov     x9, x0
1:      cmp     x9, x1
        b.hs    2f
        ldrb    w10, [x9]
        orr     w11, w10, #0x20
        sub     w11, w11, #'a'
        cmp     w11, #25
        b.ls    3f
        sub     w11, w10, #'0'
        cmp     w11, #9
        b.ls    3f
        cmp     w10, #'_'
        b.eq    3f
        b       2f
3:      add     x9, x9, #1
        b       1b
2:      sub     x0, x9, x0
        ret

// close_paren(x0 p (at '('), x1 end) -> x0 = pointer to the matching ')', or 0
leaf close_paren
        mov     w12, #0                 // depth
        mov     w13, #0                 // inside quote char, or 0
1:      cmp     x0, x1
        b.hs    9f
        ldrb    w9, [x0]
        cbz     w13, 2f
        cmp     w9, w13
        b.ne    5f
        mov     w13, #0
        b       5f
2:      cmp     w9, #0x27               // '
        b.eq    3f
        cmp     w9, #'"'
        b.ne    4f
3:      mov     w13, w9
        b       5f
4:      cmp     w9, #'('
        b.ne    6f
        add     w12, w12, #1
        b       5f
6:      cmp     w9, #')'
        b.ne    5f
        subs    w12, w12, #1
        b.eq    7f
5:      add     x0, x0, #1
        b       1b
7:      ret
9:      mov     x0, #0
        ret

// string_arg(x0 p, x1 end) -> x0 = ptr, x1 = len, x2 = after the closing quote (x0 = 0 if none)
fn string_arg
        bl      skip_ws
        cmp     x0, x1
        b.hs    9f
        ldrb    w9, [x0]
        cmp     w9, #0x27
        b.eq    1f
        cmp     w9, #'"'
        b.ne    9f
1:      add     x10, x0, #1
        mov     x11, x10
2:      cmp     x11, x1
        b.hs    9f
        ldrb    w12, [x11]
        cmp     w12, w9
        b.eq    3f
        add     x11, x11, #1
        b       2b
3:      mov     x0, x10
        sub     x1, x11, x10
        add     x2, x11, #1
        ret_fn
9:      mov     x0, #0
        mov     x1, #0
        mov     x2, #0
        ret_fn

// trimmed(x0 p, x1 end) -> x0, x1 = the range without surrounding whitespace
fn trimmed
        str     x1, [sp, #-16]!
        bl      skip_ws
        ldr     x1, [sp], #16
1:      cmp     x1, x0
        b.ls    2f
        ldrb    w9, [x1, #-1]
        cmp     w9, #' '
        b.eq    3f
        cmp     w9, #'\n'
        b.ne    2f
3:      sub     x1, x1, #1
        b       1b
2:      sub     x1, x1, x0
        ret_fn

// cond_depth(x0 name, x1 len) -> x0 = +1 for @if, @auth and @guest, -1 for the directives that
// close them, else 0. An @else belongs to the innermost of these blocks.
fn cond_depth
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, cond_directives
1:      ldp     x2, x3, [x21]
        cbz     x2, 8f
        mov     x0, x19
        mov     x1, x20
        bl      memeq
        cbnz    x0, 2f
        add     x21, x21, #24
        b       1b
2:      ldr     x0, [x21, #16]
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// find_directive(x0 p, x1 end, x2 open, x3 olen, x4 close, x5 clen, x6 mid, x7 mlen)
//   -> x0 = '@' of the matching close (0 if none), x1 = '@' of a depth-0 mid (0 if none).
// A mid inside a nested @if, @auth or @guest belongs to that block, not this one.
fn find_directive
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        sub     sp, sp, #16             // [sp] the identifier's length, [sp, #8] cond_depth
        str     xzr, [sp, #8]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        mov     x26, x7
        mov     x27, #0                 // depth
        mov     x28, #0                 // mid
1:      cmp     x19, x20
        b.hs    8f
        ldrb    w9, [x19]
        cmp     w9, #'@'
        b.eq    2f
        add     x19, x19, #1
        b       1b
2:      add     x0, x19, #1
        mov     x1, x20
        bl      ident_len
        str     x0, [sp]                // identifier length
        mov     x1, x0
        add     x0, x19, #1
        bl      cond_depth
        ldr     x9, [sp, #8]
        add     x9, x9, x0
        str     x9, [sp, #8]
        add     x0, x19, #1
        ldr     x1, [sp]
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbz     x0, 3f
        add     x27, x27, #1
        b       7f
3:      add     x0, x19, #1
        ldr     x1, [sp]
        mov     x2, x23
        mov     x3, x24
        bl      memeq
        cbz     x0, 4f
        cbz     x27, 9f                 // the close we were looking for
        sub     x27, x27, #1
        b       7f
4:      cbnz    x27, 7f
        cbnz    x28, 7f
        cbz     x26, 7f
        ldr     x9, [sp, #8]
        cbnz    x9, 7f                  // inside another conditional block
        add     x0, x19, #1
        ldr     x1, [sp]
        mov     x2, x25
        mov     x3, x26
        bl      memeq
        cbz     x0, 7f
        mov     x28, x19
7:      ldr     x9, [sp]
        add     x19, x19, #1
        add     x19, x19, x9
        b       1b
8:      mov     x0, #0
        mov     x1, x28
        b       10f
9:      mov     x0, x19
        mov     x1, x28
10:     add     sp, sp, #16
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Expressions
// ---------------------------------------------------------------------------------------------

// prefix_is(x0 p, x1 end, x2 lit, x3 llen) -> x0 = 1 if [p, end) starts with lit
fn prefix_is
        sub     x9, x1, x0
        cmp     x9, x3
        b.lo    1f
        mov     x1, x3
        bl      memeq
        ret_fn
1:      mov     x0, #0
        ret_fn

        .macro  if_prefix text, label
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "\text"
        bl      prefix_is
        cbnz    x0, \label
        .endm

// eval(x0 p, x1 end) -> x0 = type, x1..x3 = value
fn eval
        save    x19, x20
        save    x21, x22
        save    x23, x24
        bl      trimmed
        mov     x19, x0
        add     x20, x0, x1
        cmp     x19, x20
        b.hs    .Lnull
        ldrb    w9, [x19]
        cmp     w9, #'$'
        b.eq    .Lvariable
        cmp     w9, #0x27
        b.eq    .Lstring
        cmp     w9, #'"'
        b.eq    .Lstring
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    .Lnumber
        if_prefix "csrf_token()", .Lcsrf
        if_prefix "count(", .Lcount
        if_prefix "route(", .Lroute
        if_prefix "session(", .Lsession
        if_prefix "config(", .Lconfig
        if_prefix "now()", .Lnow
        if_prefix "elapsed()", .Lelapsed
        if_prefix "old(", .Lold
        if_prefix "auth()->", .Lauth
        b       .Lnull

.Lvariable:
        add     x19, x19, #1
        mov     x0, x19
        mov     x1, x20
        bl      ident_len
        mov     x21, x0
        mov     x0, x19
        mov     x1, x21
        bl      view_lookup
        cbz     x0, .Lnull
        mov     x22, x0                 // the variable
        add     x19, x19, x21
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "->"
        bl      prefix_is
        cbz     x0, .Lwhole
        add     x19, x19, #2            // $var->attribute
        mov     x0, x19
        mov     x1, x20
        bl      ident_len
        mov     x21, x0
        ldr     x9, [x22, #16]
        cmp     x9, #VT_RECORD
        b.eq    .Lattribute
        cmp     x9, #VT_LOOP
        b.eq    .Lloop
        b       .Lnull
.Lattribute:
        ldp     x23, x24, [x22, #24]    // record, model
.Lattribute_of:                         // x23 record, x24 model, x19/x21 the attribute's name
        mov     x0, x24
        mov     x1, x19
        mov     x2, x21
        bl      model_field
        cbz     x0, .Lnull
        mov     x2, x0
        mov     x1, x23
        mov     x0, #VT_FIELD
        b       .Lout
.Lloop:
        ldp     x23, x24, [x22, #24]    // index, count
        mov     x0, x19
        mov     x1, x21
        lit     x2, x3, "iteration"
        bl      memeq
        cbz     x0, 1f
        add     x1, x23, #1
        b       .Lint
1:      mov     x0, x19
        mov     x1, x21
        lit     x2, x3, "count"
        bl      memeq
        cbz     x0, 2f
        mov     x1, x24
        b       .Lint
2:      mov     x0, x19
        mov     x1, x21
        lit     x2, x3, "first"
        bl      memeq
        cbz     x0, 3f
        cmp     x23, #0
        cset    x1, eq
        b       .Lint
3:      mov     x0, x19
        mov     x1, x21
        lit     x2, x3, "last"
        bl      memeq
        cbz     x0, 4f
        add     x9, x23, #1
        cmp     x9, x24
        cset    x1, eq
        b       .Lint
4:      mov     x1, x23                 // index
        b       .Lint
.Lwhole:
        ldr     x0, [x22, #16]
        ldp     x1, x2, [x22, #24]
        ldr     x3, [x22, #40]
        b       .Lout
.Lstring:
        mov     x0, x19
        mov     x1, x20
        bl      string_arg
        cbz     x2, .Lnull
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lnumber:
        mov     x0, x19
        sub     x1, x20, x19
        bl      dec_to_u64
        mov     x1, x0
        b       .Lint
.Lcsrf:
        bl      session_token
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lcount:
        add     x0, x19, #6
        sub     x1, x20, #1             // drop the ')'
        bl      eval
        cmp     x0, #VT_COLLECTION
        b.ne    .Lnull
        mov     x1, x2
        b       .Lint
.Lroute:
        add     x0, x19, #6             // route('name' [, $param])
        mov     x1, x20
        bl      string_arg
        cbz     x0, .Lnull
        mov     x21, x0
        mov     x22, x1
        mov     x0, x2
        mov     x1, x20
        bl      skip_ws
        mov     x23, #0                 // the parameter, as text
        mov     x24, #0
        ldrb    w9, [x0]
        cmp     w9, #','
        b.ne    5f
        add     x0, x0, #1
        sub     x1, x20, #1
        bl      eval
        bl      value_text
        mov     x23, x0
        mov     x24, x1
5:      mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        mov     x3, x24
        bl      route_url
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lsession:
        add     x0, x19, #8
        mov     x1, x20
        bl      string_arg
        cbz     x0, .Lnull
        bl      session_flash_get
        cbz     x0, .Lnull
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lconfig:
        bl      app_name                // config('app.name') is the only config there is
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lold:
        add     x0, x19, #4
        mov     x1, x20
        bl      string_arg
        cbz     x0, .Lnull
        bl      session_old
        cbz     x0, .Lnull
        mov     x2, x1
        mov     x1, x0
        mov     x0, #VT_STRING
        b       .Lout
.Lauth:
        add     x19, x19, #8            // auth()->
        if_prefix "check()", .Lauth_check
        if_prefix "guest()", .Lauth_guest
        if_prefix "id()", .Lauth_id
        if_prefix "user()", .Lauth_user
        b       .Lnull
.Lauth_check:
        bl      auth_check
        mov     x1, x0
        b       .Lint
.Lauth_guest:
        bl      auth_check
        eor     x1, x0, #1
        b       .Lint
.Lauth_id:
        bl      auth_id
        cbz     x0, .Lnull              // a guest's id is null
        mov     x1, x0
        b       .Lint
.Lauth_user:
        add     x19, x19, #6
        bl      auth_user
        cbz     x0, .Lnull
        mov     x23, x0
        la      x9, auth_provider
        ldr     x24, [x9, #AP_model]
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "->"
        bl      prefix_is
        cbz     x0, 6f
        add     x19, x19, #2            // auth()->user()->attribute
        mov     x0, x19
        mov     x1, x20
        bl      ident_len
        mov     x21, x0
        b       .Lattribute_of
6:      mov     x0, #VT_RECORD
        mov     x1, x23
        mov     x2, x24
        b       .Lout
.Lnow:
        mov     x0, #VT_NOW
        b       .Lout
.Lelapsed:
        mov     x0, #VT_ELAPSED
        b       .Lout
.Lint:
        mov     x0, #VT_INT
        b       .Lout
.Lnull:
        mov     x0, #VT_NULL
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
.Lout:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// value_text(x0 type, x1..x3 value) -> x0, x1 = the value as text (for route parameters)
fn value_text
        save    x19, x20
        cmp     x0, #VT_STRING
        b.ne    1f
        mov     x0, x1
        mov     x1, x2
        b       9f
1:      cmp     x0, #VT_INT
        b.eq    3f
        cmp     x0, #VT_RECORD          // a model becomes its key
        b.ne    2f
        ldr     x1, [x1, #REC_id]
        b       3f
2:      cmp     x0, #VT_FIELD
        b.ne    8f
        ldr     x9, [x2, #FD_offset]
        ldr     x10, [x2, #FD_type]
        cmp     x10, #FT_STRING
        b.eq    4f
        ldr     x1, [x1, x9]
3:      mov     x19, x1
        mov     x0, #24
        bl      arena_alloc
        mov     x20, x0
        mov     x0, x19
        mov     x1, x20
        bl      u64_to_dec
        mov     x1, x0
        mov     x0, x20
        b       9f
4:      mov     x0, x1
        mov     x1, x9
        ldr     x2, [x2, #FD_size]
        bl      record_get
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// truthy(x0 type, x1..x3 value) -> x0
fn truthy
        cmp     x0, #VT_NULL
        b.eq    8f
        cmp     x0, #VT_STRING
        b.eq    1f
        cmp     x0, #VT_INT
        b.eq    2f
        cmp     x0, #VT_COLLECTION
        b.eq    3f
        cmp     x0, #VT_FIELD
        b.eq    4f
        mov     x0, #1
        ret_fn
1:      cmp     x2, #0
        cset    x0, ne
        ret_fn
2:      cmp     x1, #0
        cset    x0, ne
        ret_fn
3:      cmp     x2, #0
        cset    x0, ne
        ret_fn
4:      bl      value_text
        cmp     x1, #0
        cset    x0, ne
        ret_fn
8:      mov     x0, #0
        ret_fn

// out_value(x0 type, x1..x3 value, x4 raw): {{ }} escapes, {!! !!} does not
fn out_value
        save    x19, x20
        mov     x19, x4
        cmp     x0, #VT_STRING
        b.ne    1f
        mov     x0, x1
        mov     x1, x2
        cbnz    x19, 11f
        bl      out_html
        b       9f
11:     bl      out_bytes
        b       9f
1:      cmp     x0, #VT_INT
        b.ne    2f
        mov     x0, x1
        bl      out_u64
        b       9f
2:      cmp     x0, #VT_FIELD
        b.ne    3f
        mov     x0, x1
        mov     x1, x2
        mov     x2, #0
        bl      out_field
        b       9f
3:      cmp     x0, #VT_RECORD
        b.ne    4f
        mov     x0, x2
        bl      model_json
        b       9f
4:      cmp     x0, #VT_COLLECTION
        b.ne    5f
        mov     x0, x3
        bl      collection_json
        b       9f
5:      cmp     x0, #VT_NOW
        b.ne    6f
        bl      now
        bl      out_datetime
        b       9f
6:      cmp     x0, #VT_ELAPSED
        b.ne    9f
        bl      hrtime                  // microseconds since the request line arrived
        la      x9, request
        ldr     x10, [x9, #REQ_start_ns]
        sub     x0, x0, x10
        mov     x9, #1000
        udiv    x0, x0, x9
        bl      out_u64
        out     " µs"
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------------------------

// render_template(x0 src, x1 len): handles @extends, then renders
fn render_template
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        add     x20, x0, x1
        mov     x0, x19
        mov     x1, x20
        bl      skip_ws
        mov     x21, x0
        mov     x1, x20
        lit     x2, x3, "@extends("
        bl      prefix_is
        cbz     x0, 8f
        add     x0, x21, #9             // the layout's name
        mov     x1, x20
        bl      string_arg
        cbz     x0, 8f
        mov     x21, x0
        mov     x22, x1
        mov     x0, x2
        mov     x1, x20
        bl      collect_sections
        mov     x0, x21
        mov     x1, x22
        bl      view_find
        bl      render_template
        b       9f
8:      mov     x0, x19
        mov     x1, x20
        bl      render_range
9:      restore x21, x22
        restore x19, x20
        ret_fn

// collect_sections(x0 p, x1 end): register every @section of a child view
fn collect_sections
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
1:      mov     x0, x19
        sub     x1, x20, x19
        lit     x2, x3, "@section("
        bl      memfind
        tbnz    x0, #63, 9f
        add     x19, x19, x0
        add     x0, x19, #9
        mov     x1, x20
        bl      string_arg
        cbz     x0, 9f
        mov     x21, x0                 // name
        mov     x22, x1
        mov     x0, x2
        mov     x1, x20
        bl      skip_ws
        ldrb    w9, [x0]
        cmp     w9, #','
        b.ne    2f
        add     x0, x0, #1              // @section('title', 'Users')
        mov     x1, x20
        bl      string_arg
        cbz     x0, 9f
        mov     x23, x2
        mov     x2, x0
        mov     x3, x1
        mov     x0, x21
        mov     x1, x22
        mov     x4, #1
        bl      section_add
        mov     x19, x23
        b       1b
2:      add     x23, x0, #1             // body: after the ')' up to @endsection
        mov     x0, x23
        sub     x1, x20, x23
        lit     x2, x3, "@endsection"
        bl      memfind
        tbnz    x0, #63, 9f
        add     x24, x23, x0
        mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        sub     x3, x24, x23
        mov     x4, #0
        bl      section_add
        add     x19, x24, #11
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// section_add(x0 name, x1 len, x2 ptr, x3 len, x4 literal)
leaf section_add
        la      x9, nsections
        ldr     x10, [x9]
        cmp     x10, #SEC_MAX
        b.hs    1f
        mov     x11, #SEC_SIZE
        la      x12, sections
        madd    x12, x10, x11, x12
        stp     x0, x1, [x12]
        stp     x2, x3, [x12, #16]
        str     x4, [x12, #32]
        add     x10, x10, #1
        str     x10, [x9]
1:      ret

// section_find(x0 name, x1 len) -> x0 = section entry, or 0 (the child's comes first)
fn section_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, nsections
        ldr     x21, [x9]
        la      x22, sections
1:      cbz     x21, 8f
        ldp     x0, x1, [x22]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 2f
        add     x22, x22, #SEC_SIZE
        sub     x21, x21, #1
        b       1b
2:      mov     x0, x22
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// render_range(x0 p, x1 end)
fn render_range
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
.Lscan:
        mov     x21, x19
1:      cmp     x19, x20
        b.hs    2f
        ldrb    w9, [x19]
        cmp     w9, #'{'
        b.eq    2f
        cmp     w9, #'@'
        b.eq    2f
        add     x19, x19, #1
        b       1b
2:      mov     x0, x21
        sub     x1, x19, x21
        bl      out_bytes
        cmp     x19, x20
        b.hs    .Ldone
        ldrb    w9, [x19]
        cmp     w9, #'@'
        b.eq    .Lat

        // '{'
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "{{--"
        bl      prefix_is
        cbnz    x0, .Lcomment
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "{{"
        bl      prefix_is
        cbnz    x0, .Lecho
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "{!!"
        bl      prefix_is
        cbnz    x0, .Lraw
        mov     w0, #'{'
        bl      out_char
        add     x19, x19, #1
        b       .Lscan
.Lcomment:
        mov     x0, x19
        sub     x1, x20, x19
        lit     x2, x3, "--}}"
        bl      memfind
        tbnz    x0, #63, .Ldone
        add     x19, x19, x0
        add     x19, x19, #4
        b       .Lscan
.Lecho:
        add     x21, x19, #2
        mov     x0, x21
        sub     x1, x20, x21
        lit     x2, x3, "}}"
        bl      memfind
        tbnz    x0, #63, .Ldone
        add     x22, x21, x0
        mov     x0, x21
        mov     x1, x22
        bl      eval
        mov     x4, #0
        bl      out_value
        add     x19, x22, #2
        b       .Lscan
.Lraw:
        add     x21, x19, #3
        mov     x0, x21
        sub     x1, x20, x21
        lit     x2, x3, "!!}"
        bl      memfind
        tbnz    x0, #63, .Ldone
        add     x22, x21, x0
        mov     x0, x21
        mov     x1, x22
        bl      eval
        mov     x4, #1
        bl      out_value
        add     x19, x22, #3
        b       .Lscan
.Lat:
        add     x9, x19, #1
        cmp     x9, x20
        b.hs    3f
        ldrb    w10, [x9]
        cmp     w10, #'@'               // @@ is a literal @
        b.ne    4f
        add     x19, x19, #1
3:      mov     w0, #'@'
        bl      out_char
        add     x19, x19, #1
        b       .Lscan
4:      mov     x0, x19
        mov     x1, x20
        bl      directive
        cbnz    x0, 5f
        mov     w0, #'@'                // not a directive: an email address, say
        bl      out_char
        add     x19, x19, #1
        b       .Lscan
5:      mov     x19, x0
        b       .Lscan
.Ldone:
        restore x21, x22
        restore x19, x20
        ret_fn

// directive(x0 at, x1 end) -> x0 = where to continue, or 0 if this is no directive
fn directive
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        add     x0, x19, #1
        bl      ident_len
        mov     x21, x0
        la      x22, directives
1:      ldr     x0, [x22]
        cbz     x0, 8f
        ldr     x1, [x22, #8]
        add     x2, x19, #1
        mov     x3, x21
        bl      memeq
        cbnz    x0, 2f
        add     x22, x22, #24
        b       1b
2:      add     x0, x19, #1             // handler(after the name, end)
        add     x0, x0, x21
        mov     x1, x20
        ldr     x9, [x22, #16]
        blr     x9
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// paren_args(x0 p, x1 end) -> x0 = inside start, x1 = inside end, x2 = after ')'. x0 = 0 if none.
fn paren_args
        save    x19, x20
        mov     x20, x1
        bl      skip_ws
        cmp     x0, x20
        b.hs    9f
        ldrb    w9, [x0]
        cmp     w9, #'('
        b.ne    9f
        mov     x19, x0
        mov     x1, x20
        bl      close_paren
        cbz     x0, 9f
        mov     x1, x0
        add     x2, x0, #1
        add     x0, x19, #1
        b       10f
9:      mov     x0, #0
10:     restore x19, x20
        ret_fn

// ---- directives: (x0 after the name, x1 end) -> x0 = where to continue ----

fn d_csrf
        save    x19, x20
        mov     x19, x0
        out     "<input type=\"hidden\" name=\"_token\" value=\""
        bl      session_token
        bl      out_bytes
        out     "\" autocomplete=\"off\">"
        mov     x0, x19
        restore x19, x20
        ret_fn

fn d_method
        save    x19, x20
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        bl      string_arg
        cbz     x0, 9f
        mov     x20, x1
        str     x0, [sp, #-16]!
        out     "<input type=\"hidden\" name=\"_method\" value=\""
        ldr     x0, [sp], #16
        mov     x1, x20
        bl      out_html
        out     "\">"
        mov     x0, x19
        b       10f
9:      mov     x0, #0
10:     restore x19, x20
        ret_fn

fn d_json
        save    x19, x20
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        la      x9, json_hex_tags       // Blade's @json is safe inside HTML
        mov     x10, #1
        str     x10, [x9]
        bl      eval
        cmp     x0, #VT_RECORD
        b.ne    1f
        mov     x0, x2
        bl      model_json
        b       8f
1:      cmp     x0, #VT_COLLECTION
        b.ne    2f
        mov     x0, x3
        bl      collection_json
        b       8f
2:      cmp     x0, #VT_STRING
        b.ne    3f
        mov     x0, x1
        mov     x1, x2
        bl      out_json_str
        b       8f
3:      cmp     x0, #VT_INT
        b.ne    4f
        mov     x0, x1
        bl      out_u64
        b       8f
4:      out     "null"
8:      la      x9, json_hex_tags
        str     xzr, [x9]
        mov     x0, x19
        b       10f
9:      mov     x0, #0
10:     restore x19, x20
        ret_fn

// @dd($user): the value lands in x0..x3, then brk
fn d_dd
        bl      paren_args
        cbz     x0, 1f
        bl      eval
        dd
1:      ret_fn

fn d_yield
        save    x19, x20
        save    x21, x22
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        mov     x20, x1
        bl      string_arg              // the name
        cbz     x0, 9f
        mov     x21, x2
        bl      section_find
        cbz     x0, 3f
        ldp     x9, x10, [x0, #16]
        ldr     x11, [x0, #32]
        cbz     x11, 2f
        mov     x0, x9                  // a literal: escaped
        mov     x1, x10
        bl      out_html
        b       8f
2:      mov     x0, x9                  // a body: rendered here, with our variables
        add     x1, x9, x10
        bl      render_range
        b       8f
3:      mov     x0, x21                 // @yield('title', 'default')
        mov     x1, x20
        bl      skip_ws
        ldrb    w9, [x0]
        cmp     w9, #','
        b.ne    8f
        add     x0, x0, #1
        mov     x1, x20
        bl      string_arg
        cbz     x0, 8f
        bl      out_html
8:      mov     x0, x19
        b       10f
9:      mov     x0, #0
10:     restore x21, x22
        restore x19, x20
        ret_fn

fn d_include
        save    x19, x20
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        bl      string_arg
        cbz     x0, 9f
        bl      view_find
        bl      render_template
        mov     x0, x19
        b       10f
9:      mov     x0, #0
10:     restore x19, x20
        ret_fn

// @section / @endsection outside a child view: nothing to print
fn d_skip
        ret_fn

fn d_skip_args
        save    x19, x20
        mov     x19, x0
        bl      paren_args
        cbz     x0, 1f
        mov     x0, x2
        b       2f
1:      mov     x0, x19
2:      restore x19, x20
        ret_fn

// @if (expr) ... @else ... @endif
fn d_if
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x20, x1
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2                 // the body starts after ')'
        mov     x21, #0                 // negate?
        bl      skip_ws
        ldrb    w9, [x0]
        cmp     w9, #'!'
        b.ne    1f
        mov     x21, #1
        add     x0, x0, #1
1:      bl      eval
        bl      truthy
        eor     x22, x0, x21            // take the first branch?
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "if"
        lit     x4, x5, "endif"
        lit     x6, x7, "else"
        bl      find_directive
        cbz     x0, 9f
        mov     x23, x0                 // @endif
        mov     x24, x1                 // @else, or 0
        cbz     x22, 2f
        mov     x0, x19                 // the if branch
        cmp     x24, #0
        csel    x1, x24, x23, ne
        bl      render_range
        b       8f
2:      cbz     x24, 8f
        add     x0, x24, #5             // the else branch
        mov     x1, x23
        bl      render_range
8:      add     x0, x23, #6             // after @endif
        b       10f
9:      mov     x0, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// @auth ... @else ... @endauth: the first part for a logged-in user. @auth('web') names the
// guard; there is only the one.
fn d_auth
        mov     x2, #1
        lit     x3, x4, "auth"
        lit     x5, x6, "endauth"
        bl      auth_block
        ret_fn

// @guest ... @else ... @endguest: the first part for a guest
fn d_guest
        mov     x2, #0
        lit     x3, x4, "guest"
        lit     x5, x6, "endguest"
        bl      auth_block
        ret_fn

// auth_block(x0 after the name, x1 end, x2 1 = @auth / 0 = @guest, x3 open, x4 olen, x5 close,
// x6 clen) -> x0 = after the closing directive
fn auth_block
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        bl      paren_args              // ('web'), if there is one
        cbz     x0, 1f
        mov     x19, x2
1:      bl      auth_check
        eor     x26, x0, x21
        eor     x26, x26, #1            // take the first part?
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        mov     x3, x23
        mov     x4, x24
        mov     x5, x25
        lit     x6, x7, "else"
        bl      find_directive
        cbz     x0, 9f
        mov     x22, x0                 // the closing directive
        mov     x23, x1                 // @else, or 0
        cbz     x26, 2f
        mov     x0, x19                 // the first part
        cmp     x23, #0
        csel    x1, x23, x22, ne
        bl      render_range
        b       8f
2:      cbz     x23, 8f
        add     x0, x23, #5             // the @else part
        mov     x1, x22
        bl      render_range
8:      add     x0, x22, #1             // after the closing directive
        add     x0, x0, x25
        b       10f
9:      mov     x0, #0
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// loop_parse(x0 inside, x1 inside_end) -> x0 type .. x3 (the collection), x4 = var name, x5 = len
fn loop_parse
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        sub     x1, x20, x19
        lit     x2, x3, " as $"
        bl      memfind
        tbnz    x0, #63, 9f
        add     x21, x19, x0            // " as $"
        add     x22, x21, #5            // the loop variable's name
        mov     x0, x22
        mov     x1, x20
        bl      ident_len
        str     x0, [sp, #-16]!
        mov     x0, x19
        mov     x1, x21
        bl      eval
        ldr     x5, [sp], #16
        mov     x4, x22
        b       10f
9:      mov     x0, #VT_NULL
10:     restore x21, x22
        restore x19, x20
        ret_fn

// render_loop(x0 body, x1 body_end, x2 first, x3 count, x4 model, x5 name, x6 len)
fn render_loop
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        la      x9, nvars
        ldr     x26, [x9]               // the scope to restore
        mov     x27, #0
1:      cmp     x27, x22
        b.hs    8f
        la      x9, nvars
        str     x26, [x9]
        ldr     x9, [x23, #MD_size]     // $user
        madd    x3, x27, x9, x21
        mov     x0, x24
        mov     x1, x25
        mov     x2, #VT_RECORD
        mov     x4, x23
        mov     x5, #0
        bl      view_share
        lit     x0, x1, "loop"          // $loop
        mov     x2, #VT_LOOP
        mov     x3, x27
        mov     x4, x22
        mov     x5, #0
        bl      view_share
        mov     x0, x19
        mov     x1, x20
        bl      render_range
        add     x27, x27, #1
        b       1b
8:      la      x9, nvars
        str     x26, [x9]
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// @foreach ($users as $user) ... @endforeach
fn d_foreach
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x20, x1
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        bl      loop_parse
        mov     x21, x0
        mov     x22, x1
        mov     x23, x2
        mov     x24, x3
        mov     x25, x4
        mov     x26, x5
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "foreach"
        lit     x4, x5, "endforeach"
        mov     x6, #0
        mov     x7, #0
        bl      find_directive
        cbz     x0, 9f
        mov     x20, x0                 // @endforeach
        cmp     x21, #VT_COLLECTION
        b.ne    8f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        mov     x3, x23
        mov     x4, x24
        mov     x5, x25
        mov     x6, x26
        bl      render_loop
8:      add     x0, x20, #11
        b       10f
9:      mov     x0, #0
10:     restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// @forelse ($users as $user) ... @empty ... @endforelse
fn d_forelse
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x20, x1
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        bl      loop_parse
        mov     x21, x0
        mov     x22, x1
        mov     x23, x2
        mov     x24, x3
        mov     x25, x4
        mov     x26, x5
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "forelse"
        lit     x4, x5, "endforelse"
        lit     x6, x7, "empty"
        bl      find_directive
        cbz     x0, 9f
        mov     x20, x0                 // @endforelse
        mov     x27, x1                 // @empty
        cmp     x21, #VT_COLLECTION
        b.ne    2f
        cbz     x23, 2f
        mov     x0, x19
        cmp     x27, #0
        csel    x1, x27, x20, ne
        mov     x2, x22
        mov     x3, x23
        mov     x4, x24
        mov     x5, x25
        mov     x6, x26
        bl      render_loop
        b       8f
2:      cbz     x27, 8f
        add     x0, x27, #6
        mov     x1, x20
        bl      render_range
8:      add     x0, x20, #11
        b       10f
9:      mov     x0, #0
10:     restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// @error('email') <p>{{ $message }}</p> @enderror
fn d_error
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x20, x1
        bl      paren_args
        cbz     x0, 9f
        mov     x19, x2
        bl      string_arg              // the field
        cbz     x0, 9f
        mov     x21, x0
        mov     x22, x1
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "error"
        lit     x4, x5, "enderror"
        mov     x6, #0
        mov     x7, #0
        bl      find_directive
        cbz     x0, 9f
        mov     x20, x0                 // @enderror
        lit     x0, x1, "error_field"
        bl      session_flash_get
        cbz     x0, 8f
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbz     x0, 8f
        la      x9, nvars
        ldr     x23, [x9]
        lit     x0, x1, "error"
        bl      session_flash_get
        mov     x3, x0
        mov     x4, x1
        lit     x0, x1, "message"
        mov     x2, #VT_STRING
        mov     x5, #0
        bl      view_share
        mov     x0, x19
        mov     x1, x20
        bl      render_range
        la      x9, nvars
        str     x23, [x9]
8:      add     x0, x20, #9             // after @enderror
        b       10f
9:      mov     x0, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

        .section .rodata
        .balign 8
directives:
        .macro  directive_entry name, handler
        .pushsection .rodata.lit, "a"
.Ld\@:  .ascii  "\name"
.Lde\@:
        .popsection
        .quad   .Ld\@, .Lde\@ - .Ld\@, \handler
        .endm
        directive_entry csrf, d_csrf
        directive_entry method, d_method
        directive_entry json, d_json
        directive_entry dd, d_dd
        directive_entry yield, d_yield
        directive_entry include, d_include
        directive_entry if, d_if
        directive_entry auth, d_auth
        directive_entry guest, d_guest
        directive_entry foreach, d_foreach
        directive_entry forelse, d_forelse
        directive_entry error, d_error
        directive_entry section, d_skip_args
        directive_entry endsection, d_skip
        directive_entry extends, d_skip_args
        .quad   0

// cond_depth's table: name, length, how it moves the depth
        .balign 8
cond_directives:
        .macro  cond_entry name, delta
        .pushsection .rodata.lit, "a"
.Lc\@:  .ascii  "\name"
.Lce\@:
        .popsection
        .quad   .Lc\@, .Lce\@ - .Lc\@, \delta
        .endm
        cond_entry if, 1
        cond_entry auth, 1
        cond_entry guest, 1
        cond_entry endif, -1
        cond_entry endauth, -1
        cond_entry endguest, -1
        .quad   0
