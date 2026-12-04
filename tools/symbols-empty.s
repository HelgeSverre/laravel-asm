// The first link pass: an empty symbol table, so .text lands where it will in the final binary.
        .include "framework/include/bti.inc"
        .section .rodata
        .balign 8
        .global symtab
symtab:
        .global symtab_count
symtab_count:
        .quad   0
