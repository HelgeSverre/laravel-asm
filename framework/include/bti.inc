// framework/include/bti.inc
//
// The ELF property note that marks an object file as compatible with Branch Target
// Identification and pointer authentication (GNU_PROPERTY_AARCH64_FEATURE_1_AND, BTI | PAC).
// ld keeps a feature in the binary only when every object file has it, so every source file
// includes this: laravel.inc does it for the files that include laravel.inc.
//
// With BTI in the binary's note, Linux maps a static binary's code with PROT_BTI on CPUs that
// have FEAT_BTI. Every indirect branch must then land on a landing pad: `bti c` or `paciasp`
// after a blr, `bti j` after a br (`bti c` and `paciasp` too after a br from x16 or x17). The fn,
// leaf and controller macros start every function with one; `./armtisan lint` checks.

        .ifndef BTI_INC
        .set    BTI_INC, 1
        .pushsection .note.gnu.property, "a"
        .balign 8
        .word   4                       // n_namesz: "GNU\0"
        .word   16                      // n_descsz
        .word   5                       // n_type: NT_GNU_PROPERTY_TYPE_0
        .asciz  "GNU"
        .word   0xc0000000              // pr_type: GNU_PROPERTY_AARCH64_FEATURE_1_AND
        .word   4                       // pr_datasz
        .word   3                       // BTI | PAC
        .word   0                       // to a multiple of 8
        .popsection
        .endif
