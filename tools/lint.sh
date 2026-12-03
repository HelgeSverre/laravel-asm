#!/usr/bin/env bash
# tools/lint.sh: ./armtisan lint. Pint for assembly.
#
#   - no trailing whitespace
#   - x18 is the platform register: never touch it
#   - no non-hint pointer-authentication instructions (retaa, pacga, blraa, ...): they are
#     SIGILL on cores without FEAT_PAuth, while paciasp/autiasp are NOPs there
#   - the binary: every instruction is 32 bits wide (it is AArch64; this check cannot fail)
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
fi

if [ $bad -gt 0 ]; then
    printf '\n  \e[41;37m FAIL \e[0m %d of %d files\n\n' "$bad" "$count"
    exit 1
fi
printf '\n  \e[42;30m PASS \e[0m %d files\n\n' "$count"
