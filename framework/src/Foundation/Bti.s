// framework/src/Foundation/Bti.s
//
// Whether Branch Target Identification guards this process's code. Linux maps a static binary's
// code with PROT_BTI when the CPU has FEAT_BTI and the binary's ELF property note says BTI,
// which this one's does (framework/include/bti.inc). /proc/self/smaps then lists the mapping
// with "bt" among its VmFlags. The code is the first mapping: the lowest address, 0x400000.

        .include "framework/include/laravel.inc"

        .set SM_BUF, 4096

        .section .rodata
smaps_path:     .asciz "/proc/self/smaps"

        .bss
        .balign 16
sm_buf:         .skip SM_BUF

        .text

// bti_enforced() -> x0 = 1 if this process's code is in a BTI-guarded mapping, else 0
fn bti_enforced
        save    x19, x20
        mov     x0, #AT_FDCWD
        la      x1, smaps_path
        mov     x2, #(O_RDONLY | O_CLOEXEC)
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 8f             // no /proc: say not enforced
        mov     x19, x0
        la      x1, sm_buf
        mov     x2, #SM_BUF
        syscall SYS_read                // the first mapping fits: it is about 1 KiB
        mov     x20, x0
        mov     x0, x19
        syscall SYS_close
        cmp     x20, #1
        b.lt    8f
        la      x0, sm_buf              // its VmFlags line
        mov     x1, x20
        lit     x2, x3, "VmFlags:"
        bl      memfind
        tbnz    x0, #63, 8f
        la      x9, sm_buf
        add     x19, x9, x0             // the line, to its end
        sub     x20, x20, x0
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "\n"
        bl      memfind
        tbnz    x0, #63, 1f
        mov     x20, x0
1:      mov     x0, x19                 // flags are two letters each: " bt" is the bt flag
        mov     x1, x20
        lit     x2, x3, " bt"
        bl      memfind
        cmn     x0, #1
        cset    x0, ne
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn
