// framework/src/Queue/Worker.s
//
// php artisan queue:work. One process runs one job at a time, as Laravel's worker does:
//
//   claim   the oldest available job on the worker's queues, by renaming it from jobs/ into
//           reserved/. When several workers rename the same file, exactly one of them succeeds.
//           One scan of jobs/ sorts the oldest BATCH_MAX available jobs into a batch, and claims
//           walk it in order. jobs/ is scanned again when the batch runs out, when a delayed job
//           falls due, or when inotify reports a job that goes before the rest of the batch.
//   run     its handler inside a catch: a udf or a fault in the job lands back here (catch_pc,
//           in Exceptions.s) instead of ending the process.
//   finish  delete it; or, after an exception, release it to jobs/ with a backoff, or move it
//           to failed/ once it is out of tries.
//   wait    on inotify for the next job, or until a delayed one is due. Without inotify the
//           worker looks again every --sleep seconds.
//
// SIGTERM and SIGQUIT are blocked while a job runs, so the job finishes and the worker exits
// before it takes another.

        .include "framework/include/laravel.inc"

        .set SYS_inotify_init1, 26
        .set SYS_inotify_add_watch, 27
        .set SYS_ppoll, 73
        .set SYS_rt_sigprocmask, 135
        .set SYS_renameat2, 276
        .set SIGQUIT, 3
        .set SIG_BLOCK, 0
        .set SIG_UNBLOCK, 1
        .set STOP_SIGNALS, (1 << (SIGTERM - 1)) | (1 << (SIGQUIT - 1))
        .set IN_MOVED_TO, 0x80
        .set IN_Q_OVERFLOW, 0x4000
        .set IN_NONBLOCK, 04000
        .set POLLIN, 1
        .set QUEUES_MAX, 8
        .set ST_mtime, 88
        .set ST_RUNNING, 0
        .set ST_DONE, 1
        .set ST_RELEASED, 2
        .set ST_FAILED, 3
        .set BATCH_MAX, 4096            // jobs per scan of jobs/
        .set BK_seq, 0                  // a batch key, 32 bytes: compared as (queue, seq)
        .set BK_queue, 8                // the queue's place in --queue
        .set BK_slot, 16                // where its file name is, in batch_names
        .set BK_SIZE, 32
        .set BN_len, 0                  // a file name in batch_names, 128 bytes
        .set BN_name, 8                 // NUL-terminated; job_file_parse allows up to QN_MAX
        .set BN_SIZE, 128

        .bss
        .balign 16
batch_keys:     .skip BATCH_MAX * BK_SIZE   // a max-heap while scanning, then sorted, oldest first
batch_names:    .skip BATCH_MAX * BN_SIZE
batch_len:      .skip 8
batch_pos:      .skip 8                 // the next key to claim
scan_needed:    .skip 8                 // the batch may be out of order: scan before claiming
cur_rec:        .skip JR_SIZE           // the job being worked
cur_name:       .skip 128               // its file in reserved/
cur_name_len:   .skip 8
cur_fd:         .skip 8
cur_desc:       .skip 8                 // its job class, or 0
new_name:       .skip 128
started_ns:     .skip 8
queues:         .skip QUEUES_MAX * 16   // --queue=high,default, in order
nqueues:        .skip 8
queue_arg:      .skip 16
opt_once:       .skip 8
opt_stop:       .skip 8                 // --stop-when-empty
opt_tries:      .skip 8
opt_sleep:      .skip 8
opt_max_jobs:   .skip 8
opt_backoff:    .skip 16                // "1,5,10"
retry_after:    .skip 8
jobs_done:      .skip 8
next_due:       .skip 8                 // when the earliest delayed job is due, in ns; 0 for none
inotify_fd:     .skip 8
should_quit:    .skip 8
rt_buf:         .skip 32
statbuf:        .skip 128
events:         .skip 4096

        .text

        command "queue:work", WorkCommand_handle, "Start processing jobs on the queue as a daemon"

controller WorkCommand_handle
        save    x19, x20
        bl      worker_options
        cbnz    x0, 9f
        bl      queue_open_dirs
        tbz     x0, #63, 1f
        bl      error_begin
        out     "Unable to open storage/framework/queue."
        bl      error_end
        b       9f
1:      bl      exceptions_install
        mov     x0, #SIGTERM
        la      x1, worker_stop
        bl      signal_handle
        mov     x0, #SIGQUIT
        la      x1, worker_stop
        bl      signal_handle
        mov     x0, #SIG_BLOCK
        bl      worker_mask
        bl      worker_watch
        out     "\n   \033[44;37m INFO \033[0m Processing jobs from the ["
        la      x9, queue_arg
        ldp     x0, x1, [x9]
        bl      out_bytes
        out     "] queue"
        la      x9, nqueues
        ldr     x9, [x9]
        cmp     x9, #1
        b.eq    2f
        out     "s"
2:      out     ".\n\n"
        mov     x0, #1
        bl      out_flush
        mov     x19, #0                 // --once: waited for a job already

.Lwork:
        mov     x0, #SIG_UNBLOCK        // a stop signal that came during the last job lands here
        bl      worker_mask
        mov     x0, #SIG_BLOCK
        bl      worker_mask
        la      x9, should_quit
        ldr     x9, [x9]
        cbnz    x9, 8f
        bl      worker_reclaim
        bl      worker_claim
        cbz     x0, 4f
        bl      worker_run
        la      x9, jobs_done
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        la      x9, opt_once
        ldr     x9, [x9]
        cbnz    x9, 8f
        la      x9, opt_max_jobs
        ldr     x9, [x9]
        cbz     x9, .Lwork
        cmp     x10, x9
        b.hs    8f
        b       .Lwork
4:      la      x9, opt_stop            // nothing to do
        ldr     x9, [x9]
        cbnz    x9, 8f
        cbnz    x19, 8f                 // --once: still nothing after one wait
        bl      worker_wait
        la      x9, opt_once
        ldr     x19, [x9]
        b       .Lwork
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// worker_stop(signo): SIGTERM or SIGQUIT. The worker stops before its next job.
fn worker_stop
        la      x9, should_quit
        mov     x10, #1
        str     x10, [x9]
        ret_fn

// worker_mask(x0 how): block or unblock SIGTERM and SIGQUIT
fn worker_mask
        sub     sp, sp, #16
        mov     x9, #STOP_SIGNALS
        str     x9, [sp]
        mov     x1, sp
        mov     x2, #0
        mov     x3, #8
        syscall SYS_rt_sigprocmask
        add     sp, sp, #16
        ret_fn

// worker_options() -> x0 = 0, or 1 after reporting a bad option
fn worker_options
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "--queue"
        bl      option_value
        cbnz    x0, 1f
        lit     x0, x1, "default"
1:      la      x9, queue_arg
        stp     x0, x1, [x9]
        mov     x19, x0                 // split it on commas
        add     x20, x0, x1
        mov     x21, #0
2:      mov     x22, x19                // a name starts here
3:      cmp     x19, x20
        b.hs    4f
        ldrb    w9, [x19]
        cmp     w9, #','
        b.eq    4f
        add     x19, x19, #1
        b       3b
4:      cmp     x21, #QUEUES_MAX
        b.hs    .Lbad_queue
        mov     x0, x22
        sub     x1, x19, x22
        bl      queue_name_valid
        cbz     x0, .Lbad_queue
        la      x9, queues
        add     x9, x9, x21, lsl #4
        sub     x10, x19, x22
        stp     x22, x10, [x9]
        add     x21, x21, #1
        cmp     x19, x20
        b.hs    5f
        add     x19, x19, #1            // past the comma
        b       2b
5:      la      x9, nqueues
        str     x21, [x9]
        lit     x0, x1, "--once"
        bl      option
        la      x9, opt_once
        str     x0, [x9]
        lit     x0, x1, "--stop-when-empty"
        bl      option
        la      x9, opt_stop
        str     x0, [x9]
        lit     x0, x1, "--tries"
        mov     x2, #1
        la      x3, opt_tries
        bl      worker_number
        cbnz    x0, 9f
        lit     x0, x1, "--sleep"
        mov     x2, #3
        la      x3, opt_sleep
        bl      worker_number
        cbnz    x0, 9f
        lit     x0, x1, "--max-jobs"
        mov     x2, #0
        la      x3, opt_max_jobs
        bl      worker_number
        cbnz    x0, 9f
        lit     x0, x1, "--backoff"
        bl      option_value
        cbnz    x0, 6f
        lit     x0, x1, "0"
6:      la      x9, opt_backoff
        stp     x0, x1, [x9]
        bl      backoff_valid
        cbz     x0, .Lbad_backoff
        lit     x0, x1, "QUEUE_RETRY_AFTER"
        mov     x2, #90
        bl      env_int
        la      x9, retry_after
        str     x0, [x9]
        mov     x0, #0
        b       9f
.Lbad_queue:
        bl      error_begin
        out     "Invalid queue name in ["
        la      x9, queue_arg
        ldp     x0, x1, [x9]
        bl      out_bytes
        out     "]: names are 1 to 32 letters, digits, dots, dashes, colons or underscores."
        bl      error_end
        b       9f
.Lbad_backoff:
        bl      error_begin
        out     "The \"--backoff\" option requires seconds, or a list of them: --backoff=1,5,10."
        bl      error_end
9:      restore x21, x22
        restore x19, x20
        ret_fn

// worker_number(x0 name, x1 len, x2 default, x3 dest) -> x0 = 0, or 1 after an error
fn worker_number
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x3
        bl      option_number
        cbz     x1, 8f
        str     x0, [x21]
        mov     x0, #0
        b       9f
8:      bl      error_begin
        out     "The \""
        mov     x0, x19
        mov     x1, x20
        bl      out_bytes
        out     "\" option requires a whole number."
        bl      error_end
9:      restore x21, x22
        restore x19, x20
        ret_fn

// backoff_valid(x0 p, x1 len) -> x0 = 1 for "10" or "1,5,10": up to nine digits each
leaf backoff_valid
        mov     x9, #0                  // digits in this number
1:      cbz     x1, 3f
        ldrb    w10, [x0], #1
        sub     x1, x1, #1
        cmp     w10, #','
        b.eq    2f
        sub     w10, w10, #'0'
        cmp     w10, #9
        b.hi    8f
        add     x9, x9, #1
        cmp     x9, #9
        b.hi    8f
        b       1b
2:      cbz     x9, 8f
        mov     x9, #0
        b       1b
3:      cbz     x9, 8f
        mov     x0, #1
        ret
8:      mov     x0, #0
        ret

// worker_backoff(x0 attempts) -> x0 seconds. --backoff=1,5,10 waits 1 s after the first
// attempt, 5 after the second and 10 after every one after that.
fn worker_backoff
        save    x19, x20
        save    x21, x22
        la      x9, opt_backoff
        ldp     x19, x20, [x9]
        add     x20, x19, x20           // end
        sub     x21, x0, #1             // which number
1:      mov     x22, x19
2:      cmp     x19, x20
        b.hs    3f
        ldrb    w9, [x19]
        cmp     w9, #','
        b.eq    3f
        add     x19, x19, #1
        b       2b
3:      cmp     x19, x20                // the last number serves for every attempt after it
        b.hs    4f
        cbz     x21, 4f
        sub     x21, x21, #1
        add     x19, x19, #1
        b       1b
4:      mov     x0, x22
        sub     x1, x19, x22
        bl      dec_to_u64
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_watch(): watch jobs/ with inotify, so a new job wakes the worker. inotify_fd = -1
// when the kernel offers none.
fn worker_watch
        save    x19, x20
        mov     x0, #IN_NONBLOCK
        orr     x0, x0, #O_CLOEXEC
        syscall SYS_inotify_init1
        tbnz    x0, #63, 8f
        mov     x19, x0
        lit     x1, x2, "storage/framework/queue/jobs\0"
        mov     x2, #IN_MOVED_TO        // a dispatch, a release or a retry renames a job in
        syscall SYS_inotify_add_watch
        tbz     x0, #63, 9f
        mov     x0, x19
        syscall SYS_close
8:      mov     x19, #-1
9:      la      x9, inotify_fd
        str     x19, [x9]
        restore x19, x20
        ret_fn

// worker_wait(): sleep until a job arrives, a delayed one is due, or --sleep seconds pass.
// SIGTERM is let through for the length of the wait (ppoll swaps the signal mask atomically).
// The events that woke it are read by the next claim (worker_events).
fn worker_wait
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #48             // [sp] pollfd, [sp, #16] timespec, [sp, #32] sigset
        ldr     x22, =1000000000
        la      x9, opt_sleep
        ldr     x9, [x9]
        mul     x19, x9, x22            // the timeout in ns; -1 for none
        la      x9, inotify_fd
        ldr     x20, [x9]
        tbnz    x20, #63, 1f            // no inotify: look again every --sleep seconds
        cbnz    x19, 1f
        mov     x19, #-1                // inotify and --sleep=0: wait for the event
1:      la      x9, next_due
        ldr     x21, [x9]
        cbz     x21, 2f
        bl      realtime
        subs    x9, x21, x0             // until the delayed job is due
        csel    x9, x9, xzr, hi
        cmp     x9, x19
        csel    x19, x9, x19, lo
2:      str     xzr, [sp, #32]          // the mask while waiting: nothing blocked
        mov     x2, #0
        cmn     x19, #1
        b.eq    3f
        udiv    x9, x19, x22
        msub    x10, x9, x22, x19
        stp     x9, x10, [sp, #16]
        add     x2, sp, #16
3:      mov     x0, #0
        mov     x1, #0
        tbnz    x20, #63, 4f
        str     w20, [sp]               // { fd, POLLIN, 0 }
        mov     w9, #POLLIN
        str     w9, [sp, #4]
        mov     x0, sp
        mov     x1, #1
4:      add     x3, sp, #32
        mov     x4, #8
        syscall SYS_ppoll
        add     sp, sp, #48
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_queue_index(x0 name, x1 len) -> x0 = the queue's place in --queue, or -1
fn worker_queue_index
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
        la      x9, nqueues
        ldr     x22, [x9]
1:      cmp     x21, x22
        b.hs    8f
        la      x9, queues
        add     x9, x9, x21, lsl #4
        ldp     x0, x1, [x9]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 2f
        add     x21, x21, #1
        b       1b
2:      mov     x0, x21
        b       9f
8:      mov     x0, #-1
9:      restore x21, x22
        restore x19, x20
        ret_fn

// worker_claim() -> x0 = 1 with a job reserved into cur_*, 0 when none is available. The
// oldest job on the first queue in --queue that has one: the next one in the batch, after a
// scan if the batch is used up or may be out of order.
fn worker_claim
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, #0                 // scanned during this claim
        bl      worker_events
        la      x9, inotify_fd          // without inotify nothing says what changed: scan
        ldr     x9, [x9]
        tbnz    x9, #63, .Lclaim_scan
        la      x9, next_due            // a delayed job has fallen due: it may go first
        ldr     x20, [x9]
        cbz     x20, .Lclaim_next
        bl      realtime
        cmp     x0, x20
        b.hs    .Lclaim_scan
.Lclaim_next:
        la      x9, scan_needed
        ldr     x9, [x9]
        cbnz    x9, .Lclaim_scan
        la      x9, batch_len
        ldp     x21, x20, [x9]          // batch_len, batch_pos
        cmp     x20, x21
        b.lo    1f
        cbnz    x19, 8f                 // used up, and just scanned: nothing is available
        b       .Lclaim_scan
1:      add     x9, x20, #1
        la      x10, batch_pos
        str     x9, [x10]
        la      x9, batch_keys
        add     x9, x9, x20, lsl #5     // BK_SIZE
        ldr     x9, [x9, #BK_slot]
        la      x22, batch_names
        add     x22, x22, x9, lsl #7    // BN_SIZE
        ldr     x23, [x22, #BN_len]
        la      x9, cur_name_len
        str     x23, [x9]
        la      x0, cur_name
        add     x1, x22, #BN_name
        add     x2, x23, #1             // with its NUL
        bl      memcpy
        la      x9, queue_jobs_fd       // claim it
        ldr     x0, [x9]
        la      x1, cur_name
        la      x9, queue_reserved_fd
        ldr     x2, [x9]
        la      x3, cur_name
        mov     x4, #0
        syscall SYS_renameat2
        cmn     x0, #ENOENT
        b.eq    .Lclaim_next            // another worker took it first, or it was cleared
        tbnz    x0, #63, 8f
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        la      x1, cur_name
        mov     x2, #O_RDWR
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0
        syscall SYS_openat
        tbnz    x0, #63, .Lclaim_next
        mov     x24, x0
        la      x1, cur_rec
        mov     x2, #JR_SIZE
        mov     x3, #0
        syscall SYS_pread64
        mov     x1, x0
        la      x0, cur_rec
        bl      job_record_valid
        cbnz    x0, 6f
        mov     x0, x24                 // not a job: drop it
        syscall SYS_close
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        la      x1, cur_name
        mov     x2, #0
        syscall SYS_unlinkat
        b       .Lclaim_next
6:      la      x9, cur_rec             // one more attempt. The write stamps mtime: reserved_at.
        ldr     x10, [x9, #JR_attempts]
        add     x10, x10, #1
        str     x10, [x9, #JR_attempts]
        mov     x0, x24
        add     x1, x9, #JR_attempts
        mov     x2, #8
        mov     x3, #JR_attempts
        syscall SYS_pwrite64
        la      x9, cur_fd
        str     x24, [x9]
        mov     x0, #1
        b       9f
.Lclaim_scan:
        mov     x19, #1
        bl      worker_scan
        b       .Lclaim_next
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_scan(): read jobs/ once. The oldest BATCH_MAX available jobs on the worker's queues
// become the batch, sorted by the queue's place in --queue, then by sequence: a max-heap keeps
// the oldest while the directory is read, and a heapsort orders them. next_due becomes the time
// the earliest delayed job falls due.
fn worker_scan
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        la      x9, scan_needed
        str     xzr, [x9]
        la      x9, next_due
        str     xzr, [x9]
        bl      realtime
        mov     x19, x0                 // now
        mov     x20, #0                 // keys in the heap
        la      x9, queue_jobs_fd
        ldr     x0, [x9]
        bl      dir_rewind
1:      bl      dir_next
        cbz     x0, 5f
        mov     x22, x0
        mov     x23, x1
        bl      job_file_parse          // x0 available_at, x1 sequence, x2/x3 queue
        cbz     x4, 1b
        mov     x24, x0
        mov     x25, x1
        mov     x0, x2
        mov     x1, x3
        bl      worker_queue_index
        tbnz    x0, #63, 1b             // not one of ours
        mov     x26, x0
        cmp     x24, x19
        b.ls    2f
        mov     x0, x24                 // delayed: remember when to look again
        bl      worker_due
        b       1b
2:      la      x21, batch_keys
        cmp     x20, #BATCH_MAX
        b.hs    3f
        add     x9, x21, x20, lsl #5    // room: append it and sift it up
        stp     x25, x26, [x9, #BK_seq]
        str     x20, [x9, #BK_slot]
        mov     x0, x20
        mov     x1, x22
        mov     x2, x23
        bl      batch_name_set
        mov     x0, x20
        add     x20, x20, #1
        bl      batch_sift_up
        b       1b
3:      ldp     x9, x10, [x21, #BK_seq] // full: it takes the newest one's place, if it is older
        cmp     x25, x9
        sbcs    xzr, x26, x10
        b.hs    1b
        stp     x25, x26, [x21, #BK_seq]
        ldr     x0, [x21, #BK_slot]
        mov     x1, x22
        mov     x2, x23
        bl      batch_name_set
        mov     x0, #0
        mov     x1, x20
        bl      batch_sift_down
        b       1b
5:      mov     x21, x20                // heapsort: the newest to the end, then the next newest
6:      cmp     x21, #1
        b.ls    7f
        sub     x21, x21, #1
        la      x9, batch_keys
        add     x10, x9, x21, lsl #5
        ldp     q16, q17, [x9]
        ldp     q18, q19, [x10]
        stp     q18, q19, [x9]
        stp     q16, q17, [x10]
        mov     x0, #0
        mov     x1, x21
        bl      batch_sift_down
        b       6b
7:      la      x9, batch_len
        stp     x20, xzr, [x9]          // batch_len, batch_pos
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_events(): what inotify has seen since the last claim, read without waiting. A job that
// goes before the rest of the batch (on a queue with more priority, or dispatched before a job
// already in it) asks for a scan, as does a lost event; a delayed job moves next_due. Jobs that
// go after the batch are found by the scan that follows it.
fn worker_events
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        la      x9, inotify_fd
        ldr     x19, [x9]
        tbnz    x19, #63, 9f
1:      mov     x0, x19
        la      x1, events
        mov     x2, #4096
        syscall SYS_read
        cmp     x0, #1
        b.lt    9f                      // EAGAIN: that was all
        la      x20, events
        add     x21, x20, x0
        bl      realtime
        mov     x22, x0                 // now
2:      cmp     x20, x21
        b.hs    1b
        ldr     w9, [x20, #4]           // struct inotify_event: wd, mask, cookie, len, name
        ldr     w23, [x20, #12]
        add     x24, x20, #16
        add     x20, x24, x23           // the next one
        tst     w9, #IN_Q_OVERFLOW
        b.ne    7f
        mov     x0, x24
        mov     x1, x23
        bl      strnlen                 // the name is padded with NULs
        mov     x23, x0
        mov     x1, x0
        mov     x0, x24
        bl      job_file_parse
        cbz     x4, 2b
        mov     x25, x0                 // available_at
        mov     x26, x1                 // sequence
        mov     x0, x2
        mov     x1, x3
        bl      worker_queue_index
        tbnz    x0, #63, 2b             // not one of ours
        cmp     x25, x22
        b.ls    3f
        mov     x0, x25                 // delayed
        bl      worker_due
        b       2b
3:      mov     x25, x0                 // its queue's place
        la      x9, batch_len
        ldp     x10, x11, [x9]          // batch_len, batch_pos
        cmp     x11, x10
        b.hs    2b                      // the batch is used up: a scan comes anyway
        la      x9, batch_keys          // before the newest in the batch?
        sub     x10, x10, #1
        add     x9, x9, x10, lsl #5
        ldp     x10, x11, [x9, #BK_seq]
        cmp     x26, x10
        sbcs    xzr, x25, x11
        b.hs    2b
        mov     x0, x26
        mov     x1, x25
        mov     x2, x24
        mov     x3, x23
        bl      batch_find
        cbnz    x0, 2b                  // the batch has it: the scan saw it arrive
7:      la      x9, scan_needed
        mov     x10, #1
        str     x10, [x9]
        b       2b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_due(x0 available_at): next_due = the earlier of the two
leaf worker_due
        la      x9, next_due
        ldr     x10, [x9]
        cbz     x10, 1f
        cmp     x0, x10
        b.hs    2f
1:      str     x0, [x9]
2:      ret

// batch_name_set(x0 slot, x1 name, x2 len): keep a file name in batch_names
fn batch_name_set
        la      x9, batch_names
        add     x0, x9, x0, lsl #7      // BN_SIZE
        str     x2, [x0, #BN_len]
        add     x0, x0, #BN_name
        add     x2, x2, #1              // with its NUL
        bl      memcpy
        ret_fn

// batch_find(x0 sequence, x1 queue, x2 name, x3 len) -> x0 = 1 if the batch has that file
fn batch_find
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, #0                 // a binary search for the first key not below it
        la      x9, batch_len
        ldr     x24, [x9]
1:      cmp     x23, x24
        b.hs    2f
        add     x9, x23, x24
        lsr     x9, x9, #1
        la      x10, batch_keys
        add     x10, x10, x9, lsl #5
        ldp     x11, x12, [x10, #BK_seq]
        cmp     x11, x19
        sbcs    xzr, x12, x20
        b.hs    11f
        add     x23, x9, #1
        b       1b
11:     mov     x24, x9
        b       1b
2:      la      x9, batch_len           // then each key equal to it: is it this file?
        ldr     x24, [x9]
3:      cmp     x23, x24
        b.hs    8f
        la      x10, batch_keys
        add     x10, x10, x23, lsl #5
        ldp     x11, x12, [x10, #BK_seq]
        cmp     x11, x19
        b.ne    8f
        cmp     x12, x20
        b.ne    8f
        ldr     x9, [x10, #BK_slot]
        la      x10, batch_names
        add     x10, x10, x9, lsl #7
        ldr     x1, [x10, #BN_len]
        add     x0, x10, #BN_name
        mov     x2, x21
        mov     x3, x22
        bl      memeq
        cbnz    x0, 9f
        add     x23, x23, #1
        b       3b
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// batch_sift_up(x0 i): the max-heap property, from key i up. Keys compare as (queue, sequence).
leaf batch_sift_up
        la      x9, batch_keys
1:      cbz     x0, 9f
        sub     x10, x0, #1
        lsr     x10, x10, #1            // its parent
        add     x12, x9, x0, lsl #5
        add     x13, x9, x10, lsl #5
        ldp     x14, x15, [x12, #BK_seq]
        ldp     x16, x17, [x13, #BK_seq]
        cmp     x16, x14
        sbcs    xzr, x17, x15           // parent - key
        b.hs    9f
        ldp     q16, q17, [x12]
        ldp     q18, q19, [x13]
        stp     q18, q19, [x12]
        stp     q16, q17, [x13]
        mov     x0, x10
        b       1b
9:      ret

// batch_sift_down(x0 i, x1 n): the max-heap property, from key i down, in the first n keys
leaf batch_sift_down
        la      x9, batch_keys
1:      lsl     x10, x0, #1
        add     x10, x10, #1            // the left child
        cmp     x10, x1
        b.hs    9f
        add     x11, x10, #1            // the right child, if it is the larger
        cmp     x11, x1
        b.hs    2f
        add     x12, x9, x10, lsl #5
        add     x13, x9, x11, lsl #5
        ldp     x14, x15, [x12, #BK_seq]
        ldp     x16, x17, [x13, #BK_seq]
        cmp     x14, x16
        sbcs    xzr, x15, x17           // left - right
        b.hs    2f
        mov     x10, x11
2:      add     x12, x9, x0, lsl #5
        add     x13, x9, x10, lsl #5
        ldp     x14, x15, [x12, #BK_seq]
        ldp     x16, x17, [x13, #BK_seq]
        cmp     x14, x16
        sbcs    xzr, x15, x17           // key - child
        b.hs    9f
        ldp     q16, q17, [x12]
        ldp     q18, q19, [x13]
        stp     q18, q19, [x12]
        stp     q16, q17, [x13]
        mov     x0, x10
        b       1b
9:      ret

// worker_reclaim(): a reservation older than QUEUE_RETRY_AFTER seconds belongs to a worker that
// died mid-job. Its job goes back to the end of the line; the attempt still counts.
fn worker_reclaim
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, retry_after
        ldr     x19, [x9]
        cbz     x19, 9f
        ldr     x21, =1000000000
        mul     x19, x19, x21           // in ns
        bl      realtime
        mov     x20, x0                 // now, ns
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        bl      dir_rewind
1:      bl      dir_next
        cbz     x0, 9f
        mov     x22, x0
        mov     x23, x1
        bl      job_file_parse
        cbz     x4, 1b
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        mov     x1, x22
        la      x2, statbuf
        mov     x3, #0x100              // AT_SYMLINK_NOFOLLOW
        syscall SYS_newfstatat
        tbnz    x0, #63, 1b
        la      x9, statbuf
        ldp     x9, x10, [x9, #ST_mtime] // st_mtime, st_mtime_nsec: when it was reserved
        madd    x9, x9, x21, x10
        sub     x9, x20, x9
        cmp     x9, x19
        b.le    1b
        la      x0, new_name
        mov     x1, x22
        mov     x2, x23
        mov     x3, x20                 // available now
        mov     x4, x20                 // and last in line
        bl      job_file_rename
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        mov     x1, x22
        la      x9, queue_jobs_fd
        ldr     x2, [x9]
        la      x3, new_name
        mov     x4, #0
        syscall SYS_renameat2           // ENOENT: another worker reclaimed it
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_run(): run the reserved job; then delete it, release it or fail it
fn worker_run
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        la      x19, cur_rec
        add     x0, x19, #JR_name
        ldr     x1, [x19, #JR_name_len]
        bl      job_find
        la      x9, cur_desc
        str     x0, [x9]
        mov     x20, x0
        bl      hrtime
        la      x9, started_ns
        str     x0, [x9]
        mov     x0, #ST_RUNNING
        bl      worker_line
        cbz     x20, .Lno_class
        bl      worker_max_tries
        cbz     x0, 1f                  // no limit
        ldr     x9, [x19, #JR_attempts]
        cmp     x9, x0
        b.hi    .Ltoo_many
1:      bl      arena_reset
        la      x9, catch_sp            // try {
        mov     x10, sp
        stp     x10, x29, [x9]
        adr     x10, .Lcaught
        la      x9, catch_pc
        str     x10, [x9]
        add     x0, x19, #JR_payload
        ldr     x1, [x19, #JR_payload_len]
        ldr     x2, [x19, #JR_attempts]
        ldr     x9, [x20, #JB_handler]
        blr     x9                      //     $job->handle();
        la      x9, catch_pc            // }
        str     xzr, [x9]
        bl      db_request_end          // a transaction the job left open is rolled back
        la      x9, queue_reserved_fd   // done: delete it
        ldr     x0, [x9]
        la      x1, cur_name
        mov     x2, #0
        syscall SYS_unlinkat
        la      x9, cur_fd
        ldr     x0, [x9]
        syscall SYS_close
        mov     x0, #ST_DONE
        bl      worker_line
        b       .Lran
.Lcaught:                               // catch: sp and x29 are back, x0 is the status
        bti     j
        bl      db_request_end
        bl      worker_exception
        b       .Lfailed
.Lno_class:
        out     "No job class ["
        la      x9, cur_rec
        add     x0, x9, #JR_name
        ldr     x1, [x9, #JR_name_len]
        bl      out_bytes
        out     "] in this build."
        bl      worker_exception_text
        b       .Lfailed
.Ltoo_many:                             // its worker died, and that was its last try
        add     x0, x19, #JR_name
        ldr     x1, [x19, #JR_name_len]
        bl      out_bytes
        out     " has been attempted too many times."
        bl      worker_exception_text
        b       .Lfail
.Lfailed:
        bl      worker_max_tries
        cbz     x0, .Lrelease
        la      x9, cur_rec
        ldr     x9, [x9, #JR_attempts]
        cmp     x9, x0
        b.hs    .Lfail
.Lrelease:
        bl      worker_release
        mov     x0, #ST_RELEASED
        bl      worker_line
        b       .Lreport
.Lfail:
        bl      worker_fail
        mov     x0, #ST_FAILED
        bl      worker_line
.Lreport:
        bl      worker_exception_line
.Lran:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_max_tries() -> x0: the job class's tries, else --tries. 0 means no limit.
fn worker_max_tries
        la      x9, cur_desc
        ldr     x9, [x9]
        cbz     x9, 1f
        ldr     x0, [x9, #JB_tries]
        tbz     x0, #63, 2f
1:      la      x9, opt_tries
        ldr     x0, [x9]
2:      ret_fn

// worker_exception(): what ended the job, as text in cur_rec's exception. What the job left in
// out_buf, such as half a mail, is dropped, as a failed request's half-built response is.
fn worker_exception
        bl      out_reset
        bl      render_summary_text     // "udf #404 at model_find_or_fail+0x14"
        la      x9, abort_message
        ldp     x0, x1, [x9]
        cbz     x0, 1f
        stp     x0, x1, [sp, #-16]!
        out     ": "
        ldp     x0, x1, [sp], #16
        bl      out_bytes
1:      la      x9, abort_message
        stp     xzr, xzr, [x9]
        la      x9, abort_field
        stp     xzr, xzr, [x9]
        bl      worker_exception_text
        ret_fn

// worker_exception_text(): cur_rec's exception = out_buf, cut to fit; out_buf is emptied
fn worker_exception_text
        la      x9, out_len
        ldr     x2, [x9]
        mov     x10, #JR_EXCEPTION_MAX
        cmp     x2, x10
        csel    x2, x2, x10, ls
        la      x9, cur_rec
        str     x2, [x9, #JR_exception_len]
        add     x0, x9, #JR_exception
        la      x1, out_buf
        bl      memcpy
        bl      out_reset
        ret_fn

// worker_exception_line(): the exception, in grey, under the FAIL line
fn worker_exception_line
        out     "    \033[90m"
        la      x9, cur_rec
        add     x0, x9, #JR_exception
        ldr     x1, [x9, #JR_exception_len]
        bl      out_bytes
        out     "\033[0m\n"
        mov     x0, #1
        bl      out_flush
        ret_fn

// worker_write_back(): the record to its file, and close it
fn worker_write_back
        la      x9, cur_fd
        ldr     x0, [x9]
        la      x1, cur_rec
        mov     x2, #JR_SIZE
        mov     x3, #0
        syscall SYS_pwrite64
        la      x9, cur_fd
        ldr     x0, [x9]
        syscall SYS_close
        ret_fn

// worker_release(): back into jobs/, at the end of the line, once the backoff has passed
fn worker_release
        save    x19, x20
        la      x9, cur_desc
        ldr     x9, [x9]
        mov     x19, #-1
        cbz     x9, 1f
        ldr     x19, [x9, #JB_backoff]
1:      tbz     x19, #63, 2f
        la      x9, cur_rec
        ldr     x0, [x9, #JR_attempts]
        bl      worker_backoff
        mov     x19, x0
2:      bl      realtime
        la      x9, cur_rec
        str     x0, [x9, #JR_seq]
        ldr     x10, =1000000000
        madd    x10, x19, x10, x0
        str     x10, [x9, #JR_available_at]
        bl      worker_write_back
        la      x0, cur_rec
        la      x1, new_name
        bl      queue_file_name
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        la      x1, cur_name
        la      x9, queue_jobs_fd
        ldr     x2, [x9]
        la      x3, new_name
        mov     x4, #0
        syscall SYS_renameat2
        restore x19, x20
        ret_fn

// worker_fail(): out of tries. Into failed/, named after the job's UUID.
fn worker_fail
        bl      realtime
        la      x9, cur_rec
        str     x1, [x9, #JR_failed_at]
        str     x0, [x9, #JR_failed_ns]
        bl      worker_write_back
        la      x0, new_name
        la      x1, cur_rec
        add     x1, x1, #JR_uuid
        mov     x2, #36
        bl      memcpy
        strb    wzr, [x0, #36]
        la      x9, queue_reserved_fd
        ldr     x0, [x9]
        la      x1, cur_name
        la      x9, queue_failed_fd
        ldr     x2, [x9]
        la      x3, new_name
        mov     x4, #0
        syscall SYS_renameat2
        ret_fn

// worker_line(x0 status): "  2026-12-03 21:15:02 App\Jobs\SendWelcomeEmail ..... RUNNING", then
// "... 1.23ms DONE" or FAIL (yellow when released, red when failed), as Laravel lays it out
fn worker_line
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        out     "  \033[90m"
        bl      now
        bl      out_datetime
        out     "\033[0m "
        la      x9, cur_rec
        add     x0, x9, #JR_name
        ldr     x1, [x9, #JR_name_len]
        bl      out_bytes
        bl      console_width
        la      x9, cur_rec
        ldr     x9, [x9, #JR_name_len]
        sub     x20, x0, x9
        cbnz    x19, 1f
        sub     x0, x20, #33
        bl      worker_dots
        out     " \033[33;1mRUNNING\033[0m\n"
        b       9f
1:      bl      hrtime
        la      x9, started_ns
        ldr     x9, [x9]
        sub     x0, x0, x9
        la      x1, rt_buf
        bl      format_runtime
        mov     x21, x0
        sub     x0, x20, x21
        sub     x0, x0, #31
        bl      worker_dots
        out     " \033[90m"
        la      x0, rt_buf
        mov     x1, x21
        bl      out_bytes
        out     "\033[0m"
        cmp     x19, #ST_DONE
        b.ne    2f
        out     " \033[32;1mDONE\033[0m\n"
        b       9f
2:      cmp     x19, #ST_RELEASED
        b.ne    3f
        out     " \033[33;1mFAIL\033[0m\n"
        b       9f
3:      out     " \033[31;1mFAIL\033[0m\n"
9:      mov     x0, #1
        bl      out_flush
        restore x21, x22
        restore x19, x20
        ret_fn

// worker_dots(x0 n): a space and n grey dots
fn worker_dots
        save    x19, x20
        mov     x19, x0
        out     " \033[90m"
1:      cmp     x19, #1
        b.lt    2f
        mov     w0, #'.'
        bl      out_char
        sub     x19, x19, #1
        b       1b
2:      out     "\033[0m"
        restore x19, x20
        ret_fn

// format_runtime(x0 ns, x1 dst) -> x0 length: "1.23ms", or "2s 340ms" past a second
fn format_runtime
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1                 // cursor
        mov     x21, x1                 // start
        ldr     x9, =1000000000
        cmp     x19, x9
        b.ls    1f
        udiv    x0, x19, x9             // seconds
        mov     x1, x20
        bl      u64_to_dec
        add     x20, x20, x0
        mov     w9, #'s'
        strb    w9, [x20], #1
        ldr     x9, =1000000000
        udiv    x10, x19, x9
        msub    x0, x10, x9, x19
        ldr     x9, =1000000
        udiv    x0, x0, x9              // and milliseconds
        cbz     x0, 9f
        mov     w9, #' '
        strb    w9, [x20], #1
        mov     x1, x20
        bl      u64_to_dec
        add     x20, x20, x0
        b       8f
1:      mov     x9, #10000
        udiv    x19, x19, x9            // hundredths of a millisecond
        mov     x9, #100
        udiv    x0, x19, x9
        msub    x22, x0, x9, x19
        mov     x1, x20
        bl      u64_to_dec
        add     x20, x20, x0
        mov     w9, #'.'
        strb    w9, [x20], #1
        mov     x9, #10
        udiv    x10, x22, x9
        msub    x11, x10, x9, x22
        add     w10, w10, #'0'
        add     w11, w11, #'0'
        strb    w10, [x20], #1
        strb    w11, [x20], #1
8:      mov     w9, #'m'
        strb    w9, [x20], #1
        mov     w9, #'s'
        strb    w9, [x20], #1
9:      sub     x0, x20, x21
        restore x21, x22
        restore x19, x20
        ret_fn
