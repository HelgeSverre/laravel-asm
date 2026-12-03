// framework/src/Cache/RateLimiter.s
//
// Illuminate\Cache\RateLimiter, on a file cache. Each key is a 16-byte file in
// storage/framework/cache/, named sha1($key) as Laravel's file store names its entries:
//
//   0     hits in the current window
//   8     when the window ends (unix seconds); the count is void after that
//
// Workers are separate processes, so every read-modify-write holds an flock on the file: five
// attempts spread over four workers are still five. The window starts at the first hit and
// does not slide, as Laravel's timer does not. The directory is created on first use.

        .include "framework/include/laravel.inc"

        .set RL_hits, 0
        .set RL_until, 8
        .set DIR_LEN, 24                // "storage/framework/cache/"

        .bss
        .balign 16
rl_path:        .skip 72                // storage/framework/cache/<40 hex>\0
rl_rec:         .skip 16

        .text

// rl_path_for(x0 key, x1 len): rl_path = storage/framework/cache/<sha1(key)>
fn rl_path_for
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        la      x0, rl_path
        la      x1, cache_dir
        mov     x2, #DIR_LEN
        bl      memcpy
        mov     x0, x19
        mov     x1, x20
        la      x2, rl_path
        add     x2, x2, #DIR_LEN
        bl      sha1_hex
        la      x9, rl_path
        strb    wzr, [x9, #DIR_LEN + 40]
        restore x19, x20
        ret_fn

// rl_open(x0 flags, x1 lock) -> x0 = fd holding the lock, or negative. With O_CREAT, a missing
// cache directory is made and the open tried again.
fn rl_open
        save    x19, x20
        save    x21, x22
        orr     x19, x0, #O_CLOEXEC
        mov     x20, x1
        mov     x21, #2                 // tries
1:      mov     x0, #AT_FDCWD
        la      x1, rl_path
        mov     x2, x19
        mov     x3, #0600
        syscall SYS_openat
        tbz     x0, #63, 2f
        tbz     x19, #6, 9f             // without O_CREAT a missing file is just missing
        subs    x21, x21, #1
        b.eq    9f
        mov     x0, #AT_FDCWD
        la      x1, cache_dir_z
        mov     x2, #0755
        syscall SYS_mkdirat
        b       1b
2:      mov     x21, x0
        mov     x1, x20
        syscall SYS_flock
        mov     x0, x21
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rl_read(x0 fd) -> x0 hits, x1 window end: zero for a new, short or expired entry
fn rl_read
        save    x19, x20
        la      x1, rl_rec
        mov     x2, #16
        mov     x3, #0
        syscall SYS_pread64
        cmp     x0, #16
        b.ne    8f
        la      x9, rl_rec
        ldp     x19, x20, [x9]
        bl      now
        cmp     x0, x20
        b.hs    8f
        mov     x0, x19
        mov     x1, x20
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// rate_limiter_available_in(x0 key, x1 len, x2 max) -> x0 = 0 when the key has had fewer than
// max hits in its window, else the seconds until the window ends:
// RateLimiter::tooManyAttempts($key, $max) ? RateLimiter::availableIn($key) : 0
fn rate_limiter_available_in
        save    x19, x20
        save    x21, x22
        mov     x19, x2
        bl      rl_path_for
        mov     x0, #O_RDONLY
        mov     x1, #LOCK_SH
        bl      rl_open
        tbnz    x0, #63, 8f
        mov     x20, x0
        bl      rl_read
        mov     x21, x0
        mov     x22, x1
        mov     x0, x20
        syscall SYS_close
        cmp     x21, x19
        b.lo    8f
        bl      now
        sub     x0, x22, x0
        cmp     x0, #0
        b.gt    9f                      // else it closed in the meantime: not limited any more
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rate_limiter_hit(x0 key, x1 len, x2 decay seconds): RateLimiter::hit($key, $decay)
fn rate_limiter_hit
        save    x19, x20
        save    x21, x22
        mov     x19, x2
        bl      rl_path_for
        mov     x0, #(O_RDWR | O_CREAT)
        mov     x1, #LOCK_EX
        bl      rl_open
        tbnz    x0, #63, 9f
        mov     x20, x0
        bl      rl_read
        add     x21, x0, #1
        mov     x22, x1
        cbnz    x22, 1f                 // a new window starts now
        bl      now
        add     x22, x0, x19
1:      la      x9, rl_rec
        stp     x21, x22, [x9]
        mov     x0, x20
        la      x1, rl_rec
        mov     x2, #16
        mov     x3, #0
        syscall SYS_pwrite64
        mov     x0, x20
        syscall SYS_close
9:      restore x21, x22
        restore x19, x20
        ret_fn

// rate_limiter_clear(x0 key, x1 len): RateLimiter::clear($key)
fn rate_limiter_clear
        bl      rl_path_for
        mov     x0, #AT_FDCWD
        la      x1, rl_path
        mov     x2, #0
        syscall SYS_unlinkat
        ret_fn

        .section .rodata
cache_dir:
        .ascii  "storage/framework/cache/"
cache_dir_z:
        .asciz  "storage/framework/cache"
