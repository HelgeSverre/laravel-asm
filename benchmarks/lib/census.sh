#!/usr/bin/env bash
# census.sh: count the processes and threads of the server container whose PID namespace this joins
# (docker run --pid=container:<server>), leaving out this script and anything it starts.
# Works for any image, FROM scratch included. Uses only builtins in the loop, so it forks nothing
# that could be counted.
#
# Output: processes=N, threads=N, then "count name" per thread name.
shopt -s nullglob
self=$$
processes=0 threads=0
names=()
for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    [ "$pid" = "$self" ] && continue
    read -r stat < "$dir/stat" 2> /dev/null || continue
    set -- ${stat##*) }
    [ "${2:-}" = "$self" ] && continue # a child of this script
    processes=$((processes + 1))
    for task in "$dir"/task/*; do
        threads=$((threads + 1))
        read -r name < "$task/comm" 2> /dev/null && names+=("$name")
    done
done
echo "processes=$processes"
echo "threads=$threads"
printf '%s\n' "${names[@]}" | sort | uniq -c | sort -rn
