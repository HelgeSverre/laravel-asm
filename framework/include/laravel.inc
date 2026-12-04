// framework/include/laravel.inc
//
// vendor/autoload.php. The service container, the facades and the helpers: all of them macros.
// Every file in the application includes this once. Nothing here emits code unless used.

        .ifndef LARAVEL_INC
        .set    LARAVEL_INC, 1
        .arch   armv8.5-a               // PAC and BTI hints. On CPUs without them they are NOPs.
        .include "framework/include/bti.inc"

// ---------------------------------------------------------------------------------------------
// Syscalls (Linux arm64, asm-generic numbering: svc #0, number in x8, -errno in x0)
// ---------------------------------------------------------------------------------------------
        .set SYS_epoll_create1, 20
        .set SYS_epoll_ctl, 21
        .set SYS_epoll_pwait, 22
        .set SYS_fcntl, 25
        .set SYS_flock, 32
        .set SYS_mkdirat, 34
        .set SYS_unlinkat, 35
        .set SYS_ftruncate, 46
        .set SYS_faccessat, 48
        .set SYS_openat, 56
        .set SYS_close, 57
        .set SYS_getdents64, 61
        .set SYS_read, 63
        .set SYS_write, 64
        .set SYS_writev, 66
        .set SYS_pread64, 67
        .set SYS_pwrite64, 68
        .set SYS_newfstatat, 79
        .set SYS_fstat, 80
        .set SYS_fsync, 82
        .set SYS_exit, 93
        .set SYS_exit_group, 94
        .set SYS_nanosleep, 101
        .set SYS_clock_gettime, 113
        .set SYS_sched_getaffinity, 123
        .set SYS_kill, 129
        .set SYS_rt_sigaction, 134
        .set SYS_uname, 160
        .set SYS_prctl, 167
        .set SYS_getpid, 172
        .set SYS_socket, 198
        .set SYS_bind, 200
        .set SYS_listen, 201
        .set SYS_getpeername, 205
        .set SYS_setsockopt, 208
        .set SYS_munmap, 215
        .set SYS_mremap, 216
        .set SYS_clone, 220
        .set SYS_mmap, 222
        .set SYS_accept4, 242
        .set SYS_wait4, 260
        .set SYS_getrandom, 278

        .set AT_FDCWD, -100
        .set O_RDONLY, 0
        .set O_WRONLY, 1
        .set O_RDWR, 2
        .set O_CREAT, 0100
        .set O_TRUNC, 01000
        .set O_APPEND, 02000
        .set O_DIRECTORY, 040000         // arm64's value, not x86's
        .set O_CLOEXEC, 02000000
        .set LOCK_SH, 1
        .set LOCK_EX, 2
        .set LOCK_UN, 8
        .set ENOENT, 2
        .set EINTR, 4
        .set EAGAIN, 11

        .set EPOLL_CTL_ADD, 1
        .set EPOLL_CTL_DEL, 2
        .set EPOLL_CTL_MOD, 3
        .set EPOLLIN, 0x1
        .set EPOLLOUT, 0x4
        .set EPOLLERR, 0x8
        .set EPOLLHUP, 0x10
        .set EPOLLEXCLUSIVE, 0x10000000
        .set PROT_READ, 1
        .set PROT_WRITE, 2
        .set MAP_PRIVATE, 2
        .set MAP_ANONYMOUS, 0x20
        .set MREMAP_MAYMOVE, 1

        .set AF_INET, 2
        .set AF_INET6, 10
        .set SOCK_STREAM, 1
        .set SOCK_NONBLOCK, 04000
        .set SOCK_CLOEXEC, 02000000
        .set SOL_SOCKET, 1
        .set SO_REUSEADDR, 2
        .set SO_RCVTIMEO, 20
        .set SO_SNDTIMEO, 21
        .set IPPROTO_TCP, 6
        .set TCP_NODELAY, 1
        .set IPPROTO_IPV6, 41
        .set IPV6_V6ONLY, 26

        .set SIGINT, 2
        .set SIGILL, 4
        .set SIGTRAP, 5
        .set SIGBUS, 7
        .set SIGFPE, 8
        .set SIGKILL, 9
        .set SIGSEGV, 11
        .set SIGPIPE, 13
        .set SIGTERM, 15
        .set SIGCHLD, 17
        .set SA_SIGINFO, 4
        .set SA_NODEFER, 0x40000000
        .set SIG_DFL, 0
        .set SIG_IGN, 1
        .set PR_SET_PDEATHSIG, 1

// ---------------------------------------------------------------------------------------------
// Struct layouts. Laravel has classes; we have offsets.
// ---------------------------------------------------------------------------------------------

// The request (one per worker; a worker serves one request at a time)
        .set REQ_method, 0
        .set REQ_method_len, 8
        .set REQ_path, 16
        .set REQ_path_len, 24
        .set REQ_query, 32
        .set REQ_query_len, 40
        .set REQ_version, 48            // 0 = HTTP/1.0, 1 = HTTP/1.1
        .set REQ_keepalive, 56
        .set REQ_body, 64
        .set REQ_body_len, 72
        .set REQ_nheaders, 80
        .set REQ_nparams, 88
        .set REQ_route, 96
        .set REQ_start_ns, 104
        .set REQ_fd, 112
        .set REQ_head, 120              // 1 for HEAD requests
        .set REQ_headers, 128           // 32 x {name, name_len, value, value_len}
        .set REQ_MAX_HEADERS, 32
        .set REQ_params, 1152           // 8 x {name, name_len, value, value_len}
        .set REQ_MAX_PARAMS, 8
        .set REQ_SIZE, 1408

// The response
        .set RES_status, 0
        .set RES_ctype, 8
        .set RES_ctype_len, 16
        .set RES_hdr_len, 24

// A route: 96 bytes in section `routes`
        .set RT_method, 0
        .set RT_method_len, 8
        .set RT_path, 16
        .set RT_path_len, 24
        .set RT_handler, 32
        .set RT_mw, 40
        .set RT_group, 48
        .set RT_name, 56
        .set RT_name_len, 64
        .set RT_hname, 72
        .set RT_hname_len, 80
        .set RT_SIZE, 96

// A middleware group
        .set GR_prefix, 0
        .set GR_prefix_len, 8
        .set GR_mw, 16
        .set GR_name, 24
        .set GR_name_len, 32

// A console command: 40 bytes in section `commands`
        .set CMD_name, 0
        .set CMD_name_len, 8
        .set CMD_handler, 16
        .set CMD_desc, 24
        .set CMD_desc_len, 32
        .set CMD_SIZE, 40

// A model descriptor: 64 bytes in section `models`
        .set MD_name, 0
        .set MD_name_len, 8
        .set MD_table, 16
        .set MD_table_len, 24
        .set MD_path, 32                // NUL-terminated, for openat
        .set MD_size, 40                // record size in bytes
        .set MD_nfields, 48
        .set MD_fields, 56
        .set MD_hidden, 64              // $hidden: bit n set = field n stays out of JSON
        .set MD_SIZE, 72

// A model field: 40 bytes
        .set FD_name, 0
        .set FD_name_len, 8
        .set FD_offset, 16
        .set FD_size, 24
        .set FD_type, 32
        .set FD_SIZE, 40
        .set FT_INT, 1
        .set FT_STRING, 2
        .set FT_TIMESTAMP, 3

// Every record starts with this header
        .set REC_flags, 0               // 1 = exists. Deleting clears it. All deletes are soft.
        .set REC_id, 8
        .set REC_created_at, 16
        .set REC_updated_at, 24
        .set REC_HEADER, 32

// A view registered in section `views`: 32 bytes
        .set VW_name, 0
        .set VW_name_len, 8
        .set VW_src, 16
        .set VW_src_len, 24
        .set VW_SIZE, 32

// View data types (view_share x2)
        .set VT_STRING, 1               // x3 = ptr, x4 = len
        .set VT_INT, 2                  // x3 = value
        .set VT_RECORD, 3               // x3 = record, x4 = model descriptor
        .set VT_COLLECTION, 4           // x3 = first record, x4 = count, x5 = model descriptor

// ---------------------------------------------------------------------------------------------
// The helpers
// ---------------------------------------------------------------------------------------------

        .macro  syscall nr
        mov     x8, #\nr
        svc     #0
        .endm

// la x0, symbol: load the address of a symbol (±4 GiB, no literal pool)
        .macro  la reg, sym
        adrp    \reg, \sym
        add     \reg, \reg, :lo12:\sym
        .endm

// fn name: a public function. paciasp signs the return address; on CPUs with pointer
// authentication, a corrupted return address faults instead of returning. The frame record
// (x29, x30) chains every call: middleware is an onion because the stack is one.
        .macro  fn name
        .text
        .balign 4
        .global \name
        .type   \name, %function
\name:
        paciasp
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        .endm

// ret_fn: return $response;
        .macro  ret_fn
        ldp     x29, x30, [sp], #16
        autiasp
        ret
        .endm

// leaf name: a function that calls nothing and keeps x30 in place
        .macro  leaf name
        .text
        .balign 4
        .global \name
        .type   \name, %function
\name:
        bti     c
        .endm

        .macro  save r1, r2
        stp     \r1, \r2, [sp, #-16]!
        .endm

        .macro  restore r1, r2
        ldp     \r1, \r2, [sp], #16
        .endm

// lit x0, x1, "text": a string literal as (pointer, length)
        .macro  lit ptr, len, text
        .pushsection .rodata.lit, "a"
.Llit\@:
        .ascii  "\text"
.Llite\@:
        .popsection
        adrp    \ptr, .Llit\@
        add     \ptr, \ptr, :lo12:.Llit\@
        mov     \len, #(.Llite\@ - .Llit\@)
        .endm

// out "text": echo into the response body (or stdout, for console commands)
        .macro  out text
        lit     x0, x1, "\text"
        bl      out_bytes
        .endm

// abort 404: an undefined instruction whose immediate is the status code.
// The SIGILL handler reads the immediate back out of the faulting instruction.
        .macro  abort code
        udf     #\code
        .endm

// dd: dump and die. A breakpoint; the SIGTRAP handler dumps the register file.
        .macro  dd
        brk     #0xdd
        .endm

// next: return $next($request);
        .macro  next
        bl      pipeline_next
        .endm

// ---------------------------------------------------------------------------------------------
// Routing
// ---------------------------------------------------------------------------------------------

// group web: routes declared after this belong to middleware group `web`
        .macro  __route_group
        .quad   group_none
        .endm
        .macro  group name
        .purgem __route_group
        .macro  __route_group
        .quad   group_\name
        .endm
        .endm

// route GET, "/users/{user}", UserController_show, users.show, middleware...
        .macro  route method, path, handler, name, middleware:vararg
        .pushsection .rodata.routes, "a"
.Lrm\@: .ascii  "\method"
.Lrme\@:
.Lrp\@: .ascii  "\path"
.Lrpe\@:
.Lrn\@: .ascii  "\name"
.Lrne\@:
.Lrh\@: .ascii  "\handler"
.Lrhe\@:
        .balign 8
.Lrw\@:
        .irp    mw, \middleware
        .ifnb   \mw
        .quad   \mw
        .endif
        .endr
        .quad   0
        .popsection
        .pushsection routes, "a"
        .balign 8
        .quad   .Lrm\@, .Lrme\@ - .Lrm\@
        .quad   .Lrp\@, .Lrpe\@ - .Lrp\@
        .quad   \handler, .Lrw\@
        __route_group
        .quad   .Lrn\@, .Lrne\@ - .Lrn\@
        .quad   .Lrh\@, .Lrhe\@ - .Lrh\@
        .quad   0
        .popsection
        .endm

        .macro  get path, handler, name, middleware:vararg
        route   GET, "\path", \handler, \name, \middleware
        .endm
        .macro  post path, handler, name, middleware:vararg
        route   POST, "\path", \handler, \name, \middleware
        .endm
        .macro  put path, handler, name, middleware:vararg
        route   PUT, "\path", \handler, \name, \middleware
        .endm
        .macro  patch path, handler, name, middleware:vararg
        route   PATCH, "\path", \handler, \name, \middleware
        .endm
        .macro  delete path, handler, name, middleware:vararg
        route   DELETE, "\path", \handler, \name, \middleware
        .endm

// middleware_group web, "", StartSession, VerifyCsrfToken
        .macro  middleware_group name, prefix, middleware:vararg
        .pushsection .rodata.groups, "a"
.Lgp\@: .ascii  "\prefix"
.Lgpe\@:
.Lgn\@: .ascii  "\name"
.Lgne\@:
        .balign 8
.Lgw\@:
        .irp    mw, \middleware
        .ifnb   \mw
        .quad   \mw
        .endif
        .endr
        .quad   0
        .balign 8
        .global group_\name
group_\name:
        .quad   .Lgp\@, .Lgpe\@ - .Lgp\@, .Lgw\@, .Lgn\@, .Lgne\@ - .Lgn\@
        .popsection
        .endm

// global_middleware PoweredBy, ...: runs on every request, before the group
        .macro  global_middleware middleware:vararg
        .pushsection .rodata.groups, "a"
        .balign 8
        .global kernel_middleware
kernel_middleware:
        .irp    mw, \middleware
        .ifnb   \mw
        .quad   \mw
        .endif
        .endr
        .quad   0
        .popsection
        .endm

        .macro  middleware name
        fn      \name
        .endm

// A controller's first instruction is `bti j`: the router reaches it with a br from a register
// other than x16 and x17, which only `bti j` and `bti jc` accept once BTI is enforced. Any other
// function starts with `paciasp` or `bti c`, which the CPU refuses after such a br: a route can
// only lead to a controller, and anywhere else is a Branch Target exception, rendered as 403.
        .macro  controller name
        .text
        .balign 4
        .global \name
        .type   \name, %function
\name:
        bti     j
        paciasp
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        .endm

// ---------------------------------------------------------------------------------------------
// Console
// ---------------------------------------------------------------------------------------------

// command "route:list", RouteListCommand_handle, "List all registered routes"
        .macro  command name, handler, description
        .pushsection .rodata.commands, "a"
.Lcn\@: .ascii  "\name"
.Lcne\@:
.Lcd\@: .ascii  "\description"
.Lcde\@:
        .popsection
        .pushsection commands, "a"
        .balign 8
        .quad   .Lcn\@, .Lcne\@ - .Lcn\@, \handler, .Lcd\@, .Lcde\@ - .Lcd\@
        .popsection
        .endm

// ---------------------------------------------------------------------------------------------
// Queues
//
//   job      SendWelcomeEmail                        // App\Jobs\SendWelcomeEmail
//   job      ProcessPodcast, tries=5, backoff=10     // public $tries = 5; public $backoff = 10;
//
//   dispatch SendWelcomeEmail                        // x0, x1 = the payload
//   dispatch SendWelcomeEmail, queue=emails, delay=60 // ->onQueue('emails')->delay(60)
//
// The handler is <Name>_handle(x0 payload, x1 length, x2 attempts). Return to finish the job;
// abort (or fault) to fail it.
// ---------------------------------------------------------------------------------------------

// A job class: 40 bytes in section `jobs`
        .set JB_name, 0
        .set JB_name_len, 8
        .set JB_handler, 16
        .set JB_tries, 24               // -1: the worker's --tries
        .set JB_backoff, 32             // -1: the worker's --backoff
        .set JB_SIZE, 40
        .set JOB_PAYLOAD_MAX, 1024

// A queued job on disk: one 2,048-byte file per job in storage/framework/queue/
        .set JR_magic, 0
        .set JR_attempts, 8
        .set JR_available_at, 16        // nanoseconds since the epoch
        .set JR_created_at, 24          // seconds since the epoch
        .set JR_failed_at, 32           // seconds since the epoch
        .set JR_failed_ns, 40
        .set JR_seq, 48                 // dispatch order: nanoseconds since the epoch
        .set JR_payload_len, 56
        .set JR_name_len, 64
        .set JR_queue_len, 72
        .set JR_exception_len, 80
        .set JR_uuid, 88                // 36 characters
        .set JR_name, 128
        .set JR_NAME_MAX, 128
        .set JR_queue, 256
        .set JR_QUEUE_MAX, 32
        .set JR_exception, 320
        .set JR_EXCEPTION_MAX, 704
        .set JR_payload, 1024
        .set JR_SIZE, 2048

        .macro  job name, tries=-1, backoff=-1
        .pushsection .rodata.jobs, "a"
.Ljn\@: .ascii  "App"
        .byte   0x5c
        .ascii  "Jobs"
        .byte   0x5c
        .ascii  "\name"
.Ljne\@:
        .popsection
        .pushsection jobs, "a"
        .balign 8
        .global \name\()_job
\name\()_job:
        .quad   .Ljn\@, .Ljne\@ - .Ljn\@, \name\()_handle, \tries, \backoff
        .popsection
        .endm

// dispatch Name[, queue=name][, delay=seconds]: x0, x1 = the payload. x0 = the job's UUID
// (36 characters) on return, or 0 when QUEUE_CONNECTION=sync ran it on the spot. For a queue
// or a delay known only at run time, call queue_dispatch: x2 job, x3/x4 queue, x5 delay.
        .macro  dispatch name, queue=, delay=0
        la      x2, \name\()_job
        .ifb    \queue
        mov     x3, #0
        mov     x4, #0
        .else
        lit     x3, x4, "\queue"
        .endif
        ldr     x5, =\delay
        bl      queue_dispatch
        .endm

// ---------------------------------------------------------------------------------------------
// Responses and requests
// ---------------------------------------------------------------------------------------------

        .macro  status code
        mov     x0, #\code
        bl      response_status
        .endm

// header "X-Powered-By", "AArch64"
        .macro  header name, value
        lit     x0, x1, "\name"
        lit     x2, x3, "\value"
        bl      response_header
        .endm

// redirect "/users"
        .macro  redirect to
        lit     x0, x1, "\to"
        bl      response_redirect
        .endm

// redirect_route users.show, x2=param ptr, x3=param len (x2 = 0 for none)
        .macro  redirect_route name
        lit     x0, x1, "\name"
        bl      route_url
        bl      response_redirect
        .endm

// view "users.index": render resources/views/users/index.blade.html into the response
        .macro  view name
        lit     x0, x1, "\name"
        bl      view_render
        .endm

// with "user": share x2 = type, x3..x5 = value with the view
        .macro  with name
        lit     x0, x1, "\name"
        bl      view_share
        .endm

// input "email": x0, x1 = $request->input('email'), URL-decoded. x0 = 0 when missing.
        .macro  input name
        lit     x0, x1, "\name"
        bl      request_input
        .endm

// param "user": x0, x1 = the {user} route parameter, URL-decoded
        .macro  param name
        lit     x0, x1, "\name"
        bl      route_param
        .endm

// flash "status", x2 = ptr, x3 = len: session()->flash('status', ...)
        .macro  flash key
        lit     x0, x1, "\key"
        bl      session_flash
        .endm

// ---------------------------------------------------------------------------------------------
// Eloquent. The schema is the struct.
//
//   model User, users
//   field User, name, STRING, 64
//   field User, email, STRING, 128
//   field User, password, STRING, 60, hidden
//   endmodel User
//
// Defines User_SIZE and one offset per field (User_name, ...). Include the model file wherever
// you use it: the tables are emitted in a COMDAT group, so the linker keeps exactly one copy.
// A field marked `hidden` is left out of the model's JSON, like Laravel's $hidden.
// ---------------------------------------------------------------------------------------------

        .macro  __field_entry model, name, type, size, offset
        .pushsection .rodata.fieldnames, "a"
.Lfn\@: .ascii  "\name"
.Lfne\@:
        .popsection
        .pushsection .rodata.model_\model, "aG", %progbits, model_\model, comdat
        .quad   .Lfn\@, .Lfne\@ - .Lfn\@, \offset, \size, \type
        .popsection
        .endm

        .macro  model name, table
        .set    \name\()_SIZE, REC_HEADER
        .set    \name\()_NFIELDS, 0
        .set    \name\()_HIDDEN, 0
        .set    \name\()_id, REC_id
        .set    \name\()_created_at, REC_created_at
        .set    \name\()_updated_at, REC_updated_at
        .pushsection .rodata.model_\name, "aG", %progbits, model_\name, comdat
        .balign 8
        .global \name\()_fields
\name\()_fields:
        .popsection
        __field_entry \name, id, FT_INT, 8, REC_id
        .set    \name\()_NFIELDS, \name\()_NFIELDS + 1
        .pushsection .rodata.modelnames, "a"
\name\()_label:
        .ascii  "\name"
\name\()_label_end:
\name\()_table:
        .ascii  "\table"
\name\()_table_end:
\name\()_path:
        .asciz  "storage/database/\table\().db"
        .popsection
        .endm

        .macro  field model, name, type, size=8, flag
        .set    \model\()_\name, \model\()_SIZE
        .set    \model\()_\name\()_SIZE, \size
        .ifnb   \flag
        .ifc    \flag, hidden
        .set    \model\()_HIDDEN, \model\()_HIDDEN | (1 << \model\()_NFIELDS)
        .else
        .error  "field \model, \name: the only flag a field takes is hidden"
        .endif
        .endif
        __field_entry \model, \name, FT_\type, \size, \model\()_\name
        .set    \model\()_SIZE, \model\()_SIZE + ((\size + 7) & ~7)
        .set    \model\()_NFIELDS, \model\()_NFIELDS + 1
        .endm

        .macro  endmodel name
        __field_entry \name, created_at, FT_TIMESTAMP, 8, REC_created_at
        __field_entry \name, updated_at, FT_TIMESTAMP, 8, REC_updated_at
        .set    \name\()_NFIELDS, \name\()_NFIELDS + 2
        .pushsection models, "aG", %progbits, model_\name, comdat
        .balign 8
        .global \name\()_model
\name\()_model:
        .quad   \name\()_label, \name\()_label_end - \name\()_label
        .quad   \name\()_table, \name\()_table_end - \name\()_table
        .quad   \name\()_path, \name\()_SIZE, \name\()_NFIELDS, \name\()_fields
        .quad   \name\()_HIDDEN
        .popsection
        .endm

// authenticatable User: the model the session guard logs in (config/auth.php's users provider).
// It needs an email and a password field; the password holds a bcrypt hash.
        .set AP_model, 0
        .set AP_email, 8
        .set AP_email_size, 16
        .set AP_password, 24
        .set AP_password_size, 32
        .macro  authenticatable model
        .pushsection .rodata.auth_provider, "aG", %progbits, auth_provider, comdat
        .balign 8
        .global auth_provider
auth_provider:
        .quad   \model\()_model
        .quad   \model\()_email, \model\()_email_SIZE
        .quad   \model\()_password, \model\()_password_SIZE
        .popsection
        .endm

// migration 2026_12_03_000000_create_users_table, User
        .macro  migration name, model
        .pushsection .rodata.lit, "a"
.Lmn\@: .ascii  "\name"
.Lmne\@:
        .popsection
        .pushsection migrations, "a"
        .balign 8
        .quad   .Lmn\@, .Lmne\@ - .Lmn\@, \model\()_model
        .popsection
        .endm

// unique User, email: $table->string('email')->unique() in the model's migration. On SQLite the
// migration creates the index users_email_unique with the table.
        .macro  unique model, field
        .pushsection .rodata.lit, "a"
.Lun\@: .ascii  "\field"
.Lune\@:
        .popsection
        .pushsection unique_indexes, "a"
        .balign 8
        .quad   \model\()_model, .Lun\@, .Lune\@ - .Lun\@
        .popsection
        .endm

// new User: x19 = a zeroed record (or another register: new User, x20)
        .macro  new model, rec=x19
        la      x0, \model\()_model
        bl      model_new
        mov     \rec, x0
        .endm

// set User, name, "Ada Lovelace": $user->name = 'Ada Lovelace'
        .macro  set model, field, value, rec=x19
        lit     x3, x4, "\value"
        mov     x0, \rec
        mov     x1, #\model\()_\field
        mov     x2, #\model\()_\field\()_SIZE
        bl      record_set
        .endm

// assign User, name: $user->name = (x3, x4)
        .macro  assign model, field, rec=x19
        mov     x0, \rec
        mov     x1, #\model\()_\field
        mov     x2, #\model\()_\field\()_SIZE
        bl      record_set
        .endm

// create User: User::create($attributes), x0 = the new id
        .macro  create model, rec=x19
        la      x0, \model\()_model
        mov     x1, \rec
        bl      model_create
        .endm

// find_or_fail User: x0 = id in, x0 = record out (udf #404 when missing)
        .macro  find_or_fail model
        mov     x1, x0
        la      x0, \model\()_model
        bl      model_find_or_fail
        .endm

// ---------------------------------------------------------------------------------------------
// The DB facade (framework/src/Database/DB.s), with DB_CONNECTION=sqlite
//
//   bind    int                    x0 = the next binding           DB::select($sql, [..., $id])
//   bind    text                   x0, x1 = the next binding
//   bind    null
//   db      select, "select * from users where id = ?"
//                                  DB::select(): x0 = the rows (db_json writes them), x1 = count
//   db      selectOne, "..."       x0 = the rows, x1 = 0 or 1 (db_first_json writes it)
//   db      scalar, "..."          x0, x1, x2 = the value: type, integer or pointer, length
//   db      insert, "..."          x0 = rows changed; update and delete as well
//   db      statement, "..."       DB::statement()
//   db      beginTransaction       commit, rollBack and transactionLevel the same way
//   db      transaction, callback[, attempts]
//                                  DB::transaction(): x2 = the callback's x0 (its `use`), x0 =
//                                  what it returned
//
// A call takes every binding made since the previous one.
// ---------------------------------------------------------------------------------------------

        .macro  bind type
        bl      db_bind_\type
        .endm

        .macro  db method, sql, attempts=1
        .ifc    \method, transaction
        la      x0, \sql
        mov     x1, #\attempts
        bl      DB_transaction
        .else
        .ifb    \sql
        bl      DB_\method
        .else
        lit     x0, x1, "\sql"
        bl      DB_\method
        .endif
        .endif
        .endm

        .endif  // LARAVEL_INC
