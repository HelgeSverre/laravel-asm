// framework/src/Foundation/Application.s
//
// Illuminate\Foundation\Application and the console kernel. _start is public/index.php and
// artisan at once: argv[1] picks the command, `serve` among them.

        .include "framework/include/laravel.inc"

        .set ENV_CAP, 16384
        .set ENV_MAX, 64

        .bss
        .balign 8
        .global argc
argc:           .skip 8
        .global argv
argv:           .skip 8
        .global envp
envp:           .skip 8
        .global auxv
auxv:           .skip 8                 // the ELF auxiliary vector: AT_HWCAP and friends
dotenv_buf:     .skip ENV_CAP
dotenv_count:   .skip 8
dotenv:         .skip ENV_MAX * 32

        .text
        .global _start
        .type   _start, %function
_start:
        mov     x29, #0                 // the bottom of the frame chain
        mov     x30, #0
        ldr     x0, [sp]
        add     x1, sp, #8
        add     x2, x1, x0, lsl #3
        add     x2, x2, #8
        la      x9, argc
        str     x0, [x9]
        la      x9, argv
        str     x1, [x9]
        la      x9, envp
        str     x2, [x9]
1:      ldr     x10, [x2], #8           // auxv follows the environment's NULL
        cbnz    x10, 1b
        la      x9, auxv
        str     x2, [x9]
        bl      main
        syscall SYS_exit_group

// main() -> x0 = exit code
fn main
        save    x19, x20
        save    x21, x22
        bl      dotenv_load
        bl      exceptions_install      // an abort in a command prints ERROR, not "Illegal instruction"
        la      x9, argc
        ldr     x9, [x9]
        cmp     x9, #2
        b.lo    1f
        mov     x0, #1
        bl      argument
        mov     x19, x0
        mov     x20, x1
        b       2f
1:      lit     x19, x20, "list"
2:      la      x21, __start_commands
        la      x22, __stop_commands
3:      cmp     x21, x22
        b.hs    8f
        ldr     x0, [x21, #CMD_name]
        ldr     x1, [x21, #CMD_name_len]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 4f
        add     x21, x21, #CMD_SIZE
        b       3b
4:      bl      out_reset
        ldr     x9, [x21, #CMD_handler]
        adr     x30, 5f                 // a br, as the router enters a controller: the handler
        br      x9                      // starts with bti j, which a blr cannot land on
5:      mov     x19, x0
        mov     x0, #1
        bl      out_flush
        mov     x0, x19
        b       9f
8:      out     "\n   ERROR  Command \""
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "\" is not defined.\n\n"
        mov     x0, #2
        bl      out_flush
        mov     x0, #1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// argument(x0 n) -> x0, x1 = argv[n] (x0 = 0 when there is none)
fn argument
        la      x9, argc
        ldr     x9, [x9]
        cmp     x0, x9
        b.hs    1f
        la      x9, argv
        ldr     x9, [x9]
        ldr     x0, [x9, x0, lsl #3]
        mov     x1, #4096
        str     x0, [sp, #-16]!
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
        ret_fn
1:      mov     x0, #0
        mov     x1, #0
        ret_fn

// option(x0 name, x1 len) -> x0 = 1 if argv contains it, e.g. --seed
fn option
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #2
1:      mov     x0, x21
        bl      argument
        cbz     x0, 2f
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 3f
        add     x21, x21, #1
        b       1b
2:      mov     x0, #0
3:      restore x21, x22
        restore x19, x20
        ret_fn

// dotenv_load(): read .env into the table (KEY=VALUE, # comments, optional quotes)
fn dotenv_load
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x0, #AT_FDCWD
        lit     x1, x2, ".env\0"
        mov     x2, #O_RDONLY
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 9f
        mov     x19, x0
        la      x1, dotenv_buf
        mov     x2, #ENV_CAP
        syscall SYS_read
        mov     x20, x0
        mov     x0, x19
        syscall SYS_close
        cmp     x20, #1
        b.lt    9f
        la      x19, dotenv_buf
        add     x20, x19, x20           // end
        la      x21, dotenv
        mov     x22, #0                 // count
1:      cmp     x19, x20
        b.hs    8f
        mov     x0, x19                 // line
        sub     x1, x20, x19
        mov     w2, #'\n'
        bl      memchr
        sub     x9, x20, x19
        tbz     x0, #63, 2f
        mov     x0, x9
2:      mov     x23, x0                 // line length
        ldrb    w9, [x19]
        cmp     w9, #'#'
        b.eq    7f
        mov     x0, x19
        mov     x1, x23
        mov     w2, #'='
        bl      memchr
        cmp     x0, #1
        b.lt    7f
        cmp     x22, #ENV_MAX
        b.hs    8f
        add     x10, x21, x22, lsl #5
        stp     x19, x0, [x10]          // key
        add     x11, x19, x0
        add     x11, x11, #1            // value
        sub     x12, x23, x0
        sub     x12, x12, #1
        cmp     x12, #2                 // strip "quotes"
        b.lo    3f
        ldrb    w13, [x11]
        cmp     w13, #'"'
        b.ne    3f
        add     x11, x11, #1
        sub     x12, x12, #2
3:      stp     x11, x12, [x10, #16]
        add     x22, x22, #1
7:      add     x19, x19, x23
        add     x19, x19, #1
        b       1b
8:      la      x9, dotenv_count
        str     x22, [x9]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// env(x0 name, x1 len) -> x0 value (0 if unset), x1 length. The process environment wins over .env.
fn env
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, envp
        ldr     x21, [x9]
1:      ldr     x22, [x21], #8          // "KEY=VALUE\0"
        cbz     x22, 4f
        mov     x0, x22
        mov     x1, x20
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 1b
        ldrb    w9, [x22, x20]
        cmp     w9, #'='
        b.ne    1b
        add     x0, x22, x20
        add     x0, x0, #1
        str     x0, [sp, #-16]!
        mov     x1, #4096
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
        b       9f
4:      la      x9, dotenv_count
        ldr     x22, [x9]
        la      x21, dotenv
5:      cbz     x22, 8f
        ldp     x0, x1, [x21]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 6f
        add     x21, x21, #32
        sub     x22, x22, #1
        b       5b
6:      ldp     x0, x1, [x21, #16]
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// env_int(x0 name, x1 len, x2 default) -> x0
fn env_int
        save    x19, x20
        mov     x19, x2
        bl      env
        cbz     x0, 1f
        bl      dec_to_u64
        cbz     x1, 1f
        b       2f
1:      mov     x0, x19
2:      restore x19, x20
        ret_fn

// env_is(x0 name, x1 len, x2 value, x3 vlen) -> x0 = 1 if env(name) == value
fn env_is
        save    x19, x20
        mov     x19, x2
        mov     x20, x3
        bl      env
        cbz     x0, 1f
        mov     x2, x19
        mov     x3, x20
        bl      memeq
1:      restore x19, x20
        ret_fn

// app_debug() -> x0 = config('app.debug')
fn app_debug
        lit     x0, x1, "APP_DEBUG"
        lit     x2, x3, "true"
        bl      env_is
        ret_fn

// app_name() -> x0, x1 = config('app.name')
fn app_name
        lit     x0, x1, "APP_NAME"
        bl      env
        cbnz    x0, 1f
        lit     x0, x1, "laravel-asm"
1:      ret_fn

// ---------------------------------------------------------------------------------------------
// php artisan list
// ---------------------------------------------------------------------------------------------

        command "list", ListCommand_handle, "List commands"

controller ListCommand_handle
        save    x19, x20
        save    x21, x22
        out     "laravel-asm \033[32m"
        bl      app_version
        bl      out_bytes
        out     "\033[0m (AArch64, no PHP)\n\n\033[33mUsage:\033[0m\n  command [options] [arguments]\n\n\033[33mAvailable commands:\033[0m\n"
        la      x19, __start_commands
        la      x20, __stop_commands
1:      cmp     x19, x20
        b.hs    2f
        out     "  \033[32m"
        ldr     x0, [x19, #CMD_name]
        ldr     x1, [x19, #CMD_name_len]
        mov     x2, #22
        bl      out_padded
        out     "\033[0m"
        ldr     x0, [x19, #CMD_desc]
        ldr     x1, [x19, #CMD_desc_len]
        bl      out_bytes
        mov     w0, #'\n'
        bl      out_char
        add     x19, x19, #CMD_SIZE
        b       1b
2:      mov     x0, #0
        restore x21, x22
        restore x19, x20
        ret_fn

// app_version() -> x0, x1
fn app_version
        lit     x0, x1, "0.1.0"
        ret_fn
