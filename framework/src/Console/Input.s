// framework/src/Console/Input.s
//
// Symfony's InputInterface::getOption() for options that carry a value: --queue=emails.
// option() in Application.s answers whether a flag such as --seed was passed at all.

        .include "framework/include/laravel.inc"

        .text

// option_value(x0 name, x1 len) -> x0 value, x1 length. name includes the dashes ("--queue").
// x0 = 0 when the option is absent; "--queue=" gives a value of length 0. The last one wins.
fn option_value
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, #2                 // argv[1] is the command
        mov     x23, #0                 // the value found so far
        mov     x24, #0
1:      mov     x0, x21
        bl      argument
        cbz     x0, 9f
        add     x21, x21, #1
        mov     x25, x0
        mov     x26, x1
        cmp     x26, x20
        b.ls    1b                      // too short to be "name=..."
        ldrb    w9, [x25, x20]
        cmp     w9, #'='
        b.ne    1b
        mov     x0, x25
        mov     x1, x20
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 1b
        add     x23, x25, x20
        add     x23, x23, #1
        sub     x24, x26, x20
        sub     x24, x24, #1
        b       1b
9:      mov     x0, x23
        mov     x1, x24
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// option_number(x0 name, x1 len, x2 default) -> x0 value, x1 = 1, or x1 = 0 when the option is
// there but is not a whole number. An absent option is the default.
fn option_number
        save    x19, x20
        mov     x19, x2
        bl      option_value
        cbz     x0, 1f
        bl      dec_to_u64
        b       9f
1:      mov     x0, x19
        mov     x1, #1
9:      restore x19, x20
        ret_fn
