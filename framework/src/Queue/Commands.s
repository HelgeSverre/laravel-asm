// framework/src/Queue/Commands.s
//
// queue:failed, queue:retry, queue:forget, queue:flush and queue:clear. The failed_jobs table
// is storage/framework/queue/failed/: one file per job, named after the job's UUID.

        .include "framework/include/laravel.inc"

        .set SYS_renameat2, 276

        .set ROW_failed_ns, 0           // a row of queue:failed
        .set ROW_failed_at, 8
        .set ROW_name_len, 16
        .set ROW_queue_len, 24
        .set ROW_uuid, 32
        .set ROW_queue, 80
        .set ROW_name, 112
        .set ROW_SIZE, 256

        .bss
        .balign 16
cmd_rec:        .skip JR_SIZE
cmd_name:       .skip 128
job_name:       .skip 128
row_tmp:        .skip ROW_SIZE
retry_heading:  .skip 8                 // printed "Pushing failed queue jobs back..." yet?

        .text

        command "queue:failed", ListFailedCommand_handle, "List all of the failed queue jobs"
        command "queue:retry", RetryCommand_handle, "Retry a failed queue job"
        command "queue:forget", ForgetFailedCommand_handle, "Delete a failed queue job"
        command "queue:flush", FlushFailedCommand_handle, "Flush all of the failed queue jobs"
        command "queue:clear", ClearCommand_handle, "Delete all of the jobs from the specified queue"

// queue_storage() -> x0 = 0, or 1 after reporting that storage/framework/queue is unusable
fn queue_storage
        bl      queue_open_dirs
        tbnz    x0, #63, 1f
        mov     x0, #0
        ret_fn
1:      bl      error_begin
        out     "Unable to open storage/framework/queue."
        bl      error_end
        ret_fn

// failed_open(x0 uuid, NUL-terminated) -> x0 = an fd with the failed job read into cmd_rec,
// or negative
fn failed_open
        save    x19, x20
        mov     x1, x0
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        mov     x2, #O_RDWR
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, 9f
        mov     x19, x0
        la      x1, cmd_rec
        mov     x2, #JR_SIZE
        mov     x3, #0
        syscall SYS_pread64
        mov     x1, x0
        la      x0, cmd_rec
        bl      job_record_valid
        cbnz    x0, 1f
        mov     x0, x19
        syscall SYS_close
        mov     x0, #-1
        b       9f
1:      mov     x0, x19
9:      restore x19, x20
        ret_fn

// uuid_arg(x0 p, x1 len) -> x0 = cmd_name holding it NUL-terminated, or 0 if it is no UUID.
// The check keeps an argument from naming any file outside failed/.
fn uuid_arg
        save    x19, x20
        mov     x19, x0
        mov     x20, x1
        bl      is_uuid
        cbz     x0, 9f
        la      x0, cmd_name
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        strb    wzr, [x0, x20]
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// queue:failed
// ---------------------------------------------------------------------------------------------

controller ListFailedCommand_handle
        save    x19, x20
        save    x21, x22
        save    x23, x24
        bl      queue_storage
        cbnz    x0, 10f
        mov     x19, #0                 // the first row
        mov     x20, #0                 // rows
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        bl      dir_rewind
1:      bl      dir_next                // collect: one 256-byte row each, end to end in the arena
        cbz     x0, 3f
        mov     x21, x0
        bl      is_uuid
        cbz     x0, 1b
        mov     x0, x21
        bl      failed_open
        tbnz    x0, #63, 1b
        syscall SYS_close
        mov     x0, #ROW_SIZE
        bl      arena_alloc
        mov     x22, x0
        cbnz    x19, 2f
        mov     x19, x0
2:      la      x23, cmd_rec
        ldr     x9, [x23, #JR_failed_ns]
        ldr     x10, [x23, #JR_failed_at]
        stp     x9, x10, [x22, #ROW_failed_ns]
        ldr     x9, [x23, #JR_name_len]
        ldr     x10, [x23, #JR_queue_len]
        stp     x9, x10, [x22, #ROW_name_len]
        add     x0, x22, #ROW_uuid
        mov     x1, x21
        mov     x2, #36
        bl      memcpy
        add     x0, x22, #ROW_queue
        add     x1, x23, #JR_queue
        ldr     x2, [x23, #JR_queue_len]
        bl      memcpy
        add     x0, x22, #ROW_name
        add     x1, x23, #JR_name
        ldr     x2, [x23, #JR_name_len]
        bl      memcpy
        add     x20, x20, #1
        b       1b
3:      cbnz    x20, 4f
        lit     x0, x1, "No failed jobs found."
        bl      info
        b       9f
4:      mov     x21, #1                 // insertion sort, the most recent failure first
5:      cmp     x21, x20
        b.hs    7f
        mov     x22, x21
6:      cbz     x22, 61f
        mov     x9, #ROW_SIZE
        madd    x23, x22, x9, x19       // row j
        sub     x24, x23, #ROW_SIZE     // row j - 1
        ldr     x9, [x24, #ROW_failed_ns]
        ldr     x10, [x23, #ROW_failed_ns]
        cmp     x9, x10
        b.hs    61f
        la      x0, row_tmp
        mov     x1, x24
        mov     x2, #ROW_SIZE
        bl      memcpy
        mov     x0, x24
        mov     x1, x23
        mov     x2, #ROW_SIZE
        bl      memcpy
        mov     x0, x23
        la      x1, row_tmp
        mov     x2, #ROW_SIZE
        bl      memcpy
        sub     x22, x22, #1
        b       6b
61:     add     x21, x21, #1
        b       5b
7:      mov     w0, #'\n'
        bl      out_char
        mov     x21, #0
8:      cmp     x21, x20
        b.hs    81f
        mov     x9, #ROW_SIZE
        madd    x22, x21, x9, x19
        bl      detail_begin            // "  2026-12-03 21:15:02 <uuid> ..... file@default App\Jobs\..."
        out     "\033[90m"
        ldr     x0, [x22, #ROW_failed_at]
        bl      out_datetime
        out     "\033[0m "
        add     x0, x22, #ROW_uuid
        mov     x1, #36
        bl      out_bytes
        bl      detail_middle
        out     "\033[90mfile@"
        add     x0, x22, #ROW_queue
        ldr     x1, [x22, #ROW_queue_len]
        bl      out_bytes
        out     "\033[0m "
        add     x0, x22, #ROW_name
        ldr     x1, [x22, #ROW_name_len]
        bl      out_bytes
        bl      detail_end
        add     x21, x21, #1
        b       8b
81:     mov     w0, #'\n'
        bl      out_char
9:      mov     x0, #0
10:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// queue:retry {id* | all} [--queue=name]
// ---------------------------------------------------------------------------------------------

controller RetryCommand_handle
        save    x19, x20
        save    x21, x22
        bl      queue_storage
        cbnz    x0, 10f
        la      x9, retry_heading
        str     xzr, [x9]
        mov     x19, #2
1:      mov     x0, x19                 // the ids, or "all"
        bl      argument
        cbz     x0, 3f
        add     x19, x19, #1
        ldrb    w9, [x0]
        cmp     w9, #'-'
        b.eq    1b                      // an option
        mov     x20, x0
        mov     x21, x1
        lit     x2, x3, "all"
        bl      memeq
        cbz     x0, 2f
        mov     x0, #0
        mov     x1, #0
        bl      retry_all
        b       1b
2:      mov     x0, x20
        mov     x1, x21
        bl      retry_one
        b       1b
3:      lit     x0, x1, "--queue"
        bl      option_value
        cbz     x0, 4f
        bl      retry_all
4:      la      x9, retry_heading
        ldr     x9, [x9]
        cbz     x9, 5f
        mov     w0, #'\n'
        bl      out_char
        b       9f
5:      lit     x0, x1, "No retryable jobs found."
        bl      info
9:      mov     x0, #0
10:     restore x21, x22
        restore x19, x20
        ret_fn

// retry_heading_once(): the INFO line, before the first job
fn retry_heading_once
        la      x9, retry_heading
        ldr     x10, [x9]
        cbnz    x10, 1f
        mov     x10, #1
        str     x10, [x9]
        lit     x0, x1, "Pushing failed queue jobs back onto the queue."
        bl      info
1:      ret_fn

// retry_all(x0 queue, x1 len): every failed job, or every one from that queue (x0 != 0)
fn retry_all
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        bl      dir_rewind
1:      bl      dir_next
        cbz     x0, 9f
        mov     x21, x0
        mov     x22, x1
        bl      is_uuid
        cbz     x0, 1b
        cbz     x19, 2f
        mov     x0, x21                 // --queue: read it to see which queue it was on
        bl      failed_open
        tbnz    x0, #63, 1b
        syscall SYS_close
        la      x9, cmd_rec
        add     x0, x9, #JR_queue
        ldr     x1, [x9, #JR_queue_len]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 1b
2:      mov     x0, x21
        mov     x1, x22
        bl      retry_one
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// retry_one(x0 id, x1 len): attempts back to 0, and the job back into jobs/, at the end of the line
fn retry_one
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      retry_heading_once
        bl      hrtime
        mov     x21, x0
        mov     x0, x19
        mov     x1, x20
        bl      uuid_arg
        cbz     x0, 8f
        bl      failed_open
        tbnz    x0, #63, 8f
        mov     x22, x0
        bl      realtime
        la      x9, cmd_rec
        str     xzr, [x9, #JR_attempts]
        stp     xzr, xzr, [x9, #JR_failed_at]
        str     xzr, [x9, #JR_exception_len]
        str     x0, [x9, #JR_available_at]
        str     x0, [x9, #JR_seq]
        mov     x0, x22
        mov     x1, x9
        mov     x2, #JR_SIZE
        mov     x3, #0
        syscall SYS_pwrite64
        mov     x0, x22
        syscall SYS_close
        la      x0, cmd_rec
        la      x1, job_name
        bl      queue_file_name
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        la      x1, cmd_name
        la      x9, queue_jobs_fd
        ldr     x2, [x9]
        la      x3, job_name
        mov     x4, #0
        syscall SYS_renameat2
        tbnz    x0, #63, 8f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        lit     x3, x4, "DONE"
        bl      task_line
        b       9f
8:      bl      error_begin
        out     "Unable to find failed job with ID ["
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "]."
        bl      error_end
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// queue:forget {id}, queue:flush [--hours=N]
// ---------------------------------------------------------------------------------------------

controller ForgetFailedCommand_handle
        bl      queue_storage
        cbnz    x0, 9f
        mov     x0, #2
        bl      argument
        cbnz    x0, 1f
        bl      error_begin
        out     "Not enough arguments (missing: \"id\")."
        bl      error_end
        b       9f
1:      bl      uuid_arg
        cbz     x0, 8f
        mov     x1, x0
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        mov     x2, #0
        syscall SYS_unlinkat
        tbnz    x0, #63, 8f
        lit     x0, x1, "Failed job deleted successfully."
        bl      info
        mov     x0, #0
        b       9f
8:      bl      error_begin
        out     "No failed job matches the given ID."
        bl      error_end
9:      ret_fn

controller FlushFailedCommand_handle
        save    x19, x20
        save    x21, x22
        bl      queue_storage
        cbnz    x0, 10f
        lit     x0, x1, "--hours"
        mov     x2, #0
        bl      option_number
        cbnz    x1, 1f
        bl      error_begin
        out     "The \"--hours\" option requires a whole number."
        bl      error_end
        b       10f
1:      mov     x19, x0
        bl      now
        mov     x9, #3600
        msub    x20, x19, x9, x0        // failed before this, with --hours
        la      x9, queue_failed_fd
        ldr     x0, [x9]
        bl      dir_rewind
2:      bl      dir_next
        cbz     x0, 5f
        mov     x21, x0
        bl      is_uuid
        cbz     x0, 2b
        cbz     x19, 3f
        mov     x0, x21
        bl      failed_open
        tbnz    x0, #63, 2b
        syscall SYS_close
        la      x9, cmd_rec
        ldr     x9, [x9, #JR_failed_at]
        cmp     x9, x20
        b.hi    2b
3:      la      x9, queue_failed_fd
        ldr     x0, [x9]
        mov     x1, x21
        mov     x2, #0
        syscall SYS_unlinkat
        b       2b
5:      cbnz    x19, 6f
        lit     x0, x1, "All failed jobs deleted successfully."
        bl      info
        b       9f
6:      out     "\n   \033[44;37m INFO \033[0m All jobs that failed more than "
        mov     x0, x19
        bl      out_u64
        out     " hours ago have been deleted successfully.\n\n"
9:      mov     x0, #0
10:     restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// queue:clear [--queue=name]: the waiting jobs, delayed ones included. Reserved jobs finish.
// ---------------------------------------------------------------------------------------------

controller ClearCommand_handle
        save    x19, x20
        save    x21, x22
        bl      queue_storage
        cbnz    x0, 10f
        lit     x0, x1, "--queue"
        bl      option_value
        cbnz    x0, 1f
        lit     x0, x1, "default"
1:      mov     x19, x0
        mov     x20, x1
        bl      queue_name_valid
        cbnz    x0, 2f
        bl      error_begin
        out     "Invalid queue name ["
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "]."
        bl      error_end
        b       10f
2:      mov     x21, #0                 // cleared
        la      x9, queue_jobs_fd
        ldr     x0, [x9]
        bl      dir_rewind
3:      bl      dir_next
        cbz     x0, 5f
        mov     x22, x0
        bl      job_file_parse
        cbz     x4, 3b
        mov     x0, x2
        mov     x1, x3
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbz     x0, 3b
        la      x9, queue_jobs_fd
        ldr     x0, [x9]
        mov     x1, x22
        mov     x2, #0
        syscall SYS_unlinkat
        tbnz    x0, #63, 3b             // a worker claimed it first
        add     x21, x21, #1
        b       3b
5:      out     "\n   \033[44;37m INFO \033[0m Cleared "
        mov     x0, x21
        bl      out_u64
        out     " job"
        cmp     x21, #1
        b.eq    6f
        out     "s"
6:      out     " from the ["
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "] queue.\n\n"
        mov     x0, #0
10:     restore x21, x22
        restore x19, x20
        ret_fn
