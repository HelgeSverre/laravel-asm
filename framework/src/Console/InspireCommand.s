// framework/src/Console/InspireCommand.s
//
// php artisan inspire. Laravel ships with real quotes; these are the AArch64 cuts. The choice
// comes from getrandom(2), the attributions from nowhere in particular.

        .include "framework/include/laravel.inc"

        .set QT_text, 0
        .set QT_text_len, 8
        .set QT_author, 16
        .set QT_author_len, 24
        .set QT_SIZE, 32

        .text

        command "inspire", InspireCommand_handle, "Display an inspiring quote"

controller InspireCommand_handle
        save    x19, x20
        sub     sp, sp, #16
        mov     x0, sp
        mov     x1, #8
        mov     x2, #0
        syscall SYS_getrandom
        ldr     x19, [sp]
        add     sp, sp, #16
        cmp     x0, #8
        b.eq    1f
        bl      hrtime                  // no entropy to be had: the clock will do
        mov     x19, x0
1:      la      x9, quotes
        la      x10, quotes_end
        sub     x10, x10, x9
        mov     x11, #QT_SIZE
        udiv    x10, x10, x11           // how many
        udiv    x12, x19, x10
        msub    x12, x12, x10, x19      // which
        madd    x20, x12, x11, x9
        out     "\n  \033[1m“ "
        ldr     x0, [x20, #QT_text]
        ldr     x1, [x20, #QT_text_len]
        bl      out_bytes
        out     " ”\033[0m\n  \033[90m— "
        ldr     x0, [x20, #QT_author]
        ldr     x1, [x20, #QT_author_len]
        bl      out_bytes
        out     "\033[0m\n\n"
        mov     x0, #0
        restore x19, x20
        ret_fn

        .macro  quote text, author
        .pushsection .rodata.lit, "a"
.Lq\@:  .ascii  "\text"
.Lqe\@:
.La\@:  .ascii  "\author"
.Lae\@:
        .popsection
        .quad   .Lq\@, .Lqe\@ - .Lq\@, .La\@, .Lae\@ - .La\@
        .endm

        .section .rodata
        .balign 8
quotes:
        quote   "Simplicity is the ultimate sophistication. Every instruction is 32 bits.", "Leonardo da Vinci, probably"
        quote   "I think, therefore I BL.", "René Descartes, with link"
        quote   "Well begun is half done. Well returned is RET.", "Aristotle, from x30"
        quote   "Waste no more time arguing about what a good register should be. Be x19.", "Marcus Aurelius, callee-saved"
        quote   "The journey of a thousand miles begins with a single ADRP.", "Lao Tzu, page-aligned"
        quote   "Give me six hours to chop down a tree and I will spend the first four zeroing XZR.", "Abraham Lincoln, allegedly"
        quote   "Everything should be made as simple as possible, but not simpler than a load-store architecture.", "Albert Einstein, reduced"
        quote   "Nothing in life is to be feared, it is only to be understood. Except CONSTRAINED UNPREDICTABLE.", "Marie Curie, after reading the manual"
        quote   "Excellence is not an act but a habit. A habit is SUBS, then B.NE.", "Aristotle, unrolled"
        quote   "To be, or not to be: CSEL.", "William Shakespeare, branchless"
        quote   "Brevity is the soul of wit, and of fixed-width encodings.", "Polonius, who never had to decode Thumb"
        quote   "An ounce of prevention is worth a pound of cure. PACIASP is the ounce, where the hardware has it.", "Benjamin Franklin, probably"
        quote   "Know thyself. Then read MIDR_EL1, in case the hypervisor disagrees.", "Socrates, at EL0"
        quote   "Fall seven times, stand up eight. On EINTR, retry.", "Japanese proverb, Linux edition"
        quote   "Whether you think you can or you think you can't, you're right. The flags are set either way.", "Henry Ford, after a CMP"
        quote   "There is no PHP in this binary. There is only the instruction stream.", "The Zen of laravel-asm"
        quote   "The best way to predict the future is to execute it speculatively, then roll it back.", "Every branch predictor"
        quote   "Stay hungry. Stay foolish. Stay 16-byte aligned.", "sp, at every call"
quotes_end:
