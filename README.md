<div align="center">

# Laravel for AArch64

### Assembly for Artisans.

<p>
<img src="https://img.shields.io/badge/AArch64-hand--written-0091bd?style=flat-square" alt="AArch64: hand-written">
<img src="https://img.shields.io/badge/libc-none-lightgrey?style=flat-square" alt="libc: none">
<img src="https://img.shields.io/badge/build-95%20ms-success?style=flat-square" alt="Build: 95 ms">
<img src="https://img.shields.io/badge/PAC-production%20feature-orange?style=flat-square" alt="PAC: production feature">
<img src="https://img.shields.io/badge/instructions-32%20bits%20each-ff2d20?style=flat-square" alt="Instructions: 32 bits each">
<img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="License: MIT">
</p>

**Batteries included. Zero overhead. Zero safety.**

[About](#about) ·
[Why AArch64?](#why-aarch64) ·
[A Taste](#a-taste-of-laravel-for-aarch64) ·
[Getting Started](#getting-started) ·
[Performance](#performance) ·
[Roadmap](#roadmap) ·
[Contributing](#contributing)

<br><br>

<!-- BENCHMARK-TABLE -->

</div>

---

> [!IMPORTANT]
> **Laravel for AArch64 is an unofficial, satirical project.** It is not affiliated with, endorsed by, or connected to Laravel or Laravel Holdings Inc. "Laravel" is used here purely for parody and commentary. Everything below the jokes is real: the server, the router, Blade, Eloquent, sessions and the tests run.

---

## About

Laravel now ships in Rust and in Go. The Rust announcement asked the right question:

> If humans aren't writing code anymore … does it make sense to use languages that pay a measurable price to accommodate us humans?

We agree, so we removed the language. Laravel for AArch64 is a web framework written by hand in AArch64 assembly: a static Linux ELF with no libc, no runtime and no allocator, talking to the kernel through `svc #0`. It has routing, middleware, controllers, Blade, Eloquent, migrations, seeders, sessions, CSRF protection, validation, `dd()` and a CLI called `armtisan`.

## Why AArch64?

The x86 editions of this joke both list ARM64 on their roadmaps. We found the sixty-four arms.

- **Laravel Cloud runs on AWS Graviton.** Laravel's own 18x benchmark ran on one 1-vCPU Graviton instance. Your production target was always AArch64; we stopped pretending otherwise.
- **Thirty-one general-purpose registers.** Twice the x86 edition. We still ran out.
- **Ten singletons.** x19–x28 are callee-saved, so they live for as long as the request does.
- **x30 is the back button.**

|                              | PHP              | Rust                 | AArch64                         |
| ---------------------------- | ---------------- | -------------------- | ------------------------------- |
| Garbage collector            | Yes              | Borrow checker       | **The request ends**            |
| Cold build                   | 27 s             | 180.5 s              | **95 ms**                       |
| Binary                       | An interpreter   | A compiler's opinion | **297 KB**, of which 31 KB is code |
| Docker image                 | Ask your agent   | Ask your agent       | **395 KB**, `FROM scratch`      |
| Instruction width            | Varies           | Varies               | **32 bits. Always.**            |
| Context for your AI agent    | Some             | More                 | **All of it**                   |

<sub>PHP and Rust: median published Laravel Cloud build times. AArch64: a clean `make` in the dev container on an M2. Different machines, same smugness. The other 266 KB of the binary is Arm's instruction set, embedded so `armtisan explain` can decode all 4,429 encodings.</sub>

## A taste of Laravel for AArch64

### Routing

```asm
// routes/web.s
        group   web

        get     "/",                WelcomeController_index,  welcome
        get     "/users",           UserController_index,     users.index
        get     "/users/create",    UserController_create,    users.create
        post    "/users",           UserController_store,     users.store
        get     "/users/{user}",    UserController_show,      users.show
        delete  "/users/{user}",    UserController_destroy,   users.destroy
```

`get` is a macro. It writes a 96-byte route record into a linker section called `routes`, and the router walks `__start_routes` to `__stop_routes`. Route registration happens at link time, so `route:cache` is the default and the only option.

### Middleware

```asm
// app/Http/Kernel.s
        global_middleware PoweredBy
        middleware_group web, "", StartSession, VerifyCsrfToken
        middleware_group api, "/api"

// app/Http/Middleware/PoweredBy.s
middleware PoweredBy
        header  "X-Powered-By", "AArch64"
        next
        ret_fn
```

The onion is the frame chain. Each middleware pushes `x29, x30` on the way in and pops them on the way out; `next` is a `bl`. When `dd()` walks the frame pointers, you see the onion:

```
Backtrace (x29 frame chain):
  #0  DebugController_dd+0x28
  #1  pipeline_next+0x30
  #2  VerifyCsrfToken+0xbc
  #3  pipeline_next+0x30
  #4  StartSession+0x10
  #5  pipeline_next+0x30
  #6  PoweredBy+0x28
  #7  pipeline_next+0x30
  #8  kernel_handle+0xb8
```

### Eloquent models

The schema is the struct:

```asm
// app/Models/User.s
        model   User, users
        field   User, name, STRING, 64
        field   User, email, STRING, 128
        endmodel User
```

Every table is one file of fixed-width records in `storage/database/`. Record *n* lives at byte `n × User_SIZE`, so `User::find()` is one `pread`. Deleting a user clears a flag byte, so `SoftDeletes` comes free. Writes take an `flock`. The JSON looks exactly like Laravel's, down to the microseconds:

```json
{"id":2,"name":"Kathleen Booth","email":"kathleen@example.com","created_at":"2026-12-03T19:59:13.000000Z","updated_at":"2026-12-03T19:59:13.000000Z"}
```

Kathleen Booth wrote the first assembly language in 1947. She is user 2 in the seeder.

### Controllers

```asm
// app/Http/Controllers/UserController.s

// GET /users/{user}: implicit route model binding
controller UserController_show
        bl      user_from_route
        mov     x3, x0
        la      x4, User_model
        mov     x5, #0
        mov     x2, #VT_RECORD
        with    "user"
        view    "users.show"
        ret_fn

// POST /users: create, flash, redirect to the new user
controller UserController_store
        save    x19, x20
        bl      StoreUserRequest_create
        bl      u64_to_str
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "User created."
        flash   "status"
        mov     x2, x19
        mov     x3, x20
        redirect_route users.show
        restore x19, x20
        ret_fn
```

> [!TIP]
> `StoreUserRequest` is a form request. When validation fails it executes `udf #422`; the API turns that into Laravel's JSON error bag, and the web turns it into `back()->withErrors()->withInput()`.

### Blade

```blade
@extends('layouts.app')

@section('content')
@forelse ($users as $user)
<tr>
<td><a href="{{ route('users.show', $user) }}">{{ $user->name }}</a></td>
<td><form method="POST" action="{{ route('users.destroy', $user) }}">@csrf @method('DELETE') ...</form></td>
</tr>
@empty
<tr><td>No users.</td></tr>
@endforelse
@endsection
```

Supported: `{{ }}` (escaped with NEON, sixteen bytes per compare), `{!! !!}`, `{{-- --}}`, `@extends`, `@section`, `@yield`, `@include`, `@if`/`@else`, `@foreach`, `@forelse`/`@empty`, `$loop`, `@csrf`, `@method`, `@error`, `@json` (hex-encoded, like Laravel's), `@dd`, and the helpers `route()`, `old()`, `session()`, `csrf_token()`, `count()`, `config('app.name')`, `now()`. The templates are `.incbin`'d into the binary at build time.

### Errors

`abort(404)` is `udf #404`: a permanently undefined instruction whose immediate is the status code. The `SIGILL` handler reads the immediate back out of the faulting instruction, renders the error page and longjmps back into the kernel. Each status gets the ARM exception it deserves:

| You did                          | You get                                                 |
| -------------------------------- | ------------------------------------------------------- |
| `GET /missing`                   | `404` Data Abort, translation fault, level 3 (EC 0x24)  |
| `PUT /`                          | `405` Undefined Instruction (EC 0x00)                   |
| Forget `@csrf`                   | `419` Pointer Authentication failure: the CSRF token did not authenticate (EC 0x1C) |
| Leave the name empty             | `422` SP Alignment fault (EC 0x26)                      |
| Dereference `NULL`               | `500` SError interrupt (EC 0x2F), from a real `SIGSEGV` |
| `dd($user)`                      | `brk #0xdd`: every register, `pstate` and a symbolized backtrace |

With `APP_DEBUG=true`, the JSON error includes the faulting instruction and symbol: `"exception":"udf #404 at model_find_or_fail+0x…"`. The binary carries its own symbol table, linked in a second pass.

### Armtisan

```bash
./armtisan serve                     # prefork server, 64 workers
./armtisan route:list
./armtisan migrate:fresh --seed
./armtisan make:controller PostController
./armtisan make:middleware EnsureTokenIsValid
./armtisan make:model Post
./armtisan test                      # boots the real binary, curls it
./armtisan lint                      # checks every instruction is 32 bits wide
./armtisan about                     # reads your CPU's ID registers, decodes them with Arm's spec
./armtisan explain 0xd4000001        # SVC (SVC_EX_exception)
./armtisan inspire                   # “Be x19.” — Marcus Aurelius, callee-saved
./armtisan benchmark                 # against Laravel Rust, see Performance
```

## Getting started

### Requirements

| Component         | Supported                                                         |
| ----------------- | ----------------------------------------------------------------- |
| Runtime           | Docker with `linux/arm64`. Apple Silicon and Graviton run it natively; x86 hosts emulate |
| Assembler         | GNU `as` and `ld` (binutils 2.42). The dev image brings them      |
| Database          | Fixed-width record files. SQL: please call sales                  |
| Operating system  | Linux. The binary speaks raw syscalls and nothing else            |
| Pointer authentication | `paciasp` on every function. On your MacBook it is a NOP. PAC is a production feature |
| Patience          | Not required. The build takes 95 ms                               |

### Installation

```bash
git clone https://github.com/<your-org>/laravel-asm.git my-app
cd my-app
cp .env.example .env
./armtisan build
./armtisan migrate:fresh --seed
./armtisan serve
```

Open `http://localhost:8000`. In a second terminal, run `./armtisan test`.

`armtisan` is a Bash script on your machine; it runs `build/armtisan`, the real binary, inside a `linux/arm64` container. For production there is a `FROM scratch` image with a seeded database:

```bash
docker build --platform linux/arm64 -t laravel-asm .
docker run --rm -p 8000:8000 laravel-asm
```

### How it works

- **Server.** The supervisor binds the socket and `clone`s `WORKERS` processes that each `accept4` in a loop. Requests are parsed in place, keep-alive and pipelining work, and the response leaves in one `writev`. Workers die with their parent (`PR_SET_PDEATHSIG`); the supervisor respawns any that crash.
- **The service container** is `framework/include/laravel.inc`: 579 lines of assembler macros. `route`, `middleware`, `command`, `model` and `migration` each append a record to a linker section, so the linker does what a service provider would.
- **Requests** are global. A worker handles one request at a time, so `request` and `response` are a fixed address each, and every allocation comes from a 4 MiB arena that is reset between requests.
- **Blade** is an interpreter over the embedded template bytes. View variables are typed (string, int, record, collection), so `$user->name` looks the field up in the model descriptor.
- **Sessions** are 2,112-byte files in `storage/framework/sessions/`, named by 128 bits from `getrandom`. The CSRF token is compared in constant time.

### Directory structure

```
my-app/
├── app/
│   ├── Http/
│   │   ├── Controllers/       # *.s
│   │   ├── Middleware/
│   │   ├── Requests/          # form requests
│   │   └── Kernel.s           # middleware groups
│   └── Models/                # the schema is the struct
├── database/
│   ├── migrations/
│   └── seeders/
├── framework/                 # what vendor/laravel would be, in AArch64
│   ├── include/laravel.inc    # the service container, as macros
│   └── src/                   # Foundation, Http, Routing, View, Database, Session, Support
├── resources/views/           # *.blade.html, embedded with .incbin
├── routes/
│   ├── web.s
│   └── api.s
├── storage/
├── stubs/                     # make:* templates
├── tests/Feature/             # run with ./armtisan test
├── Dockerfile                 # FROM scratch
└── armtisan
```

## Performance

<!-- BENCHMARK-SECTION -->

## Roadmap

Laravel for AArch64 is in **early development**. Our agents are working hard to close the gap between the instructions we have and the instructions we need.

| Feature                                  | Status                 |
| ---------------------------------------- | ---------------------- |
| This README                              | ✅ Shipped             |
| Routing, `{params}`, middleware groups   | ✅ Shipped             |
| Eloquent (fixed-width record driver)     | ✅ Shipped             |
| Blade, layouts, `@foreach`, `@csrf`      | ✅ Shipped             |
| Sessions, CSRF, validation               | ✅ Shipped             |
| `udf #404`, `brk #0xdd`                  | ✅ Shipped             |
| `armtisan lint`                          | ✅ Passes forever      |
| Branch Target Identification route guards | 🤖 Agent assigned     |
| Octane mode (`epoll`)                    | 🤖 Agent assigned      |
| SQLite driver                            | 🗓️ Planned             |
| Laravel Cloud deployment                 | 💭 Under consideration |
| x86-64 support                           | 🚫 Variable-length instructions are not a Laravel value |
| Understanding the codebase               | 🚫 Not on the roadmap  |

## Agentic development

Laravel for AArch64 is designed to be written by AI agents. For the best results:

1. Describe what you want in plain language.
2. Let your agent allocate the registers.
3. Commit with confidence.
4. Do not read the diff. It is all `ldp` and `stp`.

## Philosophy

Taylor Otwell wrote that programming languages are an implementation detail, "even if it leads to languages beyond these — we'll be there too."

We went there first. Somebody had to be the implementation detail.

## Contributing

Thank you for considering contributing to Laravel for AArch64! Pull requests are welcome, especially from humans who can still read them. Please:

- Keep every instruction exactly 32 bits wide. `./armtisan lint` checks this.
- Never touch `x18`. It belongs to the platform.
- Save what you clobber. x19–x28 are somebody's singletons.

## Code of Conduct

Be kind and respectful to everyone, including the people who wrote `printf` so we did not have to. We did not use it.

## Security Vulnerabilities

If you discover a security vulnerability in Laravel for AArch64, please report it privately through [GitHub Security Advisories](../../security/advisories/new). Every function signs its return address with `paciasp`. On hardware without pointer authentication, that instruction is a NOP, so please test your exploit on a Graviton3 first.

## License

Laravel for AArch64 is open-sourced software licensed under the [MIT license](LICENSE).

---

<div align="center">

**Laravel for AArch64.** Assembly for Artisans.

<sub>Laravel for AArch64 is an unofficial satirical project and is not affiliated with Laravel or Laravel Holdings Inc.</sub>

</div>
