#!/usr/bin/env bash
# tools/lint.sh: ./armtisan lint. Pint for assembly.
#
#   - no trailing whitespace
#   - x18 is the platform register: never touch it
#   - no non-hint pointer-authentication instructions (retaa, pacga, blraa, ...): they are
#     SIGILL on cores without FEAT_PAuth, while paciasp/autiasp are NOPs there
#   - the binary: every instruction is 32 bits wide (it is AArch64; this check cannot fail)
#   - the binary: its ELF property note says BTI, every function starts with a landing pad
#     (paciasp, bti c, bti j), and every route leads to a bti j except GET /bti, the demo of
#     what happens when one does not
set -uo pipefail
cd "$(dirname "$0")/.."

files=$(find app framework routes database -name '*.s' | sort)
bad=0
count=0
for f in $files; do
    count=$((count + 1))
    problems=""
    if grep -nE '[[:space:]]+$' "$f" >/dev/null; then
        problems+="trailing whitespace on line(s) $(grep -nE '[[:space:]]+$' "$f" | cut -d: -f1 | paste -sd, -). "
    fi
    if sed 's#//.*##; s/"[^"]*"//g' "$f" | grep -nwE 'x18|w18' >/dev/null; then
        problems+="uses x18, the platform register. "
    fi
    if sed 's#//.*##; s/"[^"]*"//g' "$f" | grep -niE '^[[:space:]]*([A-Za-z0-9_.]+:)?[[:space:]]*(retaa|retab|pacga|blraa|blrab|braa|brab|eretaa|eretab|ldraa|ldrab)([[:space:]]|$)' >/dev/null; then
        problems+="non-hint PAC instruction (SIGILL without FEAT_PAuth). "
    fi
    if [ -n "$problems" ]; then
        printf '  \e[31m⨯\e[0m %s  %s\n' "$f" "$problems"
        bad=$((bad + 1))
    else
        printf '  \e[32m✓\e[0m %s\n' "$f"
    fi
done

if [ -x build/armtisan ]; then
    widths=$(objdump -d build/armtisan | awk -F'\t' '/^ +[0-9a-f]+:\t/ { gsub(/ /, "", $2); print length($2) }' | sort | uniq -c)
    total=$(awk '{ s += $1 } END { print s }' <<< "$widths")
    other=$(awk '$2 != 8 { s += $1 } END { print s + 0 }' <<< "$widths")
    printf '\n  %s instructions in build/armtisan; %s of them are 32 bits wide.\n' "$total" "$((total - other))"
    [ "$other" = 0 ] || bad=$((bad + 1))

    if readelf -n build/armtisan | grep -q 'AArch64 feature: BTI'; then
        printf '  The ELF property note says BTI and PAC: Linux guards the code where the CPU has BTI.\n'
    else
        printf '  \e[31m⨯\e[0m build/armtisan has no BTI property note: some object file lacks framework/include/bti.inc.\n'
        bad=$((bad + 1))
    fi

    # Every function's first instruction, by address: objdump's symbol headers against readelf's FUNCs
    unpadded=$(awk 'NR == FNR { if ($4 == "FUNC") want[$2] = $8; next }
        /^[0-9a-f]+ <.*>:$/ { cur = $1; next }
        cur != "" && /^ +[0-9a-f]+:/ {
            ins = $0; sub(/^ +[0-9a-f]+:[ \t]+/, "", ins); gsub(/[ \t]+/, " ", ins)
            if ((cur in want) && want[cur] != "_start" && ins !~ /^(paciasp|bti (c|j|jc))( |$)/) print want[cur]
            cur = ""
        }' <(readelf -sW build/armtisan) <(objdump -d --no-show-raw-insn build/armtisan) | sort -u)
    nfunc=$(readelf -sW build/armtisan | awk '$4 == "FUNC"' | wc -l)
    if [ -z "$unpadded" ]; then
        printf '  %s functions; every one starts with a landing pad (paciasp, bti c or bti j).\n' "$nfunc"
    else
        printf '  \e[31m⨯\e[0m no landing pad, so an indirect call there faults under BTI: %s\n' "$(paste -sd' ' - <<< "$unpadded")"
        bad=$((bad + 1))
    fi

    # The console kernel enters a command with a br, as the router enters a controller: each
    # handler in the commands table (40-byte entries, the handler at +16) must start with bti j
    cmdbad=$(objcopy -O binary --only-section=commands build/armtisan /dev/stdout | od -An -v -t x8 |
        tr -s ' ' '\n' | grep . | awk 'NR % 5 == 3 { sub(/^0+/, ""); print }' |
        awk 'NR == FNR { want[$1] = 1; next }
            /^[0-9a-f]+ <.*>:$/ { a = $1; sub(/^0+/, "", a); name = $2; next }
            name != "" && /^ +[0-9a-f]+:/ {
                if (a in want) { ins = $0; sub(/^ +[0-9a-f]+:[ \t]+/, "", ins); gsub(/[ \t]+/, " ", ins); seen[a] = 1
                                 if (ins !~ /^bti jc?( |$)/) print name }
                name = ""
            }
            END { for (a in want) if (!(a in seen)) print "0x" a }' - <(objdump -d --no-show-raw-insn build/armtisan))
    ncmd=$(( $(objcopy -O binary --only-section=commands build/armtisan /dev/stdout | wc -c) / 40 ))
    if [ -z "$cmdbad" ]; then
        printf '  %s commands; every one leads to a bti j.\n' "$ncmd"
    else
        printf '  \e[31m⨯\e[0m commands whose handler does not start with bti j: %s\n' "$(paste -sd' ' - <<< "$cmdbad")"
        bad=$((bad + 1))
    fi

    unguarded=$(build/armtisan route:list | sed 's/\x1b\[[0-9;]*m//g' | grep ' no bti j$' | grep -v ' DebugController@unguarded ')
    if [ -z "$unguarded" ]; then
        printf '  Every route leads to a bti j, apart from GET /bti, which shows what happens when one does not.\n'
    else
        printf '  \e[31m⨯\e[0m routes whose handler is not a controller:\n%s\n' "$unguarded"
        bad=$((bad + 1))
    fi
fi

if [ $bad -gt 0 ]; then
    printf '\n  \e[41;37m FAIL \e[0m %d of %d files\n\n' "$bad" "$count"
    exit 1
fi
printf '\n  \e[42;30m PASS \e[0m %d files\n\n' "$count"
