#!/usr/bin/env bash
# sample.sh CONTAINER_ID OUTFILE [INTERVAL]: sample a container's cgroup v2 memory and CPU until the
# container is gone or this sampler is stopped. Runs in the laravel-bench-tools container with
# --cgroupns=host and the Docker host's /sys/fs/cgroup mounted read-only at /cg.
#
# Each line: epoch_seconds memory.current inactive_file anon cpu_usage_usec
#   peak memory  = max(memory.current - inactive_file), the working set `docker stats` reports
#   server CPU   = delta(cpu_usage_usec) / delta(time), per sample interval
set -uo pipefail
id=$1 out=$2 interval=${3:-0.25}

cg=
for candidate in "/cg/docker/$id" "/cg/system.slice/docker-$id.scope" "/cg/docker.slice/docker-$id.scope"; do
    [ -r "$candidate/memory.current" ] && cg=$candidate && break
done
[ -n "$cg" ] || { echo "sample.sh: no cgroup found for container $id" >&2; exit 1; }

while [ -r "$cg/memory.current" ]; do
    current=$(cat "$cg/memory.current" 2>/dev/null) || break
    cpu=$(awk '$1 == "usage_usec" { print $2 }' "$cg/cpu.stat" 2>/dev/null) || break
    awk -v now="$(date +%s.%N)" -v current="$current" -v cpu="$cpu" '
        $1 == "inactive_file" { inactive = $2 }
        $1 == "anon" { anon = $2 }
        END { print now, current, inactive + 0, anon + 0, cpu }
    ' "$cg/memory.stat" >> "$out" 2>/dev/null || break
    sleep "$interval"
done
