#!/bin/sh
# sh tools/views.sh resources/views/**/*.blade.html > build/views.s
# Registers every Blade template in section `views`, the bytes included verbatim with .incbin.
# resources/views/users/index.blade.html is the view "users.index".
echo '        .include "framework/include/bti.inc"'
i=0
for f in "$@"; do
    name=${f#resources/views/}
    name=${name%.blade.html}
    name=$(printf '%s' "$name" | tr '/' '.')
    cat <<ASM
        .section views, "a"
        .balign 8
        .quad   .Lvn$i, ${#name}, .Lvs$i, .Lve$i - .Lvs$i
        .section .rodata.views, "a"
.Lvn$i: .ascii  "$name"
.Lvs$i: .incbin "$f"
.Lve$i:
ASM
    i=$((i + 1))
done
