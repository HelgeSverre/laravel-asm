# Report: the "Laravel for Laravel Ports" genre (as of 2026-12-03 ~12:20 UTC)

Clones (not executed): `scratchpad/clones/`. 🟢 primary · 🟡 inferred · 🔴 guess.

## Summary

1. 🟢 Two assembly/machine-code Laravel ports exist, both x86-64, neither with hand-written asm: `Dava96/laravel-assembly-x86-64` (12-02 22:39Z, 3★; README self-declares features/CLI/benchmarks fictional; the "real assembly" is ~272 MB of `rustc --emit asm` output of laravel/rust-framework) and `xNiicki/laravel-binary` (12-03 09:26Z, 1★; working 28 KB static x86-64 ELF, no libc, routing/Blade/Eloquent-on-files/CSRF/tests, benchmark 7,173 vs 64 req/s vs PHP; no source published). Both list ARM64 as a roadmap joke ("Waiting on sixty-four arms"; "ARM support: Different binary. Under consideration").
2. 🟢 Assembly is the most-requested port: top comment (115 pts) on the genre's biggest post (r/laravel "Laravel Cobol 0.x Release!", ~520 pts, 83 comments) is "I'm waiting for Laravel Assembly guys!". The x86 repo was only linked in a reply from a burner. HN: "I'm waiting for Django assembly".
3. 🟢 Genre is fast and saturating: ~15 joke ports in ~15 hours, COBOL 38 minutes after Laravel Go launched. Only the first got traction (COBOL ~520 Reddit pts / 29★; HolyC ~60 pts; everything else ≤5★, no own Reddit post). Mods removed the Emojicode post as self-promotion → collection repo created. No joke port submitted to HN as a story.
4. 🟢 Formula: working app + near-verbatim README template (pihedy) + domain-native error names (ABEND S0C7, ?UNDEF'D STATEMENT, SIGSEGV) + `<lang>tisan` CLI whose `lint` is the joke + one real cherry-picked benchmark win + roadmap with "🤖 Agent assigned" / "🚫 Understanding the codebase". Code is small: 472–~2,000 LOC.
5. 🟡 Verdict: the readable, hand-written AArch64 slot is open and both existing ports leave it as a punchline. "Laravel in assembly" is no longer novel (Binary already did signal errors, no libc, 100× PHP). To differentiate: readable `.S` source, ARM-only jokes (PAC, BTI, `udf #404`, `brk` as `dd()`, x8/x16 syscall split, exception levels), benchmark vs Laravel Rust rather than PHP. Channels: PR to the collection repo + Show HN beat another r/laravel post. Ship within 24–48 h.

## Collision verdict

- AArch64/ARM64 Laravel port: does not exist. GitHub searches (laravel asm/assembly/x86/arm64/aarch64/riscv/nasm, "artisan assembly", laravel-asm), all ~100 new Assembly-language repos since 12-01, and web search found only the two x86 ports, neither with ARM64 code.
- Name `laravel-asm` is free where it matters: GitHub `laravel/asm` and user `laravel-asm` 404 (only unrelated 0★ student repos, Vietnamese "ASM" = assignment: `namdt247/laravel-asm`, `duongdtph13852/laravel-asm`); Packagist 0 results; npm `laravel-asm`, `@laravel/asm`, `asmtisan` 404; crates.io `laravel-asm` 404.
- CLI names taken: `artisasm` (Dava96), `01tisan` (Binary). Free: `armtisan`, `aartisan`, `asmtisan`.

## Ports table

| Port | Repo | Language | Created (UTC) | ★ | Source size | Working? |
|---|---|---|---|---|---|---|
| Laravel Rust (official) | laravel/rust-framework | Rust | repo 10-05, launch 12-01 ~17:40 | 827 | — | Yes |
| Laravel Go (official) | laravel/go | Go | repo 11-10, launch 12-02 ~17:57 | 1,086 | — | Yes |
| COBOL | pihedy/laravel-cobol | GnuCOBOL 3.1 | 12-02 18:35 | 29 | 33 .cbl + 8 .cpy = 1,978 lines; 396-line README | Yes: lighttpd CGI, Docker, tests, benchmark |
| GOTO | pihedy/laravel-goto | FreeBASIC | 12-02 19:31 | 2 | 472 lines | Yes, benchmark vs Rust/Go/PHP |
| Smiley | pihedy/laravel-smiley | Emojicode | 12-02 21:47 | 1 | 1,222 lines | Yes |
| HolyC | parablesoft/laravel-holyc | HolyC | 12-02 20:47 | 2 | 145 lines | No ("Nothing here works, by design") |
| Assembly | Dava96/laravel-assembly-x86-64 | x86-64 | 12-02 22:39 | 3 | 16 `.s`, ~272 MB rustc output | No hand-written code |
| TS | JLarky/laravel-ts | TypeScript | 12-02 20:47 | 1 | 7,598 lines | Yes, earnest not satire |
| COBOL (alt) | makelarisjr/laravel-cobol | GnuCOBOL 3.2 | 12-02 19:25 | 1 | 8,658 lines | Yes, most complete, least traction |
| Binary | xNiicki/laravel-binary | x86-64 machine code | 12-03 09:26 | 1 | 28,152-byte ELF + 25 `.bin` | Yes per README; no source |
| Bash | leostera/laravel-sh | Bash | 12-02 19:58 | 3 | 2,723 | Yes |
| C | mostafa-amine/laravel-c | C | 12-02 19:39 | 2 | 2,444 | Yes |
| Brainfuck | garyburgmann/laravel-brainfuck | BF on Python | 12-02 23:54 | 0 | 677 | Yes |
| FORTRAN | wearetherobots/laravel-fortran | Fortran | 12-03 03:17 | 0 | 1,796; `fortisan` | Yes |
| Lua | jakeandreoli/laravel-for-lua | Lua | 12-03 08:06 | 2 | 10,601 | Yes, benchmark |

Collection repo `pihedy/laravel-for-laravel-ports` created 12-03 06:00Z, 4★; open PRs add Lua and Binary.

## What lands (Q2)

- r/laravel COBOL ~517–521 pts — top post of launch week, above official "Laravel Rust is here" (265) and "Laravel Go is Here" (101). Comments: "I'm waiting for Laravel Assembly guys!" (115); "Is ironic that even Laravel Cobol supports blade but Laravel Rust doesn't" (55); "Let's go deeper. Laravel Binary" (12 → someone built it).
- HolyC 61 pts. pihedy: "They took down the Smiley post, citing self-promotion." r/PHP "Laravel COBOL Demo" 15 pts. Bluesky ≤6 likes. X unknown (login wall).
- 🟡 COBOL won on: timing + pre-existing demand (posted 31 min after repo creation), it ran, it jabbed the official launch (Blade). Completeness doesn't matter (most complete COBOL port: 1★).
- Recurring beats: "The X framework for ambitious applications." · "Ship confidently. Understand optionally." · badges (AI-first, understanding optional) · hero table vs PHP with 🏆 on one cherry-picked win · "not affiliated with Laravel Holdings Inc." · "Why X?" table · "Built for the AI era" (verbosity = more agent context) · feature list renamed into the domain · domain error names + storage-dump error page · `<lang>tisan` with joke `lint` · real ApacheBench benchmark in Docker on 1 vCPU/1 GB ("$5 VPS") · "Battle-tested" table · roadmap ✅/🤖/🗓️/💭/🚫 · "Do not read the diff." · jokes in Contributing/Security · jokes in source comments (~119 in COBOL).
- Size/time: COBOL ~2,000 LOC + ~250 CLI + ~150 tests/bench; GOTO 472. Each built in ~30 min–2.5 h by commit timestamps.

## AArch64-native jokes (Q6)

Already used — avoid or top: Dava96: `artisasm`, "ambitious registers", "Preserve `rbx`", "16 registers, one available", routing as conditional jump, queues as push/pop, Blade in `.rodata`, status in `%eax`. Binary: POSIX signal names as HTTP errors, "no libc", "compiler eliminated", 28 KB badge, 100× PHP, "readability 0%" lint.

Top 15 (🔴 brainstorm; ✱ = can be a real working feature):

1. `./armtisan`, "Assembly for Artisans". "We found the sixty-four arms." "Thirty-one general-purpose registers, twice the x86 edition. We still ran out."
2. ✱ `abort(404)` → `udf #404`; SIGILL handler reads the imm16 from the faulting word and renders that status. x86 `ud2` has no immediate — ARM-only.
3. ✱ `dd()` → `brk #0xdd`; dumps x0–x30, sp, pc, pstate, walks the x29 frame chain. ARM's storage dump.
4. Errors as ARM exception classes: 404 Data Abort translation fault L3 (EC 0x24); 403 Branch Target Exception; 401 PAC auth failure (FPAC); 422 SP alignment fault; 500 SError.
5. ✱ Middleware = stack frame: `stp x29, x30, [sp,#-16]!` in, `ldp` out. The onion is the frame chain.
6. ✱ Sanctum in silicon: `paciasp`/`autiasp`/`retaa`; CSRF tokens = `pacga` MAC of the session ID. 🟡 "On CPUs without PAuth, CSRF is disabled for your safety" (Graviton PAuth support per generation unverified).
7. ✱ BTI route guards: dispatch via `br x16` jump table; only handlers beginning `bti j` reachable, else 403. `route:list` shows `[bti j]`.
8. One facade: `svc #0`; `getFacadeAccessor()` returns x8. macOS: `svc #0x80` + x16 — "the Herd edition reads x16, the Forge edition reads x8."
9. Service container = x19–x28, exactly ten singletons. Constructor injection capped at x0–x7 ("the ninth argument spills to the stack"); Response returned via x8 (indirect result register).
10. 72-columns equivalent: every instruction is 32 bits, lint passes 100% forever. Config > 4095 needs `lsl #12`; `APP_KEY` = one `movz` + three `movk` ("that's `config:cache`"); route groups within `bl` range (±128 MiB).
11. 16-byte stack alignment as a validation rule (`aligned:16`, else 422). `$fillable` is the padding.
12. ✱ "The schema is the `.struct`": records in `mmap(MAP_SHARED)` files; `find` = `ldr`, `save` = `str`, `push` = `stp`, `fresh` = `ldar`.
13. ✱ ACID = `ldaxr`/`stlxr` + `dmb ish`; `Cache::lock()` = `casal`; `queue:work` idles on `wfe`, `dispatch()` does `sev`.
14. Gates as exception levels: users EL0, admins EL1, Laravel Cloud EL2, Taylor EL3. `Cache::flush()` = `ic iallu` → "403: requires EL1"; `Cache::forget()` = `dc civac`.
15. ✱ NEON Collections and Blade escaping: `->map()` 16 lanes at a time; `{{ }}` escapes via `tbl` lookup. `null` is `xzr`; `redirect()->back()` is `ret` ("x30 is the back button").

🟡 Strongest: 2, 3, 6, 7 — the joke is the implementation and none port to x86.

## Sources

github.com/pihedy/{laravel-for-laravel-ports,laravel-cobol,laravel-goto,laravel-smiley}; parablesoft/laravel-holyc; makelarisjr/laravel-cobol; JLarky/laravel-ts; Dava96/laravel-assembly-x86-64; xNiicki/laravel-binary; leostera/laravel-sh; mostafa-amine/laravel-c; garyburgmann/laravel-brainfuck; wearetherobots/laravel-fortran; jakeandreoli/laravel-for-lua; caramelworks/framework; laravel/rust-framework; laravel/go; azac/cobol-on-wheelchair. old.reddit.com/r/laravel/comments/1yb7hzq, /1ybatmq; r/laravel/new; r/PHP/new; news.ycombinator.com/item?id=50733083, 50718151; hn.algolia.com; api.bsky.app searchPosts; dev-null.sh/@phpete1/commits/01a233a3-7966-79d7-b241-37da727ea6d6; web.archive.org/web/20261203011611/https://cobol.laravel.cloud/compare; packagist.org/search.json?q=laravel-asm; registry.npmjs.org/laravel-asm; crates.io/api/v1/crates/laravel-asm.
