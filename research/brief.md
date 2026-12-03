# Research brief: laravel-asm — "Assembly for Artisans"

## Objective

Decide whether a satirical-but-working "Laravel for AArch64 assembly" port is worth building, and what it should look like.
Context (Dec 2026): Laravel officially launched Laravel Go (laravel.com/go) and Laravel Rust (laravel.com/rust).
A joke genre followed: "Laravel for Laravel Ports" (github.com/pihedy/laravel-for-laravel-ports), e.g. pihedy/laravel-cobol
(created 2026-12-02): a satirical README plus a real, running GnuCOBOL app (lighttpd CGI, routing in PROCEDURE DIVISION,
VSAM-backed "Eloquent", Blade subset, `cobtisan` CLI, benchmark vs stock PHP Laravel on a $5 VPS).
The candidate: laravel-asm, tagline "Assembly for Artisans", targeting ARM64 (AArch64) specifically.

## Key design questions

1. **Collision / timing**: Does an assembly port (any ISA) already exist or is one announced? How fast is the genre moving (repo creation dates, stars, HN/Reddit/X reception)? Is the window closing?
2. **What makes a port land**: Which ports got traction and why — working code vs README-only, quality of domain-native jokes, benchmarks? What is the satire formula?
3. **Joke inversion**: COBOL is slower than PHP. Assembly could genuinely be faster than Laravel Rust ("fastest batteries-included web framework in the world"). Is that the stronger hook? What benchmarks did Laravel Go/Rust publish?
4. **ARM specifically**: Why AArch64 over x86-64 — Apple Silicon, AWS Graviton, does Laravel Cloud run on ARM/Graviton? Linux arm64 vs Darwin arm64 syscall ABI — which target?
5. **Feasibility of a working slice**: HTTP server via raw syscalls, router, middleware, templates, persistence (SQLite? flat files?), CLI. What prior art exists for web servers written in AArch64/x86 assembly, and how big are they?
6. **Domain-native jokes**: What are the assembly equivalents of COBOL's ABEND/VSAM/RACF/72-columns beats?

## Per-agent report structure

Write markdown to the given output path. Sections: Summary (5 bullets max) · Findings per question assigned · Sources (URLs).
Mark every section 🟢 primary source · 🟡 inferred · 🔴 guess. "Unknown" beats a plausible guess. Never fabricate stars, dates, or benchmark numbers.
