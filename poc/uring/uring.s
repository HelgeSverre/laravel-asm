// exit status = -io_uring_setup(4, &params): 0 means io_uring is allowed
        .global _start
_start: mov     x0, #4
        ldr     x1, =params
        mov     x8, #425                // io_uring_setup
        svc     #0
        neg     x0, x0
        tbz     x0, #63, 1f             // positive fd came back negated -> report 0
        mov     x0, #0
1:      mov     x8, #93
        svc     #0
        .bss
params: .skip   120
