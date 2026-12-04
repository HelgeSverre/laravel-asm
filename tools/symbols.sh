#!/bin/sh
# nm -n build/pass1 | sh tools/symbols.sh > build/symbols.s
# Every text symbol, sorted by address: what out_symbol prints in backtraces.
awk '
$2 ~ /^[Tt]$/ && $3 !~ /^\$/ && $3 !~ /^\./ { addr[n] = $1; name[n] = $3; n++ }
END {
    print "        .include \"framework/include/bti.inc\""
    print "        .section .rodata"
    print "        .balign 8"
    print "        .global symtab"
    print "symtab:"
    for (i = 0; i < n; i++) printf "        .quad   0x%s, .Lsym%d, %d\n", addr[i], i, length(name[i])
    print "        .global symtab_count"
    printf "symtab_count:\n        .quad   %d\n", n
    for (i = 0; i < n; i++) printf ".Lsym%d: .ascii \"%s\"\n", i, name[i]
}'
