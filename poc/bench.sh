#!/bin/sh
# Runs inside rust:1-alpine (linux/arm64). Same container, same 4 CPUs for every server and for wrk.
set -e
apk add --no-cache wrk binutils nginx procps >/dev/null 2>&1
cd /src/axum && cargo build --release -q 2>&1 | tail -3
as -o /tmp/s4.o /src/server.s && ld -static -o /tmp/asm4 /tmp/s4.o
as --defsym WORKERS=64 -o /tmp/s64.o /src/server.s && ld -static -o /tmp/asm64 /tmp/s64.o
run() { # name url conns
  echo "=== $1 c=$3"; wrk -t2 -c$3 -d10s "$2" | grep -E "Requests/sec|Latency|Non-2xx|Socket errors"
}
/tmp/asm4 & sleep 0.3; run "asm prefork x4" http://127.0.0.1:8080/json 4; kill $(pgrep asm4) 2>/dev/null || pkill asm4; sleep 0.3
/tmp/asm64 & sleep 0.3; run "asm prefork x64" http://127.0.0.1:8080/json 64
echo "asm RSS kB per worker:"; ps -C asm64 -o rss= | sort -u | tr '\n' ' '; echo; pkill asm64; sleep 0.3
TOKIO_WORKER_THREADS=4 /src/axum/target/release/axum-hello & sleep 0.3
run "axum 0.8 (tokio x4)" http://127.0.0.1:8083/json 4; run "axum 0.8 (tokio x4)" http://127.0.0.1:8083/json 64
echo "axum RSS kB:"; ps -C axum-hello -o rss=
nginx -c /src/nginx.conf; sleep 0.3
run "nginx x4 return 200" http://127.0.0.1:8081/json 4; run "nginx x4 return 200" http://127.0.0.1:8081/json 64
