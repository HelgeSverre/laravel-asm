// abort(404) as `udf #404`: SIGILL handler reads imm16 from the faulting word
        .global _start
        .text
_start:
        mov     x0, #4                  // SIGILL
        adr     x1, sigact
        mov     x2, #0
        mov     x3, #8
        mov     x8, #134                // rt_sigaction
        svc     #0
        udf     #404                    // abort(404)
handler:                                // x0 signo, x1 siginfo*, x2 ucontext*
        ldr     x3, [x1, #16]           // si_addr = faulting pc
        ldr     w4, [x3]                // the instruction word
        and     w4, w4, #0xffff         // imm16
        adr     x5, msg_end - 3
        mov     w7, #10
        mov     x9, #3
1:      udiv    w6, w4, w7
        msub    w10, w6, w7, w4
        add     w10, w10, #'0'
        strb    w10, [x5], #-1
        mov     w4, w6
        subs    x9, x9, #1
        b.ne    1b
        mov     x0, #1
        adr     x1, msg
        mov     x2, #(msg_end - msg)
        mov     x8, #64                 // write
        svc     #0
        mov     x0, #0
        mov     x8, #94                 // exit_group
        svc     #0
        .data
        .balign 8
sigact: .quad   handler, 4, 0, 0        // sa_handler, SA_SIGINFO, restorer, mask
msg:    .ascii  "abort(000)\n"
msg_end:
