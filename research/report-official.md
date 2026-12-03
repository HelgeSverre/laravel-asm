# Report: official Laravel Go / Laravel Rust (as of 2026-12-03)

Markers: [P] primary source · [I] inferred · [G] guess. Raw material: `scratchpad/official/` (landing-page copy from public source maps in `js/src/resources__js__pages__{go,rust}__content.ts`, blog posts in `blog/*.md`, Cloud docs in `clouddocs/llms-full.txt`).

## Summary

- [P] Laravel Rust launched 2026-12-01, Laravel Go 2026-12-02. Both beta, MIT, docs `0.x`. Built by Taylor Otwell in ~2 months "with heavy use of cloud agents". Install: `curl -fsSL https://laravel.com/install.sh | sh` → `laravel new example-app --rust|--go` (new Rust-built CLI v0.4.0, `laravel/cli-releases`). Both landing pages are `noindex, nofollow`.
- [P] Only Rust publishes benchmarks: 18x Laravel PHP throughput on one 1-vCPU Graviton (arm64) Cloud instance. Go publishes none.
- [P] Laravel's own framing invites assembly: "If humans aren't writing code anymore … does it make sense to use languages that pay a measurable price to accommodate us humans?" (benchmark post); "Programming languages are an implementation detail … even if it leads to languages beyond these — we'll be there too." (Taylor's letter).
- [P] Laravel Cloud runs on AWS Graviton (Linux arm64). No Docker/custom-image upload, but generic Rust/Go apps with custom build/start commands exist → a hand-assembled AArch64 binary is plausibly deployable [I, untested].
- [P] On r/laravel, "Laravel Cobol 0.x Release!" (513 pts) outranks "Laravel Rust is here" (264). Top comment on the COBOL thread (117 pts): "I'm waiting for Laravel Assembly guys!"

## Benchmark claims [P]

/rust landing "Raw speed. Light footprint.":

| Headline | Laravel Rust | Laravel PHP |
| --- | --- | --- |
| 18x higher request throughput | 1,774 req/s | 97 req/s |
| 20% lower median latency | 62ms | 78ms |
| 8x lower memory use | 16MB | 134MB |
| 4x faster median wake time | 154ms | 712ms |

Footnote: "Measured on Laravel Cloud: peak throughput is the busiest 10-second window with zero failed requests during a 20-minute ramp; latency and memory are recorded at a steady 50 req/s; wake time is the median restore time from sleep across nine regions."

Blog (https://laravel.com/blog/laravel-rust-benchmark, Sam Rose), ramp 1→2,000 RPS over 20 min:

| Framework | Peak RPS | p50/p95/p99 ms | Peak RAM |
| --- | --- | --- | --- |
| Laravel Rust | 1,774.4 | 65 / 112 / 137 | 179 MiB |
| Rocket | 1,622.9 | 110 / 173 / 213 | 146 MiB |
| Beego (Go) | 1,596 | 275 / 685 / 940 | 159 MiB |
| Rails | 253.4 | 121 / 264 / 283 | 252 MiB |
| Django | 183.4 | 689 / 946 / 987 | 147 MiB |
| Laravel PHP | 96.7 | 1,995 / 2,634 / 2,707 | 481 MiB |

- Steady 50 RPS: Rust 62 ms p50 / 4.2% CPU / 16 MiB; PHP 78 ms / 52.4% / 134 MiB. Wake p50: Rust = Beego 154 ms; PHP 712 ms.
- Cold Cloud builds (median of published samples): Rust 180.5 s, PHP 27 s. M4 Pro incremental rebuild: Rust 1.09 s.
- Method (github.com/laravel/laravel-framework-benchmarking-2026): one `pro.m-1vcpu-4gb` replica, ca-central-1, MySQL 8.4 Pro 4 GiB seeded with 200 chirps/10 authors; k6 on a separate 2 vCPU/8 GiB instance ("the original generator ran on Linux arm64"); PHP = Octane + FrankenPHP, 4 workers; Go not benchmarked.
- [I] k6 script caps at 2,000 RPS; Rust nearly saturates it. Independent Hetzner rerun: Rust hit the cap (1,991 req/s), 11–13x over PHP. An asm port can't show a big multiple over Rust without raising the cap. Workload needs a MySQL client. Headline latency/memory are from the easy 50-RPS run; wake time is platform restore, not binary size.

## Laravel Cloud and ARM [P]

- Compute docs: "Laravel Cloud applications run on the latest generation of AWS Graviton EC2 servers". Ruby guide: "Your application runs on Linux with ARM64 processors." /cloud/rust shows `targets = ["aarch64-unknown-linux-gnu"]`. Cloud = AWS EKS + Karpenter.
- Laravel Go/Rust ship source (crate / Go module), no ARM mention; Go deploy doc's cross-compile example assumes `GOARCH=amd64`. The Laravel CLI ships `aarch64-apple-darwin` and `aarch64-unknown-linux-gnu` builds.
- Custom binary path: runtime detected from `Cargo.toml`/`go.mod`; "generic Rust applications" and plain Go supported; build/start commands editable; non-root builds (no `apt-get`), 15-min build limit. Rust image has `build-essential`; Go image has `make`, `g++`, `autoconf` → GNU `as`/`ld` likely present [I].
- [I] Recipe: stub `Cargo.toml`, build command `make`, start command `./artisan serve`. App must read `$PORT` (Go guide says default 3000, scale-to-zero section mentions 8080 — verify on first deploy), listen on IPv6 ("Cloud's startup probes reach your application over IPv6"), handle SIGTERM, serve `/up`.

## Launch facts [P]

| | Laravel Rust | Laravel Go |
| --- | --- | --- |
| Launch post | "Introducing Laravel Rust", 2026-12-01 | "Introducing Laravel Go", 2026-12-02 |
| Repos (stars @ 2026-12-03 12:15 UTC) | `laravel/rust` 2,110 (created 2026-10-05); `laravel/rust-framework` 826 | `laravel/go` 1,085 (created 2026-11-10); `laravel/go-framework` 320 |
| Built on | Axum + Tokio | `net/http` + goroutines |
| Templates | Jinja-syntax views (no Blade) | `html/template` (no Blade) |

- r/laravel: "Is ironic that even Laravel Cobol supports blade but Laravel Rust doesn't" (56 pts).
- Installer installs to `~/.laravel/bin`; `laravel new` prompts for language; also `laravel dev`, `migrate`, `route:list`, `reverb:start`.

## Landing-page structure [P]

- /rust: "Laravel, reimagined in Rust." Sections: framework, Batteries included, Inertia, Queues & workflows, Real-time, Async, Validation & testing, Agents, Performance, FAQ. Closing: "Make every millisecond count."
- /go: "Laravel, let's #@$%&! Go." (animated). Same minus Performance, plus Concurrency, Auth & testing. Closing: "Start building with Laravel Go."
- Feature grid: 4 groups × 4. Rust: "Batteries included. Zero overhead."; Go: "Batteries included. Idiomatic Go."
- Agents section: new apps ship `AGENTS.md`, `CLAUDE.md` (`@AGENTS.md`), seven skills in `.agents/skills/` (`writing-laravel-{go,rust}-apps` with `scripts/docs-path.sh`, `database-and-models`, `auth-and-authorization`, `validation-and-input`, `queues-and-workflows`, `testing-laravel-{go,rust}-apps`, `inertia-frontend`). Framework bundles "the exact Markdown documentation for your Cargo.lock/go.mod version". Parody can mirror file for file.
- Code samples: routing (`route.get("/posts", posts::index)` / `route.Get("/posts", posts.Index)`), models (`Post::query().filter(Post::votes.gt(100))…` / `model.Query[models.Post]().Where("votes", ">", 100)`), Inertia render + deferred props, `#[derive(Queueable)]` jobs, `#[workflow]` with `run.sleep(3.days())`, `#[derive(Event)]` broadcasting, live props.

## Marketing claims to invert

| Claim | Where | Inversion [I] |
| --- | --- | --- |
| "The fastest batteries-included web framework in the world" | /rust hero | Faster; the batteries are 64-bit registers |
| "Batteries included. Zero overhead." | /rust | Zero overhead, literally; zero safety, also literally |
| "compile-time safety" / "Typed queries, verified at compile time" | /rust | The assembler verifies your mnemonics |
| "builds finish in milliseconds" | /go | Rust cold build on Cloud: 180.5 s. `as` actually finishes in milliseconds |
| "Compiled to native machine code, with no interpreter and no garbage collector." | /rust Performance | "Written in native machine code. No compiler either." |
| "Async all the way down." / "A goroutine for every request." | section titles | "Syscalls all the way down." / "A `fork()` for every request." |
| "coding agents write most of the code and the compiler verifies it" | Rust FAQ | No compiler. The agent writes, the CPU decides |
| "languages that pay a measurable price to accommodate us humans" | benchmark post | Laravel's own argument for assembly — quote it |
| "languages beyond these — we'll be there too." | letter | "Beyond" taken literally |
| "hand-curated and hand-tuned by me" | letter | "Hand-assembled." |
| "near feature parity to Laravel PHP" | Rust post | "near register parity" |

## Why Go/Rust; PHP continues [P]

- Letter: humans "increasingly no longer reading or writing code by hand at scale … how many ambitious, net-new projects in 2027 and beyond are going to choose PHP?"; "In the AI age, why not write in very fast, type-safe, compiled languages?"
- Aaron Francis post quotes Taylor: "We're sort of post-programming language"; "For the last year, I have not written a single line of code by hand."
- "Laravel PHP is not going anywhere, and it is not entering maintenance mode … Both frameworks will be developed in parallel."

## Reception [P] (scores @ 2026-12-03 ~12:20 UTC)

- HN: "Laravel Go" 251 pts / 185 comments (item 50733083); "Laravel, reimagined in Rust…" 122 / 23 (50718151); "Ask HN: Laravel Rust – legitimate launch or potential compromise?" (lookalike `taylororwell` account). Go-thread comments seed the genre: "Laravel C++ when?", "I'm looking forward to Laravel COBOL.", "Now do Laravel OCaml...."
- r/laravel top of week: Laravel Cobol 0.x Release! 513/83 · Laravel Rust is here 264/182 · "New laravel homepage: 14 occurrences of 'Cloud', ZERO of 'Artisan'" 237/81 · What's Laravel's strategy with Rust and Go? 112/91 · Laravel Go is Here 105/142 · Introducing Laravel for Holy-C (0.2.2-omega) 58/14 · Hetzner benchmark rerun 55/71.
- "ZERO of 'Artisan'" makes "Assembly for Artisans" land as a pointed tagline. [I] Window: days, not weeks.

## Sources

laravel.com/{go,rust,php}, /cloud/{go,rust}; source maps content-DCMqMp5U.js.map (Go), content-BXqKA38i.js.map (Rust); /go/docs/0.x/{installation,deployment,development}.md; /rust/docs/0.x/{installation,deployment}.md; blog: introducing-laravel-for-rust, introducing-laravel-for-go, a-letter-to-the-laravel-community, laravel-rust-benchmark, laravel-rust-and-laravel-cloud-for-every-framework, how-cloud-packs-kubernetes-nodes; /cloud/docs/llms-full.txt; laravel.com/install.sh; github.com/laravel/{cli-releases,rust,go,rust-framework,go-framework,laravel-framework-benchmarking-2026}; news.ycombinator.com items 50733083, 50718151, 50720106, 49971142; old.reddit.com/r/laravel top/week and threads 1yb7hzq, 1yabmcw, 1ybdaow, 1yb3kn9. Not fetched: hafiz.dev Hetzner rerun (numbers from the Reddit post).
