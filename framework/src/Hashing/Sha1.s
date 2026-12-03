// framework/src/Hashing/Sha1.s
//
// sha1(), FIPS 180-4. Laravel's file cache names each entry after sha1($key); so does ours
// (Cache/RateLimiter.s). Not for passwords: those go to Bcrypt.s.

        .include "framework/include/laravel.inc"

        .bss
        .balign 16
sha1_h:         .skip 32                // the five words of state
sha1_w:         .skip 80 * 4            // the message schedule
sha1_pad:       .skip 128               // the last one or two blocks
sha1_out:       .skip 32

        .text

// sha1_block(x0 64 bytes): fold one block into sha1_h
fn sha1_block
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x24, sha1_w
        mov     x9, #0                  // w[0..15]: the block, big-endian
1:      ldr     w10, [x0, x9, lsl #2]
        rev     w10, w10
        str     w10, [x24, x9, lsl #2]
        add     x9, x9, #1
        cmp     x9, #16
        b.lo    1b
2:      sub     x10, x9, #3             // w[t] = rol1(w[t-3] ^ w[t-8] ^ w[t-14] ^ w[t-16])
        ldr     w11, [x24, x10, lsl #2]
        sub     x10, x9, #8
        ldr     w12, [x24, x10, lsl #2]
        eor     w11, w11, w12
        sub     x10, x9, #14
        ldr     w12, [x24, x10, lsl #2]
        eor     w11, w11, w12
        sub     x10, x9, #16
        ldr     w12, [x24, x10, lsl #2]
        eor     w11, w11, w12
        ror     w11, w11, #31
        str     w11, [x24, x9, lsl #2]
        add     x9, x9, #1
        cmp     x9, #80
        b.lo    2b
        la      x9, sha1_h              // a..e in w19..w23
        ldp     w19, w20, [x9]
        ldp     w21, w22, [x9, #8]
        ldr     w23, [x9, #16]
        mov     x9, #0
3:      cmp     x9, #20
        b.hs    4f
        and     w10, w20, w21           // Ch(b, c, d)
        bic     w11, w22, w20
        orr     w10, w10, w11
        mov     w12, #0x7999
        movk    w12, #0x5a82, lsl #16
        b       7f
4:      cmp     x9, #40
        b.hs    5f
        eor     w10, w20, w21           // Parity
        eor     w10, w10, w22
        mov     w12, #0xeba1
        movk    w12, #0x6ed9, lsl #16
        b       7f
5:      cmp     x9, #60
        b.hs    6f
        and     w10, w20, w21           // Maj(b, c, d)
        and     w11, w20, w22
        orr     w10, w10, w11
        and     w11, w21, w22
        orr     w10, w10, w11
        mov     w12, #0xbcdc
        movk    w12, #0x8f1b, lsl #16
        b       7f
6:      eor     w10, w20, w21           // Parity
        eor     w10, w10, w22
        mov     w12, #0xc1d6
        movk    w12, #0xca62, lsl #16
7:      ror     w11, w19, #27           // rol5(a) + f + e + k + w[t]
        add     w11, w11, w10
        add     w11, w11, w23
        add     w11, w11, w12
        ldr     w13, [x24, x9, lsl #2]
        add     w11, w11, w13
        mov     w23, w22
        mov     w22, w21
        ror     w21, w20, #2            // rol30(b)
        mov     w20, w19
        mov     w19, w11
        add     x9, x9, #1
        cmp     x9, #80
        b.lo    3b
        la      x9, sha1_h
        ldp     w10, w11, [x9]
        add     w10, w10, w19
        add     w11, w11, w20
        stp     w10, w11, [x9]
        ldp     w10, w11, [x9, #8]
        add     w10, w10, w21
        add     w11, w11, w22
        stp     w10, w11, [x9, #8]
        ldr     w10, [x9, #16]
        add     w10, w10, w23
        str     w10, [x9, #16]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// sha1(x0 data, x1 len, x2 dst): the 20-byte digest at dst
fn sha1
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x1
        la      x9, sha1_h
        mov     w10, #0x2301
        movk    w10, #0x6745, lsl #16
        mov     w11, #0xab89
        movk    w11, #0xefcd, lsl #16
        stp     w10, w11, [x9]
        mov     w10, #0xdcfe
        movk    w10, #0x98ba, lsl #16
        mov     w11, #0x5476
        movk    w11, #0x1032, lsl #16
        stp     w10, w11, [x9, #8]
        mov     w10, #0xe1f0
        movk    w10, #0xc3d2, lsl #16
        str     w10, [x9, #16]
1:      cmp     x20, #64
        b.lo    2f
        mov     x0, x19
        bl      sha1_block
        add     x19, x19, #64
        sub     x20, x20, #64
        b       1b
2:      la      x0, sha1_pad            // the rest, 0x80, zeros, and the length in bits
        mov     x1, #0
        mov     x2, #128
        bl      memset
        la      x0, sha1_pad
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        la      x9, sha1_pad
        mov     w10, #0x80
        strb    w10, [x9, x20]
        mov     x11, #64
        cmp     x20, #56
        b.lo    3f
        mov     x11, #128
3:      lsl     x10, x22, #3
        rev     x10, x10
        add     x12, x9, x11
        stur    x10, [x12, #-8]
        mov     x19, x11
        la      x0, sha1_pad
        bl      sha1_block
        cmp     x19, #128
        b.ne    4f
        la      x0, sha1_pad
        add     x0, x0, #64
        bl      sha1_block
4:      la      x9, sha1_h              // the digest, big-endian
        mov     x10, #0
5:      ldr     w11, [x9, x10, lsl #2]
        rev     w11, w11
        str     w11, [x21, x10, lsl #2]
        add     x10, x10, #1
        cmp     x10, #5
        b.lo    5b
        restore x21, x22
        restore x19, x20
        ret_fn

// sha1_hex(x0 data, x1 len, x2 dst): sha1($data), 40 lowercase hex digits at dst
fn sha1_hex
        save    x19, x20
        mov     x19, x2
        la      x2, sha1_out
        bl      sha1
        mov     x0, x19
        la      x1, sha1_out
        mov     x2, #20
        bl      hex_encode
        restore x19, x20
        ret_fn
