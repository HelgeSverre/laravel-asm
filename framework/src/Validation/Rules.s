// framework/src/Validation/Rules.s
//
// The validation rules the registration and login forms use, beyond required, email and max
// (Model.s). Each returns when the value passes and fails the request with 422 when it does not,
// with Laravel's message for the rule.

        .include "framework/include/laravel.inc"

        .set MSG_CAP, 256

        .bss
        .balign 16
msg_buf:        .skip MSG_CAP
msg_len:        .skip 8

        .text

// ---------------------------------------------------------------------------------------------
// A message built in pieces: msg_reset, msg_add and msg_add_u64, then msg_fail
// ---------------------------------------------------------------------------------------------

leaf msg_reset
        la      x9, msg_len
        str     xzr, [x9]
        ret

// msg_add(x0 p, x1 n): appends, cut at MSG_CAP
leaf msg_add
        la      x9, msg_len
        ldr     x10, [x9]
        la      x11, msg_buf
        mov     x12, #0
1:      cmp     x12, x1
        b.hs    2f
        cmp     x10, #MSG_CAP
        b.hs    2f
        ldrb    w13, [x0, x12]
        strb    w13, [x11, x10]
        add     x10, x10, #1
        add     x12, x12, #1
        b       1b
2:      str     x10, [x9]
        ret

// msg_add_u64(x0 n): appends n in decimal
fn msg_add_u64
        sub     sp, sp, #32
        mov     x1, sp
        bl      u64_to_dec
        mov     x1, x0
        mov     x0, sp
        bl      msg_add
        add     sp, sp, #32
        ret_fn

// msg_fail(x0 field, x1 flen): the error for the field is the message built so far. -> 422
fn msg_fail
        la      x2, msg_buf
        la      x3, msg_len
        ldr     x3, [x3]
        bl      fail_validation

// msg_field(x0 field, x1 flen): msg_reset, then "The <field>"
fn msg_field
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      msg_reset
        lit     x0, x1, "The "
        bl      msg_add
        mov     x0, x19
        mov     x1, x20
        bl      msg_add
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Rules
// ---------------------------------------------------------------------------------------------

// validate_min(x0 value, x1 len, x2 min, x3 field, x4 flen): 'password' => 'min:8'. A string is
// counted in characters, as mb_strlen() counts it: UTF-8 continuation bytes are not characters.
fn validate_min
        save    x19, x20
        save    x21, x22
        mov     x19, x2
        mov     x20, x3
        mov     x21, x4
        mov     x9, #0                  // characters
        mov     x10, #0
1:      cmp     x10, x1
        b.hs    2f
        ldrb    w11, [x0, x10]
        and     w11, w11, #0xc0
        cmp     w11, #0x80
        cinc    x9, x9, ne
        add     x10, x10, #1
        b       1b
2:      cmp     x9, x19
        b.lo    8f
        restore x21, x22
        restore x19, x20
        ret_fn
8:      mov     x0, x20
        mov     x1, x21
        bl      msg_field
        lit     x0, x1, " field must be at least "
        bl      msg_add
        mov     x0, x19
        bl      msg_add_u64
        lit     x0, x1, " characters."
        bl      msg_add
        mov     x0, x20
        mov     x1, x21
        bl      msg_fail

// validate_confirmed(x0 value, x1 len, x2 field, x3 flen): 'password' => 'confirmed'. The
// request must carry <field>_confirmation with the same value. The error belongs to the field.
fn validate_confirmed
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        add     x0, x22, #13            // "_confirmation"
        bl      arena_alloc
        mov     x1, x21
        mov     x2, x22
        bl      memcpy
        add     x0, x0, x22
        la      x1, confirmation_suffix
        mov     x2, #13
        bl      memcpy
        sub     x0, x0, x22
        add     x1, x22, #13
        bl      request_input
        cbz     x0, 8f
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 8f
        restore x21, x22
        restore x19, x20
        ret_fn
8:      mov     x0, x21
        mov     x1, x22
        bl      msg_field
        lit     x0, x1, " field confirmation does not match."
        bl      msg_add
        mov     x0, x21
        mov     x1, x22
        bl      msg_fail

// validate_lowercase(x0 value, x1 len, x2 field, x3 flen): 'email' => 'lowercase'. ASCII
// letters: a value with an upper-case A to Z fails.
fn validate_lowercase
        mov     x9, #0
1:      cmp     x9, x1
        b.hs    2f
        ldrb    w10, [x0, x9]
        sub     w10, w10, #'A'
        cmp     w10, #25
        b.ls    8f
        add     x9, x9, #1
        b       1b
2:      ret_fn
8:      save    x19, x20
        mov     x19, x2
        mov     x20, x3
        mov     x0, x19
        mov     x1, x20
        bl      msg_field
        lit     x0, x1, " field must be lowercase."
        bl      msg_add
        mov     x0, x19
        mov     x1, x20
        bl      msg_fail

// validate_unique(x0 desc, x1 offset, x2 size, x3 value, x4 len, x5 field, x6 flen):
// 'email' => 'unique:users'. No live record may hold the value in that column.
fn validate_unique
        save    x19, x20
        mov     x19, x5
        mov     x20, x6
        bl      model_first_where
        cbnz    x0, 8f
        restore x19, x20
        ret_fn
8:      mov     x0, x19
        mov     x1, x20
        bl      msg_field
        lit     x0, x1, " has already been taken."
        bl      msg_add
        mov     x0, x19
        mov     x1, x20
        bl      msg_fail

        .section .rodata
confirmation_suffix:
        .ascii  "_confirmation"
