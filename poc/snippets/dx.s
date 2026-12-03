// DX snippets for laravel-asm. Assembles with GNU as 2.42 and Apple clang 17 (--target=aarch64-linux-gnu).

// ---- 1. Routes with {params} and a middleware list (vararg) -------------------------------
// Entry: {pattern ptr, pattern len, handler, middleware list ptr}; the runtime matcher treats
// "{...}" as one path segment and stores the captured span in the request struct.
        .macro route method, path, handler, middleware:vararg
        .pushsection .rodata
.Lrp\@: .ascii  "\method \path"
.Lrpe\@:
        .balign 8
.Lmw\@:
        .irp    mw, \middleware
        .quad   \mw
        .endr
        .quad   0                       // end of middleware chain
        .popsection
        .pushsection routes, "a"
        .balign 8
        .quad   .Lrp\@, .Lrpe\@ - .Lrp\@, \handler, .Lmw\@
        .popsection
        .endm

        .macro  get path, handler, middleware:vararg
        route   GET, "\path", \handler, \middleware
        .endm
        .macro  post path, handler, middleware:vararg
        route   POST, "\path", \handler, \middleware
        .endm

// routes/web.s
        get     "/",              WelcomeController_index
        get     "/users/{id}",    UserController_show,  auth
        post    "/users",         UserController_store, auth, verify_csrf, throttle

// ---- 2. Eloquent-ish models: fixed-width records, field offsets computed by the assembler --
        .macro  model name
        .set    \name\()_SIZE, 0
        .endm
        .macro  field model, name, size
        .set    \model\()_\name, \model\()_SIZE
        .set    \model\()_SIZE, \model\()_SIZE + \size
        .endm

        model   User
        field   User, id,         8
        field   User, name,       64
        field   User, email,      96
        field   User, created_at, 8     // User_SIZE == 176, User_email == 72

// User::find(x0 = id) -> pread(fd, buf, User_SIZE, id * User_SIZE)
        .text
User_find:
        mov     x9, #User_SIZE
        mul     x3, x0, x9              // offset
        ldr     x0, =users_fd
        ldr     x0, [x0]
        ldr     x1, =user_buf
        mov     x2, #User_SIZE
        mov     x8, #67                 // pread64
        svc     #0
        ret

// ---- 3. Blade: a template compiled to an op list at assemble time -----------------------
// resources/views/users/show.blade.html is turned into these lines by a ~30-line awk script;
// render walks the ops: TEXT copies bytes, ECHO HTML-escapes a model field into the response.
        .equ    OP_END, 0
        .equ    OP_TEXT, 1
        .equ    OP_ECHO, 2
        .macro  view name
        .pushsection .rodata
        .balign 8
\name:
        .endm
        .macro  text s
        .pushsection .rodata.str, "aMS", %progbits, 1
.Lt\@:  .ascii  "\s"
.Lte\@:
        .popsection
        .quad   OP_TEXT, .Lt\@, .Lte\@ - .Lt\@
        .endm
        .macro  echo field, len
        .quad   OP_ECHO, \field, \len   // {{ $user->field }}, escaped
        .endm
        .macro  endview
        .quad   OP_END, 0, 0
        .popsection
        .endm

        view    users_show
        text    "<h1>"
        echo    User_name, 64
        text    "</h1>\n<a href=\"mailto:"
        echo    User_email, 96
        text    "\">Email</a>\n"
        endview

// stubs so the file links
WelcomeController_index:
UserController_show:
UserController_store:
auth:
verify_csrf:
throttle:
        ret
        .bss
users_fd:  .skip 8
user_buf:  .skip User_SIZE
