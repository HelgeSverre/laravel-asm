#!/usr/bin/env bash
# report.sh OUT_DIR RESULTS_PATH: turns one run's raw output into RESULTS.md (stdout) and
# OUT_DIR/summary.tsv. Runs in the laravel-bench-tools container (bash, jq, awk, GNU coreutils).
# Every number in RESULTS.md comes from the files in OUT_DIR; nothing is typed in by hand.
set -euo pipefail
out=$1 rel=$2

meta() { sed -n "s/^$1=//p" "$out/meta.env" | head -1; }
version() { sed -n "s/^$2=//p" "$out/$1/versions.txt" 2> /dev/null | head -1; }

label() {
    case $1 in
        laravel-asm) echo "laravel-asm" ;;
        laravel-asm-sqlite) echo "laravel-asm (SQLite)" ;;
        laravel-rust) echo "Laravel Rust" ;;
        laravel-go) echo "Laravel Go" ;;
        laravel-php) echo "Laravel PHP (Octane + FrankenPHP)" ;;
        *) echo "$1" ;;
    esac
}

median() {
    sort -g | awk '{ a[NR] = $1 } END {
        if (NR == 0) print ""
        else if (NR % 2) print a[(NR + 1) / 2]
        else print (a[NR / 2] + a[NR / 2 + 1]) / 2
    }'
}
group() { # 1234567.8 -> 1,234,568
    awk -v n="$1" 'BEGIN {
        s = sprintf("%.0f", n); r = ""
        while (length(s) > 3) { r = "," substr(s, length(s) - 2) r; s = substr(s, 1, length(s) - 3) }
        print s r
    }'
}
fixed() { awk -v n="$1" -v d="$2" 'BEGIN { printf "%." d "f", n }'; }
ratio() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        if (a == "" || b == "" || b == 0) { print "—"; exit }
        r = a / b
        if (r >= 10) printf "%.0f×", r; else if (r >= 0.1) printf "%.1f×", r; else printf "%.3f×", r
    }'
}
mib() { awk -v n="$1" 'BEGIN { if (n == "") print "—"; else printf "%.1f MiB", n / 1048576 }'; }
bytes() { awk -v n="$1" 'BEGIN { if (n >= 1e9) printf "%.2f GB", n / 1e9; else if (n >= 1e6) printf "%.0f MB", n / 1e6; else printf "%.0f kB", n / 1e3 }'; }
census_file() { # the census taken after the last endpoint, in run order, that was measured
    local entry found=
    for entry in $(meta endpoints); do
        [ -s "$out/$1/${entry##*:}/census.txt" ] && found=$out/$1/${entry##*:}/census.txt
    done
    echo "$found"
}
census() { # census FW: "processes / threads" after the framework's last measured endpoint
    local file
    file=$(census_file "$1")
    [ -n "$file" ] || { echo "—"; return; }
    echo "$(sed -n 's/^processes=//p' "$file") / $(sed -n 's/^threads=//p' "$file")"
}
thread_names() { # thread_names FW: "armtisan ×65, ..."
    local file
    file=$(census_file "$1")
    [ -n "$file" ] || return 0
    awk 'NF == 2 && $1 ~ /^[0-9]+$/ { printf "%s`%s` ×%s", sep, $2, $1; sep = ", " }' "$file"
}

frameworks=$(meta frameworks)
endpoints=$(meta endpoints)
runs=$(meta runs)

# --- per-run rows: fw path run rps p50_ms p99_ms responses non200 errors --------------------------
: > "$out/runs.tsv"
for fw in $frameworks; do
    for entry in $endpoints; do
        path=${entry#*:} slug=${entry##*:}
        path=${path%:*}
        for n in $(seq 1 "$runs"); do
            file=$out/$fw/$slug/run-$n.json
            [ -s "$file" ] || continue
            jq -r --arg fw "$fw" --arg path "$path" --arg run "$n" '
                [ $fw, $path, $run,
                  (.summary.requestsPerSec // 0),
                  ((.latencyPercentiles.p50 // 0) * 1000),
                  ((.latencyPercentiles.p99 // 0) * 1000),
                  ([.statusCodeDistribution[]?] | add // 0),
                  ([.statusCodeDistribution | to_entries[]? | select(.key != "200") | .value] | add // 0),
                  ([.errorDistribution[]?] | add // 0)
                ] | @tsv' "$file" >> "$out/runs.tsv"
        done
    done
done

# --- per endpoint summary ----------------------------------------------------------------------------
# fw path check rps p50 p99 responses failures peak_ws peak_anon cpu_pct
printf 'framework\tendpoint\tcheck\trps_median\tp50_ms_median\tp99_ms_median\tresponses\tfailures\tpeak_working_set_bytes\tpeak_anon_bytes\tserver_cpu_pct_median\n' > "$out/summary.tsv"
check_of() { # check_of FW SLUG
    local status
    status=$(cat "$out/$1/status" 2> /dev/null || echo "not run")
    if [ "$status" != ok ]; then
        echo "not run: $status"
    else
        cat "$out/$1/$2/verify.status" 2> /dev/null || echo "not verified"
    fi
}
column() { awk -F'\t' -v fw="$1" -v path="$2" -v col="$3" '$1 == fw && $2 == path { print $col }' "$out/runs.tsv"; }
sum() { awk '{ s += $1 } END { printf "%d", s }'; }

for fw in $frameworks; do
    for entry in $endpoints; do
        path=${entry#*:} slug=${entry##*:}
        path=${path%:*}
        check=$(check_of "$fw" "$slug")
        rps= p50= p99= responses= failures= ws= anon= cpu=
        if [ "$check" = PASS ] && [ -n "$(column "$fw" "$path" 4)" ]; then
            rps=$(column "$fw" "$path" 4 | median)
            p50=$(column "$fw" "$path" 5 | median)
            p99=$(column "$fw" "$path" 6 | median)
            responses=$(column "$fw" "$path" 7 | sum)
            failures=$( (column "$fw" "$path" 8; column "$fw" "$path" 9) | sum)
            samples=$out/$fw/$slug/samples.log
            if [ -s "$samples" ]; then
                ws=$(awk '{ w = $2 - $3; if (w > m) m = w } END { printf "%d", m }' "$samples")
                anon=$(awk '{ if ($4 > m) m = $4 } END { printf "%d", m }' "$samples")
                cpu=$(awk 'NR > 1 { dt = $1 - t; if (dt > 0) print ($5 - c) / 1e6 / dt * 100 } { t = $1; c = $5 }' "$samples" | median)
            fi
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$fw" "$path" "$check" "$rps" "$p50" "$p99" \
            "$responses" "$failures" "$ws" "$anon" "$cpu" >> "$out/summary.tsv"
    done
done

field() { awk -F'\t' -v fw="$1" -v path="$2" -v col="$3" 'NR > 1 && $1 == fw && $2 == path { print $col }' "$out/summary.tsv"; }

# --- RESULTS.md ----------------------------------------------------------------------------------------
cat << EOF
# Benchmark results

Generated by \`benchmarks/run.sh\` (\`./armtisan benchmark\`) on $(meta date_utc), commit \`$(meta git_commit)\`$([ "$(meta git_dirty_files)" != 0 ] && echo " plus uncommitted changes (\`git status --porcelain\` listed $(meta git_dirty_files) path(s))").
Raw output: [\`$rel/\`](${rel#benchmarks/}/). This file is rewritten by every run; don't edit it by hand.

## Results

Median of $runs runs × $(meta duration) s at $(meta connections) keep-alive connections, after a $(meta warmup) s warm-up. Each server: its own container, \`--cpus $(meta server_cpus) --memory $(meta server_memory)\`, pinned to CPU $(meta server_cpuset); oha on CPUs $(meta loadgen_cpuset).

| Framework | Endpoint | Check | Req/s | p50 | p99 | Failed requests | Peak memory | Server CPU | vs Laravel PHP | vs Laravel Rust |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
EOF

for fw in $frameworks; do
    for entry in $endpoints; do
        path=${entry#*:}
        path=${path%:*}
        check=$(field "$fw" "$path" 3)
        rps=$(field "$fw" "$path" 4)
        if [ "$check" = PASS ] && [ -n "$rps" ]; then
            php=$(field laravel-php "$path" 4)
            rust=$(field laravel-rust "$path" 4)
            vs_php=$([ "$fw" = laravel-php ] && echo "1.0×" || ratio "$rps" "$php")
            vs_rust=$([ "$fw" = laravel-rust ] && echo "1.0×" || ratio "$rps" "$rust")
            cpu=$(field "$fw" "$path" 11)
            printf '| %s | `%s` | pass | %s | %s ms | %s ms | %s of %s | %s | %s | %s | %s |\n' \
                "$(label "$fw")" "$path" "$(group "$rps")" "$(fixed "$(field "$fw" "$path" 5)" 2)" \
                "$(fixed "$(field "$fw" "$path" 6)" 2)" "$(group "$(field "$fw" "$path" 8)")" \
                "$(group "$(field "$fw" "$path" 7)")" "$(mib "$(field "$fw" "$path" 9)")" \
                "$([ -n "$cpu" ] && echo "$(fixed "$cpu" 0) %" || echo "—")" "$vs_php" "$vs_rust"
        else
            printf '| %s | `%s` | **%s** | — | — | — | — | — | — | — | — |\n' "$(label "$fw")" "$path" "$check"
        fi
    done
done

cat << EOF

- **Req/s, p50, p99**: oha's requests per second and latency percentiles for each run; the table shows the median run value of each.
- **Failed requests**: non-200 responses plus transport errors over all measured runs, out of all responses.
- **Peak memory**: the server container's highest working set (cgroup \`memory.current - inactive_file\`, what \`docker stats\` shows), sampled every 250 ms through the warm-up and the runs.
- **Server CPU**: median CPU use of the server container over the same samples. Near 100 % means the server was the bottleneck; well below it means something else (the load generator, the network, a lock) limited the run.
- **Check**: the endpoint answered one request with 200 and the expected body before any load was applied. A row that failed it has no numbers.

### Every run

| Framework | Endpoint | Run | Req/s | p50 | p99 | Responses | Non-200 | Errors |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
EOF
while IFS=$'\t' read -r fw path run rps p50 p99 responses non200 errors; do
    printf '| %s | `%s` | %s | %s | %s ms | %s ms | %s | %s | %s |\n' "$(label "$fw")" "$path" "$run" \
        "$(group "$rps")" "$(fixed "$p50" 2)" "$(fixed "$p99" 2)" "$(group "$responses")" "$non200" "$errors"
done < "$out/runs.tsv"

cat << EOF

## Verification

One \`GET\` per endpoint before it is benchmarked (\`benchmarks/lib/verify.sh\`). \`/up\` must answer 200 with a body containing "Application up"; \`/api/users/1\` must answer 200 with \`application/json\` holding the seeded user 1 (\`"id":1\`, "Test User", \`test@example.com\`, \`created_at\`, \`updated_at\`, no \`password\` or \`remember_token\`).
EOF
for fw in $frameworks; do
    for entry in $endpoints; do
        path=${entry#*:} slug=${entry##*:}
        path=${path%:*}
        dir=$out/$fw/$slug
        echo
        echo "**$(label "$fw") \`$path\`**: $(check_of "$fw" "$slug")"
        if [ -f "$dir/verify-headers.txt" ]; then
            bytes=$(wc -c < "$dir/verify-body" | tr -d ' ')
            echo
            echo '```http'
            grep -v '^$' "$dir/verify-headers.txt" | grep -i -v -E '^(date|x-request-id):'
            echo
            head -c 400 "$dir/verify-body"
            [ "$bytes" -gt 400 ] && printf '\n… (%s bytes in total)' "$bytes"
            echo
            echo '```'
        fi
    done
done

cat << EOF

## Method

**Machine.** $(meta host_cpu)$([ -n "$(meta host_instance)" ] && echo ", an EC2 $(meta host_instance)") ($(meta host_cores) cores), $(meta host_memory_gib) GiB, $(meta host_os). Docker $(meta docker_server) on $(meta docker_os)$([ -n "$(meta orbstack)" ] && echo " $(meta orbstack)")$(if [ -n "$(meta host_instance)" ]; then echo ", directly on the instance's kernel"; else echo ": a Linux $(meta docker_arch) VM (kernel $(meta docker_kernel))"; fi) with $(meta docker_ncpu) vCPUs and $(meta docker_memory_gib) GiB, cgroup $(meta docker_cgroup). Every image is linux/arm64 and runs natively, without emulation.

**Isolation.** One server at a time, each in its own container on the user-defined bridge network \`laravel-bench\`, with \`--cpus $(meta server_cpus) --cpuset-cpus $(meta server_cpuset) --memory $(meta server_memory) --memory-swap $(meta server_memory)\`. The load generator runs in a separate container with \`--cpuset-cpus $(meta loadgen_cpuset)\`, and the cgroup sampler on CPU $(meta sampler_cpuset). Each server starts from a fresh container whose entrypoint runs \`migrate:fresh --seed\` before serving.

**Procedure.** For each endpoint: verify it (above), start the sampler, run \`oha -z $(meta warmup)s\` as a warm-up and discard it, then $runs × \`oha -z $(meta duration)s -c $(meta connections) -w --no-tui --output-format json\` against \`http://<framework>:8000<endpoint>\`. oha keeps $(meta connections) HTTP/1.1 keep-alive connections busy (closed loop: a new request as soon as the previous one returns) and waits for in-flight requests at the deadline (\`-w\`).

**Tools.** $(meta oha) (\`$(meta oha_image)\`); curl and jq in \`laravel-bench-tools\` (Alpine) for the checks, the sampler and this report.

### What runs

| Server | Image size | Lifetime peak memory | Processes / threads | Build |
| --- | ---: | ---: | ---: | --- |
EOF
for fw in $frameworks; do
    size=$(cat "$out/$fw/image-bytes" 2> /dev/null || true)
    peak=$(cat "$out/$fw/memory.peak" 2> /dev/null || true)
    details=$(grep -v '^$' "$out/$fw/versions.txt" 2> /dev/null | sed 's/=/: /' | awk 'NR > 1 { printf "; " } { printf "%s", $0 }' || true)
    printf '| %s | %s | %s | %s | %s |\n' "$(label "$fw")" \
        "$([ -n "$size" ] && bytes "$size" || echo "—")" "$(mib "$peak")" "$(census "$fw")" "${details:-—}"
done

cat << EOF

Lifetime peak memory is the cgroup's \`memory.peak\` at the end of the framework's runs: start-up, migration, seeding and every benchmark, page cache included. Processes and threads are counted in the server's PID namespace after its last measured endpoint (\`benchmarks/lib/census.sh\`).

EOF
for fw in $frameworks; do
    case $fw in
        laravel-asm) cat << EOF
- **laravel-asm**: \`FROM scratch\` with \`build/armtisan\` (from \`./armtisan build\`), an empty \`storage/\` tree and a static AArch64 entrypoint (\`benchmarks/images/laravel-asm/entrypoint.s\`) that runs \`armtisan migrate:fresh --seed\`, then \`armtisan serve\`. Its workers ($(meta asm_workers)) are forked processes, each an \`epoll\` event loop over many keep-alive connections.
EOF
            ;;
        laravel-asm-sqlite) cat << EOF
- **laravel-asm (SQLite)**: the laravel-asm image with \`DB_CONNECTION=sqlite\`. \`migrate:fresh --seed\` writes \`storage/database/database.sqlite\`, and every Eloquent call goes through laravel-asm's SQLite driver: the SQLite 3 file format implemented in assembly, with SQLite's \`fcntl\` locks and its own SQL engine. \`find()\` sends \`select * from "users" where "users"."id" = ? limit 1\`; each worker parses it once into a statement cache, and the planner runs it as a b-tree lookup by rowid under a \`SHARED\` lock.
EOF
            ;;
        laravel-rust) cat << EOF
- **Laravel Rust**: generated inside the image build by the official installer (\`curl -fsSL https://laravel.com/install.sh | sh\`, \`laravel new bench --rust\`), then switched to SQLite and given \`GET /api/users/{user}\` (route model binding, \`Json<User>\`) and a seeder for the same ten users (\`benchmarks/images/laravel-rust/app/\`). \`cargo build --release\` with \`lto = "thin"\` and \`codegen-units = 1\`, as in Laravel's own benchmark app. \`APP_ENV=production\`, \`APP_DEBUG=false\`; \`APP_URL\` names the container so that the production host check (\`TrustHosts\`) accepts the requests.
EOF
            ;;
        laravel-php) cat << EOF
- **Laravel PHP**: \`composer create-project laravel/laravel\` on \`dunglas/frankenphp\` with \`php.ini-production\`, then \`laravel/octane\` with \`octane:install --server=frankenphp\`, \`php artisan install:api\` with \`Route::get('/users/{user}', fn (User \$user) => \$user)\`, the same ten users, \`composer install --no-dev -o\`, \`php artisan optimize\`, \`APP_ENV=production\` and \`APP_DEBUG=false\` (\`benchmarks/images/laravel-php/app/\`). Served by \`php artisan octane:frankenphp --workers=$(meta octane_workers)\`, the worker count Laravel used on its 1-vCPU instance.
EOF
            ;;
        laravel-go) cat << EOF
- **Laravel Go**: generated inside the image build by the official installer (\`laravel new bench --go\`), then switched to SQLite and given \`GET /api/users/{user}\` and a seeder for the same ten users (\`benchmarks/images/laravel-go/app/\`). \`CGO_ENABLED=0 go build -trimpath -ldflags="-s -w"\`, Laravel's benchmark build command. \`APP_ENV=production\`, \`APP_DEBUG=false\`, and \`APP_URL\` set for the same host check as Laravel Rust. Laravel didn't benchmark Laravel Go; it's here because it costs one more image.
EOF
            ;;
    esac
done

cat << EOF

## Caveats

- **Flat file against SQLite.** The laravel-asm row reads a fixed-width record from a flat file under \`storage/database/\`. The Laravel frameworks query SQLite through their ORMs and the SQLite library. These aren't the same work.$(case " $frameworks " in *" laravel-asm-sqlite "*) echo " The laravel-asm (SQLite) row reads the same kind of file the Laravel frameworks do, a SQLite 3 database, through its own SQL engine in place of the SQLite library." ;; esac)
- **\`/up\` isn't the same page everywhere.** laravel-asm answers with a static page from a route outside the middleware groups. Laravel Rust's and Laravel Go's health routes run before any middleware. Laravel PHP's goes through the router and global middleware, dispatches \`DiagnosingHealth\` and renders a Blade view. Body sizes are in the verification output above.
$(if [ -n "$(meta host_instance)" ]; then
    echo "- **One vCPU of a larger instance.** Laravel measured on a 1-vCPU AWS Graviton instance with the load generator on another machine. Here each server gets one pinned vCPU of a $(meta host_instance), and the load generator runs on other vCPUs of the same instance, so the network path is the loopback bridge rather than a VPC."
else
    echo '- **Docker on a Mac isn'"'"'t Graviton.** The servers run in a Linux VM on Apple silicon. VM vCPUs are host threads that macOS schedules across performance and efficiency cores, and `--cpuset-cpus` pins only inside the VM. Laravel measured on a 1-vCPU AWS Graviton instance. Absolute numbers will differ there.'
fi)
- **Not Laravel's methodology.** Laravel's benchmark (laravel.com/blog/laravel-rust-benchmark) drove an open-model k6 ramp from 1 to 2,000 requests per second over 20 minutes against a paginated chirps API on MySQL across the network, and took the busiest 10-second window with zero failures. This harness is closed-loop, local and SQLite-backed. Its numbers can't be compared with Laravel's 1,774 against 97 req/s.
- **One machine.** The load generator shares the host with the server under test, on separate vCPUs. Check the Server CPU column before reading too much into a throughput number.
- **Short runs.** $runs runs of $(meta duration) s each, reported as medians, without confidence intervals. The per-run table shows the spread.
- **Different concurrency models, one CPU each.** laravel-asm forks \`epoll\` workers ($(meta asm_workers)), Laravel Rust sizes its Tokio pool and Laravel Go its \`GOMAXPROCS\` from the CPUs they can see, and Laravel PHP runs $(meta octane_workers) Octane workers. Threads by name after the last measured endpoint:
EOF
for fw in $frameworks; do
    names=$(thread_names "$fw")
    [ -n "$names" ] && echo "  - $(label "$fw"): $names"
done

# Failed checks, listed again where nobody can miss them
failed=$(awk -F'\t' 'NR > 1 && $3 != "PASS" { printf "%s `%s` (%s); ", $1, $2, $3 }' "$out/summary.tsv")
if [ -n "$failed" ]; then
    echo "- **Not measured.** ${failed%; }. These rows have no numbers because the check failed. They weren't skipped."
fi
