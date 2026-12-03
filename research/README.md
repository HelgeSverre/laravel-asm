# laravel-asm — "Assembly for Artisans": research synthesis (2026-12-03)

Verdict: **build it, now, as a working AArch64 port, or don't build it.** The slot is open, the ISA choice is backed by real facts, and the core is proven. The value depends on shipping within 24–48 hours, while the joke-port genre is still running.

Per-system reports: [report-official.md](report-official.md) (Laravel Go/Rust launch) · [report-ports.md](report-ports.md) (joke-port genre) · [report-feasibility.md](report-feasibility.md) (asm web stack). Brief: [brief.md](brief.md). Proofs: [`../poc/`](../poc/).

## Top findings

1. **People are asking for exactly this, and nobody has delivered it.** The top comment (~115 pts) on the genre's biggest post (r/laravel "Laravel Cobol 0.x Release!", ~515 pts, the top post of launch week) is "I'm waiting for Laravel Assembly guys!". Two x86-64 "assembly" ports exist, and neither has hand-written source. `Dava96/laravel-assembly-x86-64` is `rustc --emit asm` output; `xNiicki/laravel-binary` publishes a 28 KB ELF and no source. Both list ARM64 as a roadmap joke. 🟢
2. **ARM fits for real reasons, not just flavour.** Laravel Cloud runs on AWS Graviton (arm64), and Laravel's official "18x" benchmark ran on a single 1-vCPU Graviton. Cloud accepts generic Rust/Go apps with custom build/start commands, so "Ship it on Laravel Cloud" could be literally true for a hand-assembled binary (untested). 🟢/🟡
3. **The core works.** `poc/server.s` (179 lines) is a prefork, keep-alive HTTP server with macro routes, built as a 1,832-byte static ELF with no libc. Reproduced twice in a linux/arm64 container. A full slice is about 2,500–4,500 lines. 🟢
4. **The joke flips the usual benchmark result.** COBOL loses to PHP; assembly can beat Laravel Rust. Rough, unisolated run: asm 452k req/s vs bare axum 178k (c=4), 346k vs 257k (c=64); nginx wins at c=64 (507k). Laravel's own k6 script caps at 2,000 RPS and Rust already reaches ~1,774, so a headline multiple needs your own methodology. 🟡
5. **Several ARM-only features work as both joke and implementation.** `abort(404)` assembles to `udf #404`, and a SIGILL handler reads the 404 back out of the faulting instruction. This is verified in `poc/udf.s`, which prints `abort(404)`, and x86's `ud2` has no immediate to copy it with. 🟢 Pointer authentication (PAC) and branch target identification (BTI) are **absent** in the local dev VM (M2 Pro/OrbStack hwcaps lack `paca pacg bti rng`), so those jokes only work on real hardware. 🟢

## Key design questions

| Question | Answer | Confidence |
|---|---|---|
| Collision / timing | No AArch64 port exists; the name `laravel-asm` is free on GitHub, Packagist, npm and crates.io. CLI `armtisan` is free (`artisasm` and `01tisan` are taken). The genre produced ~15 ports in ~15 hours, and only the first (COBOL) got real traction. | 🟢 |
| What makes a port land | Timing, existing demand, a working app, a direct jab at the official launch (COBOL's "even Laravel Cobol supports Blade"), one cherry-picked benchmark win, and the template README. How complete the port is didn't matter: the most complete COBOL port has 1★. | 🟢/🟡 |
| Joke inversion | Assembly beating Laravel Rust is the stronger hook, and Laravel's own words set it up: "does it make sense to use languages that pay a measurable price to accommodate us humans?" | 🟢 |
| Why ARM | Graviton on Laravel Cloud plus the official benchmark hardware; both x86 ports joke about ARM; Apple Silicon makes it native for the dev loop. | 🟢 |
| Feasibility | Proven for the server core. Unproven: HTTP parser edge cases, flat-file ORM, views, sessions/CSRF, CLI. | 🟢/🟡 |
| ARM-native jokes | See below; the best ones are real features. | 🟡 |

## Feature matrix

| | laravel-cobol | Dava96 x86 | laravel-binary | Laravel Rust | **laravel-asm (proposed)** |
|---|---|---|---|---|---|
| Working app | ✅ | ❌ | ✅ | ✅ | ✅ (core proven) |
| Readable source | ✅ | ❌ (compiler output) | ❌ (binary only) | ✅ | ✅ hand-written `.S` |
| ISA | — | x86-64 | x86-64 | any | **AArch64** |
| Benchmark | ✅ vs PHP (loses) | fictional | ✅ vs PHP | ✅ vs PHP | vs **Laravel Rust** |
| Blade | ✅ subset | fictional | ✅ | ❌ (Jinja) | ✅ build-time compiled |
| ORM | VSAM files | fictional | files | SQL | fixed-width record files |
| CLI | `cobtisan` | `artisasm` | `01tisan` | `laravel` | `armtisan` |
| Runs on Laravel Cloud | ❌ | ❌ | ❌ | ✅ | 🟡 plausible (stub `Cargo.toml`) |

## Recommendations

### Target: Linux arm64, static ELF, no libc
- **Do:** raw syscalls (`svc #0`, x8). Build on the Mac with `clang --target=aarch64-linux-gnu` + `ld.lld` and run in a linux/arm64 container. Use GNU as as the reference assembler and keep the source LLVM-compatible (no `.struct`). Ship a `FROM scratch` image.
- **Avoid:** Darwin raw syscalls. Apple guarantees no syscall ABI, has no static binaries and requires signing. A macOS build can be a joke line instead ("the Herd edition reads x16").

### Server: prefork now, epoll as "Octane mode"
- **Do:** the PoC's prefork model, with workers ≥ benchmark connections.
- **Avoid:** CGI (~16k req/s, which kills the speed hook) and io_uring (Docker's default seccomp profile blocks it; verified EPERM).

### Persistence: fixed-width record files
- One file per model, record *n* at `n × size`, `flock`, and a deleted-flag byte (that's `SoftDeletes`). Disclose this in every benchmark table. Stretch goal: read-only SQLite file parser.

### Benchmark: against Laravel Rust, done properly
- Isolated containers with a pinned load generator; `/up`, `/json`, `/users/{id}`, `/users`; 3 × 30 s at 4/64/256 connections. For publishable numbers, use a native arm64 host (Graviton). State that the comparison is flat files vs SQL and that Laravel's own k6 cap is 2,000 RPS.

### Use of `./arm-docs`
- **Shippable (BSD-3-Clause):** the AARCHMRS JSON (`Instructions.json` 6,649 encodings, `Registers.json` 1,830 registers with field names, `Features.json`). Uses:
  - `armtisan about`: `mrs` the ID registers (Linux emulates them for EL0; `cpuid` hwcap is present) and decode fields such as `ID_AA64ISAR0_EL1.{AES,SHA2,CRC32,Atomic,RNDR}` from tables generated from `Registers.json`.
  - `armtisan explain 0xd4000001` → `SVC #0`, from the encoding tables.
  - `armtisan lint`: "every line is 32 bits; passes forever".
- **Local only (Arm proprietary notice, no reproduction):** the A64 XML and the restyled site. Point the bundled `AGENTS.md` at the local mirror to ground agents (parodying Laravel's "exact Markdown documentation bundled for your version"); link `developer.arm.com` in the public repo. Instruction "briefs" (e.g. "Supervisor call") are part of that proprietary content, so write `armtisan inspire` quips yourself.

### ARM-native jokes that are also features (ranked)
1. `abort(404)` = `udf #404` → SIGILL handler renders the status from imm16. **Verified.**
2. `dd()` = `brk #0xdd` → SIGTRAP handler dumps x0–x30/sp/pc/pstate and walks the x29 frame chain (ARM's version of COBOL's storage dump).
3. Middleware = stack frames: `stp x29, x30, [sp,#-16]!` in, `ldp` out. The onion *is* the frame chain.
4. `armtisan about` reads the CPU's own ID registers and prints features, using names from Arm's spec.
5. NEON Blade escaping (`tbl` lookup) and NEON Collections, which give real speed for the benchmark.
6. Errors named after ARM exception classes: 404 Data Abort (EC 0x24), 403 Branch Target Exception, 401 FPAC, 422 SP alignment fault, 500 SError.
7. PAC/BTI "Sanctum in silicon": `paciasp`/`autiasp` and `bti j` route guards are hint-space NOPs on the dev VM, so the joke writes itself: "PAC is a production feature. On your MacBook, security is a no-op." Avoid `pacga` for CSRF: it is not hint-space and raises SIGILL without PAuth. Use `getrandom` for CSRF tokens.
8. Lines for the README: "We found the sixty-four arms." · "Thirty-one general-purpose registers, twice the x86 edition. We still ran out." · "Builds finish in milliseconds. Laravel Rust's cold build on Cloud: 180.5 s." · "Batteries included. Zero overhead. Zero safety." · "Ten singletons: x19–x28." · "x30 is the back button."

### MVP scope (≈ one focused day with agents)
- Routes with `{param}` and middleware chain; build-time Blade views (`{{ }}`, `{!! !!}`, `@csrf`, `@foreach`); a flat-file `User` model with factories/seeder; sessions + CSRF via `getrandom`; `udf` aborts, `brk` `dd()`.
- `armtisan serve | route:list | make:controller | migrate:fresh --seed | about | explain | lint | benchmark | inspire`.
- A `/up` route, IPv6 listen, `$PORT`, and SIGTERM handling (Laravel Cloud's requirements).
- README in the genre's template, with ARM twists and Laravel's own quotes; "not affiliated with Laravel Holdings Inc." disclaimer.
- Launch: PR to `pihedy/laravel-for-laravel-ports` and a Show HN (no joke port has been on HN yet). r/laravel risks a self-promotion removal (the Emojicode post was taken down).

## Open questions

| Question | How to resolve |
|---|---|
| Does Laravel Cloud's Graviton generation expose `paca`/`pacg`/`bti`? | `grep Features /proc/cpuinfo` on a Graviton instance or a Cloud deploy |
| Does a hand-assembled binary deploy on Laravel Cloud via a stub `Cargo.toml`? Default `$PORT` (docs say both 3000 and 8080)? | One test deploy. Needs a Cloud account; costs money, so ask first |
| Does asm still beat Laravel Rust's *full app* (not bare axum) with isolated CPUs and a DB-backed route? | Run the benchmark plan |
| Is the genre still hot by launch time? | Check r/laravel new and the collection repo's PRs on launch day |
