// framework/src/Database/QueryCommand.s
//
// db:query "select ..." [binding ...]: SQL against the SQLite database, through the same
// statement cache and executor Eloquent uses. Each further argument binds a ? as text. A SELECT
// prints its rows as a table; any other statement prints how many rows it changed.
//
// Statements separated by ';' run in turn, as sqlite3 runs a file: a failing one prints its error
// to stderr, the rest still run, and the exit code is 1. The bindings are handed out in order:
// each statement takes as many as its highest ? number, and the last one takes the rest, so
// left-over bindings are an error there. A transaction still open at the end is rolled back.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .set QC_MAXB, 64
        .set QC_MAXW, SQ_MAXCOL
        .set QC_MAXS, 16384

        .bss
        .balign 16
qc_binds:       .skip SV_SIZE * QC_MAXB
qc_rows:        .skip 24                // rows: array of cell arrays, count, capacity
qc_width:       .skip 8 * QC_MAXW
qc_num:         .skip 64
qc_stmts:       .skip 24 * QC_MAXS      // a script's statements: text, length, highest ?
qc_nstmt:       .skip 8
qc_i:           .skip 8                 // the next statement to run
qc_nb:          .skip 8                 // bindings given
qc_bi:          .skip 8                 // bindings handed out
qc_failed:      .skip 8

        .text

        command "db:query", DbQueryCommand_handle, "Run an SQL statement against the SQLite database"

// qc_arg(x0 n) -> x0, x1 = argument n, or x0 = 0. Up to 1 MiB: argument() stops at 4 KiB.
fn qc_arg
        bl      argument
        cbz     x0, 1f
        str     x0, [sp, #-16]!
        mov     x1, #0x100000
        bl      strnlen
        mov     x1, x0
        ldr     x0, [sp], #16
1:      ret_fn

// qc_cell(x0 value) -> x0, x1 = the text a cell shows: NULL as NULL, numbers as SQLite prints them
fn qc_cell
        save    x19, x20
        mov     x19, x0
        ldr     x9, [x19, #SV_type]
        cbnz    x9, 1f
        lit     x0, x1, "NULL"
        b       9f
1:      cmp     x9, #SV_INT
        b.ne    2f
        mov     x0, #24
        bl      arena_alloc
        mov     x20, x0
        mov     x1, x0
        ldr     x0, [x19, #SV_i]
        bl      sv_fmt_int
        mov     x1, x0
        mov     x0, x20
        b       9f
2:      cmp     x9, #SV_REAL
        b.ne    3f
        mov     x0, #40
        bl      arena_alloc
        mov     x20, x0
        ldr     d0, [x19, #SV_i]
        bl      sv_fmt_real
        mov     x1, x0
        mov     x0, x20
        b       9f
3:      ldp     x0, x1, [x19, #SV_i]
        bl      arena_dup
9:      restore x19, x20
        ret_fn

// qc_sink(x0 ctx, x1 values, x2 count, x3 stmt) -> x0 = 0: the row's cells, kept for printing
fn qc_sink
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x1
        mov     x20, x2
        lsl     x0, x20, #4
        add     x0, x0, #16
        bl      arena_alloc
        mov     x21, x0
        mov     x22, #0
1:      cmp     x22, x20
        b.hs    2f
        add     x0, x19, x22, lsl #5
        bl      qc_cell
        add     x9, x21, x22, lsl #4
        stp     x0, x1, [x9]
        add     x22, x22, #1
        b       1b
2:      la      x23, qc_rows
        ldp     x9, x10, [x23]
        ldr     x11, [x23, #16]
        cmp     x10, x11
        b.lo    3f
        lsl     x22, x11, #1
        cmp     x22, #64
        mov     x9, #64
        csel    x22, x22, x9, hs
        lsl     x0, x22, #3
        bl      arena_alloc
        mov     x24, x0
        ldp     x1, x2, [x23]
        lsl     x2, x2, #3
        bl      memcpy
        str     x24, [x23]
        str     x22, [x23, #16]
3:      ldp     x9, x10, [x23]
        str     x21, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x23, #8]
        mov     x0, #0
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_widen(x0 column, x1 text, x2 len): the column is at least that wide
fn qc_widen
        save    x19, x20
        mov     x19, x0
        mov     x0, x1
        mov     x1, x2
        bl      visible_len
        la      x9, qc_width
        ldr     x10, [x9, x19, lsl #3]
        cmp     x0, x10
        csel    x10, x0, x10, hi
        str     x10, [x9, x19, lsl #3]
        restore x19, x20
        ret_fn

// qc_rule(x0 columns): +------+-----+
fn qc_rule
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
1:      mov     w0, #'+'
        bl      out_char
        cmp     x20, x19
        b.hs    9f
        la      x9, qc_width
        ldr     x21, [x9, x20, lsl #3]
        add     x21, x21, #2
2:      cbz     x21, 3f
        mov     w0, #'-'
        bl      out_char
        sub     x21, x21, #1
        b       2b
3:      add     x20, x20, #1
        b       1b
9:      mov     w0, #'\n'
        bl      out_char
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_line(x0 cells, x1 columns): | a    | b   |
fn qc_line
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
1:      out     "| "
        cmp     x21, x20
        b.lo    2f
        b       9f
2:      add     x9, x19, x21, lsl #4
        ldp     x22, x23, [x9]
        mov     x0, x22
        mov     x1, x23
        bl      out_bytes
        mov     x0, x22
        mov     x1, x23
        bl      visible_len
        la      x9, qc_width
        ldr     x24, [x9, x21, lsl #3]
        sub     x24, x24, x0
3:      cbz     x24, 4f
        mov     w0, #' '
        bl      out_char
        sub     x24, x24, #1
        b       3b
4:      mov     w0, #' '
        bl      out_char
        add     x21, x21, #1
        b       1b
9:      la      x9, out_len             // the last "| " was one too many: "|"
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        mov     w0, #'\n'
        bl      out_char
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_one(x0 sql, x1 len, x2 bindings, x3 count): run one statement and print what it did
fn qc_one
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, qc_rows
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        la      x4, qc_sink
        mov     x5, #0
        bl      db_statement
        mov     x22, x0
        la      x9, ex_stmt
        ldr     x19, [x9]
        ldr     x9, [x19, #ST_kind]
        cmp     x9, #SK_SELECT
        b.ne    .Lqc_changed
        ldp     x20, x21, [x19, #ST_ncol]       // the header sets the widths, then every row
        cmp     x20, #QC_MAXW
        mov     x9, #QC_MAXW
        csel    x20, x20, x9, ls
        la      x0, qc_width
        mov     w1, #0
        lsl     x2, x20, #3
        bl      memset
        lsl     x0, x20, #4
        bl      arena_alloc
        mov     x23, x0                 // the header's cells
        mov     x24, #0
4:      cmp     x24, x20
        b.hs    5f
        mov     x9, #RC_SIZE
        madd    x9, x24, x9, x21
        ldp     x1, x2, [x9, #RC_name]
        add     x10, x23, x24, lsl #4
        stp     x1, x2, [x10]
        mov     x0, x24
        bl      qc_widen
        add     x24, x24, #1
        b       4b
5:      la      x9, qc_rows
        ldp     x21, x22, [x9]
        mov     x24, #0
6:      cmp     x24, x22
        b.hs    8f
        ldr     x19, [x21, x24, lsl #3]
        str     x24, [sp, #-16]!
        mov     x24, #0
7:      cmp     x24, x20
        b.hs    71f
        add     x9, x19, x24, lsl #4
        ldp     x1, x2, [x9]
        mov     x0, x24
        bl      qc_widen
        add     x24, x24, #1
        b       7b
71:     ldr     x24, [sp], #16
        add     x24, x24, #1
        b       6b
8:      mov     x0, x20
        bl      qc_rule
        mov     x0, x23
        mov     x1, x20
        bl      qc_line
        mov     x0, x20
        bl      qc_rule
        cbz     x22, 99f
        mov     x24, #0
81:     cmp     x24, x22
        b.hs    82f
        ldr     x0, [x21, x24, lsl #3]
        mov     x1, x20
        bl      qc_line
        add     x24, x24, #1
        b       81b
82:     mov     x0, x20
        bl      qc_rule
        b       99f
.Lqc_changed:
        cmp     x9, #SK_DELETE
        b.hi    9f
        out     "\n   \033[44;37m INFO \033[0m "
        mov     x0, x22
        bl      out_u64
        out     " row"
        cmp     x22, #1
        b.eq    81f
        mov     w0, #'s'
        bl      out_char
81:     out     " changed.\n\n"
        b       99f
9:      out     "\n   \033[44;37m INFO \033[0m Statement executed.\n\n"
99:     restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_split(x0 sql, x1 len) -> x0 = how many statements: each one's text, without its ';' and the
// blanks around it, and its highest ? number, go to qc_stmts. A ';' inside a string, a quoted
// name or a comment does not end a statement; one with only blanks and comments is no statement.
fn qc_split
        save    x19, x20
        save    x21, x22
        save    x23, x24
        la      x9, qc_nstmt
        str     xzr, [x9]
        add     x20, x0, x1             // the end
        mov     x21, x0                 // the cursor
        mov     x22, x0                 // the statement's start
        mov     x23, #0                 // 1: it has more than blanks and comments
        mov     x24, #0                 // its highest parameter
1:      cmp     x21, x20
        b.hs    .Lsp_end
        ldrb    w9, [x21]
        cmp     w9, #' '
        b.eq    .Lsp_skip
        sub     w10, w9, #9             // \t \n \v \f \r
        cmp     w10, #4
        b.ls    .Lsp_skip
        add     x11, x21, #1            // the next character
        cmp     w9, #'-'
        b.ne    3f
        cmp     x11, x20
        b.hs    .Lsp_tok
        ldrb    w10, [x11]
        cmp     w10, #'-'
        b.ne    .Lsp_tok
2:      add     x21, x21, #1            // -- to the end of the line
        cmp     x21, x20
        b.hs    1b
        ldrb    w10, [x21]
        cmp     w10, #'\n'
        b.ne    2b
        b       1b
3:      cmp     w9, #'/'
        b.ne    5f
        cmp     x11, x20
        b.hs    .Lsp_tok
        ldrb    w10, [x11]
        cmp     w10, #'*'
        b.ne    .Lsp_tok
        add     x21, x21, #2
4:      cmp     x21, x20                // /* to */
        b.hs    1b
        ldrb    w10, [x21]
        add     x21, x21, #1
        cmp     w10, #'*'
        b.ne    4b
        cmp     x21, x20
        b.hs    1b
        ldrb    w10, [x21]
        cmp     w10, #'/'
        b.ne    4b
        add     x21, x21, #1
        b       1b
5:      mov     w12, w9                 // ' " ` [: to the closing one ('' inside is two strings)
        cmp     w9, #'\''
        b.eq    51f
        cmp     w9, #'"'
        b.eq    51f
        cmp     w9, #'`'
        b.eq    51f
        cmp     w9, #'['
        b.ne    7f
        mov     w12, #']'
51:     mov     x23, #1
        mov     x21, x11
6:      cmp     x21, x20
        b.hs    1b
        ldrb    w10, [x21]
        add     x21, x21, #1
        cmp     w10, w12
        b.ne    6b
        b       1b
7:      cmp     w9, #'?'                // ? is the highest so far plus one, ?NNN is NNN
        b.ne    9f
        mov     x23, #1
        mov     x21, x11
        mov     x13, #0
        mov     x14, #0                 // digits
        mov     x15, #10
8:      cmp     x21, x20
        b.hs    81f
        ldrb    w10, [x21]
        sub     w10, w10, #'0'
        cmp     w10, #9
        b.hi    81f
        madd    x13, x13, x15, x10
        add     x14, x14, #1
        add     x21, x21, #1
        b       8b
81:     add     x10, x24, #1
        cmp     x14, #0
        csel    x13, x10, x13, eq
        cmp     x13, x24
        csel    x24, x13, x24, hi
        b       1b
9:      cmp     w9, #';'
        b.ne    .Lsp_tok
        cbz     x23, 91f
        mov     x0, x22
        mov     x1, x21
        mov     x2, x24
        bl      qc_emit
91:     add     x21, x21, #1
        mov     x22, x21
        mov     x23, #0
        mov     x24, #0
        b       1b
.Lsp_tok:
        mov     x23, #1
.Lsp_skip:
        add     x21, x21, #1
        b       1b
.Lsp_end:
        cbz     x23, 1f
        mov     x0, x22
        mov     x1, x20
        mov     x2, x24
        bl      qc_emit
1:      la      x9, qc_nstmt
        ldr     x0, [x9]
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// qc_emit(x0 start, x1 end, x2 parameters): one more statement, its blanks trimmed off. It has a
// character that is not blank, so neither loop runs off it.
fn qc_emit
1:      ldrb    w9, [x0]
        bl      qc_blank
        cbz     x10, 2f
        add     x0, x0, #1
        b       1b
2:      ldrb    w9, [x1, #-1]
        bl      qc_blank
        cbz     x10, 3f
        sub     x1, x1, #1
        b       2b
3:      la      x9, qc_nstmt
        ldr     x10, [x9]
        cmp     x10, #QC_MAXS
        b.hs    9f
        la      x11, qc_stmts
        mov     x12, #24
        madd    x11, x10, x12, x11
        sub     x1, x1, x0
        stp     x0, x1, [x11]
        str     x2, [x11, #16]
        add     x10, x10, #1
        str     x10, [x9]
        ret_fn
9:      sq_error "db:query runs at most 16384 statements at a time."

// qc_blank(w9 character) -> x10 = 1 for a space, tab, newline, vertical tab, form feed or return
leaf qc_blank
        sub     w10, w9, #9
        cmp     w10, #4
        mov     w10, #' '
        ccmp    w9, w10, #4, hi
        cset    x10, eq
        ret

controller DbQueryCommand_handle
        save    x19, x20
        save    x21, x22
        mov     x0, #2
        bl      qc_arg
        cbnz    x0, 1f
        bl      error_begin
        out     "Not enough arguments (missing: \"sql\")."
        bl      error_end
        mov     x0, #0
        b       99f
1:      mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // bindings: the rest of the arguments, as text
2:      cmp     x21, #QC_MAXB
        b.hs    3f
        add     x0, x21, #3
        bl      qc_arg
        cbz     x0, 3f
        la      x9, qc_binds
        add     x9, x9, x21, lsl #5
        mov     x10, #SV_TEXT
        str     x10, [x9, #SV_type]
        stp     x0, x1, [x9, #SV_i]
        add     x21, x21, #1
        b       2b
3:      mov     x0, x19
        mov     x1, x20
        bl      qc_split
        cmp     x0, #1
        b.hi    .Lqc_script
        mov     x0, x19                 // one statement: as it was given, every binding its own
        mov     x1, x20
        la      x2, qc_binds
        mov     x3, x21
        bl      qc_one
        mov     x0, #0
        b       99f

        // A script: the statements in turn, as sqlite3 runs them from a file. One that fails
        // prints its error and the rest still run; the exit code is then 1. The registers do not
        // survive a throw into the catch, so the loop keeps its place in memory.
.Lqc_script:
        la      x9, qc_nb
        str     x21, [x9]
        la      x9, qc_bi
        str     xzr, [x9]
        la      x9, qc_i
        str     xzr, [x9]
        la      x9, qc_failed
        str     xzr, [x9]
.Lqc_next:
        la      x9, qc_i
        ldr     x19, [x9]
        la      x10, qc_nstmt
        ldr     x10, [x10]
        cmp     x19, x10
        b.hs    .Lqc_done
        add     x11, x19, #1
        str     x11, [x9]
        la      x9, qc_stmts
        mov     x12, #24
        madd    x20, x19, x12, x9
        la      x9, qc_nb               // its bindings: as many as its highest ?, and the last
        ldr     x13, [x9]               // statement takes the rest
        la      x9, qc_bi
        ldr     x14, [x9]
        sub     x15, x13, x14
        ldr     x16, [x20, #16]
        cmp     x11, x10
        b.eq    4f
        cmp     x16, x15
        csel    x15, x16, x15, lo
4:      la      x9, qc_binds
        add     x2, x9, x14, lsl #5
        mov     x3, x15
        add     x14, x14, x15
        la      x9, qc_bi
        str     x14, [x9]
        ldp     x0, x1, [x20]
        la      x9, catch_sp            // try {
        mov     x10, sp
        stp     x10, x29, [x9]
        adr     x10, .Lqc_caught
        la      x9, catch_pc
        str     x10, [x9]
        bl      qc_one
        la      x9, catch_pc            // }
        str     xzr, [x9]
        mov     x0, #1
        bl      out_flush
        b       .Lqc_next
.Lqc_caught:                            // catch: the statement undid itself (an open transaction
        bti     j                       // stays open), and its error goes to stderr
        bl      out_reset
        out     "\n   ERROR  "
        la      x9, abort_message
        ldp     x0, x1, [x9]
        cbz     x0, 5f
        bl      out_bytes
        out     "\n\n   "
5:      bl      render_summary_text
        out     "\n\n"
        mov     x0, #2
        bl      out_flush
        la      x9, abort_message
        stp     xzr, xzr, [x9]
        la      x9, abort_field
        stp     xzr, xzr, [x9]
        la      x9, qc_failed
        mov     x10, #1
        str     x10, [x9]
        b       .Lqc_next
.Lqc_done:
        bl      db_request_end          // as sqlite3 closing the file: an open transaction is
        la      x9, qc_failed           // rolled back
        ldr     x0, [x9]
99:     restore x21, x22
        restore x19, x20
        ret_fn
