#!/usr/bin/env bash
# benchmarks/run.sh: laravel-asm against Laravel Rust, Laravel Go and Laravel PHP (Octane + FrankenPHP).
#
#   ./armtisan benchmark [framework ...]        or        bash benchmarks/run.sh [framework ...]
#
# Frameworks: laravel-asm laravel-asm-sqlite laravel-rust laravel-go laravel-php (default: all five).
# Endpoints:  /up and /api/users/1 (the seeded "Test User", as JSON).
#
# Every server runs in its own linux/arm64 container with the same limits, on a user-defined network;
# oha runs in another container pinned to other cores. Each endpoint is verified (status and body)
# before it is measured; a failed check is reported in RESULTS.md, never skipped silently.
#
# Environment, with defaults:
#   CONNECTIONS=64  DURATION=15 (seconds per run)  RUNS=3  WARMUP=5 (seconds)
#   SERVER_CPUS=1  SERVER_MEMORY=1g  SERVER_CPUSET=1  LOADGEN_CPUSET=4-7  SAMPLER_CPUSET=11
#   ASM_WORKERS=(one per CPU)  OCTANE_WORKERS=4  READY_TIMEOUT=120
#   SKIP_BUILD=0 (1: use the images already built)  OHA_IMAGE=ghcr.io/hatoo/oha:1.17.0
#
# Output: benchmarks/results/<UTC timestamp>/ (raw oha JSON, samples, logs) and benchmarks/RESULTS.md.
# Runs on bash 3.2 (macOS /bin/bash); needs only bash and docker on the host.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
BENCH=$ROOT/benchmarks

CONNECTIONS=${CONNECTIONS:-64}
DURATION=${DURATION:-15}
RUNS=${RUNS:-3}
WARMUP=${WARMUP:-5}
SERVER_CPUS=${SERVER_CPUS:-1}
SERVER_MEMORY=${SERVER_MEMORY:-1g}
SERVER_CPUSET=${SERVER_CPUSET:-1}
LOADGEN_CPUSET=${LOADGEN_CPUSET:-4-7}
SAMPLER_CPUSET=${SAMPLER_CPUSET:-11}
ASM_WORKERS=${ASM_WORKERS:-}       # empty: the framework's default, one event loop per CPU
OCTANE_WORKERS=${OCTANE_WORKERS:-4}
READY_TIMEOUT=${READY_TIMEOUT:-120}
SKIP_BUILD=${SKIP_BUILD:-0}
OHA_IMAGE=${OHA_IMAGE:-ghcr.io/hatoo/oha:1.17.0}

NETWORK=laravel-bench
TOOLS=laravel-bench-tools
SAMPLER=lb-sampler
ALL_FRAMEWORKS="laravel-asm laravel-asm-sqlite laravel-rust laravel-go laravel-php"
# kind:path:slug. kind picks the check in lib/verify.sh; slug names the results directory.
ENDPOINTS="up:/up:up user:/api/users/1:api-users-1"

say() { printf '\n   \033[44;37m INFO \033[0m %s\n' "$*"; }
warn() { printf '\n   \033[43;30m WARN \033[0m %s\n' "$*" >&2; }
die() { printf '\n   \033[41;37m ERROR \033[0m %s\n\n' "$*" >&2; exit 1; }

image_of() {
    case $1 in
        laravel-asm-sqlite) echo laravel-bench-asm ;; # the same image, with DB_CONNECTION=sqlite
        *) echo "laravel-bench-${1#laravel-}" ;;
    esac
}

# Per-framework `docker run` arguments, one per line
run_args_of() {
    case $1 in
        laravel-asm) [ -z "$ASM_WORKERS" ] || printf '%s\n' -e "WORKERS=$ASM_WORKERS" ;;
        laravel-asm-sqlite)
            printf '%s\n' -e DB_CONNECTION=sqlite
            [ -z "$ASM_WORKERS" ] || printf '%s\n' -e "WORKERS=$ASM_WORKERS"
            ;;
        # Laravel Rust and Go only answer the host in APP_URL in production (TrustHosts)
        laravel-rust) printf '%s\n' -e "APP_URL=http://laravel-rust:8000" ;;
        laravel-go) printf '%s\n' -e "APP_URL=http://laravel-go:8000" ;;
        laravel-php) printf '%s\n' -e "OCTANE_WORKERS=$OCTANE_WORKERS" ;;
    esac
}

tools() { docker run --rm --network "$NETWORK" -v "$BENCH/lib:/bench/lib:ro" "$@"; }

build_image() { # build_image FRAMEWORK LOGFILE
    local fw=$1 log=$2
    case $fw in
        laravel-asm | laravel-asm-sqlite)
            { bash ./armtisan build &&
                docker build --platform linux/arm64 --progress=plain --build-context armtisan=build \
                    -t laravel-bench-asm "$BENCH/images/laravel-asm"; } > "$log" 2>&1
            ;;
        *)
            docker build --platform linux/arm64 --progress=plain -t "$(image_of "$fw")" \
                "$BENCH/images/$fw" > "$log" 2>&1
            ;;
    esac
}

record_meta() {
    {
        echo "stamp=$STAMP"
        echo "date_utc=$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        echo "frameworks=$FRAMEWORKS"
        echo "endpoints=$ENDPOINTS"
        echo "connections=$CONNECTIONS"
        echo "duration=$DURATION"
        echo "runs=$RUNS"
        echo "warmup=$WARMUP"
        echo "server_cpus=$SERVER_CPUS"
        echo "server_memory=$SERVER_MEMORY"
        echo "server_cpuset=$SERVER_CPUSET"
        echo "loadgen_cpuset=$LOADGEN_CPUSET"
        echo "sampler_cpuset=$SAMPLER_CPUSET"
        echo "asm_workers=${ASM_WORKERS:-one per CPU}"
        echo "octane_workers=$OCTANE_WORKERS"
        echo "oha_image=$OHA_IMAGE"
        echo "oha=$(docker run --rm "$OHA_IMAGE" --version 2>/dev/null | head -1)"
        echo "git_commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
        echo "git_dirty_files=$(git status --porcelain --untracked-files=no -- . ':!benchmarks/RESULTS.md' 2>/dev/null | wc -l | tr -d ' ')"
        if [ "$(uname -s)" = Darwin ]; then
            echo "host_cpu=$(sysctl -n machdep.cpu.brand_string)"
            echo "host_cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo ?) performance + $(sysctl -n hw.perflevel1.physicalcpu 2>/dev/null || echo ?) efficiency"
            echo "host_memory_gib=$(($(sysctl -n hw.memsize) / 1073741824))"
            echo "host_os=macOS $(sw_vers -productVersion)"
        else
            # arm64 /proc/cpuinfo has no model name; lscpu knows it (Neoverse-V2 on Graviton4)
            echo "host_cpu=$(sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -1 | grep . ||
                lscpu 2>/dev/null | sed -n 's/^Model name:[[:space:]]*//p' | head -1)"
            [ -r /sys/devices/virtual/dmi/id/product_name ] && echo "host_instance=$(cat /sys/devices/virtual/dmi/id/product_name)"
            echo "host_cores=$(nproc)"
            echo "host_memory_gib=$(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo)"
            echo "host_os=$(uname -sr)"
        fi
        command -v orb > /dev/null 2>&1 && echo "orbstack=$(orb version 2>/dev/null | sed -n 's/^Version: //p')"
        docker info --format 'docker_server={{.ServerVersion}}
docker_os={{.OperatingSystem}}
docker_kernel={{.KernelVersion}}
docker_arch={{.Architecture}}
docker_ncpu={{.NCPU}}
docker_memory_gib={{.MemTotal}}
docker_cgroup={{.CgroupDriver}} v{{.CgroupVersion}}'
    } > "$OUT/meta.env"
    # MemTotal is in bytes; keep the file human-readable
    awk -F= '$1 == "docker_memory_gib" { printf "%s=%.1f\n", $1, $2 / 1073741824; next } { print }' \
        "$OUT/meta.env" > "$OUT/meta.env.tmp" && mv "$OUT/meta.env.tmp" "$OUT/meta.env"
}

preflight() {
    command -v docker > /dev/null || die "docker is not installed"
    docker info > /dev/null 2>&1 || die "the Docker daemon is not running"
    case $(docker info --format '{{.Architecture}}') in
        aarch64 | arm64) ;;
        *) die "Docker runs $(docker info --format '{{.Architecture}}'); these images are linux/arm64 only" ;;
    esac
    local fw
    for fw in $FRAMEWORKS; do
        case " $ALL_FRAMEWORKS " in
            *" $fw "*) ;;
            *) die "Unknown framework '$fw'. Choose from: $ALL_FRAMEWORKS" ;;
        esac
    done
}

start_sampler() { # start_sampler CONTAINER_ID OUTFILE (inside $OUT)
    docker rm -f "$SAMPLER" > /dev/null 2>&1 || true
    docker run -d --name "$SAMPLER" --cgroupns=host --cpuset-cpus "$SAMPLER_CPUSET" \
        -v /sys/fs/cgroup:/cg:ro -v "$BENCH/lib:/bench/lib:ro" -v "$OUT:/out" \
        "$TOOLS" bash /bench/lib/sample.sh "$1" "/out/$2" > /dev/null
}

stop_sampler() { docker rm -f "$SAMPLER" > /dev/null 2>&1 || true; }

oha() { # oha URL SECONDS OUTFILE
    docker run --rm --network "$NETWORK" --cpuset-cpus "$LOADGEN_CPUSET" --ulimit nofile=65536:65536 \
        "$OHA_IMAGE" -z "${2}s" -c "$CONNECTIONS" -w --no-tui --output-format json "$1" > "$3"
}

bench_framework() { # bench_framework FRAMEWORK
    local fw=$1 dir=$OUT/$1 name=lb-$1 image id cid entry kind path slug result run args=()
    image=$(image_of "$fw")

    docker image inspect -f '{{.Size}}' "$image" > "$dir/image-bytes"
    cid=$(docker create "$image")
    docker cp "$cid:/versions.txt" "$dir/versions.txt" > /dev/null 2>&1 || echo "versions=unknown" > "$dir/versions.txt"
    docker rm "$cid" > /dev/null

    while IFS= read -r entry; do args+=("$entry"); done < <(run_args_of "$fw")
    docker rm -f "$name" > /dev/null 2>&1 || true
    say "$fw: starting $image (--cpus $SERVER_CPUS --cpuset-cpus $SERVER_CPUSET --memory $SERVER_MEMORY)"
    docker run -d --name "$name" --network "$NETWORK" --network-alias "$fw" \
        --cpus "$SERVER_CPUS" --cpuset-cpus "$SERVER_CPUSET" \
        --memory "$SERVER_MEMORY" --memory-swap "$SERVER_MEMORY" \
        ${args[@]+"${args[@]}"} "$image" > /dev/null
    id=$(docker inspect -f '{{.Id}}' "$name")

    if ! tools "$TOOLS" curl -fsS -o /dev/null -m 5 --retry "$READY_TIMEOUT" --retry-delay 1 \
        --retry-all-errors --retry-connrefused "http://$fw:8000/up" > "$dir/ready.log" 2>&1; then
        echo "did not answer /up within ${READY_TIMEOUT}s" > "$dir/status"
        warn "$fw did not answer /up within ${READY_TIMEOUT}s; see $dir/server.log"
    else
        echo ok > "$dir/status"
        for entry in $ENDPOINTS; do
            kind=${entry%%:*} path=${entry#*:} slug=${entry##*:}
            path=${path%:*}
            mkdir -p "$dir/$slug"
            result=$(tools -v "$dir/$slug:/out" "$TOOLS" bash /bench/lib/verify.sh "http://$fw:8000$path" "$kind" /out)
            echo "$result" > "$dir/$slug/verify.status"
            if [ "$result" != PASS ]; then
                warn "$fw $path: verification $result"
                continue
            fi
            say "$fw $path: verified; warm-up ${WARMUP}s, then $RUNS x ${DURATION}s at $CONNECTIONS connections"
            start_sampler "$id" "$fw/$slug/samples.log"
            oha "http://$fw:8000$path" "$WARMUP" "$dir/$slug/warmup.json"
            for run in $(seq 1 "$RUNS"); do
                oha "http://$fw:8000$path" "$DURATION" "$dir/$slug/run-$run.json"
                printf '      run %s: %s req/s\n' "$run" \
                    "$(sed -n 's/^ *"requestsPerSec": \([0-9]*\).*/\1/p' "$dir/$slug/run-$run.json" | head -1)"
            done
            stop_sampler
            tools --pid "container:$name" "$TOOLS" bash /bench/lib/census.sh > "$dir/$slug/census.txt" 2>&1 || true
        done
    fi

    tools --cgroupns=host -v /sys/fs/cgroup:/cg:ro "$TOOLS" sh -c \
        "cat /cg/docker/$id/memory.peak 2>/dev/null || cat /cg/system.slice/docker-$id.scope/memory.peak 2>/dev/null" \
        > "$dir/memory.peak" || true
    docker logs "$name" > "$dir/server.log" 2>&1 || true
    docker rm -f "$name" > /dev/null
}

cleanup() {
    stop_sampler
    local fw
    for fw in $ALL_FRAMEWORKS; do docker rm -f "lb-$fw" > /dev/null 2>&1 || true; done
}

main() {
    FRAMEWORKS=${*:-$ALL_FRAMEWORKS}
    preflight
    STAMP=$(date -u +%Y%m%dT%H%M%SZ)
    OUT=$BENCH/results/$STAMP
    mkdir -p "$OUT/build"
    trap cleanup EXIT

    say "Results: benchmarks/results/$STAMP"
    docker build -q --platform linux/arm64 -t "$TOOLS" "$BENCH/images/tools" > /dev/null
    local cpuset
    for cpuset in "$SERVER_CPUSET" "$LOADGEN_CPUSET" "$SAMPLER_CPUSET"; do
        docker run --rm --cpuset-cpus "$cpuset" "$TOOLS" true 2> /dev/null ||
            die "cpuset '$cpuset' is not available (Docker has $(docker info --format '{{.NCPU}}') CPUs); set SERVER_CPUSET, LOADGEN_CPUSET and SAMPLER_CPUSET"
    done
    docker network inspect "$NETWORK" > /dev/null 2>&1 || docker network create "$NETWORK" > /dev/null
    record_meta

    local fw
    for fw in $FRAMEWORKS; do
        mkdir -p "$OUT/$fw"
        if [ "$SKIP_BUILD" != 1 ]; then
            say "$fw: building $(image_of "$fw") (log: benchmarks/results/$STAMP/build/$fw.log)"
            if ! build_image "$fw" "$OUT/build/$fw.log"; then
                echo "image build failed (see build/$fw.log)" > "$OUT/$fw/status"
                warn "$fw: image build failed; last lines of the log:"
                tail -15 "$OUT/build/$fw.log" >&2
                continue
            fi
        elif ! docker image inspect "$(image_of "$fw")" > /dev/null 2>&1; then
            echo "image $(image_of "$fw") missing (SKIP_BUILD=1)" > "$OUT/$fw/status"
            warn "$fw: image $(image_of "$fw") does not exist; run without SKIP_BUILD=1"
            continue
        fi
        bench_framework "$fw"
    done

    docker run --rm -v "$BENCH/lib:/bench/lib:ro" -v "$OUT:/out" "$TOOLS" \
        bash /bench/lib/report.sh /out "benchmarks/results/$STAMP" > "$OUT/RESULTS.md"
    cp "$OUT/RESULTS.md" "$BENCH/RESULTS.md"
    say "Wrote benchmarks/RESULTS.md"
    sed -n '/^## Results/,/^## /p' "$BENCH/RESULTS.md" | sed '$d'
}

main "$@"
