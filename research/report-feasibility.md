# Report: technical feasibility of laravel-asm on AArch64 (2026-12-03)

Test machine: Apple M2 Pro, Darwin 24.6.0. Docker 29.8.2 on OrbStack (native arm64 Linux VM, kernel `7.2.12-orbstack`), no emulation. 🟢 primary · 🟡 inferred · 🔴 guess. Proof of concept: `../poc/`.

## Summary

- 🟢 Works and is small: `poc/server.s` (179 lines) is a Linux AArch64 HTTP server with forked workers, keep-alive, macro-declared routes, 404 fallback and a build-time `Content-Length`. Stripped static ELF: 1,832 bytes, no libc, 12 kB RSS per worker. Reproduced independently in a second run.
- 🟢 Prior art proves the pieces; nobody built a framework. Asm HTTP servers exist (asmttpd x86-64 3,093★; ymawky AArch64 581★ ~4.2k lines; apollod AArch64 macOS kqueue; fireasmserver bare metal). The only large asm web app (AsmBB, ~14.5k lines) links SQLite + musl. No asm project has routing params, middleware, templates, an ORM or a CLI.
- 🟢 Target Linux arm64. Stable syscall ABI (`svc #0`, number in x8, `-errno` in x0) and static binaries. Apple: no static binaries, no syscall compatibility guarantee (QA1118), mandatory signing.
- 🟡 Architecture: in-process forked workers now, epoll later. CGI behind lighttpd measured ~16k req/s (kills the speed hook). io_uring is blocked by Docker's default seccomp profile (verified: EPERM). Full slice ≈ 2,500–4,500 lines.
- 🟡 "Faster than Laravel Rust" is plausible per core: rough run 452k req/s vs bare axum 178k at 4 connections; at 64 connections asm 346k, axum 257k, nginx 507k. Laravel Rust adds middleware on top of axum.

## Prior art 🟢

| Project | ISA / OS | Asm lines (total / code) | What it does | Licence | ★ | Last push |
|---|---|---|---|---|---|---|
| nemasu/asmttpd | x86-64 Linux, YASM | 2,334 / 1,590 | Static files, threads, sendfile, ranges | GPL-2.0 | 3,093 | 2025-03-01 |
| imtomt/ymawky (`linux` branch) | AArch64 macOS + Linux, GNU as | 6,722 / 4,213 | Fork per connection, GET/PUT/DELETE/OPTIONS/HEAD, CGI, ranges, slowloris timeouts | GPL-3.0 | 581 | 2026-06-23 |
| mcaney006/apollod | AArch64 macOS | 1,815 / 1,622 incl. tests | kqueue loop, 4,096 slots, `/metrics`, 126 checks | none | 1 | 2026-10-02 |
| johnfound/asmbb | x86 Linux, FASM | 21,651 / 14,479 | Forum engine, FastCGI in asm, SQLite (C, musl) | EUPL-1.1 | 160 | 2023-06-24 |
| edhodapp/fireasmserver | x86-64 + AArch64 bare metal | 14,627 / 7,477 | Own NIC driver, TCP, HTTP; AArch64 side only boots | AGPL-3.0 | 3 | 2026-07-02 |

ymawky's author: "the hard part … was parsing the request and handling every edge case." TechEmpower has no Assembly entry among its 43 language folders.

## Syscall ABI: Linux arm64 vs macOS arm64

| | Linux arm64 | macOS arm64 |
|---|---|---|
| Instruction / number register | `svc #0` / x8 | `svc #0x80` / x16 |
| Errors | x0 = `-errno` | carry flag set, x0 = positive errno; x1 clobbered |
| Stability | "very stable over time, and will not break" (kernel docs) | "we do not make any guarantees" (Apple QA1118) |
| Static binary | Yes (1,832 bytes) | No: `ld -static` output killed at launch (apollod); must link `-lSystem` |
| Signing | not needed | ad-hoc signature required |
| Event API | epoll, io_uring | kqueue |

Linux arm64 has no `fork`, `open` or `epoll_wait`: use `clone` (220, flags = SIGCHLD), `openat` (56), `epoll_pwait` (22). Numbers used: read 63, write 64, writev 66, pread64 67, pwrite64 68, openat 56, close 57, flock 32, fsync 82, fstat 80, getdents64 61, socket 198, bind 200, listen 201, accept 202, accept4 242, sendto 206, setsockopt 208, clone 220, wait4 260, exit_group 94, mmap 222, rt_sigaction 134, getrandom 278, clock_gettime 113, epoll_create1 20, epoll_ctl 21.

macOS port traps: sockaddr starts with a length byte; `SOL_SOCKET` 0xffff; `SO_REUSEADDR` 4; no `MSG_NOSIGNAL` (use `SO_NOSIGPIPE`).

Dev loop (verified, nothing installed):

```sh
clang --target=aarch64-linux-gnu -c server.s -o server.o   # Apple clang 17
ld.lld -static -o server server.o                          # Homebrew LLD 23.1.1
docker run -d --rm --platform linux/arm64 -p 127.0.0.1:18080:8080 -v "$PWD":/app:ro alpine:3.20 /app/server
# or GNU binutils inside the container:
docker run --rm --platform linux/arm64 -v "$PWD":/src -w /src alpine:3.20 \
  sh -c 'apk add --no-cache binutils && as -o server.o server.s && ld -static -o server server.o'
```

GNU as 2.42 and LLVM accept the same macro features (`.macro`, `:vararg`, `.irp`, `\@`, `\()`, `.pushsection`, `.set`, `.ifndef`, `--defsym`). LLVM rejects `.struct`: use `.set` arithmetic. Reference assembler: GNU as; keep source LLVM-compatible.

## Architecture options

| | (a) CGI behind lighttpd | (b) own server: prefork, epoll later | (c) io_uring |
|---|---|---|---|
| Extra asm vs (a) | 0 | prefork +300–500; epoll ~+300 | +500–1,000 over epoll |
| Measured | ~16k req/s | 452k (4 workers, c=4); 346k (64 workers, c=64) | not built |
| Risk | low, but slower than Laravel Rust | low (done) / medium (epoll) | high: Docker default seccomp blocks it since Docker 25 (moby#46762); verified EPERM |

Recommendation: (b). Prefork workers ≥ benchmark connection count; epoll as "Octane mode".

Slice estimate 🟡: syscall layer/supervisor/accept loop 300–500 · HTTP/1.1 parser 400–700 · router with `{param}`, 404/405, middleware 150–250 · response builder 150–250 · Blade-style views + ~30-line awk compiler 150–300 · flat-file models with locking 300–500 · validation 200–400 · sessions + CSRF 200–400 · CLI 300–600 · demo app 200–400 → ≈ 2,500–4,500.

## Persistence

| Option | Pure asm | Effort | Verdict |
|---|---|---|---|
| Fixed-width records, one file per model, record n at `n × size`, `flock`, deleted-flag byte | Yes | 300–500 | Recommended; the deleted byte is `SoftDeletes` |
| Link SQLite (AsmBB) | No | small asm, heavy build | breaks the "1.8 KB, no libc" brag |
| Hand-parse SQLite file format, read-only | Yes | 600–1,200 🔴 | stretch: "reads your `database.sqlite`, refuses to write it" |

Benchmarks must disclose flat files vs the others' SQL database.

## DX via GNU as macros 🟢 (all snippets assemble; see `poc/snippets/dx.s`)

- `\@` unique labels, `\()` token pasting, `:vararg`, `.irp`, `.pushsection` (one macro emits string + table entry).
- Route discovery like Laravel: GNU ld and lld create `__start_routes` / `__stop_routes` for a section named `routes`.
- Build-time `Content-Length`: `.byte 48 + ((end - start) / \d) % 10` inside `.irp d, 10000, 1000, 100, 10, 1` → `Content-Length: 00054`.
- Gotcha: GAS strips quotes from quoted macro args; re-quote in the body (`.ascii "\path"`).

```asm
// routes/web.s
        get     "/",           WelcomeController_index
        get     "/users/{id}", UserController_show,  auth
        post    "/users",      UserController_store, auth, verify_csrf, throttle

// models: offsets computed by the assembler (User_SIZE = 176, User_email = 72)
        model   User
        field   User, id, 8
        field   User, name, 64
        field   User, email, 96
        field   User, created_at, 8

// views: an awk script compiles .blade.html into op lists
        view    users_show
        text    "<h1>"
        echo    User_name, 64
        text    "</h1>\n"
        endview
```

Limits: no string functions in GAS (path segments split at runtime or in the build script); no handler signature checks; errors point into macro expansions.

## Benchmark plan

- Contenders: Laravel Rust (`laravel/rust`, Rust 1.99+), Laravel Go (`laravel/go`, Go 1.27+), PHP Laravel (FPM and Octane/FrankenPHP), laravel-asm (prefork, epoll), baselines nginx `return 200` and bare axum.
- Routes: `/up` (ships by default in Rust/Go/PHP 11+), `/json`, `/users/{id}`, `/users` (10-row HTML list).
- Isolation: per-container `--cpus 2 --memory 512m --cpuset-cpus 0-1`, load generator pinned elsewhere (the quick run did not do this).
- Tools: `wrk` peak, `oha` histograms, `wrk2`/`oha -q` fixed rate. 10 s warm-up, 3 × 30 s at 4/64/256 connections, median.
- Also replicate Laravel's method (busiest 10 s window, zero failures, 20-min ramp; latency/memory at steady 50 req/s). Publishable numbers: native arm64 host, ideally Graviton.

Local sanity run 🟢 (not a benchmark: one container, 4 CPUs, `wrk -t2 -d10s` on the same CPUs, one run each, identical 54-byte JSON; `poc/bench.sh`, `poc/bench.log`):

| Server | c=4 req/s | c=64 req/s | Memory |
|---|---|---|---|
| laravel-asm PoC (4 / 64 workers) | 452,256 (avg 9.3 µs) | 346,230 | 12 kB/worker |
| axum 0.8, 4 Tokio threads, release | 178,019 | 256,566 | 984 kB |
| nginx 1.26, 4 workers | 238,451 | 506,977 | — |
| lighttpd + asm CGI | 16,305 | 16,095 | — |

## Proof of concept 🟢

`poc/server.s`: 4 prefork workers sharing one socket (`as --defsym WORKERS=64`), keep-alive, `route GET, "/json", json` macros filling the `routes` section, `response` macro with build-time `Content-Length`, `sendto(..., MSG_NOSIGNAL)`. Routes `/`, `/json`, `/up`, 404. Limits: one read per request, no bodies, one connection per worker.

```
1832 /tmp/server.stripped
HTTP/1.1 200 OK
Content-Type: application/json
Content-Length: 00054
Server: laravel-asm

{"message":"Hello, Artisan","framework":"laravel-asm"}
GET /nope -> 404
200 new_conns=1 / 200 new_conns=0 / 200 new_conns=0   (keep-alive)
```

Other files: `poc/cgi/` (CGI variant + lighttpd config), `poc/uring/uring.s` (seccomp block test), `poc/axum/` (comparison server), `poc/snippets/dx.s`, `poc/udf.s` (see README).

## Sources

man7.org/linux/man-pages/man2/syscall.2.html · docs.kernel.org/process/stable-api-nonsense.html · developer.apple.com/library/archive/qa/qa1118 · developer.apple.com/forums/thread/657062 · go.dev/doc/go1.11 · github.com/moby/moby/pull/46762, /issues/47532 · docs.docker.com/engine/security/seccomp · sqlite.org/fileformat2.html · github.com/nemasu/asmttpd · github.com/imtomt/ymawky (+ `linux` branch, imtomt.github.io/ymawky) · github.com/mcaney006/apollod · github.com/johnfound/asmbb, asm32.info/fossil/asmbb · github.com/edhodapp/fireasmserver · github.com/8l/HeavyThing · bitstream.systems/posts/webserver_arm64 · dev.to/herasimau/i-wrote-an-http-server-in-assembly-and-it-actually-works-2icb · github.com/TechEmpower/FrameworkBenchmarks · techempower.com/blog/2025/03/17/framework-benchmarks-round-23 · laravel.com/rust, /rust/docs/installation, /go/docs/installation · github.com/laravel/{rust,go}.
