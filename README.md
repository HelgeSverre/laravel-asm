<div align="center">

# Laravel for AArch64

### Assembly for Artisans.

<p>
<img src="https://img.shields.io/badge/language-AArch64%20assembly-0091bd?style=flat-square" alt="language: AArch64 assembly">
<img src="https://img.shields.io/badge/libc-none-lightgrey?style=flat-square" alt="libc: none">
<img src="https://img.shields.io/badge/runtime-none-lightgrey?style=flat-square" alt="runtime: none">
<img src="https://img.shields.io/badge/build-155%20ms-success?style=flat-square" alt="build: 155 ms">
<a href="https://github.com/HelgeSverre/laravel-asm/actions/workflows/tests.yml"><img src="https://img.shields.io/github/actions/workflow/status/HelgeSverre/laravel-asm/tests.yml?branch=main&style=flat-square&label=tests" alt="tests"></a>
<img src="https://img.shields.io/badge/%2Fup-2.3%C3%97%20Laravel%20Rust-ff2d20?style=flat-square" alt="/up: 2.3× Laravel Rust">
<img src="https://img.shields.io/badge/instructions-32%20bits%20each-ff2d20?style=flat-square" alt="instructions: 32 bits each">
<img src="https://img.shields.io/badge/PAC-signed%20returns-orange?style=flat-square" alt="PAC: signed returns">
<img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="license: MIT">
</p>

**Batteries included. Zero overhead.**

[About](#about-laravel-for-aarch64) ·
[Installation](#installation) ·
[The Basics](#the-basics) ·
[Database](#database) ·
[Armtisan](#armtisan-console) ·
[Testing](#testing) ·
[Performance](#performance) ·
[Deployment](#deployment) ·
[Roadmap](#roadmap)

<br>

<table>
<tr><th></th><th>Laravel for AArch64</th><th>Laravel Rust</th><th>Laravel Go</th><th>Laravel (PHP, Octane)</th></tr>
<tr><td><code>GET /up</code></td><td>🏆 <b>160,750 req/s</b></td><td>68,755 req/s</td><td>35,926 req/s</td><td>1,102 req/s</td></tr>
<tr><td><code>GET /api/users/1</code>, flat file</td><td>🏆 <b>121,031 req/s</b></td><td>—</td><td>—</td><td>—</td></tr>
<tr><td><code>GET /api/users/1</code>, SQLite*</td><td>🏆 <b>85,866 req/s</b></td><td>17,689 req/s</td><td>8,289 req/s</td><td>838 req/s</td></tr>
<tr><td>Peak memory</td><td>🏆 <b>2.0 MiB</b></td><td>31.6 MiB</td><td>13.5 MiB</td><td>123.3 MiB</td></tr>
<tr><td>Docker image</td><td>🏆 <b>794 KB</b></td><td>195 MB</td><td>182 MB</td><td>1.02 GB</td></tr>
</table>

<sub>One CPU and 1 GB per server, 64 keep-alive connections, median of three 15-second runs, on AWS Graviton4 (EC2 c8g.4xlarge).<br>* Every framework runs a SQL query against the same SQLite file. Rust, Go and PHP use the SQLite library; ours parses and runs the SQL with its own engine. <a href="#performance">Full benchmark</a> · Run it yourself: <code>./armtisan benchmark</code></sub>

</div>

---

> [!IMPORTANT]
> **Laravel for AArch64 is an unofficial, satirical project.** It is not affiliated with, endorsed by, or connected to Laravel or Laravel Holdings Inc. "Laravel" is used here purely for parody and commentary. Everything beneath the jokes is real: the server, the router, Blade, Eloquent, sessions and the test suite run, and the benchmark numbers are measured.

---

## About Laravel for AArch64

Laravel for AArch64 is a web application framework with expressive, elegant syntax and no runtime. We believe development must be an enjoyable and creative experience to be truly fulfilling, and we believe the most enjoyable experience is one with thirty-one general-purpose registers.

Laravel now ships in Rust and in Go. The Rust announcement asked the right question:

> If humans aren't writing code anymore … does it make sense to use languages that pay a measurable price to accommodate us humans?

We agree, so we removed the language. Laravel for AArch64 is a static Linux ELF written in AArch64 assembly. It has no libc, no allocator and no garbage collector, and it speaks to the kernel through `svc #0`. Out of the box, it provides:

- 🛣️ **Expressive routing** with `{parameters}`, named routes and middleware groups, registered at link time.
- 🧅 **Middleware** that really is an onion: every layer is a stack frame.
- 🗄️ **Eloquent** over fixed-width record files or a SQLite database (the file format and a SQL engine for it, implemented in assembly), with migrations, seeders, `findOrFail`, soft deletes and Laravel's JSON serialization.
- 🔪 **Blade**, with layouts, sections, loops, conditionals, `@csrf`, `@error` and HTML escaping done sixteen bytes at a time with NEON.
- 🔐 **Sessions and CSRF protection** backed by `getrandom(2)` and a constant-time compare.
- 🔑 **Authentication**: registration, login, logout and a guarded dashboard, with bcrypt, session regeneration and login throttling.
- 📬 **Queues**: jobs dispatched to a file-backed queue and run by `queue:work`, with delays, retries, backoff and failed-job commands.
- ✅ **Validation** through form requests, with JSON error bags for APIs and `back()->withErrors()->withInput()` for the web.
- 💥 **`abort(404)`** compiled to `udf #404`, and **`dd()`** compiled to `brk #0xdd`, with a symbolized backtrace.
- 🧰 **Armtisan**, a console with `serve`, `migrate`, `route:list`, `make:*`, `queue:work`, `test`, `lint`, `about` and `benchmark`.

## Why AArch64?

- **Laravel's production target is already AArch64.** Laravel Cloud runs on AWS Graviton, and Laravel's own Rust benchmark ran on a single Graviton vCPU.
- **A regular instruction set.** Every instruction is 32 bits wide and there are thirty-one general-purpose registers, so the source stays readable and can be checked mechanically: `armtisan lint` verifies every instruction in the binary.
- **Ten callee-saved registers.** x19 through x28 survive every call, so a controller can keep its working state in registers for the whole request.
- **Pointer authentication.** Every function signs its return address with `paciasp` and checks it with `autiasp`. On Graviton3 and newer that protects every return; on CPUs without the feature the instructions are NOPs.
- **Branch Target Identification.** A route can only lead to a controller. Controllers start with `bti j`, the router enters them with a `br`, and on Graviton4 a `br` to anything else faults in the CPU and renders as a `403`.

|                    | PHP                   | Rust                     | AArch64                                    |
| ------------------ | --------------------- | ------------------------ | ------------------------------------------ |
| Memory management  | Garbage collector     | Ownership and borrowing  | **A per-request arena, reset after each request** |
| Cold build         | 27 s                  | 180.5 s                  | **155 ms**                                 |
| Deployed artifact  | Interpreter and source | Compiled binary         | **550 KB static binary**, of which 219 KB is code |

<sub>PHP and Rust: median published Laravel Cloud build times. AArch64: a clean `make -j` in the dev container on an M2 Max (12 cores). Most of the rest of the binary is Arm's instruction set, embedded so `armtisan explain` can decode all 4,429 encodings.</sub>

---

## Installation

### Requirements

| Component              | Supported                                                                                         |
| ---------------------- | ------------------------------------------------------------------------------------------------- |
| Container runtime      | Docker with a `linux/arm64` engine: OrbStack or Docker Desktop on Apple silicon, or any arm64 Linux host. x86 hosts work through emulation |
| Shell                  | Bash 3.2 or newer (the one macOS ships is fine)                                                   |
| Assembler              | GNU `as` and `ld` from binutils 2.42. You don't install them: the dev image brings them          |
| Database               | Fixed-width record files, built in                                                                |
| Operating system       | The binary runs on Linux only. It speaks raw syscalls and nothing else                           |
| Pointer authentication | Optional. Enforced on Graviton3 and newer; a NOP in the Linux VMs of OrbStack and Docker Desktop on Apple silicon |
| Branch Target Identification | Optional. Enforced on Graviton4; a NOP in the Linux VMs on Apple silicon and on GitHub's arm64 runners |

You need no PHP, no Composer, no Node and no compiler on your machine. The `armtisan` script runs everything inside a small Alpine `linux/arm64` image that it builds on first use.

### Creating a Project

Clone the repository and copy the example environment file:

```bash
git clone https://github.com/HelgeSverre/laravel-asm.git my-app
cd my-app
cp .env.example .env
```

Then build the application, run the migrations with the seeder, and start the development server:

```bash
./armtisan build
./armtisan migrate:fresh --seed
./armtisan serve
```

Once the server has started, your application is available at [http://localhost:8000](http://localhost:8000). The welcome page links to the users screens, the JSON API, a `dd()` demo and a deliberately missing page.

> [!TIP]
> Port 8000 taken? Run `APP_PORT=8070 ./armtisan serve`. Inside the container the server always listens on 8000; `APP_PORT` only changes the port on your machine.

### Initial Configuration

All of the configuration lives in `.env`. The process environment wins over the file, just as it does in Laravel.

| Variable    | Default       | Description                                                                                   |
| ----------- | ------------- | --------------------------------------------------------------------------------------------- |
| `APP_NAME`  | `laravel-asm` | `config('app.name')`. Shown in the layout and by `armtisan about`.                           |
| `APP_ENV`   | `production`  | Shown by `armtisan about`.                                                                    |
| `APP_DEBUG` | `false`       | When `true`, error pages and JSON errors include the faulting instruction, its symbol and any `5xx` message. When `false`, they say the status and nothing else. |
| `PORT`      | `8000`        | The port `armtisan serve` listens on. With `./armtisan serve`, use `APP_PORT` for the port on your machine instead. |
| `WORKERS`   | one per CPU   | Worker processes, at most 1,024. Each is an `epoll` event loop serving up to 1,024 connections. |
| `REQUEST_TIMEOUT` | `10`    | Seconds a client has to deliver a whole request. One that trickles in gets a `408`.           |
| `SESSION_LOTTERY` | `2`     | Requests in a hundred that sweep expired session files: Laravel's `[2, 100]` lottery.         |
| `DB_CONNECTION` | (unset) | Unset: one file of fixed-width records per table. `sqlite`: every table in one SQLite database. See [SQLite](#sqlite). |
| `DB_DATABASE` | `storage/database/database.sqlite` | The SQLite database file, used when `DB_CONNECTION=sqlite`. |
| `DB_FOREIGN_KEYS` | `true` | Whether SQLite enforces foreign keys: `PRAGMA foreign_keys` at the start of every request and job. `false`, `0`, `null` or an empty value turn it off, as in Laravel. |

### Next Steps

Run `./armtisan test` to put the real binary through the feature suite, and `./armtisan route:list` to see what you've got. Then read on: the rest of this document walks through every feature, with the code that implements it.

---

## The Basics

### A Word on Calling Conventions

Laravel has a service container. Laravel for AArch64 has the AAPCS64, Arm's procedure call standard, and a file of macros:

- **Arguments** go in `x0` through `x7`. **Return values** come back in `x0` (and `x1`).
- **Strings are `(pointer, length)` pairs**: `x0, x1` for one string, `x2, x3` for the next. Nothing is NUL-terminated unless a syscall insists.
- **x19 through x28 are yours**, but whoever called you wants them back. Use `save x19, x20` on the way in and `restore x19, x20` on the way out.
- **`fn name` … `ret_fn`** declares a public function with a frame record and a signed return address. `controller` and `middleware` are aliases for `fn`.

Every file starts with the same line. It is the closest thing we have to `use Illuminate\Support\Facades\*;`:

```asm
        .include "framework/include/laravel.inc"
```

### Routing

#### Basic Routes

Routes live in `routes/web.s` and `routes/api.s`. The most basic route accepts a URI, a controller and a name:

```asm
// routes/web.s
        .include "framework/include/laravel.inc"

        group   web

        get     "/",                WelcomeController_index,  welcome
        get     "/users",           UserController_index,     users.index
        get     "/users/create",    UserController_create,    users.create
        post    "/users",           UserController_store,     users.store
        get     "/users/{user}",    UserController_show,      users.show
        delete  "/users/{user}",    UserController_destroy,   users.destroy
```

The router provides `get`, `post`, `put`, `patch` and `delete`, plus `route METHOD, "/uri", Handler, name` for anything else. `GET` routes answer `HEAD` as well. A URI that matches with the wrong method is a `405`, with an `Allow` header listing the methods that would have worked; one that matches nothing is a `404`. Trailing slashes are ignored.

Each of these macros writes a 96-byte route record into a linker section named `routes`, and the router walks from `__start_routes` to `__stop_routes`. Route registration therefore happens at link time, which means `route:cache` is on by default and cannot be turned off.

#### Route Parameters

Capture a segment of the URI with braces, and read it in the controller with `param`:

```asm
        get     "/users/{user}", UserController_show, users.show

controller UserController_show
        param   "user"                  // x0, x1 = the {user} segment, URL-decoded
        ...
```

A route may have up to eight parameters.

#### Named Routes

Every route has a name. Generate URLs with `route()` in Blade, or redirect to a named route from a controller:

```blade
<a href="{{ route('users.show', $user) }}">{{ $user->name }}</a>
```

```asm
        mov     x2, x19                 // the parameter, as (pointer, length)
        mov     x3, x20
        redirect_route users.show
```

Pass a model to `route()` and it uses the model's key, just as Laravel does.

#### Route Groups

`group web` assigns every route declared after it to the `web` middleware group. The groups themselves, with their URI prefix and middleware, are defined in `app/Http/Kernel.s`:

```asm
// app/Http/Kernel.s
        global_middleware PoweredBy

        middleware_group web, "", StartSession, VerifyCsrfToken
        middleware_group api, "/api"
```

So `get "/users", ...` in `routes/api.s` answers `/api/users`, without sessions or CSRF checks.

#### Listing Your Routes

```bash
./armtisan route:list
```

```
  GET|HEAD   / ............................................ welcome › WelcomeController@index  bti j
  GET|HEAD   api/directory .............. api.directory.index › Api\DirectoryController@index  bti j
  POST       api/directory/swap-emails . api.directory.swap › Api\DirectoryController@swapEmails  bti j
  GET|HEAD   api/users ........................... api.users.index › Api\UserController@index  bti j
  POST       api/users ........................... api.users.store › Api\UserController@store  bti j
  GET|HEAD   api/users/{user} ...................... api.users.show › Api\UserController@show  bti j
  DELETE     api/users/{user} ................ api.users.destroy › Api\UserController@destroy  bti j
  GET|HEAD   bti ......................................... bti › DebugController@unguarded  no bti j
  GET|HEAD   dashboard ................................ dashboard › DashboardController@index  bti j
  GET|HEAD   dd ..................................................... dd › DebugController@dd  bti j
  GET|HEAD   login ....................... login › Auth\AuthenticatedSessionController@create  bti j
  POST       login ................................ Auth\AuthenticatedSessionController@store  bti j
  POST       logout .................... logout › Auth\AuthenticatedSessionController@destroy  bti j
  GET|HEAD   register ....................... register › Auth\RegisteredUserController@create  bti j
  POST       register ................................... Auth\RegisteredUserController@store  bti j
  GET|HEAD   up ................................................ health › HealthController@up  bti j
  GET|HEAD   users ....................................... users.index › UserController@index  bti j
  POST       users ....................................... users.store › UserController@store  bti j
  GET|HEAD   users/create .............................. users.create › UserController@create  bti j
  GET|HEAD   users/{user} .................................. users.show › UserController@show  bti j
  DELETE     users/{user} ............................ users.destroy › UserController@destroy  bti j
                                                                                 Showing [21] routes
```

Controllers are named `Namespace_Controller_action`, and `route:list` prints them back the way you're used to. The last column says whether the action starts with `bti j`, the one instruction the router may land on (see [Route Guards](#route-guards)).

### Middleware

#### Defining Middleware

Create a middleware with `./armtisan make:middleware EnsureTokenIsValid`, or write one by hand. Code before `next` runs before the controller; code after it runs after:

```asm
// app/Http/Middleware/PoweredBy.s
        .include "framework/include/laravel.inc"

middleware PoweredBy
        header  "X-Powered-By", "AArch64"
        next
        ret_fn
```

To reject a request, don't call `next`: `abort 403` instead.

#### Registering Middleware

| Where                                                      | Runs on                  |
| ---------------------------------------------------------- | ------------------------ |
| `global_middleware PoweredBy` in `app/Http/Kernel.s`       | Every request            |
| `middleware_group web, "", StartSession, ...`              | Every route in the group |
| `get "/admin", AdminController_index, admin, EnsureAdmin`  | One route                |

The kernel builds the pipeline in that order: global, group, route, then the controller.

#### The Onion Is the Stack

Each middleware pushes `x29, x30` on the way in and pops them on the way out; `next` is a `bl`. When `dd()` walks the frame pointers, you see the onion:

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

### Controllers

Generate a controller with `./armtisan make:controller PostController`. A controller action is a function: whatever it writes with `out` becomes the response body, and the response is `200 text/html` unless you say otherwise.

```asm
// app/Http/Controllers/UserController.s
        .include "framework/include/laravel.inc"
        .include "app/Models/User.s"

// GET /users: return view('users.index', ['users' => User::all()]);
controller UserController_index
        la      x0, User_model
        bl      model_all               // x0 = first record, x1 = count
        mov     x3, x0
        mov     x4, x1
        la      x5, User_model
        mov     x2, #VT_COLLECTION
        with    "users"
        view    "users.index"
        ret_fn

// POST /users: create, flash, redirect to the new user
controller UserController_store
        save    x19, x20
        bl      StoreUserRequest_create // validates, then User::create(); x0 = id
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

#### Route Guards

`controller` starts the function with `bti j`, where `fn` starts it with `paciasp`. The router enters a controller with a `br` rather than a `blr`, and on a CPU with Branch Target Identification a `br` may only land on `bti j`. A route that points at anything else, such as a helper or a model function, is stopped by the CPU before the function's first instruction runs, and renders as a `403`:

```asm
// routes/web.s
        get     "/bti",             DebugController_unguarded, bti

// app/Http/Controllers/DebugController.s
fn DebugController_unguarded
```

On Graviton4, [/bti](http://localhost:8000/bti) is `403 This action is unauthorized.`, and in debug mode the page names the function: `branch target exception at DebugController_unguarded`. Where the CPU has no BTI, as in the Linux VMs on Apple silicon, the handler runs and says so. `./armtisan about` tells you which applies, `route:list` marks the route `no bti j`, and `armtisan lint` fails on any other route or command that doesn't lead to a `bti j`.

The binary asks for this in its ELF property note, which every object file carries through `framework/include/bti.inc`. Linux then maps the code with `PROT_BTI`, and the CPU makes the check as it takes the branch: no code runs to enforce it.

### Requests

| Laravel                         | Laravel for AArch64                                                                 |
| ------------------------------- | ----------------------------------------------------------------------------------- |
| `$request->input('email')`      | `input "email"` → `x0, x1` (form body, JSON body, then query string; `x0 = 0` when missing) |
| `$request->route('user')`       | `param "user"` → `x0, x1`                                                           |
| `$request->header('Accept')`    | `lit x0, x1, "Accept"`, then `bl request_header` → `x0, x1`                        |
| `$request->cookie('name')`      | `bl request_cookie` → `x0, x1`                                                      |
| `$request->isMethod('post')`    | `bl request_method_is` → `x0 = 1`                                                   |
| `$request->isJson()`            | `bl request_is_json`                                                                |
| `$request->expectsJson()`       | `bl request_expects_json` (an `/api` path or `Accept: application/json`)           |

HTML forms can't send `PUT`, `PATCH` or `DELETE`, so add `@method('DELETE')` to the form and the kernel overrides the method before routing, as Laravel's method spoofing does.

The server supports HTTP/1.1 keep-alive, pipelining, `HEAD` and HTTP/1.0 clients, for requests of up to 64 KiB. Larger requests receive a `413`; malformed ones a `400`.

### Responses

| Laravel                                  | Laravel for AArch64                                   |
| ---------------------------------------- | ----------------------------------------------------- |
| `return 'Hello';`                        | `out "Hello"`                                         |
| `response()->json($user)`                | `bl response_json`, then `bl model_json`              |
| `response($body, 201)`                   | `status 201`                                          |
| `->header('X-Powered-By', 'AArch64')`    | `header "X-Powered-By", "AArch64"`                    |
| `redirect('/users')`                     | `redirect "/users"`                                   |
| `redirect()->route('users.show', $id)`   | `redirect_route users.show` (the parameter in `x2, x3`) |
| `response()->noContent()`                | `status 204`                                          |
| `->withCookie(...)`                      | `bl response_header` with `"Set-Cookie"`              |

A response that fits the 1 MiB output buffer leaves in a single `writev`, with a `Content-Length`. A larger one streams. The first time the buffer fills, the status line and headers go out with `Transfer-Encoding: chunked`, then the buffer goes out as a chunk. This repeats each time it fills again, and a zero-length chunk ends the body. Keep-alive and pipelining carry on as usual afterwards. An HTTP/1.0 client gets the body without chunk framing and `Connection: close`, and the connection closes after the body. A `HEAD` request gets the headers only.

Once the headers have gone out they are final, as in PHP once output has started. A header or cookie set after that point is lost, which is why `StartSession` writes its cookie before it calls the next layer. An error after the first chunk can no longer become an error page. The connection closes without the final chunk, so the client sees an incomplete response and not one that looks complete. A `204` carries no `Content-Type` and no `Content-Length`, as RFC 9110 asks.

### Views & Blade

Views live in `resources/views` as `*.blade.html` files and are embedded into the binary with `.incbin` at build time. Render one from a controller with `view`, after sharing its data with `with`:

```asm
        mov     x3, x0                  // the record
        la      x4, User_model          // its model
        mov     x2, #VT_RECORD
        with    "user"
        view    "users.show"            // resources/views/users/show.blade.html
```

| Type             | Registers                                    | In Blade                                      |
| ---------------- | -------------------------------------------- | --------------------------------------------- |
| `VT_STRING`      | `x3` pointer, `x4` length                    | `{{ $title }}`                                |
| `VT_INT`         | `x3` value                                   | `{{ $count }}`                                |
| `VT_RECORD`      | `x3` record, `x4` model                      | `{{ $user->name }}`, `@json($user)`           |
| `VT_COLLECTION`  | `x3` first record, `x4` count, `x5` model    | `@foreach ($users as $user)`, `count($users)` |

#### Blade Templates

```blade
@extends('layouts.app')

@section('title', 'Users')

@section('content')
<table>
@forelse ($users as $user)
<tr>
<td>{{ $loop->iteration }}</td>
<td><a href="{{ route('users.show', $user) }}">{{ $user->name }}</a></td>
<td>
<form method="POST" action="{{ route('users.destroy', $user) }}">
@csrf
@method('DELETE')
<button type="submit">Delete</button>
</form>
</td>
</tr>
@empty
<tr><td>No users.</td></tr>
@endforelse
</table>
@endsection
```

#### Supported Syntax

| Syntax                                          | Notes                                                                       |
| ----------------------------------------------- | --------------------------------------------------------------------------- |
| `{{ $expr }}`                                   | Escaped. `& < > " '` are found sixteen bytes at a time with `cmeq` and `umaxv`. |
| `{!! $expr !!}`                                 | Raw.                                                                        |
| `{{-- comment --}}`                             | Removed.                                                                    |
| `@@`                                            | A literal `@`.                                                              |
| `@extends`, `@section`, `@endsection`, `@yield` | Layouts, including `@section('title', 'Users')` and `@yield('title', 'Default')`. |
| `@include('partials.nav')`                      | Shares the current variables.                                               |
| `@if (expr)`, `@else`, `@endif`                 | `@if (!expr)` negates.                                                      |
| `@foreach ($users as $user)`, `@endforeach`     | `$loop->iteration`, `index`, `count`, `first`, `last`.                      |
| `@forelse`, `@empty`, `@endforelse`             |                                                                             |
| `@csrf`, `@method('DELETE')`                    |                                                                             |
| `@error('email')` … `@enderror`                 | `$message` inside.                                                          |
| `@json($user)`                                  | Hex-encodes `< > & ' "`, like Laravel's.                                    |
| `@dd($user)`                                    | A breakpoint, from a template.                                              |

Expressions can be `$var`, `$var->attribute`, `'strings'`, numbers, and the helpers `route()`, `old()`, `session()`, `csrf_token()`, `count()`, `config('app.name')`, `now()` and `elapsed()` (microseconds since the request arrived). Blade interprets the embedded template on every request. There is no compiled cache, because there is nothing left to compile it to.

### Session

Routes in the `web` group get a session through the `StartSession` middleware. Sessions are 2,112-byte files in `storage/framework/sessions/`, named after 128 random bits from `getrandom(2)` and carried in the `laravel_asm_session` cookie (`HttpOnly`, `SameSite=Lax`, two hours). A cookie that doesn't name a valid session is replaced with a fresh one, never trusted. A session untouched for 120 minutes has expired and is not resumed, and, as in Laravel, two requests in a hundred sweep the directory of expired files (`SESSION_LOTTERY`).

Flash data works the way you expect: it is available on the next request, then gone.

```asm
        lit     x2, x3, "User created."
        flash   "status"
```

```blade
@if (session('status'))
<p class="status">{{ session('status') }}</p>
@endif
```

### CSRF Protection

`VerifyCsrfToken` is part of the `web` group. Every `POST`, `PUT`, `PATCH` and `DELETE` request must echo the session's token, either as the `_token` form field (`@csrf` writes it for you) or in an `X-CSRF-TOKEN` header (the default layout includes `<meta name="csrf-token" content="{{ csrf_token() }}">`). Tokens are 40 hex characters, compared in constant time. A mismatch is `udf #419`.

### Validation

Form requests live in `app/Http/Requests`. The rules are function calls, and the first failure ends the request:

```asm
// app/Http/Requests/StoreUserRequest.s: name required|max:64, email required|email|max:128
fn StoreUserRequest_validated
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "name"
        bl      validate_required       // x0, x1 = the input
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        mov     x1, #User_name_SIZE
        lit     x2, x3, "name"
        bl      validate_max
        ...
```

| Rule        | Function                                       |
| ----------- | ---------------------------------------------- |
| `required`  | `validate_required(field)` → the value         |
| `email`     | `validate_email(value, field)`                 |
| `max:N`     | `validate_max(length, N, field)`               |
| Your own    | `fail_validation(field, message)`              |

A failure is `udf #422`. On API routes it becomes Laravel's JSON error bag:

```json
{"message":"The name field is required.","errors":{"name":["The name field is required."]}}
```

On web routes it becomes `back()->withErrors()->withInput()`: a redirect to the `Referer`, with the error and your old input flashed, ready for `@error('name')` and `{{ old('name') }}`.

### Error Handling

`abort 404` assembles to `udf #404`, a permanently undefined instruction whose immediate is the status code. The `SIGILL` handler reads the immediate back out of the faulting instruction, renders the error page (or JSON, for API requests), and longjmps back into the kernel. In debug mode, each status is reported with an Arm exception class:

| You did                     | You get                                                                              |
| --------------------------- | ------------------------------------------------------------------------------------ |
| `GET /missing`              | `404` Data Abort, translation fault, level 3 (EC 0x24)                                |
| `PUT /`                     | `405` Undefined Instruction (EC 0x00)                                                 |
| Route to a non-controller   | `403` Branch Target exception (EC 0x0D), from a real one where the CPU has BTI        |
| Forget `@csrf`              | `419` Pointer Authentication failure: the CSRF token did not authenticate (EC 0x1C)   |
| Leave the name empty        | `422` SP Alignment fault (EC 0x26)                                                    |
| Dereference `NULL`          | `500` SError interrupt (EC 0x2F), from a real `SIGSEGV`                               |

With `APP_DEBUG=true`, errors include the instruction that raised them and where it lives, as `"exception":"udf #404 at model_find_or_fail+0x…"`. The binary carries its own symbol table, linked in during a second pass. With `APP_DEBUG=false`, the page shows the status code and its reason phrase, a `4xx` keeps its message, and a `5xx` keeps only its reason phrase, with nothing about which instruction raised it.

### Debugging With `dd()`

`dd` assembles to `brk #0xdd`. The `SIGTRAP` handler dumps every register, `sp`, `pc` and `pstate`, then walks the `x29` frame chain and names each frame:

```asm
controller DebugController_dd
        la      x0, User_model
        mov     x1, #1
        bl      model_find
        mov     x1, x0                  // dd(User::find(1))
        la      x0, User_model
        dd
```

Visit [/dd](http://localhost:8000/dd) to see it. Return addresses are shown with their pointer authentication bits stripped, should you ever run this somewhere that has pointer authentication.

---

## Database

### Eloquent

#### Defining Models

The schema is the struct:

```asm
// app/Models/User.s
        .include "framework/include/laravel.inc"

        model   User, users
        field   User, name, STRING, 64
        field   User, email, STRING, 128
        endmodel User
```

Every model gets `id`, `created_at` and `updated_at` for free. Field types are `INT`, `STRING` (with a size in bytes) and `TIMESTAMP`. The macros define `User_SIZE`, an offset per field (`User_name`, `User_email`) and the descriptor `User_model`. Include the model file wherever you use it: its tables are emitted in a COMDAT group, so the linker keeps exactly one copy. `./armtisan make:model Post` writes the skeleton.

By default, each table is one file of fixed-width records in `storage/database/`; with `DB_CONNECTION=sqlite` the same models live in a SQLite database instead (see [SQLite](#sqlite)). Record *n* lives at byte `n × User_SIZE`, so `find()` is a single `pread` on a file each worker keeps open, `all()` is a single `read`, and writes take an `flock`. A kept file that `migrate:fresh` has since deleted is noticed (it has no links left) and opened again.

#### Retrieving Models

| Laravel                     | Laravel for AArch64                                                                  |
| --------------------------- | ------------------------------------------------------------------------------------ |
| `User::find($id)`           | `bl model_find` (`x0` model, `x1` id) → `x0` record, or `0`                          |
| `User::findOrFail($id)`     | `find_or_fail User` (`x0` id) → `x0` record, or `udf #404`                           |
| `User::all()`               | `bl model_all` → `x0` first record, `x1` count                                       |
| `User::count()`             | `bl model_count` → `x0`                                                              |
| `$user->name`               | `bl record_get` (`x0` record, `x1` `#User_name`, `x2` `#User_name_SIZE`) → `x0, x1`  |
| `return $user;`             | `bl response_json`, then `bl model_json` (`x0` model, `x1` record)                   |
| `return User::all();`       | `bl response_json`, then `bl collection_json` (`x0` model, `x1` first, `x2` count)   |

The JSON matches Laravel's, down to the microseconds:

```json
{"id":2,"name":"Kathleen Booth","email":"kathleen@example.com","created_at":"2026-12-03T19:59:13.000000Z","updated_at":"2026-12-03T19:59:13.000000Z"}
```

Kathleen Booth wrote the first assembly language in 1947. She is user 2 in the seeder.

#### Inserting, Updating and Deleting

```asm
        new     User                    // x19 = a zeroed record
        set     User, name, "Ada Lovelace"
        mov     x3, x21                 // or a value you already have, in x3 and x4
        mov     x4, x22
        assign  User, email
        create  User                    // x0 = the new id; created_at and updated_at are set
```

`model_save` (`$user->save()`) writes an existing record back and touches `updated_at`. `model_delete` (`$user->delete()`) clears the record's flag byte, so every model uses `SoftDeletes` whether it likes it or not.

### Migrations

A migration names a model, and running it creates that model's table:

```asm
// database/migrations/2026_12_03_000000_create_users_table.s
        .include "framework/include/laravel.inc"

        migration 2026_12_03_000000_create_users_table, User
        unique  User, email
```

`unique User, email` is `$table->string('email')->unique()`: on SQLite the table is created with the unique index `users_email_unique`.

```bash
./armtisan migrate                  # create the tables that don't exist yet
./armtisan migrate:fresh            # drop every table, then migrate
./armtisan migrate:fresh --seed     # ...and run the seeder
```

### Seeding

`database/seeders/DatabaseSeeder.s` defines `DatabaseSeeder_run`. Run it on its own with `./armtisan db:seed`:

```asm
        .macro  seed_user name, email
        new     User
        set     User, name, "\name"
        set     User, email, "\email"
        create  User
        .endm

fn DatabaseSeeder_run
        save    x19, x20
        seed_user "Test User", "test@example.com"
        seed_user "Kathleen Booth", "kathleen@example.com"
        seed_user "Grace Hopper", "grace@example.com"
        ...
        restore x19, x20
        ret_fn
```

Factories are macros. You may find that you prefer it.

### SQLite

By default each table is a file of fixed-width records. Set `DB_CONNECTION=sqlite` to keep every table in one SQLite database instead:

```ini
DB_CONNECTION=sqlite
DB_DATABASE=storage/database/database.sqlite
```

`DB_DATABASE` is optional and defaults to `storage/database/database.sqlite`. A relative path is resolved against the directory the binary runs in. Both settings come from the environment or from `.env`, and the environment takes precedence. Models, controllers and the Eloquent calls above do not change. Each call becomes the SQL that Laravel's query builder sends to SQLite, and the driver runs that SQL against the database file:

| Eloquent                                 | SQL                                                                                                    |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| `User::find($id)`                        | `select * from "users" where "users"."id" = ? limit 1`                                                 |
| `User::where('email', $email)->first()`  | `select * from "users" where "email" = ? limit 1`                                                      |
| `User::all()`                            | `select * from "users"`                                                                                |
| `User::count()`                          | `select count(*) as aggregate from "users"`                                                            |
| `User::create([...])`                    | `insert into "users" ("name", "email", "password", "updated_at", "created_at") values (?, ?, ?, ?, ?)` |
| `$user->save()`                          | `update "users" set "name" = ?, "email" = ?, "password" = ?, "updated_at" = ? where "id" = ?`          |
| `$user->delete()`                        | `delete from "users" where "id" = ?`                                                                   |

`./armtisan migrate` creates the database file if it does not exist, then runs the statements that Laravel's schema builder writes for the users migration, with its `id()`, `string()`, `timestamps()` and `string('email')->unique()`:

```sql
create table "users" ("id" integer primary key autoincrement not null, "name" varchar not null, "email" varchar not null, "password" varchar not null, "created_at" datetime, "updated_at" datetime)
create unique index "users_email_unique" on "users" ("email")
```

`id` is an alias for the rowid. Because the column is `autoincrement`, a new row takes one more than the largest id the table has ever held, which SQLite records in `sqlite_sequence`, so the id of a deleted row is not handed out again. Timestamps are stored as UTC text in `Y-m-d H:i:s` format, the way Laravel stores them. `delete()` removes the row and its index entries. `migrate:fresh` drops every table and index in the database, apart from SQLite's own `sqlite_sequence`, moves their pages to the freelist and runs the migrations again.

The driver implements the SQLite file format and its SQL without the SQLite library. The database is an ordinary SQLite 3 file that the `sqlite3` CLI and other SQLite clients can read and write while the application is running, and each side can use the indexes the other writes:

```bash
sqlite3 storage/database/database.sqlite 'SELECT id, name, created_at FROM users'
sqlite3 storage/database/database.sqlite "INSERT INTO users (name, email, password, created_at, updated_at)
    VALUES ('Sophie Wilson', 'sophie@example.com', '', datetime('now'), datetime('now'))"
```

Rows inserted by another client appear in `User::all()` and `User::find()`. Columns are matched to the model's fields by name, so a table created by another tool may list its columns in any order and may have columns the model does not declare; an `INSERT` gives those columns their defaults. Text longer than its field is cut to the field's size, and a `NULL` timestamp is `null` in JSON and blank in Blade. A timestamp stored as an integer is read as Unix seconds.

#### Running SQL

`./armtisan db:query` runs SQL through the same engine and prints the result. Each argument after the SQL is bound, as text, to the next `?`:

```bash
./armtisan db:query 'select id, name, email from users where name like ? order by name limit 3' 'a%'
```

```
+----+--------------+------------------+
| id | name         | email            |
+----+--------------+------------------+
| 4  | Ada Lovelace | ada@example.com  |
| 5  | Alan Turing  | alan@example.com |
+----+--------------+------------------+
```

`INSERT`, `UPDATE` and `DELETE` print the number of rows they changed. After a `CREATE`, `DROP` or `ALTER TABLE`, every running worker sees the new schema at its next statement.

Statements separated by `;` run in turn, as `sqlite3` runs a file. A statement that fails prints its error and the ones after it still run, but the exit code is 1. Each statement takes as many of the bindings as its highest `?` number, in order. A transaction left open at the end is rolled back:

```bash
./armtisan db:query 'begin; update users set name = ? where id = 1; update users set name = ? where id = 2; commit' 'Ada' 'Alan'
```

#### The DB Facade

The `DB` facade runs raw SQL from a controller, a job or a command, with `DB_CONNECTION=sqlite`. On the flat-file driver every call is a `500` that says why. Bindings are made one at a time with `bind`, before the call that takes them, in the order of the array Laravel would take:

```asm
// app/Http/Controllers/Api/DirectoryController.s

// GET /api/directory?after=3
//
//   return [
//       'total' => DB::scalar('select count(*) from users'),
//       'users' => DB::select('select id, name, email from users where id > ? order by id limit 5',
//                             [$request->integer('after')]),
//   ];
controller Api_DirectoryController_index
        save    x19, x20
        db      scalar, "select count(*) from users"
        mov     x19, x1                 // x0 = the type, x1 = the integer
        input   "after"
        cbz     x0, 1f
        bl      dec_to_u64
        cbnz    x1, 2f
1:      mov     x0, #0
2:      bind    int
        db      select, "select id, name, email from users where id > ? order by id limit 5"
        mov     x20, x0                 // x0 = the rows, x1 = how many
        bl      response_json
        out     "{\"total\":"
        mov     x0, x19
        bl      out_u64
        out     ",\"users\":"
        mov     x0, x20
        bl      db_json                 // as Laravel writes an array of rows
        mov     w0, #'}'
        bl      out_char
        restore x19, x20
        ret_fn
```

| Laravel                                          | Laravel for AArch64                                                                     |
| ------------------------------------------------ | --------------------------------------------------------------------------------------- |
| `DB::select($sql, $bindings)`                    | `db select, "..."` → `x0` = the rows, `x1` = how many. `db_json` writes them out.       |
| `DB::selectOne($sql, $bindings)`                 | `db selectOne, "..."` → `x0` = the rows, `x1` = 0 or 1. `db_first_json` writes the row or `null`. |
| `DB::scalar($sql, $bindings)`                    | `db scalar, "..."` → `x0` = the type, `x1` = the integer or a pointer, `x2` = the length |
| `DB::insert()`, `DB::update()`, `DB::delete()`   | `db insert, "..."` and so on → `x0` = the rows changed                                  |
| `DB::statement($sql)`                            | `db statement, "..."`                                                                   |
| `[$id, $email, null]`                            | `bind int`, `bind text`, `bind null`, one per `?`, with the value in `x0` (and `x1`)    |
| `DB::beginTransaction()`, `DB::commit()`, `DB::rollBack()` | `db beginTransaction`, `db commit`, `db rollBack`                             |
| `DB::transactionLevel()`                         | `db transactionLevel` → `x0`                                                            |
| `DB::transaction(fn () => ..., 3)`               | `db transaction, callback, 3`, which hands `x2` to the callback in `x0`, as its `use` |

The transaction calls count levels as Laravel does. The first `beginTransaction()` is `BEGIN`, one inside it is `SAVEPOINT trans2`, then `trans3`, and so on. `commit()` commits at level 1 and only counts down inside it. `rollBack()` is `ROLLBACK` at level 1 and `ROLLBACK TO SAVEPOINT` inside. `transaction()` runs the callback inside a catch: an `abort` or a failed statement rolls back that level and goes on to the caller, and a `database is locked` is tried again while attempts are left. `POST /api/directory/swap-emails` swaps the emails of two users in one transaction, with another inside it. A `404` for the second user, after the first has been changed, takes all of it back. The rows a call returns live in the request's arena, like every other string the request makes.

#### Supported SQL

| Statement      | Syntax                                                                                                   |
| -------------- | -------------------------------------------------------------------------------------------------------- |
| `SELECT`       | `SELECT [ALL \| DISTINCT] result, ... [FROM item, ...] [WHERE expr] [GROUP BY expr, ... [HAVING expr]] [ORDER BY expr [ASC \| DESC], ...] [LIMIT expr [OFFSET expr]]`, where a result is `*`, `table.*` or `expr [[AS] alias]`, and `LIMIT m, n` is also accepted |
| Compound       | `SELECT ... (UNION [ALL] \| INTERSECT \| EXCEPT) SELECT ... [ORDER BY ...] [LIMIT ...]`                |
| `INSERT`       | `INSERT [OR action] INTO table [AS alias] [(column, ...)] source [ON CONFLICT ...]`, where the source is `VALUES (expr, ...), ...`, a `SELECT` or `DEFAULT VALUES`, and the action is `ABORT`, `FAIL`, `IGNORE`, `REPLACE` or `ROLLBACK`. `REPLACE INTO` is `INSERT OR REPLACE INTO`. See [Upserts](#upserts). |
| `UPDATE`       | `UPDATE table SET column = expr, ... [WHERE expr]`                                                       |
| `DELETE`       | `DELETE FROM table [WHERE expr]`                                                                         |
| `CREATE TABLE` | `CREATE TABLE [IF NOT EXISTS] table (column [type] [constraint ...], ... [, table-constraint, ...])`     |
| `CREATE INDEX` | `CREATE [UNIQUE] INDEX [IF NOT EXISTS] index ON table (column, ...)`                                     |
| `DROP`         | `DROP TABLE [IF EXISTS] table` and `DROP INDEX [IF EXISTS] index`                                        |
| `ALTER TABLE`  | `ALTER TABLE table RENAME TO name`, `RENAME [COLUMN] column TO name`, `ADD [COLUMN] column-definition` and `DROP [COLUMN] column`. See [ALTER TABLE](#alter-table). |
| Transactions   | `BEGIN [DEFERRED \| IMMEDIATE \| EXCLUSIVE] [TRANSACTION]`, `COMMIT` or `END [TRANSACTION]`, `ROLLBACK [TRANSACTION] [TO [SAVEPOINT] name]`, `SAVEPOINT name` and `RELEASE [SAVEPOINT] name`. See [Transactions](#transactions). |
| `PRAGMA`       | `PRAGMA [main.]name [= value \| (value)]`: `foreign_keys`, `table_info(table)`, `index_list(table)` and `foreign_key_list(table)`, with the columns SQLite gives them. Any other pragma returns no rows, as SQLite does with a pragma it does not know. |

A `FROM` item is a table or a `(SELECT ...)`, either with an optional alias. Items are joined by a comma, `[INNER] JOIN`, `LEFT [OUTER] JOIN` or `CROSS JOIN`, any of them `NATURAL`, with `ON expr` or `USING (column, ...)`. In a compound `SELECT`, the `ORDER BY` and `LIMIT` after the last `SELECT` apply to the whole result, and its `ORDER BY` names result columns: by number, by alias, or by the column a result column is.

A `SELECT`, `INSERT`, `UPDATE` or `DELETE`, the `SELECT` of an `INSERT ... SELECT`, and any subquery, may begin with `WITH [RECURSIVE] name [(column, ...)] AS [[NOT] MATERIALIZED] (SELECT ...), ...`. Each such table can be used in `FROM`, by the statement and by the other tables of its `WITH`, as a `(SELECT ...)` there would be.

Column constraints are `PRIMARY KEY [ASC|DESC] [AUTOINCREMENT]`, `NOT NULL`, `UNIQUE`, `CHECK (expr)`, `REFERENCES table [(column, ...)]` with its actions, and `DEFAULT` with a literal, `CURRENT_TIMESTAMP`, `CURRENT_DATE`, `CURRENT_TIME` or an expression in parentheses. Table constraints are `PRIMARY KEY (...)`, `UNIQUE (...)`, `CHECK (expr)` and `FOREIGN KEY (column, ...) REFERENCES ...`. Any constraint may be named with `CONSTRAINT name`. A column's declared type gives it an affinity by SQLite's rules. Names may be bare or quoted with `"`, `` ` `` or `[]`, and a table may be written as `main.table`.

Expressions are made of:

- column names, optionally qualified by the table or its alias, and `rowid`, `oid` and `_rowid_`;
- the parameters `?` and `?NNN`; integer (decimal, or hexadecimal as `0x...`), real, string, blob (`x'...'`), `NULL`, `TRUE` and `FALSE` literals; and `CURRENT_TIMESTAMP`, `CURRENT_DATE` and `CURRENT_TIME`;
- unary `-`, `+` and `~`, the arithmetic operators `+`, `-`, `*`, `/` and `%`, concatenation with `||`, and the bitwise operators `&`, `|`, `<<` and `>>`;
- the comparisons `=`, `==`, `!=`, `<>`, `<`, `<=`, `>` and `>=`;
- `IS [NOT]`, `IS [NOT] NULL`, `ISNULL`, `NOTNULL` and `NOT NULL`;
- `[NOT] IN (...)`, `[NOT] IN (SELECT ...)`, `[NOT] LIKE ... [ESCAPE ...]` and `[NOT] BETWEEN ... AND ...`;
- `CASE`, `CAST (expr AS type)`, and `expr COLLATE` with `BINARY`, `NOCASE` or `RTRIM`;
- subqueries: `(SELECT ...)` for a value, and `[NOT] EXISTS (SELECT ...)`, either of which may read the columns of the query around it;
- `AND`, `OR`, `NOT` and parentheses.

The scalar functions are `abs`, `char`, `coalesce`, `concat`, `concat_ws`, `hex`, `ifnull`, `iif`, `instr`, `length`, `lower`, `ltrim`, `max` and `min` with two or more arguments, `nullif`, `octet_length`, `quote`, `random`, `replace`, `round`, `rtrim`, `sign`, `substr`, `substring`, `trim`, `typeof`, `unicode` and `upper`, as well as `changes`, `last_insert_rowid` and `total_changes`. The date and time functions `date`, `time`, `datetime`, `julianday`, `unixepoch` and `strftime` accept SQLite's time values and modifiers, so Laravel's `whereDate`, `whereYear`, `whereMonth`, `whereDay` and `whereTime` run; local time is UTC. The aggregate functions are `count(*)`, `count`, `sum`, `total`, `avg`, `min`, `max`, `group_concat` and `string_agg`, with `DISTINCT`, and they type their results as SQLite does, down to `integer overflow` from `sum`. `ORDER BY` and `GROUP BY` accept expressions, result column aliases and result column numbers.

Values are compared as SQLite compares them:

- A column's type affinity is applied to the other side of a comparison, so `id = '5'` finds row 5.
- A comparison with `NULL` is unknown rather than false.
- Text compares by the collation of a `COLLATE` clause or of the column: `BINARY`, byte by byte, which is the default, `NOCASE` or `RTRIM`.
- Integer arithmetic stays integer until it would overflow, and is then real. Division by zero is `NULL`.
- `LIKE` ignores case for ASCII letters only.

Errors are SQLite's, for example `no such column: nmae`, `ambiguous column name: id`, `misuse of aggregate function count()`, `sub-select returns 2 columns - expected 1` or `1st ORDER BY term out of range - should be between 1 and 3`.

#### Constraints and Foreign Keys

A row is checked in the order SQLite checks it, `NOT NULL`, then `CHECK`, then the rowid and `UNIQUE`, then foreign keys, and a violation fails with SQLite's message: `NOT NULL constraint failed: users.name`, `CHECK constraint failed: positive`, `UNIQUE constraint failed: users.email` or `FOREIGN KEY constraint failed`. An unnamed `CHECK` is named by its expression as written. A `CHECK` that comes out `NULL` passes.

Foreign keys are enforced unless `DB_FOREIGN_KEYS` turns them off, as in Laravel. `PRAGMA foreign_keys = OFF` turns them off for the rest of the request, job or `db:query` script, and inside a transaction it does nothing, as in SQLite.

- A child row needs its parent row, unless a column of its key is `NULL`.
- Deleting a parent row or changing its key runs the `ON DELETE` or `ON UPDATE` action: `NO ACTION` (the default), `RESTRICT`, `CASCADE`, `SET NULL` or `SET DEFAULT`. The rows an action changes are checked against their own table's constraints and foreign keys in turn.
- Violations are counted over the whole statement, as SQLite counts them, so a statement may break a key and mend it before it ends. `RESTRICT` fails at once.
- A `DEFERRABLE INITIALLY DEFERRED` key is counted over the transaction instead. `COMMIT` fails while a violation is left, and the transaction stays open to be fixed or rolled back.
- The parent key must be the parent table's `INTEGER PRIMARY KEY` or columns with a unique index. Otherwise a write that needs it fails with `foreign key mismatch - "books" referencing "authors"`, as in SQLite.
- Child rows are found through an index whose first columns are the child key, or by reading the whole child table when there is none.

`$table->foreignId('user_id')->constrained()->cascadeOnDelete()` in a migration becomes `foreign key("user_id") references "users"("id") on delete cascade` in the `create table` statement, and the driver enforces it from there.

#### ALTER TABLE

`ALTER TABLE` edits the `CREATE` statements stored in `sqlite_schema` token by token, the way SQLite 3.45 edits them, so `sqlite3`'s `.schema` shows the same text whichever of the two ran the statement:

| Statement                 | Changes                                                                                         |
| ------------------------- | ----------------------------------------------------------------------------------------------- |
| `RENAME TO name`          | The table's schema row, its indexes' rows, its `sqlite_sequence` row and every `REFERENCES` to it in other tables |
| `RENAME COLUMN a TO b`    | The column's name in its definition, keys, `CHECK`s and foreign keys, in the table's indexes and in other tables' `REFERENCES t (a)` |
| `ADD COLUMN definition`   | The definition is added after the last column. Rows already written keep their shorter records and read the new column's `DEFAULT`. |
| `DROP COLUMN a`           | The definition is taken out, and every row is written again without the column                 |

The restrictions are SQLite's, with its messages. An added column cannot be `PRIMARY KEY` or `UNIQUE`. While the table has rows, it cannot be `NOT NULL` with a `NULL` default, have a default that is not constant, such as `CURRENT_TIMESTAMP`, or be a `REFERENCES` column with a default other than `NULL`, and its `CHECK` must hold for the rows already there. A column cannot be dropped while it is in the primary key, a `UNIQUE` constraint or an index, or is used by a `CHECK` or `FOREIGN KEY` constraint outside its own definition. Laravel's `$table->integer('votes')->default(0)` in `Schema::table()` becomes `alter table "users" add column "votes" integer not null default '0'`.

Views and triggers are not rewritten. An `ALTER TABLE` that SQLite would carry into a view or a trigger is refused instead, with a `500` that names it: `this driver cannot alter t: it does not rewrite the view vv, which uses it`. A column added with `COLLATE` or as a generated column is refused the same way, since the driver could not write to the table afterwards. Each `ALTER TABLE` changes the schema cookie, so running workers and other clients read the new schema at their next statement, and inside a transaction it is rolled back with the rest.

#### Upserts

`INSERT` takes SQLite's conflict clauses. They are what Laravel's query builder writes for `insertOrIgnore()`, `upsert()` and `insertUsing()`, and `db insert` runs them:

| Laravel                                                  | SQL                                                                                                       |
| -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| `DB::table('users')->insertOrIgnore($rows)`              | `insert or ignore into "users" ("email", "name") values (?, ?), (?, ?)`                                   |
| `DB::table('users')->upsert($rows, ['email'], ['name'])` | `insert into "users" ("email", "name") values (?, ?), (?, ?) on conflict ("email") do update set "name" = "excluded"."name"` |
| `DB::table('archive')->insertUsing(['email'], $query)`   | `insert into "archive" ("email") select "email" from "users" where "id" < ?`                              |

- `OR IGNORE` skips a row that breaks a `NOT NULL`, `CHECK`, rowid or `UNIQUE` constraint and goes on with the next.
- `OR REPLACE` deletes the rows that hold a conflicting key, running their foreign key actions, then writes the new row. A `NULL` for a `NOT NULL` column takes the column's default instead. The deleted rows are not counted as changes.
- `OR ABORT`, the default, undoes the whole statement. `OR FAIL` keeps the rows written before the failing one. `OR ROLLBACK` also rolls back the transaction the statement is in.
- `ON CONFLICT (columns) DO NOTHING` or `DO UPDATE SET column = expr, ... [WHERE expr]` names the rowid, the primary key or a `UNIQUE` index by its columns. A clause with no columns covers every constraint that no earlier clause names. Clauses may follow one another, and each conflict is handled by the first clause that names it.
- In `DO UPDATE`, and in its subqueries, `excluded.column` is the value the new row would have had, and a column, or one qualified by the table's name or its `AS` alias, is the row already there. A `DO UPDATE` counts as a change but does not set the last insert rowid.
- `INSERT ... SELECT` reads every row of the `SELECT` before it writes the first, so a table can be copied into itself. As in SQLite, such a `SELECT` needs a `WHERE` clause, if only `WHERE true`, before `ON CONFLICT`, or `ON` is read as part of a join.
- `DEFAULT VALUES` writes a row of defaults.

`AUTOINCREMENT` follows SQLite through all of these: a row that `OR IGNORE` or `DO NOTHING` skips after it was given a rowid still moves `sqlite_sequence` on.

#### Query Planning

A statement is parsed into a tree, and a tree-walking executor runs it. There are two executors.

`INSERT`, `UPDATE`, `DELETE`, and a `SELECT` of one table that needs nothing of the second, take the first. It looks at the terms of the `WHERE` clause that are joined by `AND` and compare a column with a constant or a parameter using `=`. From them it picks one access path:

- `id = ?`, or the same test on any other name for the rowid, is a single seek in the table's b-tree.
- Equalities on the leading columns of an index are a seek in that index, followed by a lookup of each matching row by its rowid. When several indexes qualify, the one with the most leading columns covered is used. `where('email', $email)` uses `users_email_unique` this way.
- Anything else is a scan of the table in rowid order.

The whole `WHERE` clause is then evaluated against each row that the access path produces. `LIMIT` and `OFFSET` are applied last, and the scan stops as soon as the limit is reached. `count(*)` without a `WHERE` clause adds up the cell counts of the table's leaf pages and decodes no rows. `User::find()` and `User::all()` run this way.

Every other `SELECT` goes to the general executor: joins, aggregates, `GROUP BY`, `DISTINCT`, subqueries, compound `SELECT`s, and a `SELECT` of one table with `ORDER BY`, or with an `IN` list or a range among the `AND`-ed terms of its `WHERE`. Its plans follow SQLite's own planner, `where.c` as it plans without `sqlite_stat1`, so rows come out in the order `sqlite3` gives them:

- Each `FROM` item is read whichever way SQLite's cost estimates find cheapest: a scan of the table, a scan of an index that holds every column the query reads, rowid seeks for `=`, `IN` and ranges, or index seeks for `=` and `IN` on the index's leading columns followed by a range on the next one. A row an index finds is read by its rowid, and every term is still tested on it.
- The order of a join's loops is chosen by the same estimates, over every order of up to six items. An item after a `LEFT JOIN` or `CROSS JOIN` stays after the items before it. An inner item is read by a seek when a term compares one of its columns with a column of an outer item.
- A term is tested as soon as every table it reads has a row. A `LEFT JOIN` item with no matching row gives a row of `NULL`s.
- An `ORDER BY` that the chosen rowid or index order already satisfies needs no sort, and `LIMIT` then stops the scan early. Other sorts are done in memory with a stable merge sort.
- Groups are found by hashing their `GROUP BY` values, and come out in the order of those values.
- A subquery that reads no column of the query around it runs once per statement. A correlated one runs for each outer row, with that row's values as constants, so the `exists` of Laravel's `whereHas()` and the count of `withCount()` are an index seek per outer row. The values of `IN (SELECT ...)` are sorted once, and can drive rowid and index seeks the way an `IN` list does. A subquery in `FROM`, or a `WITH` table, is computed once where it is used and then read like a table; it is not merged into the outer query, as SQLite's query flattener would merge it.
- A compound of `UNION ALL` alone, without `ORDER BY`, passes its rows straight through. Any other compound gathers its rows first: `UNION`, `INTERSECT` and `EXCEPT` sort them by every column and drop duplicates, as SQLite's temporary indexes do.

#### Indexes

`INSERT`, `UPDATE` and `DELETE` keep every index on the table up to date, in SQLite's index record format: the indexed columns followed by the rowid. An `UPDATE` that leaves an index's columns unchanged does not touch that index. Unique indexes, `UNIQUE` columns and the rowid are enforced, along with the constraints in [Constraints and Foreign Keys](#constraints-and-foreign-keys). As in SQLite, `NULL` values never conflict in a unique index:

```
SQLSTATE[23000]: Integrity constraint violation: 19 UNIQUE constraint failed: users.email (Connection: sqlite, SQL: insert into "users" ...)
```

Registration validates `email` with `unique:users`, so an address that is already taken is a `422` before anything reaches the database. `POST /api/users` and the users form have no such rule, as in a new Laravel application, so a duplicate email reaches the index and is a `500` with the message above. Running `db:seed` a second time fails the same way, because the seeder's emails are fixed.

Rows and index keys too large for their page continue on overflow pages, which are written, read and freed with their row.

#### Statement Cache

Each worker keeps the statements it has parsed, keyed by their SQL text, the way PDO keeps prepared statements. A repeated `find()` is parsed and planned once per worker and only executed after that. The cache holds up to 128 statements. It is emptied when it is full, and whenever the schema cookie in the database header changes, which every `CREATE`, `DROP` and `ALTER TABLE` does, whether it comes from this application or from another client. Only `SELECT`, `INSERT`, `UPDATE` and `DELETE` statements are cached.

#### The File Format

| Area             | Support                                                                                                     |
| ---------------- | ----------------------------------------------------------------------------------------------------------- |
| Pages            | Page sizes from 512 to 65536 bytes are read and written. New databases use 4096-byte pages.                  |
| Table b-trees    | Leaf and interior pages, splits at any depth with the root page kept in place, and deletes that remove the cell, free empty pages and rebalance interior pages. |
| Index b-trees    | The same operations on index pages, whose cells hold the key and the rowid.                                  |
| Overflow pages   | Read, written and freed, for table rows and for index keys.                                                  |
| Freelist         | Freed pages are added to the freelist and reused before the file grows.                                      |
| Schema           | `sqlite_schema` rows are added by `CREATE`, edited by `ALTER TABLE` and removed by `DROP`, with the statement text stored the way SQLite stores it. |
| Header           | The change counter, version-valid-for number, database size and schema cookie are updated on every write.   |
| Locking          | SQLite's locking protocol: `fcntl` byte-range locks on the lock-byte page for `SHARED`, `RESERVED`, `PENDING` and `EXCLUSIVE`. A busy database is retried for five seconds. |
| Rollback journal | The original pages are written to `<database>-journal` and synced before the database file is changed. Deleting the journal commits the transaction. A hot journal left by a crashed writer, whether this application or another client, is rolled back by the next transaction. |

Outside `BEGIN` and `COMMIT`, every statement is its own transaction. A `SELECT` holds a `SHARED` lock while it runs. Other statements take `RESERVED`, write the journal, then take `EXCLUSIVE` while the database pages are written. A write returns only after the journal and the database file are synced to disk, so writes are bounded by the disk: on Graviton4 with an EBS gp3 volume, `POST /api/users` creates about 165 users per second on SQLite, against 28,365 on the flat-file driver, which does not sync.

Each worker keeps the database file open between transactions, and keeps the pages it has read. At the start of every transaction it reads the 100-byte database header and compares the file change counter, page count and freelist fields with the values its cached pages were read under, the same check SQLite's pager makes. Every writer, including the `sqlite3` CLI, increments the change counter, so a change made by another connection is seen by the next request and the stale pages are read again. When nothing has changed, a `find()` reads only the header: the schema and the table's pages come from the cache. The page count is taken from the header rather than from the file's size. If the file at `DB_DATABASE` is deleted or replaced, for example renamed over, the worker notices at the start of the next transaction, when it compares the path's device and inode numbers with the open file's, and opens the path again.

#### Transactions

`BEGIN`, `COMMIT`, `ROLLBACK` and savepoints run as SQLite runs them, whether they come from `db:query`, from the [DB facade](#the-db-facade) or from the statements of a request:

| Statement          | Effect                                                                                                   |
| ------------------ | -------------------------------------------------------------------------------------------------------- |
| `BEGIN [DEFERRED]` | No lock yet. The first statement that reads takes `SHARED`, and the first that writes takes `RESERVED`. |
| `BEGIN IMMEDIATE`  | `RESERVED` at once. Other connections may still read.                                                    |
| `BEGIN EXCLUSIVE`  | `EXCLUSIVE` at once. No other connection reads or writes until it ends.                                  |
| `COMMIT`, `END`    | The journal, the `EXCLUSIVE` lock, the page writes and the syncs of a single statement, once for everything the transaction changed. |
| `ROLLBACK`         | The changed pages are dropped. The database file never saw them.                                         |
| `SAVEPOINT name`   | A point to roll back to. Outside a transaction it begins a deferred one.                                 |
| `RELEASE name`     | Forgets the savepoint and every later one. Releasing the savepoint that began the transaction commits it. |
| `ROLLBACK TO name` | Undoes everything since the savepoint, which stays open.                                                 |

A transaction's changes stay in the worker's page cache until it commits, so other connections, `sqlite3` among them, go on reading the last committed state. Inside a transaction each statement runs in a savepoint of its own, as in SQLite: a statement that fails, for a constraint or for any other reason, undoes only its own changes, and the transaction stays open. A transaction never outlives the request or queued job that began it. When that ends, or aborts with nothing to catch it, whatever is still open is rolled back and its locks are released.

The first lock is taken as a single statement takes it, waiting up to five seconds for a busy database. A later write that needs `RESERVED` while another connection holds it fails at once with `database is locked`, as in SQLite, because a connection that holds `SHARED` must not wait: the other writer may be waiting for it to finish. `BEGIN IMMEDIATE` takes the write lock at the start and avoids this, and `DB::transaction()` tries the whole callback again while it has attempts left. Errors are SQLite's, such as `cannot start a transaction within a transaction`, `cannot commit - no transaction is active` and `no such savepoint: s`.

#### Limitations

- The SQL is the subset described above. A `WITH` table whose `SELECT` uses itself, `VALUES` as a query, `RIGHT` and `FULL` joins, window functions, `FILTER`, row values, `GLOB`, `REGEXP`, `IS DISTINCT FROM`, `INDEXED BY`, the functions not listed above (such as `printf`, `format` and the JSON functions), collations other than `BINARY`, `NOCASE` and `RTRIM`, views, triggers, `RETURNING`, `UPDATE OR ...` and `SET (a, b) = ...` are refused, with SQLite's error where it has one, such as `near "values": syntax error` or `no such function: printf`, and otherwise with a message that names what this driver does not do.
- Where SQLite would merge a subquery in `FROM` into the outer query, build an automatic index for a join, or infer `a.x = c.x` from `a.x = b.x AND b.x = c.x`, the general executor does not, and rows whose order the statement leaves open may then come out in another order than SQLite's. Indexes are read forwards only, so `ORDER BY ... DESC` is a sort in memory.
- In assembly, the query builder is the set of calls in the first table. `where()` compares one string field for equality, and there is no general chain of `where`, `orderBy` and `limit` calls. `db:query` accepts the whole subset.
- `save()` writes every field and `updated_at`, rather than only the attributes that changed.
- A table is read-only to the driver when it has triggers, `STRICT`, `ON CONFLICT` clauses in its definition other than `ABORT`, a `CHECK` or `DEFAULT` expression the driver cannot evaluate, collations other than `BINARY`, or an index that is partial, on an expression, `DESC`, or in another collation. Writes to such a table are refused with a `500`, for example `this driver cannot write to users because of a trigger`, while reads still work. Tables `WITHOUT ROWID`, tables with generated columns, virtual tables and definitions the parser cannot read cannot be used at all.
- Databases in WAL mode are refused (run `PRAGMA journal_mode=DELETE` to convert one), and databases with `auto_vacuum` enabled are read-only.
- The flat-file driver does not enforce unique indexes.
- The journal is synced once before the database file is written, and the database is synced before the journal is deleted. SQLite's default, `synchronous=FULL`, syncs the journal twice.
- One write transaction can touch at most 2,048 pages (16 MiB of page buffers), including the pages kept from earlier transactions and the copies its savepoints keep. At most 256 pages (2 MiB) are kept from one transaction to the next. A transaction that needs more is a `507`. At most 4,096 savepoints can be open at once.
- What a statement has to hold before it can go on is kept in the request's 4 MiB arena: the rows `ORDER BY` sorts, the rowids an `UPDATE` or `DELETE` changes, and the rows of an `INSERT ... SELECT`. A statement that needs more is a `507`.

#### Errors

| Situation                                  | Response                                                                                                 |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| The database file does not exist           | `500`: Database file at path [storage/database/database.sqlite] does not exist. Ensure this is an absolute path to the database. |
| The table does not exist                   | `500`: SQLSTATE[HY000]: General error: 1 no such table: users                                             |
| A unique index already holds the value     | `500`: SQLSTATE[23000]: Integrity constraint violation: 19 UNIQUE constraint failed: users.email           |
| A row has no parent row, or a parent row still has children | `500`: SQLSTATE[23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed  |
| A `CHECK` constraint is false              | `500`: SQLSTATE[23000]: Integrity constraint violation: 19 CHECK constraint failed: positive               |
| Another connection holds the lock for more than five seconds, or holds `RESERVED` when a transaction that has read needs it | `500`: SQLSTATE[HY000]: General error: 5 database is locked |
| The file is not a valid database           | `500`: SQLSTATE[HY000]: General error: 11 database disk image is malformed                                |
| A row is missing                           | `404`, as with the default driver                                                                        |

A message raised while a statement runs ends the way Laravel's `QueryException` ends it, with the connection and the statement, each `?` replaced by its binding: `(Connection: sqlite, SQL: select * from "users" where "users"."id" = 1 limit 1)`. As with every `500`, the message is shown only when `APP_DEBUG` is true. Console commands print it with the error.

#### Testing Against SQLite

```bash
DB_CONNECTION=sqlite ./armtisan test
```

This runs the whole suite against SQLite. The three tests that edit `users.db` byte by byte are skipped. The SQL files below, all but `DbFacadeTest.sh`, run with either setting. Each runs its own database with `DB_CONNECTION=sqlite` and checks it with the `sqlite3` CLI, using `PRAGMA integrity_check`, which also checks every index against its table.

`tests/Feature/SqlTest.sh` sends the same statements to `db:query` and to `sqlite3` on one database file and requires the same rows. The statements cover `WHERE` combinations, comparisons across types, `IN`, `LIKE` and `ESCAPE`, `IS NULL`, `BETWEEN`, `ORDER BY` on several columns in both directions, `LIMIT` and `OFFSET`, `count(*)`, bindings, and the error messages. The file also writes through indexes from both the application and `sqlite3`, compares the rows an index finds with those of a full scan (`INDEXED BY` against `NOT INDEXED`), and checks with `EXPLAIN QUERY PLAN` that `sqlite3` uses the indexes the application maintains. It covers unique indexes, overflow pages, tables whose columns are in another order, and the statement cache across a schema change.

`tests/Feature/SqlSelectTest.sh` does the same for the general executor: expressions and their types, the functions, collations, dates and times, aggregates, `GROUP BY`, `HAVING` and `DISTINCT`, joins of each kind in the row order `sqlite3` gives, plans that seek by rowid or index for `IN` and ranges and skip the sort, subqueries of each kind, also inside `UPDATE` and `DELETE`, compound `SELECT`s, `WITH`, and the error messages for all of these.

`tests/Feature/SqliteTest.sh` covers the file format: 20,000 inserts to a b-tree three levels deep, deletes spread across thousands of pages, a 512-byte-page database grown four levels deep and emptied again, `sqlite3` and the application writing at the same time, a `sqlite3` write between two requests to the same worker, a database file deleted or replaced under a running worker, and hot journals left by a killed `sqlite3` and by a killed application.

`TransactionTest.sh`, `ConstraintTest.sh`, `AlterTest.sh` and `UpsertTest.sh` run each script through `db:query` on one copy of a database and through `sqlite3` on another, then require the two files to dump the same and to pass `PRAGMA integrity_check`. Error messages are compared with the ones `sqlite3` prints. They cover:

- transactions and nested savepoints that are committed, rolled back and released, statements that fail inside them, and locking against a `sqlite3` process that holds a transaction open;
- `CHECK` constraints, every foreign key action, deferred keys, the `PRAGMA`s, and `DB_FOREIGN_KEYS`;
- the four `ALTER TABLE` forms, their restrictions, rows written before an `ADD COLUMN`, and a running application whose schema changes under it;
- every `OR` action, `ON CONFLICT` clauses alone and in sequence, `excluded`, `DO UPDATE` and `DEFAULT` expressions with arithmetic, functions and subqueries, `INSERT ... SELECT`, `DEFAULT VALUES`, `REPLACE` running foreign key actions, and several processes upserting the same keys at once.

`DbFacadeTest.sh` calls the example routes in `DirectoryController.s` and compares their JSON with what `sqlite3 -json` prints. It checks in the file what each transaction committed or took back, and that a lock is tried again and then given up on. On the flat-file driver it checks that both routes are a `500` that says why.

Setting `DB_TEST_CRASH=1` makes a write transaction kill its own process right after it writes its first database page, which leaves a hot journal behind. The suite uses it to check that both `sqlite3` and the driver roll such a transaction back.

The driver lives in `framework/src/Database/SQLite/`:

| File           | Contents                                                                         |
| -------------- | -------------------------------------------------------------------------------- |
| `Pager.s`      | The file, locks, page cache, freelist and journal                                |
| `BTree.s`      | Table b-trees                                                                    |
| `Index.s`      | Index b-trees and the index record format                                        |
| `Value.s`      | Values, the record format, affinity and comparison                               |
| `Parser.s`     | The tokenizer and the parser                                                     |
| `Grammar.s`    | The parser's operators, function calls, `CASE`, `CAST`, `FROM` items, `GROUP BY`, compound `SELECT`s and `WITH` |
| `Schema.s`     | Tables and indexes read from `sqlite_schema`, and overflow payloads              |
| `Exec.s`       | Name resolution, the first executor and its planner, and the statement cache     |
| `Func.s`       | Arithmetic, collations and the scalar functions                                  |
| `DateTime.s`   | The date and time functions                                                      |
| `Query.s`      | Name resolution and planning for the general executor                            |
| `Access.s`     | Rowid and index seeks, their costs, and the order of a join's loops               |
| `Cursor.s`     | B-tree cursors for the general executor                                          |
| `Select.s`     | The general executor's loops, `DISTINCT`, sorting and `LIMIT`                    |
| `Aggregate.s`  | The aggregate functions and `GROUP BY`                                           |
| `Subquery.s`   | Subqueries                                                                       |
| `Compound.s`   | `UNION`, `UNION ALL`, `INTERSECT` and `EXCEPT`                                   |
| `Write.s`      | `INSERT`, `UPDATE` and `DELETE`, constraints, `sqlite_sequence`, `CREATE` and `DROP` |
| `Upsert.s`     | `INSERT OR ...`, `REPLACE`, `ON CONFLICT`, `INSERT ... SELECT` and `DEFAULT VALUES` |
| `Constraint.s` | `CHECK` constraints, foreign keys and their actions                              |
| `Alter.s`      | `ALTER TABLE`                                                                    |
| `Txn.s`        | `BEGIN`, `COMMIT`, `ROLLBACK` and savepoints                                     |
| `Pragma.s`     | `PRAGMA`                                                                         |
| `Record.s`     | Dates and times                                                                  |
| `Connection.s` | The Eloquent calls as SQL, and the conversion between rows and structs           |

The DB facade is `framework/src/Database/DB.s`, and `db:query` is `framework/src/Database/QueryCommand.s`.

---

## Authentication

Laravel for AArch64 includes the session authentication of a Laravel Breeze application: registration, login, logout, and a dashboard that only logged-in users can reach. Passwords are stored as bcrypt hashes in the format of PHP's `password_hash()`, so hashes can move between this application and a PHP application in either direction.

### Configuration

The guard logs in the model that is declared `authenticatable`:

```asm
// app/Models/User.s
        .include "framework/include/laravel.inc"

        model   User, users
        field   User, name, STRING, 64
        field   User, email, STRING, 128
        field   User, password, STRING, 60, hidden
        endmodel User

        authenticatable User
```

`authenticatable` takes the place of the `users` provider in `config/auth.php`. The model needs an `email` field and a `password` field of at least 60 bytes. A field marked `hidden` is left out of `model_json`, `collection_json` and `@json`, as the attributes in a model's `$hidden` property are.

| Variable        | Default | Description                                                                 |
| --------------- | ------- | --------------------------------------------------------------------------- |
| `BCRYPT_ROUNDS` | `12`    | The bcrypt cost, from 4 to 31. Each step doubles the time a hash takes.     |

A hash runs on the worker that handles the request, and each worker is a single-threaded event loop. While a worker hashes a password, the other connections assigned to it wait. At cost 12, Laravel's default and the default here, one hash takes about 215 ms in the dev container on Apple Silicon (`htpasswd -B` takes 209 ms for the same cost there), so every registration and every login attempt holds its worker for that long. Choose the cost with that in mind. The test suite sets `BCRYPT_ROUNDS=4`.

When a user logs in with a password whose hash was made at a different cost, the password is hashed again at the configured cost and saved, as Laravel does on login.

The seeder gives every seeded user the password `password`.

### Routes

The routes are those of Breeze's `routes/auth.php`, in `routes/web.s`:

```asm
        get     "/register",  Auth_RegisteredUserController_create,       register,  RedirectIfAuthenticated
        post    "/register",  Auth_RegisteredUserController_store,        ,          RedirectIfAuthenticated
        get     "/login",     Auth_AuthenticatedSessionController_create, login,     RedirectIfAuthenticated
        post    "/login",     Auth_AuthenticatedSessionController_store,  ,          RedirectIfAuthenticated
        post    "/logout",    Auth_AuthenticatedSessionController_destroy, logout,   Authenticate

        get     "/dashboard", DashboardController_index,                  dashboard, Authenticate
```

A route may be left without a name, as `POST /register` and `POST /login` are; `route:list` then prints the action alone.

**Registration** validates the form, creates the user with the password hashed, logs the new user in and redirects to the dashboard:

| Field      | Rules                                              |
| ---------- | -------------------------------------------------- |
| `name`     | `required`, `max:64`                               |
| `email`    | `required`, `lowercase`, `email`, `max:128`, `unique:users` |
| `password` | `required`, `confirmed`, `min:8`                   |

**Login** validates `email` (`required`, `email`) and `password` (`required`), checks the [throttle](#login-throttling), and calls `Auth::attempt()`. Wrong credentials redirect back with "These credentials do not match our records." on the `email` field and the email address as old input. On success the session is regenerated and the user is sent to `redirect()->intended(route('dashboard'))`.

**Logout** logs the user out, invalidates the session, regenerates the CSRF token and redirects to `/`.

The validation rules used here are available to any form request:

| Rule           | Function                                                                  |
| -------------- | ------------------------------------------------------------------------- |
| `min:N`        | `validate_min(value, N, field)`. Strings are measured in UTF-8 characters, as `mb_strlen()` measures them. |
| `confirmed`    | `validate_confirmed(value, field)`. Compares with `<field>_confirmation`. |
| `lowercase`    | `validate_lowercase(value, field)`                                        |
| `unique:table` | `validate_unique(model, column offset, column size, value, field)`        |

### Protecting Routes

`Authenticate` is Laravel's `auth` middleware and `RedirectIfAuthenticated` is `guest`. Add them to a route as you would any route middleware:

```asm
        get     "/settings", SettingsController_edit, settings.edit, Authenticate
```

`Authenticate` lets a logged-in user through. A guest is redirected to `route('login')`, and for a `GET` request the URL they asked for, path and query string, is kept in the session as `url.intended`. After a successful login, `intended()` sends the user there once, then forgets it. A request that expects JSON, either under `/api` or with `Accept: application/json`, gets `401` with the body `{"message":"Unauthenticated."}` instead of a redirect.

`RedirectIfAuthenticated` sends a logged-in user to `route('dashboard')`, or to `/` when there is no route of that name, and lets guests through.

Both middleware read the session, so they belong on routes in the `web` group. Routes in the `api` group have no session: `Authenticate` on an API route answers every request with `401`.

### Retrieving the Authenticated User

In Blade:

```blade
@auth
<span>{{ auth()->user()->name }}</span>
<form method="POST" action="{{ route('logout') }}">
@csrf
<button type="submit">Log out</button>
</form>
@else
<a href="{{ route('login') }}">Log in</a>
<a href="{{ route('register') }}">Register</a>
@endauth
```

| Syntax                                              | Notes                                                         |
| --------------------------------------------------- | ------------------------------------------------------------- |
| `@auth`, `@else`, `@endauth`                        | The first part for a logged-in user, the `@else` part for a guest. |
| `@guest`, `@else`, `@endguest`                      | The reverse.                                                  |
| `auth()->check()`, `auth()->guest()`                | `1` or `0`.                                                   |
| `auth()->id()`                                      | The user's id, or `null` for a guest.                         |
| `auth()->user()`, `auth()->user()->name`            | The user as a record, or one of its attributes. `null` for a guest. |

`@auth('web')` and `@guest('web')` are accepted; `web` is the only guard. Blocks nest, and an `@else` belongs to the innermost `@if`, `@auth` or `@guest` around it.

In assembly:

| Laravel                                          | Laravel for AArch64                                                      |
| ------------------------------------------------ | ------------------------------------------------------------------------ |
| `Auth::user()`                                   | `bl auth_user` → `x0` record, or `0`                                     |
| `Auth::check()`                                  | `bl auth_check` → `x0`                                                   |
| `Auth::id()`                                     | `bl auth_id` → `x0`, or `0`                                              |
| `Auth::attempt(['email' => ..., 'password' => ...])` | `bl auth_attempt` (`x0, x1` email, `x2, x3` password) → `x0` = `1` or `0` |
| `Auth::login($user)`                             | `bl auth_login` (`x0` record)                                            |
| `Auth::logout()`                                 | `bl auth_logout`                                                         |
| `redirect()->intended($default)`                 | `bl auth_redirect_intended` (`x0, x1` default URL)                       |
| `$request->session()->regenerate()`              | `bl session_regenerate`                                                  |
| `$request->session()->invalidate()`              | `bl session_invalidate`                                                  |
| `$request->session()->regenerateToken()`         | `bl session_regenerate_token`                                            |

The user is read from the table once per request, the first time it is asked for. A session whose user has since been deleted is treated as a guest's.

### Sessions and CSRF Tokens

The session keeps the id of the logged-in user. Logging in moves the session to a new id and deletes the file under the old one, so a session id obtained before the login is of no use after it. The login controller then regenerates the session once more, which also gives it a new CSRF token. Logging out empties the session, moves it to a new id, deletes the old file and regenerates the CSRF token.

The `password`, `password_confirmation` and `current_password` inputs are never trimmed, and are never flashed to the session as old input when validation fails, as with Laravel's `TrimStrings` middleware and the exception handler's `$dontFlash`.

### Hashing

Passwords are hashed with bcrypt, implemented in AArch64 in `framework/src/Hashing/Bcrypt.s`. A hash is 60 characters: `$2y$`, the two-digit cost, `$`, 22 characters of salt from 16 bytes of `getrandom(2)`, and 31 characters of hash.

| Laravel                     | Laravel for AArch64                                                       |
| --------------------------- | ------------------------------------------------------------------------- |
| `Hash::make($value)`        | `bl password_hash` (`x0, x1` value) → `x0, x1` the hash                   |
| `Hash::check($value, $hash)` | `bl password_verify` (`x0, x1` value, `x2, x3` hash) → `x0` = `1` or `0` |
| `Hash::needsRehash($hash)`  | `bl password_needs_rehash` (`x0, x1` hash) → `x0`                         |

```bash
./armtisan hash:make 'my password'
./armtisan hash:check 'my password' '$2y$12$...'      # prints true or false; exits 0 or 1
```

As in PHP:

- `$2y$` and `$2b$` hashes are accepted, since they are the same algorithm. `$2a$`, `$2x$`, costs outside 4 to 31 and malformed hashes are rejected.
- Only the first 72 bytes of a password are used.
- The computed hash is compared with the stored one in constant time.

A login with an email address that belongs to no user still computes one hash, against a fixed dummy hash, so the response takes as long as it does for a wrong password.

Blowfish's initial P-array and S-boxes are the first 8,336 hexadecimal digits of the fractional part of π. `tools/gen-blowfish.mjs` computes them with Machin's formula, checks the first and last word of each table against the values published with Blowfish, and writes `framework/src/Hashing/data/blowfish.s`:

```bash
node tools/gen-blowfish.mjs
```

### Login Throttling

As in Breeze's `LoginRequest`, a login is refused after five failed attempts within a minute for the same email address and IP address. The sixth attempt fails, even with the right password, with "Too many login attempts. Please try again in N seconds." The count starts at the first failed attempt and lasts 60 seconds, and a successful login clears it.

The throttle key is the lower-cased email address, `|`, and the client's IP address. Counts are kept the way Laravel's file cache store keeps them: one file per key in `storage/framework/cache/`, named after the SHA-1 of the key. Each file holds the number of failed attempts and the time the minute ends. Every read and update of a file holds an `flock` on it, so the workers of one server, and several servers that share the `storage` directory, all count the same attempts. The directory is created when it is first needed.

The IP address is the address of the TCP peer. Behind a reverse proxy, every client therefore shares the proxy's address and its throttle.

### Not Supported

- "Remember me". A login lasts as long as its session, which expires after 120 minutes without a request, and there is no `remember_token`.
- Email verification, password reset, password confirmation and profile management.
- API tokens. `web` is the only guard, and API routes have no session.
- Authorization: gates and policies.
- Authentication events such as `Registered`, `Login` and `Lockout`.
- Trusted proxies. `X-Forwarded-For` is not read.
- A unique index. `unique:users` reads the table, so two registrations with the same email address at the same moment can both succeed.
- Expiring throttle files. A file whose minute is over is ignored, and deleted only by a successful login for its key.
- `lowercase` and the throttle key lower-case ASCII letters only, and the throttle key is not transliterated.

---

## Queues

Some work does not need to happen while the user waits for a response, such as sending an email. A queued job is stored when it is dispatched and run later by a worker, a separate `queue:work` process.

The application includes one job. `App\Jobs\SendWelcomeEmail` is dispatched when a user registers or is created through the users form or the API, and writes the welcome email to `storage/logs/mail.log`. The request only stores the job, so its response does not wait for the email.

### Configuration

| Variable            | Default | Description                                                                                                                       |
| ------------------- | ------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `QUEUE_CONNECTION`  | `file`  | `file` stores jobs in `storage/framework/queue/`. `sync` runs each job immediately, in the request or command that dispatched it. Any other value is an error: `No connector for [redis].` |
| `QUEUE_RETRY_AFTER` | `90`    | Seconds after which a job reserved by a worker that has stopped is put back on its queue. Set it higher than your longest job takes. `0` turns it off. |

Both come from the environment or from `.env`. The `file` connection keeps each job in a file of its own, 2 KiB in size:

```
storage/framework/queue/
├── jobs/        # waiting and delayed jobs
├── reserved/    # jobs that a worker is running
└── failed/      # failed jobs, named by their UUID
```

The name of a waiting job's file begins with the time it becomes available and its place in the queue, so a worker chooses the next job from the directory listing without opening a file. Dispatching writes the job to a hidden temporary file and renames it into `jobs/`, so a worker never reads half a job. A worker reserves a job by renaming it into `reserved/`. A rename is atomic: when several workers try to reserve the same job, exactly one of them succeeds.

### Creating Jobs

```bash
./armtisan make:job ProcessPodcast
```

This writes `app/Jobs/ProcessPodcast.s`:

```asm
        .include "framework/include/laravel.inc"

        job     ProcessPodcast

// handle(x0 payload, x1 length, x2 attempts)
fn ProcessPodcast_handle
        ret_fn
```

The `job` macro registers the class `App\Jobs\ProcessPodcast` and its handler, `ProcessPodcast_handle`. Laravel serializes a job's properties into its payload; here the payload is whatever bytes you dispatch, up to 1 KiB. The handler receives them in `x0` and `x1`, and the attempt number, starting at 1, in `x2`. To pass a model, pass its id: `SendWelcomeEmail` receives the user's id as text, converts it with `dec_to_u64` and loads the user with `find_or_fail User`.

A job may set its own number of tries and its backoff in seconds. Like the `$tries` and `$backoff` properties of a Laravel job, they take precedence over the worker's `--tries` and `--backoff`:

```asm
        job     ProcessPodcast, tries=5, backoff=10
```

### Dispatching Jobs

Put the payload in `x0` and `x1`, then `dispatch` the job. This works the same in a controller and in a console command:

```asm
        bl      StoreUserRequest_create // x0 = the new user's id
        bl      u64_to_str              // x0, x1 = the id as text
        dispatch SendWelcomeEmail       // SendWelcomeEmail::dispatch($user->id)
```

| Laravel                                                   | Laravel for AArch64                       |
| --------------------------------------------------------- | ----------------------------------------- |
| `SendWelcomeEmail::dispatch($payload)`                    | `dispatch SendWelcomeEmail`               |
| `SendWelcomeEmail::dispatch($payload)->onQueue('emails')` | `dispatch SendWelcomeEmail, queue=emails` |
| `SendWelcomeEmail::dispatch($payload)->delay(60)`         | `dispatch SendWelcomeEmail, delay=60`     |

When the queue or the delay is only known at run time, call `queue_dispatch` directly. `x0` and `x1` hold the payload, `x2` the job (`SendWelcomeEmail_job`), `x3` and `x4` the queue name (`x3 = 0` for `default`) and `x5` the delay in seconds. It returns the job's UUID in `x0`, 36 bytes long, or `0` when the `sync` connection has already run the job. The `mail:welcome` command in `app/Console/Commands/WelcomeMailCommand.s` works this way:

```bash
./armtisan mail:welcome 1 --queue=emails --delay=60
```

It reads its options with `option_value`, which returns the value of `--queue=emails` in `x0` and `x1`, and `option_number`, which parses a whole number and returns a default when the option is absent.

Queue names are 1 to 32 letters, digits, dots, dashes, colons or underscores. Dispatching to any other name, or a payload larger than 1 KiB, is a `500`.

### Running the Queue Worker

```bash
./armtisan queue:work
```

```
   INFO  Processing jobs from the [default] queue.

  2026-12-03 22:14:23 App\Jobs\SendWelcomeEmail ...................... RUNNING
  2026-12-03 22:14:23 App\Jobs\SendWelcomeEmail .................. 0.02ms DONE
```

| Option                              | Default   | Description                                                                                                  |
| ----------------------------------- | --------- | ------------------------------------------------------------------------------------------------------------ |
| `--queue=high,default`              | `default` | The queues to work, in order of priority. A job waiting on `high` is always taken before one on `default`. Within a queue, jobs run in the order they were dispatched, and a job that is retried goes to the back. |
| `--once`                            |           | Run one job, then exit. If no job is waiting, wait up to `--sleep` seconds for one.                          |
| `--stop-when-empty`                 |           | Exit when no job is available. Delayed jobs that are not yet due do not count.                               |
| `--max-jobs=N`                      | `0`       | Exit after running `N` jobs. `0` means no limit.                                                             |
| `--tries=N`                         | `1`       | How many times a job is attempted before it fails. `0` means no limit.                                       |
| `--backoff=N`, `--backoff=1,5,10`   | `0`       | Seconds to wait before retrying a failed job. With a list, the first retry waits the first value, the second retry the second, and every retry after that the last. |
| `--sleep=N`                         | `3`       | How often, in seconds, an idle worker checks the queue without being woken.                                  |

An idle worker waits on `inotify` for changes to `jobs/`, so a job starts as soon as it is dispatched. The worker also wakes when a delayed job becomes due, and every `--sleep` seconds to put back jobs that a stopped worker left reserved. Where `inotify` is not available, the worker checks the queue every `--sleep` seconds.

A worker runs one job at a time. Start more workers to run more jobs at once; any number of them can share the same queues.

#### Stopping Workers

On `SIGTERM` or `SIGQUIT`, a worker lets the running job finish, then exits with status 0 without taking another job. This is how a process monitor or a deployment should stop a worker. `Ctrl+C` (`SIGINT`) stops it immediately.

If a worker is killed in the middle of a job, the job stays in `reserved/`. Once `QUEUE_RETRY_AFTER` seconds have passed since it was reserved, the next worker puts it back at the end of its queue. The interrupted attempt counts: if it was the job's last try, the job fails with `App\Jobs\SendWelcomeEmail has been attempted too many times.`

With the production image, run workers next to the server on the same storage volume. `docker stop` sends `SIGTERM`, so a worker finishes its job before its container stops, provided the job takes less than the stop timeout (10 seconds by default):

```bash
docker run -d -v laravel-asm-storage:/app/storage laravel-asm queue:work --tries=3 --backoff=10
```

### Failed Jobs

A job fails when its handler executes `udf`, as `find_or_fail` and `abort` do, or when it faults, for example on a bad load. The worker catches the failure the way the HTTP kernel catches a failing request: the signal handler restores the stack pointer that the worker saved before it called the job, and lands back in the worker, which carries on with the next job. The failed job is released back onto its queue after its backoff or, after its last try, moved to `failed/`:

```
  2026-12-03 22:14:23 App\Jobs\SendWelcomeEmail ...................... RUNNING
  2026-12-03 22:14:23 App\Jobs\SendWelcomeEmail .................. 0.03ms FAIL
    udf #500 at mail_send+0x104: Failed to write storage/logs/mail.log.
```

`FAIL` is yellow when the job will be tried again and red when it has failed for good. The line under it is the exception, which is stored with the failed job.

| Command                                     | Description                                                                      |
| ------------------------------------------- | -------------------------------------------------------------------------------- |
| `./armtisan queue:failed`                   | List the failed jobs, most recent first                                          |
| `./armtisan queue:retry {id} [{id} ...]`    | Push failed jobs back onto their queues, with their attempts reset               |
| `./armtisan queue:retry all`                | Retry every failed job                                                           |
| `./armtisan queue:retry --queue=emails`     | Retry the failed jobs from one queue                                             |
| `./armtisan queue:forget {id}`              | Delete a failed job                                                              |
| `./armtisan queue:flush [--hours=N]`        | Delete every failed job, or those that failed more than `N` hours ago            |
| `./armtisan queue:clear [--queue=name]`     | Delete the waiting and delayed jobs on a queue, `default` unless given. Reserved jobs are not affected. |

```bash
./armtisan queue:failed
```

```
  2026-12-03 22:14:29 0c7d670c-1984-4b48-bd3c-37e58c461447 . file@default App\Jobs\SendWelcomeEmail
```

As in Laravel's `failed_jobs` table, a failed job is identified by its UUID.

### The Sync Connection

With `QUEUE_CONNECTION=sync`, `dispatch` calls the job's handler immediately, with an attempt number of 1, and returns when it is done. Nothing is stored and no worker is needed. A failure in the job is not caught: it fails the request or command that dispatched it. This is useful in development and in tests.

### Mail

`SendWelcomeEmail` uses the log mailer, Laravel's `MAIL_MAILER=log`: the message is appended to `storage/logs/mail.log` as a log entry instead of being delivered.

```asm
        bl      mail_begin              // the log entry's date and level
        bl      mail_from               // From: MAIL_FROM_NAME <MAIL_FROM_ADDRESS>
        out     "To: "
        ...                             // the other headers, a blank line, the body
        bl      mail_send               // append it to storage/logs/mail.log
```

```
[2026-12-03 22:14:23] local.DEBUG: From: laravel-asm <hello@example.com>
To: Sophie Wilson <sophie@example.com>
Subject: Welcome to laravel-asm
MIME-Version: 1.0
Content-Type: text/plain; charset=utf-8

Hello Sophie Wilson,

Welcome to laravel-asm. Your account is ready.
```

`MAIL_FROM_ADDRESS` defaults to `hello@example.com` and `MAIL_FROM_NAME` to `APP_NAME`. Write header values with `out_header_value`, which replaces control characters with spaces, so that a value such as a user's name cannot add a header of its own. The message is built in the output buffer and appended with a single `write`, so the mail of concurrent workers is never interleaved. If the log cannot be written, `mail_send` aborts with a `500`.

### Testing Queues

On Graviton4, with the flat-file driver and one CPU, `POST /api/users`, which creates a user and queues `SendWelcomeEmail`, serves 28,001 requests per second at a median of 2.25 ms. Dispatching a job writes one file and does not wait for a worker. One `queue:work --stop-when-empty` worker on one CPU then runs all 20,000 jobs, each writing its mail to `storage/logs/mail.log`, in 0.93 seconds, starting its container included. A worker reads the queue directory once per batch of up to 4,096 jobs and claims them in order, so a long queue costs nothing extra per job.

`tests/Feature/QueueTest.sh` runs real workers against the running application. Among other things, it checks that four workers sharing 200 jobs run each job exactly once, that a worker sent `SIGTERM` in the middle of a job finishes the job before it exits, that a worker waiting on `inotify` starts a new job within a second of its dispatch, and that a job which faults on a real `SIGSEGV` fails without stopping its worker.

### Limitations

- `file` and `sync` are the only connections. There is no `database`, `redis`, `sqs` or `beanstalkd` connection.
- There is no `--timeout`. A job that never returns holds its worker, and once `QUEUE_RETRY_AFTER` has passed, another worker runs the job again.
- A job cannot call `release()` or `fail()` on itself. It fails by executing `udf`, and its tries and backoff decide what happens next.
- Job chains, batches, unique jobs, job middleware, rate limiting and queue events are not supported.
- `queue:listen`, `queue:restart`, `queue:monitor` and `queue:prune-failed` are not available, and `queue:work` does not take `--memory`, `--rest` or `--name`.
- `queue:clear` does not ask for confirmation in production.
- Payloads are limited to 1 KiB and are not serialized for you: pass ids, not records.

---

## Armtisan Console

`./armtisan` is a Bash script on your machine. It runs `build/armtisan`, the real binary, inside the `linux/arm64` dev container, and handles the few commands that need your machine itself (`build`, `serve`, `test`, `benchmark` and `make:*`).

| Command                                                    | Description                                                         |
| ---------------------------------------------------------- | ------------------------------------------------------------------- |
| `./armtisan`, `./armtisan list`                            | List the commands the binary knows                                  |
| `./armtisan build`                                         | Assemble and link `build/armtisan` (about 155 ms)                    |
| `./armtisan serve`                                         | Start the server on [localhost:8000](http://localhost:8000)         |
| `./armtisan migrate`, `migrate:fresh [--seed]`, `db:seed`  | Create, drop and seed the tables                                    |
| `./armtisan db:query "select ..." [binding ...]`           | Run one SQL statement against the SQLite database (see [Running SQL](#running-sql)) |
| `./armtisan route:list`                                    | List every route, sorted by URI                                     |
| `./armtisan make:controller Name`                          | Write `app/Http/Controllers/Name.s` from `stubs/`                   |
| `./armtisan make:middleware Name`                          | Write `app/Http/Middleware/Name.s`                                  |
| `./armtisan make:model Name`                               | Write `app/Models/Name.s`                                           |
| `./armtisan make:job Name`                                 | Write `app/Jobs/Name.s`                                             |
| `./armtisan queue:work [--queue=a,b] [--tries=N] [--once]` | Run queued jobs (see [Queues](#queues))                             |
| `./armtisan queue:failed`, `queue:retry`, `queue:forget`, `queue:flush`, `queue:clear` | Manage failed and waiting jobs                 |
| `./armtisan test [filter]`                                 | Run the feature suite against the real binary                       |
| `./armtisan lint`                                          | Pint for assembly (see below)                                       |
| `./armtisan about`                                         | Read your CPU's ID registers and decode them with Arm's own field names |
| `./armtisan explain 0xd4000001`                            | Decode an instruction word: `SVC (SVC_EX_exception)`                |
| `./armtisan inspire`                                       | “Waste no more time arguing about what a good register should be. Be x19.” |
| `./armtisan benchmark`                                     | Benchmark against Laravel Rust, Go and PHP (see [Performance](#performance)) |
| `./armtisan shell`                                         | A shell in the dev container                                        |

`armtisan lint` checks that no file touches `x18` (the platform register), that nothing uses the pointer authentication instructions that fault on CPUs without them, and that every instruction in the binary is exactly 32 bits wide. It also checks the binary's BTI property note, that every function starts with a landing pad (`paciasp`, `bti c` or `bti j`), and that every route and command leads to a `bti j`.

`about` and `explain` are generated from Arm's machine-readable specification, the BSD-3-licensed AARCHMRS JSON, by `tools/gen-isa.mjs`.

### Writing Commands

Commands register themselves with the `command` macro, and a handler starts with `controller`, as an action does: the console enters it with a `br` (see [Route Guards](#route-guards)). Return the exit code in `x0`:

```asm
        .include "framework/include/laravel.inc"

        command "hello", HelloCommand_handle, "Say hello"

controller HelloCommand_handle
        out     "Hello from AArch64\n"
        mov     x0, #0
        ret_fn
```

`argument` returns `argv[n]`, and `option` tells you whether a flag such as `--seed` was passed.

---

## Testing

```bash
./armtisan test                          # everything
./armtisan test csrf                     # only the tests whose name contains "csrf"
DB_CONNECTION=sqlite ./armtisan test     # everything, against SQLite
```

GitHub Actions runs the build, the linter and the suite on every push and pull request, once per database driver, on native AArch64 runners ([`.github/workflows/tests.yml`](.github/workflows/tests.yml)). Their CPUs (Neoverse N2 and V3) have pointer authentication, so every signed return in the suite is checked, but their VMs don't offer Branch Target Identification, so there `GET /bti` runs its handler. The suite also passes on Graviton4 (EC2 c8g.4xlarge), with both enforced: there `GET /bti` is the CPU's `403`.

The suite in `tests/Feature/` is plain Bash. The runner creates a scratch storage directory, runs `migrate:fresh --seed`, boots the real binary with four workers and sends real HTTP requests with `curl`. Nothing is mocked. A test is a function whose name starts with `test_`:

```bash
# tests/Feature/WebTest.sh
test_posting_without_a_token_is_419() {
    post /users -d 'name=Mallory&email=mallory@example.com'
    assert_status 419
    assert_see 'Page Expired'
}
```

| Helper                                              | Does                                                                     |
| --------------------------------------------------- | ------------------------------------------------------------------------ |
| `get`, `post`, `request METHOD`                     | Send a request, keeping cookies; sets `$STATUS`, `$HEADERS` and `$BODY` |
| `csrf_token`                                        | The `_token` from the last page                                          |
| `artisan ...`                                       | Run the binary's console against the test's storage                     |
| `assert_status`, `assert_header`                    |                                                                          |
| `assert_see`, `assert_dont_see`, `assert_body_is`   |                                                                          |
| `assert_equals`, `assert_contains`, `fail`          |                                                                          |

The suite covers the HTTP layer (keep-alive, pipelining, `HEAD`, malformed requests, responses streamed past the output buffer to fast, slow and HTTP/1.0 clients), the JSON API, Blade and the web screens, sessions and CSRF, and the console commands. `SecurityTest.sh` holds a regression for every finding of an adversarial review: request smuggling, header injection, slowloris, records forged inside other records, a shutdown that signalled the wrong process group. Each of those tests fails on the code it was written against.

Setting `STREAM_TEST_ABORT=1` makes a request abort with a `500` right after its first chunk has gone out. The suite uses it to check that such a response ends without the final chunk and that the worker goes on serving.

---

## Performance

Every framework gets the same box: one CPU and 1 GB of memory in its own container, the same two endpoints, and the same ten seeded users. The load generator ([oha](https://github.com/hatoo/oha) 1.17.0) holds 64 keep-alive connections on its own CPUs, warms up for five seconds, then runs three 15-second rounds; the table shows the medians. Laravel Rust and Laravel Go are the official `laravel new --rust` and `--go` apps on SQLite, built with Laravel's own benchmark profile. Laravel PHP runs on Octane with FrankenPHP, four workers and `php artisan optimize`.

<!-- BENCHMARK-RESULTS -->
| Framework                           | Endpoint        | Database  | Requests / sec | p50      | p99       | Peak memory |
| ----------------------------------- | --------------- | --------- | -------------: | -------: | --------: | ----------: |
| **Laravel for AArch64**             | `/up`           |           | **160,750**    | 0.38 ms  | 0.77 ms   | **2.0 MiB** |
| Laravel Rust                        | `/up`           |           | 68,755         | 0.94 ms  | 1.06 ms   | 18.2 MiB    |
| Laravel Go                          | `/up`           |           | 35,926         | 1.76 ms  | 4.26 ms   | 9.6 MiB     |
| Laravel (PHP, Octane + FrankenPHP)  | `/up`           |           | 1,102          | 58.17 ms | 84.21 ms  | 117.2 MiB   |
| **Laravel for AArch64**             | `/api/users/1`  | flat file | **121,031**    | 0.52 ms  | 1.03 ms   | **1.8 MiB** |
| **Laravel for AArch64**             | `/api/users/1`  | SQLite    | **85,866**     | 0.72 ms  | 1.44 ms   | **1.9 MiB** |
| Laravel Rust                        | `/api/users/1`  | SQLite    | 17,689         | 3.62 ms  | 3.79 ms   | 31.6 MiB    |
| Laravel Go                          | `/api/users/1`  | SQLite    | 8,289          | 7.22 ms  | 9.64 ms   | 13.5 MiB    |
| Laravel (PHP, Octane + FrankenPHP)  | `/api/users/1`  | SQLite    | 838            | 75.69 ms | 101.73 ms | 123.3 MiB   |

<sub>Run [`20261204T120311Z`](benchmarks/results/20261204T120311Z/), commit `2d1b00a`, on an EC2 c8g.4xlarge (Graviton4, Neoverse-V2). Every row from the same run; no request failed.</sub>
<!-- /BENCHMARK-RESULTS -->

On `/api/users/1`, the route that reads a database, every framework runs a `select * from "users" where … = ? limit 1` against a SQLite database file. Laravel Rust, Go and PHP send it through the SQLite library. Laravel for AArch64 parses it with its own SQL engine, once per worker, and the planner turns it into a b-tree lookup by rowid. On SQLite, Laravel for AArch64 serves 4.9 times as many requests as Laravel Rust, at a fifth of the median latency, in 1.9 MiB of memory against 31.6 MiB. With its default flat-file driver, where `find()` is a single `pread`, it serves 6.8 times as many.

On `/up` it serves 2.3 times as many as Laravel Rust. `/up` does almost no work in any of these frameworks, so it mostly measures what each pays per request on the way through the kernel. Each worker is an `epoll` loop that, under load, reads, routes and writes without ever sleeping, so a request costs a `read`, a `writev` and a share of one `epoll_pwait`, and no context switch. The server was prefork until this version: one process per connection, woken for every request. On the same instance that version lost `/up` to Laravel Rust, 45,378 requests per second against 65,529 ([run `20261203T210710Z`](benchmarks/results/20261203T210710Z/)); the event loop is 3.5 times as fast.

Caveats:

- On SQLite, every framework runs `find()` as a SQL statement. Ours parses it once per worker into its statement cache and executes it against the file format with its own engine; the others send it through their ORM and the SQLite library.
- `/up` does different work in every framework.
- Each server gets one pinned vCPU of a 16-vCPU instance, and the load generator runs on four others over the Docker bridge. Laravel's published benchmark used a 1-vCPU instance and a 20-minute k6 ramp capped at 2,000 requests per second across the network, so its numbers are not comparable with these.

The harness, its images and every raw number live in [`benchmarks/`](benchmarks/). Each run writes [`benchmarks/RESULTS.md`](benchmarks/RESULTS.md); nothing in it is typed in by hand.

---

## Deployment

The repository includes a production `Dockerfile`. It builds and strips the binary, runs `migrate:fresh --seed` at build time and copies the result into an image that is `FROM scratch`. The whole image is 757 KB:

```bash
docker build --platform linux/arm64 -t laravel-asm .
docker run --rm -p 8000:8000 laravel-asm
```

The data in that image lives only as long as the container does. To keep it, mount a volume at `/app/storage` and seed it once:

```bash
docker run --rm -v laravel-asm-storage:/app/storage laravel-asm migrate:fresh --seed
docker run -d -p 8000:8000 -v laravel-asm-storage:/app/storage laravel-asm
```

The binary is static and depends on nothing but a Linux kernel, so you may also copy `build/armtisan` to any arm64 Linux machine and run `./armtisan serve` next to a `.env` and a `storage/` directory. Graviton is a natural fit.

---

## How It Works

#### The Request Lifecycle

1. **The supervisor** binds a non-blocking socket (IPv6 dual-stack, falling back to IPv4) and `clone`s `WORKERS` processes, one per CPU unless told otherwise. Workers die with their parent (`PR_SET_PDEATHSIG`), the supervisor respawns any that crash, and on `SIGTERM` it signals the workers it forked, by pid, and no one else.
2. **A worker** is an `epoll` event loop. New connections wake one worker at a time (`EPOLLEXCLUSIVE`); each connection gets a 64 KiB buffer, indexed by its file descriptor, that holds partial reads and pipelined requests. Under load the loop never sleeps, so a request costs no context switch. A response the socket cannot take yet is parked in an `mmap`'d buffer and finished on `EPOLLOUT`, while the worker goes on serving everyone else. A streamed response keeps adding to that buffer, which grows with `mremap` up to 64 MiB; a client that falls further behind is disconnected. Once a second, a sweep closes keep-alive connections idle for five seconds and readers that stopped reading, and sends a `408` to any request that has taken longer than `REQUEST_TIMEOUT` to arrive. Time comes from the generic timer (`cntvct_el0`), with no syscall.
3. **The kernel** parses the request in place, resets the per-request arena, applies method spoofing and asks the router for a route.
4. **The pipeline** runs the global middleware, the group's middleware, the route's middleware and the controller, each one calling the next with `bl`.
5. **The response** is written with a single `writev`: status line, headers and body. A body that outgrows the output buffer goes out in chunks while the controller is still writing it.
6. If anything along the way executes `udf`, `brk` or a bad load, **the signal handler** renders the error, restores the stack pointer saved in step 3 and lands back in the kernel: the signal handler is the framework's `try`/`catch`.

#### The Service Container

`framework/include/laravel.inc` is 579 lines of assembler macros. `route`, `middleware_group`, `command`, `model` and `migration` each append a record to a named linker section, and the framework finds them through the `__start_` and `__stop_` symbols the linker provides. The linker does what a service provider would.

#### State

A worker runs one request at a time, so `request` and `response` are each a fixed address, and every allocation comes from a 4 MiB arena that is reset between requests. Allocate more than that and you get a `507 Insufficient Storage`, or, once a response has started streaming, a connection closed before the final chunk. The arena, not the output buffer, sets how large a response can get.

### Directory Structure

```
my-app/
├── .github/workflows/tests.yml    # CI: build, lint and the suite on AArch64, per driver
├── app/
│   ├── Console/Commands/          # your armtisan commands
│   ├── Http/
│   │   ├── Controllers/           # *.s
│   │   ├── Middleware/
│   │   ├── Requests/              # form requests
│   │   └── Kernel.s               # global middleware and middleware groups
│   ├── Jobs/                      # queued jobs
│   └── Models/                    # the schema is the struct
├── benchmarks/                    # ./armtisan benchmark
├── database/
│   ├── migrations/
│   └── seeders/
├── docker/dev.Dockerfile          # the toolchain image: binutils, make, curl, bash, sqlite3, htpasswd
├── framework/                     # what vendor/laravel would be, in AArch64
│   ├── include/laravel.inc        # the service container, as macros
│   └── src/                       # Console, Database, Foundation, Http, Routing, Session, Support, View
│       └── Database/SQLite/       # the SQLite driver: pager, b-trees, SQL parser, planner, executor
├── resources/views/               # *.blade.html, embedded with .incbin
├── routes/
│   ├── web.s
│   └── api.s
├── storage/                       # database/, framework/sessions/, logs/
├── stubs/                         # make:* templates
├── tests/Feature/                 # ./armtisan test
├── tools/                         # lint, the view and symbol table generators, gen-isa.mjs
├── Dockerfile                     # production, FROM scratch
├── Makefile
└── armtisan
```

---

## Roadmap

Laravel for AArch64 is in **early development**.

| Feature                                    | Status                 |
| ------------------------------------------ | ---------------------- |
| Routing, `{parameters}`, middleware groups | ✅ Shipped             |
| Eloquent (fixed-width record driver)       | ✅ Shipped             |
| Migrations and seeders                     | ✅ Shipped             |
| Blade, layouts, `@foreach`, `@csrf`        | ✅ Shipped             |
| Sessions, CSRF, validation                 | ✅ Shipped             |
| `udf #404`, `brk #0xdd`                    | ✅ Shipped             |
| `armtisan lint`                            | ✅ Shipped             |
| `epoll` event loop                         | ✅ Shipped             |
| SQLite driver                              | ✅ Shipped             |
| SQL for the SQLite driver                  | ✅ Shipped             |
| Transactions, foreign keys, `ALTER TABLE`, upserts, the `DB` facade | ✅ Shipped |
| Authentication                             | ✅ Shipped             |
| Queues                                     | ✅ Shipped             |
| Branch Target Identification route guards  | ✅ Shipped             |
| Laravel Cloud deployment                   | 💭 Under consideration |
| x86-64 support                             | 🚫 Not planned         |

## Philosophy

Taylor Otwell wrote that programming languages are an implementation detail, "even if it leads to languages beyond these — we'll be there too."

Laravel for AArch64 takes that at its word: the conventions stay, and the language underneath them is the machine's own.

## Contributing

Thank you for considering contributing to Laravel for AArch64! Pull requests are welcome. Please:

- Keep every instruction exactly 32 bits wide. `./armtisan lint` checks this for you.
- Never touch `x18`. It belongs to the platform.
- Save the callee-saved registers you use (x19 through x28) with `save` and `restore`.
- Run `./armtisan test` before you open a pull request. It takes about three seconds.

## Code of Conduct

Be kind and respectful to everyone.

## Security Vulnerabilities

If you discover a security vulnerability in Laravel for AArch64, please report it privately through [GitHub Security Advisories](../../security/advisories/new) rather than opening a public issue. Every function signs its return address with `paciasp`, and every route and command leads to a `bti j`. Both are enforced only on CPUs with the features, so please say which CPU you tested on.

## License

Laravel for AArch64 is open-sourced software licensed under the [MIT license](LICENSE). The instruction and register tables in `framework/src/Console/data/` are generated from Arm's AARCHMRS specification and carry its BSD-3-Clause notice.

---

<div align="center">

**Laravel for AArch64.** Assembly for Artisans.

<sub>Laravel for AArch64 is an unofficial satirical project and is not affiliated with Laravel or Laravel Holdings Inc.</sub>

</div>
