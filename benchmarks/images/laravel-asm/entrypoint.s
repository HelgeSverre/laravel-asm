// benchmarks/images/laravel-asm/entrypoint.s
//
// The laravel-asm image is FROM scratch, so there is no shell to run
// `armtisan migrate:fresh --seed && exec armtisan serve`. This is that line, in AArch64:
// clone, execve migrate:fresh --seed, wait4, then execve serve in place of this process.
// A failed migration is reported on stderr and serving goes ahead anyway, so the benchmark's
// verification step reports the broken route instead of the container dying silently.

        .set    SYS_write, 64
        .set    SYS_exit_group, 94
        .set    SYS_clone, 220
        .set    SYS_execve, 221
        .set    SYS_wait4, 260
        .set    SIGCHLD, 17

        .text
        .global _start
_start:
        ldr     x19, [sp]                       // argc
        add     x20, sp, #8                     // argv
        add     x21, x20, x19, lsl #3
        add     x21, x21, #8                    // envp = &argv[argc + 1]

        mov     x0, #SIGCHLD                    // fork(): clone(SIGCHLD, 0, 0, 0, 0)
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        mov     x4, #0
        mov     x8, #SYS_clone
        svc     #0
        cbz     x0, child
        tbnz    x0, #63, failed                 // clone failed: skip the migration

        sub     sp, sp, #16                     // wait4(pid, &status, 0, NULL)
        mov     x1, sp
        mov     x2, #0
        mov     x3, #0
        mov     x8, #SYS_wait4
        svc     #0
        ldr     w9, [sp]
        add     sp, sp, #16
        cbz     w9, serve                       // exited with status 0

failed:
        mov     x0, #2
        adrp    x1, warning
        add     x1, x1, :lo12:warning
        mov     x2, #(warning_end - warning)
        mov     x8, #SYS_write
        svc     #0

serve:
        adrp    x1, serve_argv
        add     x1, x1, :lo12:serve_argv
        b       exec

child:
        adrp    x1, migrate_argv
        add     x1, x1, :lo12:migrate_argv

exec:   // execve("/app/armtisan", x1, envp); only returns on failure
        adrp    x0, armtisan
        add     x0, x0, :lo12:armtisan
        mov     x2, x21
        mov     x8, #SYS_execve
        svc     #0
        mov     x0, #127
        mov     x8, #SYS_exit_group
        svc     #0

        .section .rodata
armtisan:       .asciz  "/app/armtisan"
migrate:        .asciz  "migrate:fresh"
seed:           .asciz  "--seed"
serve_cmd:      .asciz  "serve"
warning:        .ascii  "entrypoint: `armtisan migrate:fresh --seed` failed; serving anyway\n"
warning_end:

        .data
        .balign 8
migrate_argv:   .quad   armtisan, migrate, seed, 0
serve_argv:     .quad   armtisan, serve_cmd, 0
