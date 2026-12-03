// framework/src/Database/Commands.s
//
// migrate, migrate:fresh, db:seed. A migration creates the table's file; dropping a table
// truncates it. The output imitates artisan, dots and all.
//
// With DB_CONNECTION=sqlite a migration is CREATE TABLE in the database file, and dropping
// every table is db:wipe: the tables' pages go onto the freelist (SQLite/Connection.s).

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set MIG_name, 0
        .set MIG_name_len, 8
        .set MIG_model, 16
        .set MIG_SIZE, 24
        .set LINE_WIDTH, 78

        .text

        command "migrate", MigrateCommand_handle, "Run the database migrations"
        command "migrate:fresh", FreshCommand_handle, "Drop all tables and re-run all migrations"
        command "db:seed", SeedCommand_handle, "Seed the database with records"

// info(x0 text, x1 len): "   INFO  text"
fn info
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        out     "\n   \033[44;37m INFO \033[0m "
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "\n\n"
        restore x19, x20
        ret_fn

// task_line(x0 name, x1 len, x2 started_ns, x3 status, x4 slen): "  name ....... 0.42ms DONE"
fn task_line
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x23, x3
        mov     x24, x4
        bl      hrtime
        sub     x21, x0, x2             // elapsed ns
        out     "  "
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        mov     w0, #' '
        bl      out_char
        mov     x22, #LINE_WIDTH        // dots up to the timing
        sub     x22, x22, x20
        sub     x22, x22, #18
1:      cmp     x22, #1
        b.lt    2f
        mov     w0, #'.'
        bl      out_char
        sub     x22, x22, #1
        b       1b
2:      out     " \033[90m"
        mov     x9, #1000
        udiv    x0, x21, x9             // microseconds
        udiv    x19, x0, x9             // ms
        msub    x20, x19, x9, x0        // remaining us
        mov     x0, x19
        bl      out_u64
        mov     w0, #'.'
        bl      out_char
        mov     x9, #10
        udiv    x0, x20, x9
        mov     x1, #2
        cmp     x0, #99
        b.ls    3f
        mov     x0, #99
3:      bl      out_u64_pad
        out     "ms\033[0m \033[32;1m"
        mov     x0, x23
        mov     x1, x24
        bl      out_bytes
        out     "\033[0m\n"
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ensure_storage(): mkdir storage/database (an existing directory is fine)
fn ensure_storage
        mov     x0, #AT_FDCWD
        lit     x1, x2, "storage\0"
        mov     x2, #0755
        syscall SYS_mkdirat
        mov     x0, #AT_FDCWD
        lit     x1, x2, "storage/database\0"
        mov     x2, #0755
        syscall SYS_mkdirat
        mov     x0, #AT_FDCWD
        lit     x1, x2, "storage/framework\0"
        mov     x2, #0755
        syscall SYS_mkdirat
        mov     x0, #AT_FDCWD
        lit     x1, x2, "storage/framework/sessions\0"
        mov     x2, #0755
        syscall SYS_mkdirat
        ret_fn

// run_migrations() -> x0 = number of migrations that ran
fn run_migrations
        save    x19, x20
        save    x21, x22
        save    x23, x24
        bl      ensure_storage
        bl      db_sqlite
        cbz     x9, 0f
        bl      ensure_sqlite_database
0:      la      x19, __start_migrations
        la      x20, __stop_migrations
        mov     x23, #0
        mov     x24, #0                 // printed the header?
1:      cmp     x19, x20
        b.hs    8f
        ldr     x21, [x19, #MIG_model]
        bl      db_sqlite
        cbz     x9, 11f
        mov     x0, x21                 // already migrated if sqlite_schema has the table
        bl      sqlite_table_exists
        cbnz    x0, 7f
        b       2f
11:     mov     x0, #AT_FDCWD           // already migrated if the file exists
        ldr     x1, [x21, #MD_path]
        mov     x2, #O_RDONLY
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 2f
        syscall SYS_close
        b       7f
2:      cbnz    x24, 3f
        lit     x0, x1, "Running migrations."
        bl      info
        mov     x24, #1
3:      bl      hrtime
        mov     x22, x0
        bl      db_sqlite
        cbz     x9, 31f
        mov     x0, x21
        bl      sqlite_create_table
        b       32f
31:     mov     x0, #AT_FDCWD
        ldr     x1, [x21, #MD_path]
        mov     x2, #(O_RDWR | O_CREAT)
        mov     x3, #0644
        syscall SYS_openat
        tbnz    x0, #63, 9f
        syscall SYS_close
32:     ldr     x0, [x19, #MIG_name]
        ldr     x1, [x19, #MIG_name_len]
        mov     x2, x22
        lit     x3, x4, "DONE"
        bl      task_line
        add     x23, x23, #1
7:      add     x19, x19, #MIG_SIZE
        b       1b
8:      cbnz    x23, 10f
        lit     x0, x1, "Nothing to migrate."
        bl      info
        b       10f
9:      out     "\n   ERROR  Could not create the table file.\n"
10:     mov     x0, x23
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ensure_sqlite_database(): a missing database file is created, as artisan offers to
fn ensure_sqlite_database
        bl      sq_db_exists
        cbnz    x0, 9f
        out     "\n   \033[43;30m WARN \033[0m The SQLite database configured for this application does not exist: "
        la      x0, sq_path
        la      x9, sq_pathlen
        ldr     x1, [x9]
        bl      out_bytes
        out     ".\n"
        mov     x0, #(TX_WRITE | TX_CREATE)
        bl      sq_begin                // opens it with O_CREAT: an empty file is an empty database
        bl      sq_end
9:      ret_fn

controller MigrateCommand_handle
        bl      run_migrations
        mov     x0, #0
        ret_fn

// drop_all_tables(): truncate every table that a migration created
fn drop_all_tables
        save    x19, x20
        save    x21, x22
        bl      hrtime
        mov     x22, x0
        bl      db_sqlite
        cbz     x9, 0f
        bl      sqlite_drop_all
        b       2f
0:      la      x19, __start_migrations
        la      x20, __stop_migrations
1:      cmp     x19, x20
        b.hs    2f
        ldr     x21, [x19, #MIG_model]
        mov     x0, #AT_FDCWD           // unlinkat(path): the file is the table
        ldr     x1, [x21, #MD_path]
        mov     x2, #0
        mov     x8, #35                 // SYS_unlinkat
        svc     #0
        add     x19, x19, #MIG_SIZE
        b       1b
2:      out     "\n"
        lit     x0, x1, "Dropping all tables"
        mov     x2, x22
        lit     x3, x4, "DONE"
        bl      task_line
        restore x21, x22
        restore x19, x20
        ret_fn

controller FreshCommand_handle
        bl      drop_all_tables
        bl      run_migrations
        lit     x0, x1, "--seed"
        bl      option
        cbz     x0, 1f
        bl      run_seeder
1:      mov     x0, #0
        ret_fn

// run_seeder(): Database\Seeders\DatabaseSeeder::run()
fn run_seeder
        save    x19, x20
        lit     x0, x1, "Seeding database."
        bl      info
        bl      hrtime
        mov     x19, x0
        bl      DatabaseSeeder_run
        lit     x0, x1, "Database\\Seeders\\DatabaseSeeder"
        mov     x2, x19
        lit     x3, x4, "DONE"
        bl      task_line
        out     "\n"
        restore x19, x20
        ret_fn

controller SeedCommand_handle
        bl      run_seeder
        mov     x0, #0
        ret_fn
