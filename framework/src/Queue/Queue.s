// framework/src/Queue/Queue.s
//
// Illuminate\Queue: dispatching, and the storage of the file connection. One file per job:
//
//   storage/framework/queue/jobs/       waiting: ready, delayed, or released for another try
//   storage/framework/queue/reserved/   claimed by a worker. rename(2) is the lock.
//   storage/framework/queue/failed/     out of tries, named after the job's UUID
//
// A waiting job's file name tells a worker all it needs to choose a job without opening one:
//
//   <available_at>.<sequence>.<uuid>.<queue>
//
// available_at and sequence are nanoseconds since the epoch, 19 digits each. The sequence is
// the time of dispatch, so the lowest is the oldest job. A dispatch writes the job to a file
// whose name starts with a dot, which workers skip, then renames it into place: no worker
// ever reads half a job.

        .include "framework/include/laravel.inc"

        .set SYS_lseek, 62
        .set SYS_renameat2, 276
        .set ENOENT, 2
        .set O_EXCL, 0200

        .set QN_AVAILABLE, 0            // the parts of a waiting job's file name
        .set QN_SEQ, 20
        .set QN_UUID, 40
        .set QN_QUEUE, 77
        .set QN_MAX, QN_QUEUE + JR_QUEUE_MAX
        .set UUID_LEN, 36
        .set JOBS_DIR_LEN, 29           // "storage/framework/queue/jobs/"
        .set DENTS_SIZE, 0x8000

        .bss
        .balign 16
dispatch_rec:   .skip JR_SIZE
tmp_path:       .skip 128
job_path:       .skip 160
        .global queue_jobs_fd
queue_jobs_fd:  .skip 8
        .global queue_reserved_fd
queue_reserved_fd: .skip 8
        .global queue_failed_fd
queue_failed_fd: .skip 8
dents_fd:       .skip 8
dents_pos:      .skip 8                 // dents_pos and dents_end: one ldp
dents_end:      .skip 8
        .balign 16
dents:          .skip DENTS_SIZE

        .text

// ---------------------------------------------------------------------------------------------
// Dispatching
// ---------------------------------------------------------------------------------------------

// queue_dispatch(x0 payload, x1 len, x2 job, x3 queue, x4 qlen, x5 delay) -> x0 = the job's UUID
// (36 characters, valid until the next dispatch), or 0 when the sync connection ran it on the
// spot. x3 = 0 is the default queue. SendWelcomeEmail::dispatch(...)->onQueue(...)->delay(...)
fn queue_dispatch
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        cmp     x20, #JOB_PAYLOAD_MAX
        b.ls    1f
        lit     x0, x1, "The job payload is larger than 1 KiB."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
1:      bl      queue_connection
        cbz     x0, 2f
        mov     x0, x19                 // sync: handle() now, in this process
        mov     x1, x20
        mov     x2, #1
        ldr     x9, [x21, #JB_handler]
        blr     x9
        mov     x0, #0
        b       9f
2:      cbnz    x22, 3f
        lit     x22, x23, "default"
3:      mov     x0, x22
        mov     x1, x23
        bl      queue_name_valid
        cbnz    x0, 4f
        lit     x0, x1, "Queue names are 1 to 32 letters, digits, dots, dashes, colons or underscores."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
4:      la      x0, dispatch_rec
        mov     w1, #0
        mov     x2, #JR_SIZE
        bl      memset
        la      x0, dispatch_rec
        add     x0, x0, #JR_uuid
        bl      uuid_v4
        bl      realtime                // x0 = ns, x1 = s
        la      x9, dispatch_rec
        ldr     x10, =0x31424f4a5f4d5341 // "ASM_JOB1"
        str     x10, [x9, #JR_magic]
        str     x1, [x9, #JR_created_at]
        str     x0, [x9, #JR_seq]
        mov     x10, #0xffffffff        // a delay of at most 136 years
        cmp     x24, x10
        csel    x24, x24, x10, ls
        ldr     x10, =1000000000
        madd    x10, x24, x10, x0
        str     x10, [x9, #JR_available_at]
        str     x20, [x9, #JR_payload_len]
        str     x23, [x9, #JR_queue_len]
        ldr     x2, [x21, #JB_name_len]
        mov     x10, #JR_NAME_MAX
        cmp     x2, x10
        csel    x2, x2, x10, ls
        str     x2, [x9, #JR_name_len]
        add     x0, x9, #JR_name
        ldr     x1, [x21, #JB_name]
        bl      memcpy
        la      x0, dispatch_rec
        add     x0, x0, #JR_queue
        mov     x1, x22
        mov     x2, x23
        bl      memcpy
        la      x0, dispatch_rec
        add     x0, x0, #JR_payload
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        la      x0, dispatch_rec
        bl      queue_publish
        la      x0, dispatch_rec
        add     x0, x0, #JR_uuid
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// queue_connection() -> x0 = 1 for sync, 0 for file. config('queue.default'), from
// QUEUE_CONNECTION; anything else is an error, as it is in Laravel.
fn queue_connection
        save    x19, x20
        save    x21, x22
        lit     x0, x1, "QUEUE_CONNECTION"
        bl      env
        cbz     x0, 8f                  // unset: file
        mov     x19, x0
        mov     x20, x1
        lit     x2, x3, "sync"
        bl      memeq
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        lit     x2, x3, "file"
        bl      memeq
        cbnz    x0, 8f
        add     x0, x20, #20            // "No connector for [redis]."
        bl      arena_alloc
        mov     x21, x0
        lit     x1, x2, "No connector for ["
        bl      memcpy
        add     x0, x21, #18
        mov     x1, x19
        mov     x2, x20
        bl      memcpy
        add     x0, x21, #18
        add     x0, x0, x20
        lit     x1, x2, "]."
        bl      memcpy
        mov     x0, x21
        add     x1, x20, #20
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500
8:      mov     x0, #0
        b       10f
9:      mov     x0, #1
10:     restore x21, x22
        restore x19, x20
        ret_fn

// queue_publish(x0 record): write a new job into jobs/ under a dot-name, then rename it into place
fn queue_publish
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x0, tmp_path            // storage/framework/queue/jobs/.<uuid>
        la      x1, jobs_dir
        mov     x2, #JOBS_DIR_LEN
        bl      memcpy
        mov     w9, #'.'
        strb    w9, [x0, #JOBS_DIR_LEN]
        add     x0, x0, #JOBS_DIR_LEN + 1
        add     x1, x19, #JR_uuid
        mov     x2, #UUID_LEN
        bl      memcpy
        strb    wzr, [x0, #UUID_LEN]
        mov     x20, #0                 // made the directories yet?
1:      mov     x0, #AT_FDCWD
        la      x1, tmp_path
        mov     x2, #(O_WRONLY | O_CREAT | O_EXCL)
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0644
        syscall SYS_openat
        tbz     x0, #63, 2f
        cmn     x0, #ENOENT
        b.ne    8f
        cbnz    x20, 8f
        mov     x20, #1
        bl      queue_make_dirs
        b       1b
2:      mov     x21, x0
        mov     x1, x19
        mov     x2, #JR_SIZE
        syscall SYS_write
        mov     x22, x0
        mov     x0, x21
        syscall SYS_close
        cmp     x22, #JR_SIZE
        b.ne    7f
        la      x0, job_path
        la      x1, jobs_dir
        mov     x2, #JOBS_DIR_LEN
        bl      memcpy
        mov     x0, x19
        la      x1, job_path
        add     x1, x1, #JOBS_DIR_LEN
        bl      queue_file_name
        mov     x0, #AT_FDCWD
        la      x1, tmp_path
        mov     x2, #AT_FDCWD
        la      x3, job_path
        mov     x4, #0
        syscall SYS_renameat2
        tbnz    x0, #63, 7f
        restore x21, x22
        restore x19, x20
        ret_fn
7:      mov     x0, #AT_FDCWD           // half a job: take it away
        la      x1, tmp_path
        mov     x2, #0
        syscall SYS_unlinkat
8:      lit     x0, x1, "Unable to write the job to storage/framework/queue/jobs."
        la      x9, abort_message
        stp     x0, x1, [x9]
        abort   500

// ---------------------------------------------------------------------------------------------
// Storage
// ---------------------------------------------------------------------------------------------

// queue_make_dirs(): mkdir -p storage/framework/queue/{jobs,reserved,failed}
fn queue_make_dirs
        save    x19, x20
        la      x19, queue_dirs
1:      ldrb    w9, [x19]
        cbz     w9, 9f
        mov     x0, #AT_FDCWD
        mov     x1, x19
        mov     x2, #0755
        syscall SYS_mkdirat             // EEXIST is fine
        mov     x0, x19
        mov     x1, #128
        bl      strnlen
        add     x19, x19, x0
        add     x19, x19, #1
        b       1b
9:      restore x19, x20
        ret_fn

// queue_open_dirs() -> x0 = 0, or negative: queue_jobs_fd, queue_reserved_fd, queue_failed_fd
fn queue_open_dirs
        save    x19, x20
        bl      queue_make_dirs
        lit     x1, x2, "storage/framework/queue/jobs\0"
        bl      dir_open
        tbnz    x0, #63, 9f
        la      x9, queue_jobs_fd
        str     x0, [x9]
        lit     x1, x2, "storage/framework/queue/reserved\0"
        bl      dir_open
        tbnz    x0, #63, 9f
        la      x9, queue_reserved_fd
        str     x0, [x9]
        lit     x1, x2, "storage/framework/queue/failed\0"
        bl      dir_open
        tbnz    x0, #63, 9f
        la      x9, queue_failed_fd
        str     x0, [x9]
        mov     x0, #0
9:      restore x19, x20
        ret_fn

// dir_open(x1 path) -> x0 = a directory fd, or negative
fn dir_open
        mov     x0, #AT_FDCWD
        mov     x2, #O_DIRECTORY
        orr     x2, x2, #O_CLOEXEC
        mov     x3, #0
        syscall SYS_openat
        ret_fn

// dir_rewind(x0 fd): read a directory from its first entry, with dir_next
fn dir_rewind
        la      x9, dents_fd
        str     x0, [x9]
        la      x9, dents_pos
        stp     xzr, xzr, [x9]
        mov     x1, #0
        mov     x2, #0                  // SEEK_SET
        syscall SYS_lseek
        ret_fn

// dir_next() -> x0 = the next entry's NUL-terminated name, x1 = its length; x0 = 0 at the end.
// Names that start with a dot (".", "..", a job still being written) are skipped.
fn dir_next
        save    x19, x20
1:      la      x9, dents_pos
        ldp     x19, x20, [x9]          // pos, end
        cmp     x19, x20
        b.lo    2f
        la      x9, dents_fd
        ldr     x0, [x9]
        la      x1, dents
        mov     x2, #DENTS_SIZE
        syscall SYS_getdents64
        cmp     x0, #1
        b.lt    8f
        la      x9, dents_pos
        stp     xzr, x0, [x9]
        b       1b
2:      la      x10, dents
        add     x10, x10, x19
        ldrh    w11, [x10, #16]         // d_reclen
        add     x19, x19, x11
        la      x9, dents_pos
        str     x19, [x9]
        add     x0, x10, #19            // d_name
        ldrb    w9, [x0]
        cmp     w9, #'.'
        b.eq    1b
        str     x0, [sp, #-16]!
        mov     x1, #256
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
        b       9f
8:      mov     x0, #0
        mov     x1, #0
9:      restore x19, x20
        ret_fn

// queue_file_name(x0 record, x1 dst) -> x0 = length: the waiting job's name, NUL-terminated
fn queue_file_name
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        ldr     x1, [x19, #JR_available_at]
        mov     x2, #19
        bl      put_digits
        mov     w21, #'.'
        strb    w21, [x20, #QN_SEQ - 1]
        add     x0, x20, #QN_SEQ
        ldr     x1, [x19, #JR_seq]
        mov     x2, #19
        bl      put_digits
        strb    w21, [x20, #QN_UUID - 1]
        add     x0, x20, #QN_UUID
        add     x1, x19, #JR_uuid
        mov     x2, #UUID_LEN
        bl      memcpy
        strb    w21, [x20, #QN_QUEUE - 1]
        add     x0, x20, #QN_QUEUE
        add     x1, x19, #JR_queue
        ldr     x22, [x19, #JR_queue_len]
        mov     x2, x22
        bl      memcpy
        add     x0, x22, #QN_QUEUE
        strb    wzr, [x20, x0]
        restore x21, x22
        restore x19, x20
        ret_fn

// job_file_parse(x0 name, x1 len) -> x0 available_at, x1 sequence, x2 queue, x3 queue length;
// x4 = 1 if name has the shape of a waiting job's file name, 0 if not
fn job_file_parse
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        cmp     x20, #QN_QUEUE + 1
        b.lo    8f
        cmp     x20, #QN_MAX
        b.hi    8f
        ldrb    w9, [x19, #QN_SEQ - 1]
        cmp     w9, #'.'
        b.ne    8f
        ldrb    w9, [x19, #QN_UUID - 1]
        cmp     w9, #'.'
        b.ne    8f
        ldrb    w9, [x19, #QN_QUEUE - 1]
        cmp     w9, #'.'
        b.ne    8f
        mov     x0, x19
        mov     x1, #19
        bl      dec_to_u64
        cbz     x1, 8f
        mov     x21, x0
        add     x0, x19, #QN_SEQ
        mov     x1, #19
        bl      dec_to_u64
        cbz     x1, 8f
        mov     x1, x0
        mov     x0, x21
        add     x2, x19, #QN_QUEUE
        sub     x3, x20, #QN_QUEUE
        mov     x4, #1
        b       9f
8:      mov     x4, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn

// job_file_rename(x0 dst, x1 name, x2 len, x3 available_at, x4 sequence): dst = name with a new
// available_at and sequence, NUL-terminated. The same job, back in line.
fn job_file_rename
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x2
        mov     x21, x3
        mov     x22, x4
        bl      memcpy
        strb    wzr, [x19, x20]
        mov     x0, x19
        mov     x1, x21
        mov     x2, #19
        bl      put_digits
        add     x0, x19, #QN_SEQ
        mov     x1, x22
        mov     x2, #19
        bl      put_digits
        restore x21, x22
        restore x19, x20
        ret_fn

// job_record_valid(x0 record, x1 bytes read) -> x0 = 1 if it is a whole job record
fn job_record_valid
        save    x19, x20
        mov     x19, x0
        cmp     x1, #JR_SIZE
        b.ne    8f
        ldr     x9, [x19, #JR_magic]
        ldr     x10, =0x31424f4a5f4d5341
        cmp     x9, x10
        b.ne    8f
        ldr     x9, [x19, #JR_payload_len]
        cmp     x9, #JOB_PAYLOAD_MAX
        b.hi    8f
        ldr     x9, [x19, #JR_name_len]
        cmp     x9, #JR_NAME_MAX
        b.hi    8f
        ldr     x9, [x19, #JR_queue_len]
        sub     x9, x9, #1
        cmp     x9, #JR_QUEUE_MAX - 1
        b.hi    8f
        ldr     x9, [x19, #JR_exception_len]
        cmp     x9, #JR_EXCEPTION_MAX
        b.hi    8f
        add     x0, x19, #JR_uuid       // it names the failed/ file: no slashes
        mov     x1, #UUID_LEN
        bl      is_uuid
        b       9f
8:      mov     x0, #0
9:      restore x19, x20
        ret_fn

// job_find(x0 name, x1 len) -> x0 = the job class registered under that name, or 0
fn job_find
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, __start_jobs
        la      x22, __stop_jobs
1:      cmp     x21, x22
        b.hs    8f
        ldp     x0, x1, [x21, #JB_name]
        mov     x2, x19
        mov     x3, x20
        bl      memeq
        cbnz    x0, 2f
        add     x21, x21, #JB_SIZE
        b       1b
2:      mov     x0, x21
        b       9f
8:      mov     x0, #0
9:      restore x21, x22
        restore x19, x20
        ret_fn
        .weak   __start_jobs            // an application without jobs links too
        .weak   __stop_jobs

// ---------------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------------

// realtime() -> x0 = nanoseconds since the epoch, x1 = seconds
fn realtime
        sub     sp, sp, #16
        mov     x0, #0                  // CLOCK_REALTIME
        mov     x1, sp
        syscall SYS_clock_gettime
        ldp     x1, x9, [sp]
        add     sp, sp, #16
        ldr     x10, =1000000000
        madd    x0, x1, x10, x9
        ret_fn

// put_digits(x0 dst, x1 value, x2 width): value as exactly width digits, zero-padded
leaf put_digits
        add     x9, x0, x2
        mov     x10, #10
1:      cbz     x2, 2f
        udiv    x11, x1, x10
        msub    x12, x11, x10, x1
        add     w12, w12, #'0'
        strb    w12, [x9, #-1]!
        mov     x1, x11
        sub     x2, x2, #1
        b       1b
2:      ret

// queue_name_valid(x0 p, x1 len) -> x0 = 1 for 1 to 32 of A-Z a-z 0-9 . _ : -
leaf queue_name_valid
        cbz     x1, 8f
        cmp     x1, #JR_QUEUE_MAX
        b.hi    8f
1:      cbz     x1, 9f
        ldrb    w9, [x0], #1
        sub     x1, x1, #1
        sub     w10, w9, #'0'
        cmp     w10, #9
        b.ls    1b
        orr     w10, w9, #0x20
        sub     w10, w10, #'a'
        cmp     w10, #25
        b.ls    1b
        cmp     w9, #'.'
        b.eq    1b
        cmp     w9, #'_'
        b.eq    1b
        cmp     w9, #':'
        b.eq    1b
        cmp     w9, #'-'
        b.eq    1b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// is_uuid(x0 p, x1 len) -> x0 = 1 for a lower-case UUID, 8-4-4-4-12 hex digits
leaf is_uuid
        cmp     x1, #UUID_LEN
        b.ne    8f
        mov     x9, #0
1:      cmp     x9, #UUID_LEN
        b.hs    9f
        ldrb    w10, [x0, x9]
        cmp     x9, #8
        b.eq    3f
        cmp     x9, #13
        b.eq    3f
        cmp     x9, #18
        b.eq    3f
        cmp     x9, #23
        b.eq    3f
        sub     w11, w10, #'0'
        cmp     w11, #9
        b.ls    2f
        sub     w11, w10, #'a'
        cmp     w11, #5
        b.hi    8f
2:      add     x9, x9, #1
        b       1b
3:      cmp     w10, #'-'
        b.ne    8f
        b       2b
8:      mov     x0, #0
        ret
9:      mov     x0, #1
        ret

// uuid_v4(x0 dst): Str::uuid(). 36 characters from getrandom(2).
fn uuid_v4
        save    x19, x20
        mov     x19, x0
        sub     sp, sp, #16
        mov     x0, sp
        mov     x1, #16
        mov     x2, #0
        syscall SYS_getrandom
        cmp     x0, #16
        b.eq    1f
        add     sp, sp, #16
        abort   500
1:      ldrb    w9, [sp, #6]            // version 4
        and     w9, w9, #0x0f
        orr     w9, w9, #0x40
        strb    w9, [sp, #6]
        ldrb    w9, [sp, #8]            // variant 10
        and     w9, w9, #0x3f
        orr     w9, w9, #0x80
        strb    w9, [sp, #8]
        mov     x0, x19
        mov     x1, sp
        mov     x2, #4
        bl      hex_encode              // leaves x0 and x1 just past what it did
        mov     w20, #'-'
        strb    w20, [x0], #1
        mov     x2, #2
        bl      hex_encode
        strb    w20, [x0], #1
        mov     x2, #2
        bl      hex_encode
        strb    w20, [x0], #1
        mov     x2, #2
        bl      hex_encode
        strb    w20, [x0], #1
        mov     x2, #6
        bl      hex_encode
        add     sp, sp, #16
        restore x19, x20
        ret_fn

        .section .rodata
jobs_dir:
        .ascii  "storage/framework/queue/jobs/"
queue_dirs:
        .asciz  "storage"
        .asciz  "storage/framework"
        .asciz  "storage/framework/queue"
        .asciz  "storage/framework/queue/jobs"
        .asciz  "storage/framework/queue/reserved"
        .asciz  "storage/framework/queue/failed"
        .byte   0
