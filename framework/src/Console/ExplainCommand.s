// framework/src/Console/ExplainCommand.s
//
// php artisan explain 0xd4000001: what is this word? Every A64 encoding is in a table generated
// from Arm's machine-readable specification (data/a64_encodings.s), sorted most specific first,
// so a straight scan finds the best match first: NOP before HINT #0, PACIASP before HINT #25.
// A match is dropped when the word hits one of the encoding's exclusions (Rm != '11111' and
// the like, which Arm writes as conditions rather than fixed bits).

        .include "framework/include/laravel.inc"

        .set ENC_mask, 0                // the layout of data/a64_encodings.s
        .set ENC_value, 4
        .set ENC_name, 8
        .set ENC_mnemonic, 16
        .set ENC_name_len, 24
        .set ENC_mnemonic_len, 28
        .set ENC_SIZE, 32
        .set SHOWN, 4                   // the best match and up to three others

        command "explain", ExplainCommand_handle, "Decode A64 instruction words"

controller ExplainCommand_handle
        save    x19, x20
        save    x21, x22
        mov     x0, #2
        bl      argument
        cbz     x0, 8f
        mov     x19, #2                 // argv index
1:      mov     x0, x19
        bl      argument
        cbz     x0, 7f
        mov     x20, x0
        mov     x21, x1
        bl      parse_word
        cbz     x1, 9f
        bl      explain_word
        add     x19, x19, #1
        b       1b
7:      mov     x0, #0
        b       10f
8:      bl      error_begin
        out     "Not enough arguments (missing: \"word\").\n\n  Usage: explain <word>...    e.g. explain 0xd4000001"
        bl      error_end
        b       10f
9:      bl      error_begin
        out     "\""
        mov     x0, x20
        mov     x1, x21
        bl      out_bytes
        out     "\" is not an instruction word: up to eight hex digits, with or without 0x."
        bl      error_end
10:     restore x21, x22
        restore x19, x20
        ret_fn

// parse_word(x0 p, x1 len) -> x0 word, x1 = 1 if p is 1 to 8 hex digits, with or without 0x
fn parse_word
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #2
        b.lo    1f
        ldrb    w9, [x19]
        cmp     w9, #'0'
        b.ne    1f
        ldrb    w9, [x19, #1]
        orr     w9, w9, #0x20
        cmp     w9, #'x'
        b.ne    1f
        add     x19, x19, #2
        sub     x20, x20, #2
1:      cbz     x20, 8f
        cmp     x20, #8
        b.hi    8f
        mov     x21, #0
2:      ldrb    w0, [x19], #1
        bl      unhex
        tbnz    w0, #31, 8f
        orr     x21, x0, x21, lsl #4
        subs    x20, x20, #1
        b.ne    2b
        mov     x0, x21
        mov     x1, #1
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// explain_word(w0 word): "0xd4000001  SVC  (SVC_EX_exception)", then the runners-up
fn explain_word
        save    x19, x20
        save    x21, x22
        mov     w19, w0
        la      x20, a64_encodings
        la      x21, a64_encodings_end
        mov     x22, #0                 // matches so far
1:      cmp     x20, x21
        b.hs    5f
        ldp     w9, w10, [x20, #ENC_mask]
        and     w9, w19, w9
        cmp     w9, w10
        b.ne    4f
        mov     x0, x20
        mov     w1, w19
        bl      excluded
        cbnz    x0, 4f
        cmp     x22, #SHOWN
        b.hs    3f
        cbnz    x22, 2f
        mov     x0, x19
        mov     x1, #8
        bl      out_hexn
        out     "  "
        mov     x0, x20
        bl      out_encoding
        out     "\n"
        b       3f
2:      out     "            \033[90malso "
        mov     x0, x20
        bl      out_encoding
        out     "\033[0m\n"
3:      add     x22, x22, #1
4:      add     x20, x20, #ENC_SIZE
        b       1b
5:      cbnz    x22, 6f
        mov     x0, x19
        mov     x1, #8
        bl      out_hexn
        out     "  unallocated  (no A64 encoding has these bits: executing it raises SIGILL)\n"
        b       9f
6:      subs    x22, x22, #SHOWN
        b.ls    9f
        out     "            \033[90mand "
        mov     x0, x22
        bl      out_u64
        out     " more\033[0m\n"
9:      restore x21, x22
        restore x19, x20
        ret_fn

// excluded(x0 entry, w1 word) -> x0 = 1 when one of the entry's exclusions has the word.
// The exclusions are in table order, so the scan stops at the first one past the entry.
leaf excluded
        la      x9, a64_exclusions
        la      x10, a64_exclusions_end
1:      cmp     x9, x10
        b.hs    2f
        ldr     x11, [x9], #16
        cmp     x11, x0
        b.lo    1b
        b.hi    2f
        ldp     w12, w13, [x9, #-8]
        and     w12, w1, w12
        cmp     w12, w13
        b.ne    1b
        mov     x0, #1
        ret
2:      mov     x0, #0
        ret

// out_encoding(x0 entry): "SVC  (SVC_EX_exception)"
fn out_encoding
        save    x19, x20
        mov     x19, x0
        ldr     x0, [x19, #ENC_mnemonic]
        ldr     w1, [x19, #ENC_mnemonic_len]
        bl      out_bytes
        out     "  ("
        ldr     x0, [x19, #ENC_name]
        ldr     w1, [x19, #ENC_name_len]
        bl      out_bytes
        out     ")"
        restore x19, x20
        ret_fn
