// framework/src/Hashing/Bcrypt.s
//
// Illuminate\Hashing\BcryptHasher: Hash::make() and Hash::check(). bcrypt, as PHP's
// password_hash() writes it: "$2y$", a two-digit cost, "$", 22 characters of salt and 31 of
// hash, 60 in all. Hashes from password_hash(), htpasswd -B and Python's bcrypt ($2b$, the same
// algorithm under another name) verify here, and ours verify there.
//
// bcrypt is Blowfish with an expensive key schedule (EksBlowfish). The state is the P-array and
// the four S-boxes, 4,168 bytes, laid out back to back so one loop rewrites all of it:
//
//   0     P[0..17]
//   72    S1[0..255], S2, S3, S4
//
// The work is 2^cost rounds of two key expansions, each 521 Blowfish encryptions. The cost
// comes from BCRYPT_ROUNDS (default 12, as Laravel's). A hash runs on the worker that serves the
// request, and nothing else on that worker moves until it is done.

        .include "framework/include/laravel.inc"

        .set BF_S, 72                   // the S-boxes, after the 18 words of P
        .set BF_STATE, BF_S + 4 * 1024
        .set BF_BLOCKS, BF_STATE / 8    // 521 blocks of 64 bits
        .set HASH_LEN, 60
        .set SETTING_LEN, 29            // "$2y$12$" and 22 characters of salt
        .set COST_MIN, 4
        .set COST_MAX, 31
        .set COST_DEFAULT, 12

        .bss
        .balign 16
bf_state:       .skip BF_STATE
bf_key:         .skip 72                // the key, cycled to 18 words
bf_salt:        .skip 16                // the salt as four words
bf_salt_key:    .skip 72                // the salt, cycled to 18 words
bf_zero:        .skip 16                // no salt at all
bf_out:         .skip 24
salt_bytes:     .skip 16
setting_buf:    .skip 32
check_buf:      .skip 64

        .text

// ---------------------------------------------------------------------------------------------
// Blowfish. x19 = P, x20..x23 = the four S-boxes; w9..w13 are scratch.
// ---------------------------------------------------------------------------------------------

// bf_round dst, src, n: dst ^= F(src) ^ P[n], where F(x) = ((S1[a] + S2[b]) ^ S3[c]) + S4[d]
// and a..d are the bytes of x, most significant first
        .macro  bf_round dst, src, n
        lsr     w9, \src, #24
        ubfx    w10, \src, #16, #8
        ubfx    w11, \src, #8, #8
        and     w12, \src, #0xff
        ldr     w13, [x19, #(\n * 4)]
        ldr     w9, [x20, w9, uxtw #2]
        ldr     w10, [x21, w10, uxtw #2]
        ldr     w11, [x22, w11, uxtw #2]
        ldr     w12, [x23, w12, uxtw #2]
        eor     \dst, \dst, w13
        add     w9, w9, w10
        eor     w9, w9, w11
        add     w9, w9, w12
        eor     \dst, \dst, w9
        .endm

// bf_encrypt l, r: one 64-bit block, sixteen rounds. The result's left half ends up in r and its
// right half in l, so a chain of encryptions alternates `bf_encrypt w0, w1` and `bf_encrypt w1, w0`.
        .macro  bf_encrypt l, r
        ldr     w13, [x19]
        eor     \l, \l, w13
        bf_round \r, \l, 1
        bf_round \l, \r, 2
        bf_round \r, \l, 3
        bf_round \l, \r, 4
        bf_round \r, \l, 5
        bf_round \l, \r, 6
        bf_round \r, \l, 7
        bf_round \l, \r, 8
        bf_round \r, \l, 9
        bf_round \l, \r, 10
        bf_round \r, \l, 11
        bf_round \l, \r, 12
        bf_round \r, \l, 13
        bf_round \l, \r, 14
        bf_round \r, \l, 15
        bf_round \l, \r, 16
        ldr     w13, [x19, #68]
        eor     \r, \r, w13
        .endm

// bf_bases: point x19..x23 at the state
        .macro  bf_bases
        la      x19, bf_state
        add     x20, x19, #BF_S
        add     x21, x20, #1024
        add     x22, x20, #2048
        add     x23, x20, #3072
        .endm

// bf_expand(x0 key words, x1 salt words). Blowfish's key schedule, as bcrypt extends it:
// P ^= the key, then (L, R) = 0 is encrypted 521 times in a chain, each block XORed with the
// next two salt words first, and every result overwrites the state from P[0] to S4[255].
// With bf_zero for the salt it is Blowfish's own ExpandKey.
fn bf_expand
        save    x19, x20
        save    x21, x22
        save    x23, x24
        bf_bases
        ld1     {v0.4s, v1.4s, v2.4s, v3.4s}, [x19]     // P[0..15] ^= key[0..15], NEON
        ld1     {v4.4s, v5.4s, v6.4s, v7.4s}, [x0]
        eor     v0.16b, v0.16b, v4.16b
        eor     v1.16b, v1.16b, v5.16b
        eor     v2.16b, v2.16b, v6.16b
        eor     v3.16b, v3.16b, v7.16b
        st1     {v0.4s, v1.4s, v2.4s, v3.4s}, [x19]
        ldr     x9, [x19, #64]          // P[16], P[17]
        ldr     x10, [x0, #64]
        eor     x9, x9, x10
        str     x9, [x19, #64]
        ldp     w2, w3, [x1]            // the salt: even blocks take words 0 and 1, odd 2 and 3
        ldp     w4, w5, [x1, #8]
        mov     x24, x19                // where the next block goes
        mov     x14, #(BF_BLOCKS - 1) / 2
        mov     w0, #0
        mov     w1, #0
1:      eor     w0, w0, w2
        eor     w1, w1, w3
        bf_encrypt w0, w1               // -> L in w1, R in w0
        stp     w1, w0, [x24], #8
        eor     w1, w1, w4
        eor     w0, w0, w5
        bf_encrypt w1, w0               // -> L in w0, R in w1
        stp     w0, w1, [x24], #8
        subs    x14, x14, #1
        b.ne    1b
        eor     w0, w0, w2              // the 521st block
        eor     w1, w1, w3
        bf_encrypt w0, w1
        stp     w1, w0, [x24]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// bcrypt_raw(x0 cost, x1 salt (16 bytes), x2 key, x3 key length): bf_out = the 24-byte digest.
// The key is read as C reads it, up to its NUL and around again, 72 bytes in all; a NUL inside
// it ends it early, so callers turn such keys away first.
fn bcrypt_raw
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x24, x0
        mov     x25, x1
        mov     x26, x2
        mov     x22, x3

        la      x9, bf_key              // 18 big-endian words of key
        mov     x10, #18
        mov     x11, #0                 // the position in the key
1:      mov     w12, #0
        mov     x13, #4
2:      mov     w14, #0
        cmp     x11, x22
        b.hs    3f
        ldrb    w14, [x26, x11]
3:      orr     w12, w14, w12, lsl #8
        add     x11, x11, #1
        cmp     w14, #0
        csel    x11, xzr, x11, eq       // past the NUL: from the top
        subs    x13, x13, #1
        b.ne    2b
        str     w12, [x9], #4
        subs    x10, x10, #1
        b.ne    1b

        ldp     w10, w11, [x25]         // the salt, as words and cycled to 18 of them
        ldp     w12, w13, [x25, #8]
        rev     w10, w10
        rev     w11, w11
        rev     w12, w12
        rev     w13, w13
        la      x9, bf_salt
        stp     w10, w11, [x9]
        stp     w12, w13, [x9, #8]
        la      x9, bf_salt_key
        mov     x14, #4
4:      stp     w10, w11, [x9], #8
        stp     w12, w13, [x9], #8
        subs    x14, x14, #1
        b.ne    4b
        stp     w10, w11, [x9]

        la      x0, bf_state            // EksBlowfishSetup
        la      x1, blowfish_init
        mov     x2, #BF_STATE
        bl      memcpy
        la      x0, bf_key
        la      x1, bf_salt
        bl      bf_expand
        mov     x9, #1
        lsl     x23, x9, x24            // 2^cost rounds
5:      la      x0, bf_key
        la      x1, bf_zero
        bl      bf_expand
        la      x0, bf_salt_key
        la      x1, bf_zero
        bl      bf_expand
        subs    x23, x23, #1
        b.ne    5b

        bf_bases                        // "OrpheanBeholderScryDoubt", encrypted 64 times
        la      x24, bcrypt_magic
        la      x25, bf_out
        mov     x26, #3
6:      ldp     w0, w1, [x24], #8
        mov     x14, #32
7:      bf_encrypt w0, w1
        bf_encrypt w1, w0
        subs    x14, x14, #1
        b.ne    7b
        rev     w0, w0                  // big-endian, as the hash is written
        rev     w1, w1
        stp     w0, w1, [x25], #8
        subs    x26, x26, #1
        b.ne    6b
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// bcrypt's base64: its own alphabet, no padding
// ---------------------------------------------------------------------------------------------

// b64_encode(x0 dst, x1 src, x2 n) -> x0 = characters written
leaf b64_encode
        la      x9, bcrypt_itoa64
        mov     x10, x0
        mov     w11, #0                 // bits waiting
        mov     w12, #0                 // how many
1:      cbz     x2, 3f
        ldrb    w13, [x1], #1
        orr     w11, w13, w11, lsl #8
        add     w12, w12, #8
        sub     x2, x2, #1
2:      cmp     w12, #6
        b.lo    1b
        sub     w12, w12, #6
        lsr     w13, w11, w12
        and     w13, w13, #63
        ldrb    w13, [x9, x13]
        strb    w13, [x10], #1
        b       2b
3:      cbz     w12, 4f
        mov     w13, #6
        sub     w13, w13, w12
        lsl     w13, w11, w13
        and     w13, w13, #63
        ldrb    w13, [x9, x13]
        strb    w13, [x10], #1
4:      sub     x0, x10, x0
        ret

// b64_decode(x0 dst, x1 src, x2 bytes) -> x0 = 1, or 0 on a character outside the alphabet.
// Reads as many characters as the bytes need; the spare low bits of the last one are dropped.
leaf b64_decode
        mov     w11, #0
        mov     w12, #0
1:      cbz     x2, 8f
        ldrb    w13, [x1], #1
        sub     w14, w13, #'.'          // ./ -> 0, 1
        cmp     w14, #1
        b.ls    2f
        sub     w14, w13, #'A'          // A-Z -> 2..27
        cmp     w14, #25
        add     w14, w14, #2
        b.ls    2f
        sub     w14, w13, #'a'          // a-z -> 28..53
        cmp     w14, #25
        add     w14, w14, #28
        b.ls    2f
        sub     w14, w13, #'0'          // 0-9 -> 54..63
        cmp     w14, #9
        add     w14, w14, #54
        b.hi    9f
2:      orr     w11, w14, w11, lsl #6
        add     w12, w12, #6
        cmp     w12, #8
        b.lo    1b
        sub     w12, w12, #8
        lsr     w13, w11, w12
        strb    w13, [x0], #1
        sub     x2, x2, #1
        b       1b
8:      mov     x0, #1
        ret
9:      mov     x0, #0
        ret

// ---------------------------------------------------------------------------------------------
// crypt(), password_hash(), password_verify()
// ---------------------------------------------------------------------------------------------

// bcrypt_crypt(x0 key, x1 klen, x2 setting, x3 slen, x4 dst) -> x0 = 1 and 60 characters at dst,
// or 0 when the setting is not "$2y$" or "$2b$", a cost from 04 to 31, "$" and 22 characters of
// salt. The salt is written back in its canonical form, as crypt() does.
fn bcrypt_crypt
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x4
        cmp     x3, #SETTING_LEN
        b.lo    8f
        ldrb    w9, [x21]               // $2y$ or $2b$
        cmp     w9, #'$'
        b.ne    8f
        ldrb    w9, [x21, #1]
        cmp     w9, #'2'
        b.ne    8f
        ldrb    w23, [x21, #2]
        cmp     w23, #'y'
        b.eq    1f
        cmp     w23, #'b'
        b.ne    8f
1:      ldrb    w9, [x21, #3]
        cmp     w9, #'$'
        b.ne    8f
        ldrb    w9, [x21, #6]
        cmp     w9, #'$'
        b.ne    8f
        ldrb    w9, [x21, #4]           // the cost, two digits
        ldrb    w10, [x21, #5]
        sub     w9, w9, #'0'
        sub     w10, w10, #'0'
        cmp     w9, #9
        b.hi    8f
        cmp     w10, #9
        b.hi    8f
        mov     w11, #10
        madd    w24, w9, w11, w10
        cmp     w24, #COST_MIN
        b.lo    8f
        cmp     w24, #COST_MAX
        b.hi    8f
        la      x0, salt_bytes
        add     x1, x21, #7
        mov     x2, #16
        bl      b64_decode
        cbz     x0, 8f

        mov     x0, x24
        la      x1, salt_bytes
        mov     x2, x19
        mov     x3, x20
        bl      bcrypt_raw

        mov     w9, #'$'                // $2y$NN$ + salt + hash
        strb    w9, [x22]
        mov     w9, #'2'
        strb    w9, [x22, #1]
        strb    w23, [x22, #2]
        mov     w9, #'$'
        strb    w9, [x22, #3]
        strb    w9, [x22, #6]
        ldrh    w9, [x21, #4]
        strh    w9, [x22, #4]
        add     x0, x22, #7
        la      x1, salt_bytes
        mov     x2, #16
        bl      b64_encode
        add     x0, x22, #SETTING_LEN
        la      x1, bf_out
        mov     x2, #23                 // 23 of the 24 bytes: 31 characters
        bl      b64_encode
        mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// bcrypt_cost() -> x0 = config('hashing.bcrypt.rounds'): BCRYPT_ROUNDS, 12 by default, kept to
// the 4..31 that bcrypt allows
fn bcrypt_cost
        lit     x0, x1, "BCRYPT_ROUNDS"
        mov     x2, #COST_DEFAULT
        bl      env_int
        cmp     x0, #COST_MIN
        mov     x9, #COST_MIN
        csel    x0, x9, x0, lo
        cmp     x0, #COST_MAX
        mov     x9, #COST_MAX
        csel    x0, x9, x0, hi
        ret_fn

// password_hash(x0 password, x1 len) -> x0, x1 = Hash::make($password): 60 characters in the
// arena, with 16 bytes of salt from getrandom(2)
fn password_hash
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      bcrypt_cost
        mov     x21, x0
        la      x0, salt_bytes
        mov     x1, #16
        mov     x2, #0
        syscall SYS_getrandom
        cmp     x0, #16
        b.eq    1f
        abort   500
1:      la      x22, setting_buf        // "$2y$" + cost + "$" + salt
        lit     x1, x2, "$2y$"
        mov     x0, x22
        bl      memcpy
        mov     x9, #10
        udiv    x10, x21, x9
        msub    x11, x10, x9, x21
        add     w10, w10, #'0'
        add     w11, w11, #'0'
        strb    w10, [x22, #4]
        strb    w11, [x22, #5]
        mov     w9, #'$'
        strb    w9, [x22, #6]
        add     x0, x22, #7
        la      x1, salt_bytes
        mov     x2, #16
        bl      b64_encode
        mov     x0, #HASH_LEN
        bl      arena_alloc
        mov     x4, x0
        mov     x21, x0
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        mov     x3, #SETTING_LEN
        bl      bcrypt_crypt
        mov     x0, x21
        mov     x1, #HASH_LEN
        restore x21, x22
        restore x19, x20
        ret_fn

// password_verify(x0 password, x1 len, x2 hash, x3 hlen) -> x0 = Hash::check($password, $hash).
// The hash is computed again with the stored salt and cost and compared in full, all 60 bytes
// whatever the first difference: no early exit.
fn password_verify
        save    x19, x20
        cmp     x3, #HASH_LEN
        b.ne    8f
        mov     x19, x2
        la      x4, check_buf
        bl      bcrypt_crypt
        cbz     x0, 8f
        la      x0, check_buf
        mov     x1, x19
        mov     x2, #HASH_LEN
        bl      ct_equals
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// password_verify_dummy(x0 password, x1 len): the work of a failed Hash::check at today's cost,
// for a login whose email matches no user: the response then takes as long either way, and its
// timing does not tell which emails have accounts
fn password_verify_dummy
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      bcrypt_cost
        mov     x21, x0
        la      x22, setting_buf        // "$2y$NN$" and a salt of zeros
        lit     x1, x2, "$2y$00$......................"
        mov     x0, x22
        bl      memcpy
        mov     x9, #10
        udiv    x10, x21, x9
        msub    x11, x10, x9, x21
        add     w10, w10, #'0'
        add     w11, w11, #'0'
        strb    w10, [x22, #4]
        strb    w11, [x22, #5]
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        mov     x3, #SETTING_LEN
        la      x4, check_buf
        bl      bcrypt_crypt
        restore x21, x22
        restore x19, x20
        ret_fn

// password_needs_rehash(x0 hash, x1 len) -> x0 = Hash::needsRehash($hash): 1 unless it is a $2y$
// hash at today's cost
fn password_needs_rehash
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        mov     x0, #1
        cmp     x20, #HASH_LEN
        b.ne    9f
        mov     x0, x19
        mov     x1, #4
        lit     x2, x3, "$2y$"
        bl      memeq
        cbz     x0, 8f
        ldrb    w9, [x19, #4]
        ldrb    w10, [x19, #5]
        sub     w9, w9, #'0'
        sub     w10, w10, #'0'
        mov     w11, #10
        madd    w19, w9, w11, w10
        bl      bcrypt_cost
        cmp     x0, x19
        cset    x0, ne
        b       9f
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// ct_equals(x0 a, x1 b, x2 n) -> x0 = 1 if the n bytes are equal. Every byte is compared.
leaf ct_equals
        mov     w9, #0
1:      cbz     x2, 2f
        ldrb    w10, [x0], #1
        ldrb    w11, [x1], #1
        eor     w10, w10, w11
        orr     w9, w9, w10
        sub     x2, x2, #1
        b       1b
2:      cmp     w9, #0
        cset    x0, eq
        ret

// ---------------------------------------------------------------------------------------------
// hash:make, hash:check
// ---------------------------------------------------------------------------------------------

        command "hash:make", HashMakeCommand_handle, "Hash a value with bcrypt (Hash::make)"
        command "hash:check", HashCheckCommand_handle, "Check a value against a bcrypt hash (Hash::check)"

// hash:make <value>: prints the hash
controller HashMakeCommand_handle
        mov     x0, #2
        bl      argument
        cbnz    x0, 1f
        out     "\n   ERROR  Not enough arguments (missing: \"value\").\n\n"
        mov     x0, #1
        ret_fn
1:      bl      password_hash
        bl      out_bytes
        mov     w0, #'\n'
        bl      out_char
        mov     x0, #0
        ret_fn

// hash:check <value> <hash>: prints true or false; the exit code is 0 for true
controller HashCheckCommand_handle
        save    x19, x20
        mov     x0, #3
        bl      argument
        cbnz    x0, 1f
        out     "\n   ERROR  Not enough arguments (missing: \"value\", \"hash\").\n\n"
        mov     x0, #1
        b       9f
1:      mov     x19, x0
        mov     x20, x1
        mov     x0, #2
        bl      argument
        mov     x2, x19
        mov     x3, x20
        bl      password_verify
        mov     x19, x0
        cbz     x19, 2f
        out     "true\n"
        mov     x0, #0
        b       9f
2:      out     "false\n"
        mov     x0, #1
9:      restore x19, x20
        ret_fn

        .section .rodata
        .balign 8
bcrypt_magic:                           // "OrpheanBeholderScryDoubt", as six big-endian words
        .word   0x4f727068, 0x65616e42, 0x65686f6c, 0x64657253, 0x63727944, 0x6f756274
bcrypt_itoa64:
        .ascii  "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
