// framework/src/Database/SQLite/Constraint.s
//
// CHECK and FOREIGN KEY constraints, enforced as SQLite enforces them (lang_createtable.html,
// foreignkeys.html):
//
//   CHECK        each expression is evaluated for the row about to be written, after NOT NULL
//                and before the rowid and UNIQUE checks. False (not NULL) fails the statement
//                with "CHECK constraint failed: <name>", where an unnamed constraint's name is
//                its expression as written.
//   FOREIGN KEY  while PRAGMA foreign_keys is on (the framework turns it on unless
//                DB_FOREIGN_KEYS says otherwise, as Laravel does), a child row needs its parent
//                row, and deleting or changing a parent key runs the ON DELETE or ON UPDATE
//                action: NO ACTION, RESTRICT, CASCADE, SET NULL or SET DEFAULT.
//
// Violations are counted as fkey.c counts them. A statement adds one for each child row it
// leaves without a parent and takes one away for each it puts right, and fails with "FOREIGN KEY
// constraint failed" if any are left when it ends. A DEFERRABLE INITIALLY DEFERRED constraint
// counts for the transaction instead: COMMIT fails while any are left, and the transaction stays
// open. RESTRICT fails at once, when a parent row that has children is deleted or its key
// changed. CASCADE, SET NULL and SET DEFAULT change the child rows after the parent row is
// written, through the same code as DELETE and UPDATE, so the child table's own constraints and
// foreign keys apply in turn.
//
// A parent key is the parent table's INTEGER PRIMARY KEY, or columns with a UNIQUE index (the
// PRIMARY KEY when REFERENCES names no columns); anything else is a "foreign key mismatch".
// Child rows are found through an index whose first columns are the child columns, or by reading
// the child table.
//
// CREATE TABLE hands its constraints over through px_cons_*. A CHECK or DEFAULT expression the
// expression parser cannot read leaves the table read-only rather than unreadable.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

// The parser's token, as Parser.s lays it out
        .set TKF_ptr, 8
        .set TKF_prev, 56
        .set TKF_SIZE, 64
        .set OP_LP, 0x28
        .set OP_RP, 0x29
        .set OP_COMMA, 0x2c

        .set PC_MAXFK, 64               // foreign keys in one table
        .set PC_MAXCK, 64               // CHECK constraints in one table
        .set FK_KEYMAX, 0x10000
        .set FK_MAXDEPTH, 1000          // SQLITE_MAX_TRIGGER_DEPTH: actions nest no deeper

        .if CK_SIZE != 32
        .error "ck_row indexes CHECK constraints with lsl #5"
        .endif
        .if AS_SIZE != 32
        .error "fk_set_stmt indexes assignments with lsl #5"
        .endif

// A row kept for the actions that run once it is written (fk_after)
        .set HF_tb, 0
        .set HF_kind, 8                 // 1 DELETE, 2 UPDATE
        .set HF_old, 16                 // the row as it was, copied, and its rowid
        .set HF_oldrowid, 24
        .set HF_new, 32                 // UPDATE: the row as it is now
        .set HF_newrowid, 40
        .set HF_SIZE, 48

        .bss
        .balign 16
        .global fk_count, fk_deferred, fk_state, fk_hold, ck_anon
fk_count:       .skip 8                 // the statement's violations
fk_deferred:    .skip 8                 // the transaction's, of deferred constraints
fk_state:       .skip 8                 // 0 not read yet, 1 enforced, 2 not
fk_hold:        .skip 8                 // the HF frame fk_after acts on, or 0
ck_anon:        .skip 8                 // 1: ck_row fails without the name (ALTER TABLE ADD COLUMN)
        .global ck_soft
ck_soft:        .skip 8                 // 1: ck_row returns instead of failing, and sets it to 2
fk_depth:       .skip 8
fk_vec:         .skip 24                // the rowids fk_children collects: array, count, capacity
fk_scan:        .skip 32                // fk_scan_cb's foreign key, table, 1 to skip a rowid, it
pc_cname:       .skip 16                // CONSTRAINT name, and where the constraint it names starts
pc_cname_at:    .skip 8
pc_nfk:         .skip 8
pc_nck:         .skip 8
pc_npk:         .skip 8
pc_tablefk:     .skip 8                 // 1 while FOREIGN KEY (columns) REFERENCES is read
pc_lenient:     .skip 8
pc_pk:          .skip 8 * SQ_MAXIDXCOL
pc_mark:        .skip TKF_SIZE
pc_tmp:         .skip TKF_SIZE
pc_jmp:         .skip 8 * 14
        .balign 16
fk_kv:          .skip SV_SIZE * (SQ_MAXIDXCOL + 1)
fk_kv2:         .skip SV_SIZE * (SQ_MAXIDXCOL + 1)
ck_val:         .skip SV_SIZE
fk_rowbuf:      .skip SV_SIZE * (SQ_MAXCOL + 1)
ck_save:        .skip SV_SIZE * (SQ_MAXCOL + 1)
fk_key:         .skip FK_KEYMAX
pc_fk:          .skip FK_SIZE * PC_MAXFK
pc_ck:          .skip CK_SIZE * PC_MAXCK

        .section .rodata
fk_off_words:                           // DB_FOREIGN_KEYS values Laravel reads as off
        .byte 5
        .ascii "false"
        .byte 7
        .ascii "(false)"
        .byte 1
        .ascii "0"
        .byte 4
        .ascii "null"
        .byte 6
        .ascii "(null)"
        .byte 5
        .ascii "empty"
        .byte 7
        .ascii "(empty)"
        .byte 0

        .text

        .macro  accept text
        lit     x0, x1, "\text"
        bl      px_accept
        .endm

        .macro  expect text
        lit     x0, x1, "\text"
        bl      px_expect
        .endm

// ---------------------------------------------------------------------------------------------
// CREATE TABLE
// ---------------------------------------------------------------------------------------------

// px_cons_reset(): a CREATE TABLE starts; no constraint is read yet
fn px_cons_reset
        la      x9, pc_nfk
        str     xzr, [x9]
        la      x9, pc_nck
        str     xzr, [x9]
        la      x9, pc_npk
        str     xzr, [x9]
        la      x9, pc_cname_at
        str     xzr, [x9]
        la      x9, pc_tablefk
        str     xzr, [x9]
        ret_fn

// px_cname_set(x0 name, x1 len): CONSTRAINT name, just read. It names the constraint that starts
// at the current token.
fn px_cname_set
        la      x9, pc_cname
        stp     x0, x1, [x9]
        la      x0, pc_tmp
        bl      px_mark
        la      x9, pc_tmp
        ldr     x10, [x9, #TKF_ptr]
        la      x9, pc_cname_at
        str     x10, [x9]
        ret_fn

// px_note_pk(x0 count, x1 columns): the PRIMARY KEY, in its own column order
fn px_note_pk
        la      x9, pc_npk
        str     x0, [x9]
        lsl     x2, x0, #3
        la      x0, pc_pk
        bl      memcpy
        ret_fn

// px_soft_group() -> x0 = the expression in the parentheses at the current token, or 0 when the
// expression parser cannot read it; the group is consumed either way. x1, x2 = the text inside
// the parentheses, without the spaces around it.
fn px_soft_group
        save    x19, x20
        la      x0, pc_mark             // at "("
        bl      px_mark
        mov     x0, #OP_LP
        bl      px_expectop
        la      x9, px_lenient          // an error comes back here, whatever the caller does with them
        ldr     x10, [x9]
        la      x11, pc_lenient
        str     x10, [x11]
        mov     x10, #1
        str     x10, [x9]
        la      x0, pc_jmp
        la      x1, px_jmp
        mov     x2, #(8 * 14)
        bl      memcpy
        la      x0, px_jmp
        bl      px_setjmp
        cbnz    x0, 8f
        bl      px_expr
        mov     x19, x0
        mov     x0, #OP_RP
        bl      px_expectop
        bl      .Lsg_restore
        b       9f
8:      bl      .Lsg_restore
        la      x0, pc_mark
        bl      px_back
        bl      px_skip_group
        mov     x19, #0
9:      la      x0, pc_tmp              // the text: after "(" to before ")"
        bl      px_mark
        la      x9, pc_mark
        ldr     x1, [x9, #TKF_ptr]
        add     x1, x1, #1
        la      x9, pc_tmp
        ldr     x2, [x9, #TKF_prev]
        sub     x2, x2, #1
1:      cmp     x1, x2
        b.hs    3f
        ldrb    w9, [x1]
        cmp     w9, #' '
        b.hi    2f
        add     x1, x1, #1
        b       1b
2:      ldrb    w9, [x2, #-1]
        cmp     w9, #' '
        b.hi    3f
        sub     x2, x2, #1
        b       2b
3:      sub     x2, x2, x1
        mov     x0, x19
        restore x19, x20
        ret_fn
.Lsg_restore:   // the caller's error handling back
        la      x9, pc_lenient
        ldr     x10, [x9]
        la      x9, px_lenient
        str     x10, [x9]
        la      x0, px_jmp
        la      x1, pc_jmp
        mov     x2, #(8 * 14)
        b       memcpy

// px_check(): CHECK (expr), at CHECK
fn px_check
        save    x19, x20
        la      x0, pc_tmp
        bl      px_mark
        la      x9, pc_tmp
        ldr     x9, [x9, #TKF_ptr]
        la      x10, pc_cname_at
        ldr     x10, [x10]
        cmp     x9, x10
        cset    x19, eq                 // CONSTRAINT name CHECK: it has a name
        bl      px_next
        bl      px_soft_group
        cbz     x0, 7f
        mov     x20, x0
        la      x9, pc_nck
        ldr     x10, [x9]
        cmp     x10, #PC_MAXCK
        b.hs    .Lpk_many
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, pc_ck
        add     x9, x9, x10, lsl #5
        cbz     x19, 1f
        la      x10, pc_cname
        ldp     x1, x2, [x10]
1:      stp     x1, x2, [x9, #CK_name]
        stp     x20, xzr, [x9, #CK_expr]
        b       9f
7:      mov     x0, #TBF_READONLY
        lit     x1, x2, "a CHECK constraint this driver cannot evaluate"
        bl      px_why
9:      restore x19, x20
        ret_fn
.Lpk_many:
        lit     x0, x1, "too many CHECK constraints"
        bl      px_fail

// px_fk_action() -> x0 = FKA_*: SET NULL, SET DEFAULT, CASCADE, RESTRICT or NO ACTION
fn px_fk_action
        accept  "SET"
        cbz     x0, 2f
        accept  "NULL"
        mov     x9, #FKA_SETNULL
        cbnz    x0, 8f
        expect  "DEFAULT"
        mov     x9, #FKA_SETDEFAULT
        b       8f
2:      accept  "CASCADE"
        mov     x9, #FKA_CASCADE
        cbnz    x0, 8f
        accept  "RESTRICT"
        mov     x9, #FKA_RESTRICT
        cbnz    x0, 8f
        expect  "NO"
        expect  "ACTION"
        mov     x9, #FKA_NONE
8:      mov     x0, x9
        ret_fn

// px_references(x0 count, x1 child columns): after REFERENCES: table [(columns)], then any of
// ON DELETE action, ON UPDATE action, MATCH name, [NOT] DEFERRABLE [INITIALLY DEFERRED|IMMEDIATE]
fn px_references
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x20, x0
        mov     x21, x1
        la      x9, pc_nfk
        ldr     x10, [x9]
        cmp     x10, #PC_MAXFK
        b.hs    .Lpr_many
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, pc_fk
        mov     x11, #FK_SIZE
        madd    x19, x10, x11, x9
        mov     x0, x19
        mov     w1, #0
        mov     x2, #FK_SIZE
        bl      memset
        str     x20, [x19, #FK_n]
        add     x0, x19, #FK_cols
        mov     x1, x21
        lsl     x2, x20, #3
        bl      memcpy
        bl      px_name
        stp     x0, x1, [x19, #FK_parent]
        mov     x0, #OP_LP
        bl      px_acceptop
        cbz     x0, 3f
        mov     x22, #0                 // the parent's columns
1:      bl      px_name
        cmp     x22, #SQ_MAXIDXCOL
        b.hs    .Lpr_count
        add     x9, x19, #FK_pnames
        add     x9, x9, x22, lsl #4
        stp     x0, x1, [x9]
        add     x22, x22, #1
        mov     x0, #OP_COMMA
        bl      px_acceptop
        cbnz    x0, 1b
        mov     x0, #OP_RP
        bl      px_expectop
        mov     x9, #1
        str     x9, [x19, #FK_named]
        cmp     x22, x20
        b.ne    .Lpr_count
3:      accept  "ON"
        cbz     x0, 5f
        accept  "DELETE"
        mov     x23, #FK_ondel
        cbnz    x0, 4f
        expect  "UPDATE"
        mov     x23, #FK_onupd
4:      bl      px_fk_action
        str     x0, [x19, x23]
        b       3b
5:      accept  "MATCH"
        cbz     x0, 6f
        bl      px_name
        b       3b
6:      la      x0, pc_tmp              // NOT may be NOT NULL, which is not ours
        bl      px_mark
        accept  "NOT"
        mov     x22, x0
        accept  "DEFERRABLE"
        cbnz    x0, 7f
        la      x0, pc_tmp
        bl      px_back
        b       9f
7:      accept  "INITIALLY"
        cbz     x0, 3b
        accept  "DEFERRED"
        cbnz    x0, 8f
        expect  "IMMEDIATE"
        b       3b
8:      cmp     x22, #0                 // NOT DEFERRABLE INITIALLY DEFERRED is immediate
        cset    x9, eq
        str     x9, [x19, #FK_defer]
        b       3b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpr_many:
        lit     x0, x1, "too many foreign keys"
        bl      px_fail
.Lpr_count:
        la      x9, pc_tablefk
        ldr     x9, [x9]
        cbnz    x9, 1f
        bl      px_err_start
        lit     x1, x2, "foreign key on "
        bl      sq_append
        la      x9, px_cols
        ldr     x10, [x21]
        mov     x11, #CO_SIZE
        madd    x9, x10, x11, x9
        ldp     x1, x2, [x9, #CO_name]
        bl      fk_app
        lit     x1, x2, " should reference only one column of table "
        bl      sq_append
        ldp     x1, x2, [x19, #FK_parent]
        bl      fk_app
        bl      px_err_end
1:      lit     x0, x1, "number of columns in foreign key does not match the number of columns in the referenced table"
        bl      px_fail

// px_foreign_key(): after FOREIGN KEY: (columns) REFERENCES ...
fn px_foreign_key
        save    x19, x20
        save    x21, x22
        sub     sp, sp, #(8 * SQ_MAXIDXCOL)
        mov     x19, #0
        mov     x0, #OP_LP
        bl      px_expectop
1:      bl      px_name
        mov     x20, x0
        mov     x21, x1
        bl      px_find_col
        tbnz    x0, #63, .Lpf_unknown
        cmp     x19, #SQ_MAXIDXCOL
        b.hs    .Lpf_many
        str     x0, [sp, x19, lsl #3]
        add     x19, x19, #1
        mov     x0, #OP_COMMA
        bl      px_acceptop
        cbnz    x0, 1b
        mov     x0, #OP_RP
        bl      px_expectop
        expect  "REFERENCES"
        mov     x9, #1
        la      x10, pc_tablefk
        str     x9, [x10]
        mov     x0, x19
        mov     x1, sp
        bl      px_references
        la      x10, pc_tablefk
        str     xzr, [x10]
        add     sp, sp, #(8 * SQ_MAXIDXCOL)
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpf_unknown:
        bl      px_err_start
        lit     x1, x2, "unknown column \""
        bl      sq_append
        mov     x1, x20
        mov     x2, x21
        bl      fk_app
        lit     x1, x2, "\" in foreign key definition"
        bl      sq_append
        bl      px_err_end
.Lpf_many:
        lit     x0, x1, "too many columns in a key"
        bl      px_fail

// px_cons_store(x0 table): the constraints read since px_cons_reset, into the table
fn px_cons_store
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x9, pc_nfk
        ldr     x20, [x9]
        str     x20, [x19, #TB_nfk]
        cbz     x20, 2f
        mov     x9, #FK_SIZE
        mul     x0, x20, x9
        bl      px_alloc_raw
        str     x0, [x19, #TB_fk]
        la      x1, pc_fk
        mov     x9, #FK_SIZE
        mul     x2, x20, x9
        bl      memcpy
        ldr     x9, [x19, #TB_fk]
        mov     x10, #0
1:      str     x19, [x9, #FK_child]
        add     x9, x9, #FK_SIZE
        add     x10, x10, #1
        cmp     x10, x20
        b.lo    1b
2:      la      x9, pc_nck
        ldr     x20, [x9]
        str     x20, [x19, #TB_nchk]
        cbz     x20, 3f
        lsl     x0, x20, #5
        bl      px_alloc_raw
        str     x0, [x19, #TB_chk]
        la      x1, pc_ck
        lsl     x2, x20, #5
        bl      memcpy
3:      la      x9, pc_npk
        ldr     x20, [x9]
        str     x20, [x19, #TB_npk]
        cbz     x20, 9f
        lsl     x0, x20, #3
        bl      px_alloc_raw
        str     x0, [x19, #TB_pk]
        la      x1, pc_pk
        lsl     x2, x20, #3
        bl      memcpy
9:      restore x21, x22
        restore x19, x20
        ret_fn

// fk_link(): the schema is read. Each foreign key finds its parent table and joins the list of
// those that reference it (TB_refs, FK_nextref).
fn fk_link
        save    x19, x20
        save    x21, x22
        la      x9, sc_tables
        ldr     x19, [x9]
1:      cbz     x19, 9f
        ldr     x20, [x19, #TB_nfk]
        ldr     x21, [x19, #TB_fk]
2:      cbz     x20, 3f
        ldp     x0, x1, [x21, #FK_parent]
        bl      sc_table
        cbz     x0, 21f
        ldr     x9, [x0, #TB_flags]
        tst     x9, #TBF_SYSTEM
        b.eq    20f
        mov     x0, #0                  // sqlite_schema is nobody's parent
        b       21f
20:     ldr     x9, [x0, #TB_refs]
        str     x9, [x21, #FK_nextref]
        str     x21, [x0, #TB_refs]
21:     str     x0, [x21, #FK_ptab]
        add     x21, x21, #FK_SIZE
        sub     x20, x20, #1
        b       2b
3:      ldr     x19, [x19, #TB_next]
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// CHECK
// ---------------------------------------------------------------------------------------------

// ck_row(x0 table, x1 values, x2 rowid): the table's CHECK constraints, for a row about to be
// written (wr_check). They are resolved against the table the first time. The row goes into
// ex_row, which the expressions read, and what ex_row held is put back after.
fn ck_row
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #TB_ncols]
        ldr     x23, [x19, #TB_chk]
        ldr     x24, [x19, #TB_nchk]
        ldr     x9, [x23, #CK_ready]
        cbnz    x9, 2f
        la      x9, rs_tb
        ldr     x25, [x9]
        str     x19, [x9]
        la      x9, rs_qual
        ldp     x10, x11, [x9]
        stp     x10, x11, [sp, #-16]!
        ldp     x10, x11, [x19, #TB_name]
        stp     x10, x11, [x9]
        mov     x26, #0
1:      cmp     x26, x24
        b.hs    11f
        add     x9, x23, x26, lsl #5
        ldr     x0, [x9, #CK_expr]
        bl      rs_expr
        add     x26, x26, #1
        b       1b
11:     mov     x9, #1
        str     x9, [x23, #CK_ready]
        la      x9, rs_qual
        ldp     x10, x11, [sp], #16
        stp     x10, x11, [x9]
        la      x9, rs_tb
        str     x25, [x9]
2:      la      x0, ck_save
        la      x1, ex_row
        add     x2, x22, #1
        lsl     x2, x2, #5
        bl      memcpy
        la      x0, ex_row
        mov     x1, x20
        lsl     x2, x22, #5
        bl      memcpy
        la      x9, ex_row
        mov     x10, #SV_INT
        add     x11, x9, x22, lsl #5
        stp     x10, x21, [x11]
        stp     xzr, xzr, [x11, #16]
        ldr     x12, [x19, #TB_ipk]
        tbnz    x12, #63, 3f
        add     x11, x9, x12, lsl #5
        stp     x10, x21, [x11]
        stp     xzr, xzr, [x11, #16]
3:      mov     x26, #0
4:      cmp     x26, x24
        b.hs    8f
        add     x25, x23, x26, lsl #5
        ldr     x0, [x25, #CK_expr]
        la      x1, ck_val
        bl      ex_eval
        la      x0, ck_val
        bl      sv_truth
        cbz     x0, .Lck_fail           // NULL passes
        add     x26, x26, #1
        b       4b
8:      la      x0, ex_row
        la      x1, ck_save
        add     x2, x22, #1
        lsl     x2, x2, #5
        bl      memcpy
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lck_fail:
        la      x9, ck_soft             // INSERT OR IGNORE asks first (Upsert.s)
        ldr     x10, [x9]
        cbz     x10, 0f
        mov     x10, #2
        str     x10, [x9]
        b       8b
0:      la      x0, px_msg
        lit     x1, x2, "SQLSTATE[23000]: Integrity constraint violation: 19 CHECK constraint failed"
        bl      sq_append
        la      x9, ck_anon
        ldr     x9, [x9]
        cbnz    x9, 1f
        lit     x1, x2, ": "
        bl      sq_append
        ldp     x1, x2, [x25, #CK_name]
        bl      fk_app
1:      la      x1, px_msg
        sub     x1, x0, x1
        la      x0, px_msg
        bl      sq_fail

// ---------------------------------------------------------------------------------------------
// Foreign keys: pieces
// ---------------------------------------------------------------------------------------------

// fk_app(x0 cursor, x1 text, x2 len) -> x0: sq_append, at most 200 bytes of it
fn fk_app
        cmp     x2, #200
        mov     x9, #200
        csel    x2, x2, x9, ls
        bl      sq_append
        ret_fn

// fk_enabled() -> x0 = 1 if foreign keys are enforced: as PRAGMA foreign_keys last set it, or
// as DB_FOREIGN_KEYS says (unset, or anything Laravel does not read as false, null or empty: on)
fn fk_enabled
        save    x19, x20
        save    x21, x22
        la      x9, fk_state
        ldr     x19, [x9]
        cbnz    x19, 8f
        mov     x19, #1
        lit     x0, x1, "DB_FOREIGN_KEYS"
        bl      env
        cbz     x0, 7f
        mov     x20, x0
        mov     x21, x1
        cbz     x21, 6f
        la      x22, fk_off_words
1:      ldrb    w3, [x22], #1
        cbz     w3, 7f
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        add     x22, x22, x3
        bl      memieq
        cbz     x0, 1b
6:      mov     x19, #2
7:      la      x9, fk_state
        str     x19, [x9]
8:      cmp     x19, #1
        cset    x0, eq
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_counter(x0 foreign key) -> x0 = the counter its violations go to: the transaction's for a
// deferred constraint inside one, the statement's otherwise
fn fk_counter
        ldr     x9, [x0, #FK_defer]
        la      x0, fk_count
        cbz     x9, 1f
        la      x10, tx_open
        ldr     x10, [x10]
        cbz     x10, 1f
        la      x0, fk_deferred
1:      ret_fn

// fk_fail(): "FOREIGN KEY constraint failed". Never returns.
fn fk_fail
        sq_error "SQLSTATE[23000]: Integrity constraint violation: 19 FOREIGN KEY constraint failed"

// fk_stmt_end(): a statement that counted violations ends (db_statement, when fk_count is not 0)
fn fk_stmt_end
        la      x9, fk_count
        ldr     x10, [x9]
        str     xzr, [x9]
        cmp     x10, #0
        b.gt    1f
        ret_fn
1:      bl      fk_fail

// fk_reset(): from the exception handler. The statement is gone, and its count with it.
fn fk_reset
        la      x9, fk_count
        str     xzr, [x9]
        la      x9, fk_hold
        str     xzr, [x9]
        la      x9, fk_depth
        str     xzr, [x9]
        la      x9, ck_anon
        str     xzr, [x9]
        la      x9, ck_soft
        str     xzr, [x9]
        la      x9, up_xtb              // excluded.* (Upsert.s)
        str     xzr, [x9]
        ret_fn

// fk_refuse(x0 table, x1 text, x2 len): "this driver cannot <text><table> because of <why>"
fn fk_refuse
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: this driver cannot "
        bl      sq_append
        mov     x1, x20
        mov     x2, x21
        bl      sq_append
        ldp     x1, x2, [x19, #TB_name]
        bl      fk_app
        lit     x1, x2, " because of "
        bl      sq_append
        ldp     x1, x2, [x19, #TB_why]
        bl      fk_app
        la      x1, px_msg
        sub     x1, x0, x1
        la      x0, px_msg
        bl      sq_fail

// fk_get(x0 dst, x1 table, x2 values, x3 rowid, x4 column): values[column] into dst, or the
// rowid for the INTEGER PRIMARY KEY and for column ncols
fn fk_get
        ldr     x9, [x1, #TB_ipk]
        cmp     x4, x9
        b.eq    1f
        ldr     x9, [x1, #TB_ncols]
        cmp     x4, x9
        b.eq    1f
        add     x2, x2, x4, lsl #5
        svcopy  x0, x2
        ret_fn
1:      mov     x9, #SV_INT
        stp     x9, x3, [x0]
        stp     xzr, xzr, [x0, #16]
        ret_fn

// fk_aff(x0 table, x1 column) -> x0 = the column's affinity (INTEGER for the rowid)
fn fk_aff
        ldr     x9, [x0, #TB_ncols]
        cmp     x1, x9
        b.hs    1f
        ldr     x9, [x0, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x1, x10, x9
        ldr     x0, [x9, #CO_aff]
        ret_fn
1:      mov     x0, #AFF_INTEGER
        ret_fn

// fk_mustbeint(x0 value) -> x0 = 1 and x1 = the value as an integer, or x0 = 0 if it is not one
// (OP_MustBeInt: no rowid can equal it)
fn fk_mustbeint
        save    x19, x20
        mov     x19, x0
        mov     x1, #AFF_INTEGER
        bl      sv_affinity_cmp
        mov     x0, x19
        bl      sv_real_to_int
        ldr     x9, [x19, #SV_type]
        cmp     x9, #SV_INT
        cset    x0, eq
        ldr     x1, [x19, #SV_i]
        restore x19, x20
        ret_fn

// fk_key_of(x0 values, x1 count) -> x0 = their record (in fk_key, or the arena when larger),
// x1 = its bytes: an index key to seek
fn fk_key_of
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        bl      rec_size
        mov     x9, #FK_KEYMAX
        cmp     x0, x9
        la      x21, fk_key
        b.ls    1f
        bl      arena_alloc
        mov     x21, x0
1:      mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        bl      rec_encode
        mov     x1, x0
        mov     x0, x21
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_push(x0 rowid): onto fk_vec
fn fk_push
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x20, fk_vec
        ldp     x9, x10, [x20]
        ldr     x11, [x20, #16]
        cmp     x10, x11
        b.lo    1f
        lsl     x21, x11, #1
        cmp     x21, #64
        mov     x9, #64
        csel    x21, x21, x9, hs
        lsl     x0, x21, #3
        bl      arena_alloc
        mov     x22, x0
        ldp     x1, x2, [x20]
        lsl     x2, x2, #3
        bl      memcpy
        str     x22, [x20]
        str     x21, [x20, #16]
1:      ldp     x9, x10, [x20]
        str     x19, [x9, x10, lsl #3]
        add     x10, x10, #1
        str     x10, [x20, #8]
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_rowcopy(x0 table, x1 values) -> x0 = a copy of the row's ncols + 1 values in the arena,
// TEXT and BLOB bytes included
fn fk_rowcopy
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x19, #TB_ncols]
        add     x21, x21, #1
        lsl     x0, x21, #5
        bl      arena_alloc
        mov     x22, x0
        mov     x1, x20
        lsl     x2, x21, #5
        bl      memcpy
        mov     x23, #0
1:      cmp     x23, x21
        b.hs    9f
        add     x24, x22, x23, lsl #5
        ldr     x9, [x24, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    2f
        ldr     x0, [x24, #SV_n]
        bl      arena_alloc
        ldp     x1, x2, [x24, #SV_i]
        str     x0, [x24, #SV_i]
        bl      memcpy
2:      add     x23, x23, #1
        b       1b
9:      mov     x0, x22
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_differ(x0 table, x1 columns, x2 count, x3 old values, x4 old rowid, x5 new values, x6 new
// rowid) -> x0 = 1 if any of the columns changed (IS NOT)
fn fk_differ
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        mov     x26, #0
1:      cmp     x26, x21
        b.hs    8f
        la      x0, fk_kv
        mov     x1, x19
        mov     x2, x22
        mov     x3, x23
        ldr     x4, [x20, x26, lsl #3]
        bl      fk_get
        la      x0, fk_kv2
        mov     x1, x19
        mov     x2, x24
        mov     x3, x25
        ldr     x4, [x20, x26, lsl #3]
        bl      fk_get
        la      x9, fk_kv
        ldr     x10, [x9, #SV_type]
        la      x9, fk_kv2
        ldr     x11, [x9, #SV_type]
        cbz     x10, 2f
        cbz     x11, 7f
        la      x0, fk_kv
        la      x1, fk_kv2
        bl      sv_cmp
        cbnz    x0, 7f
        b       3f
2:      cbnz    x11, 7f
3:      add     x26, x26, #1
        b       1b
7:      mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Foreign keys: parent and child rows
// ---------------------------------------------------------------------------------------------

// fk_parent_ix(x0 foreign key): the parent key, looked up once: FK_pslots, and FK_pix (the
// UNIQUE index, with FK_imap, or -1 for the rowid). A parent table that is not there, or has no
// such key, is an error, as it is in SQLite.
fn fk_parent_ix
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x9, [x19, #FK_pix]
        cbnz    x9, .Lpi_done
        ldr     x20, [x19, #FK_ptab]
        cbz     x20, .Lpi_notable
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.ne    .Lpi_unusable
        ldr     x21, [x19, #FK_n]
        ldr     x9, [x19, #FK_named]
        cbnz    x9, 2f
        ldr     x9, [x20, #TB_npk]      // no columns named: the PRIMARY KEY
        cmp     x9, x21
        b.ne    .Lpi_mismatch
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    4f
        ldr     x9, [x20, #TB_pk]
        ldr     x10, [x9, x22, lsl #3]
        add     x11, x19, #FK_pslots
        str     x10, [x11, x22, lsl #3]
        add     x22, x22, #1
        b       1b
2:      mov     x22, #0
3:      cmp     x22, x21
        b.hs    4f
        add     x9, x19, #FK_pnames
        add     x9, x9, x22, lsl #4
        ldp     x0, x1, [x9]
        mov     x2, x20
        bl      sc_column
        tbnz    x0, #63, .Lpi_mismatch
        add     x11, x19, #FK_pslots
        str     x0, [x11, x22, lsl #3]
        add     x22, x22, #1
        b       3b
4:      cmp     x21, #1                 // the INTEGER PRIMARY KEY: the rowid
        b.ne    5f
        ldr     x9, [x19, #FK_pslots]
        ldr     x10, [x20, #TB_ipk]
        cmp     x9, x10
        b.ne    5f
        mov     x9, #-1
        str     x9, [x19, #FK_pix]
        b       .Lpi_done
5:      ldr     x22, [x20, #TB_index]   // a UNIQUE index on exactly those columns, in any order
6:      cbz     x22, .Lpi_mismatch
        ldr     x9, [x22, #IX_unique]
        cbz     x9, 8f
        ldr     x9, [x22, #IX_flags]
        cbnz    x9, 8f
        ldr     x9, [x22, #IX_ncols]
        cmp     x9, x21
        b.ne    8f
        mov     x23, #0
7:      cmp     x23, x21
        b.hs    .Lpi_found
        add     x9, x22, #IX_cols
        ldr     x10, [x9, x23, lsl #3]
        mov     x24, #0
71:     cmp     x24, x21
        b.hs    8f
        add     x9, x19, #FK_pslots
        ldr     x11, [x9, x24, lsl #3]
        cmp     x11, x10
        b.eq    72f
        add     x24, x24, #1
        b       71b
72:     add     x9, x19, #FK_imap
        str     x24, [x9, x23, lsl #3]
        add     x23, x23, #1
        b       7b
8:      ldr     x22, [x22, #IX_next]
        b       6b
.Lpi_found:
        str     x22, [x19, #FK_pix]
.Lpi_done:
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lpi_notable:
        bl      px_err_start
        lit     x1, x2, "no such table: main."
        bl      sq_append
        ldp     x1, x2, [x19, #FK_parent]
        bl      fk_app
        bl      px_err_end
.Lpi_unusable:
        mov     x0, x20
        lit     x1, x2, "read "
        bl      fk_refuse
.Lpi_mismatch:
        bl      px_err_start
        lit     x1, x2, "foreign key mismatch - \""
        bl      sq_append
        ldr     x9, [x19, #FK_child]
        ldp     x1, x2, [x9, #TB_name]
        bl      fk_app
        lit     x1, x2, "\" referencing \""
        bl      sq_append
        ldp     x1, x2, [x19, #FK_parent]
        bl      fk_app
        lit     x1, x2, "\""
        bl      sq_append
        bl      px_err_end

// fk_parent_has(x0 foreign key, x1 values, x2 rowid, x3 1 to ignore a row, x4 its rowid) ->
// x0 = 1 if the child row's parent is there, or a child column is NULL (then it needs none).
// The row ignored is one about to change, which SQLite has already taken out of the table.
fn fk_parent_has
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x25, x3
        mov     x26, x4
        ldr     x22, [x19, #FK_n]
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    2f
        la      x0, fk_kv
        add     x0, x0, x23, lsl #5
        ldr     x1, [x19, #FK_child]
        mov     x2, x20
        mov     x3, x21
        add     x9, x19, #FK_cols
        ldr     x4, [x9, x23, lsl #3]
        bl      fk_get
        la      x9, fk_kv
        add     x9, x9, x23, lsl #5
        ldr     x10, [x9, #SV_type]
        cbz     x10, .Lph_yes
        add     x23, x23, #1
        b       1b
2:      ldr     x24, [x19, #FK_pix]
        cmn     x24, #1
        b.ne    3f
        la      x0, fk_kv               // the parent's rowid: an integer, or no row has it
        bl      fk_mustbeint
        cbz     x0, .Lph_no
        mov     x23, x1
        ldr     x9, [x19, #FK_ptab]
        ldr     x0, [x9, #TB_root]
        mov     x2, #0
        bl      bt_seek
        cbz     x1, .Lph_no
        cbz     x25, .Lph_yes
        cmp     x23, x26
        b.eq    .Lph_no
        b       .Lph_yes
3:      mov     x23, #0                 // its UNIQUE index: the values in its order, its affinity
4:      cmp     x23, x22
        b.hs    5f
        add     x9, x19, #FK_imap
        ldr     x10, [x9, x23, lsl #3]
        la      x1, fk_kv
        add     x1, x1, x10, lsl #5
        la      x0, fk_kv2
        add     x0, x0, x23, lsl #5
        svcopy  x0, x1
        ldr     x0, [x19, #FK_ptab]
        add     x9, x24, #IX_cols
        ldr     x1, [x9, x23, lsl #3]
        bl      fk_aff
        mov     x1, x0
        la      x0, fk_kv2
        add     x0, x0, x23, lsl #5
        bl      sv_affinity_store
        add     x23, x23, #1
        b       4b
5:      la      x0, fk_kv2
        mov     x1, x22
        bl      fk_key_of
        mov     x20, x0
        mov     x21, x1
        ldr     x0, [x24, #IX_root]
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        bl      ix_seek
        cbz     x0, .Lph_no
        bl      ix_entry
        mov     x23, x0
        mov     x24, x1
        mov     x2, x0
        mov     x3, x1
        mov     x0, x20
        mov     x1, x21
        mov     x4, x22
        mov     x5, #0
        bl      rec_cmp
        cbnz    x0, .Lph_no
        cbz     x25, .Lph_yes
        mov     x0, x23
        mov     x1, x24
        bl      ix_key_rowid
        cmp     x0, x26
        b.eq    .Lph_no
.Lph_yes:
        mov     x0, #1
        b       9f
.Lph_no:
        mov     x0, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_self(x0 foreign key, x1 values, x2 rowid) -> x0 = 1 if the row is its own parent: a row
// written into a self-referencing table needs no other (fkLookupParent)
fn fk_self
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #FK_child]
        ldr     x9, [x19, #FK_ptab]
        cmp     x9, x22
        b.ne    8f
        ldr     x23, [x19, #FK_n]
        mov     x24, #0
1:      cmp     x24, x23
        b.hs    7f
        la      x0, fk_kv
        mov     x1, x22
        mov     x2, x20
        mov     x3, x21
        add     x9, x19, #FK_cols
        ldr     x4, [x9, x24, lsl #3]
        bl      fk_get
        la      x0, fk_kv2
        mov     x1, x22
        mov     x2, x20
        mov     x3, x21
        add     x9, x19, #FK_pslots
        ldr     x4, [x9, x24, lsl #3]
        bl      fk_get
        la      x0, fk_kv
        la      x1, fk_kv2
        bl      sv_cmp
        cbnz    x0, 8f
        add     x24, x24, #1
        b       1b
7:      mov     x0, #1
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_child_new(x0 foreign key, x1 values, x2 rowid, x3 1 to ignore a row, x4 its rowid): a row
// as it goes into the child table: one violation more if its parent is missing
fn fk_child_new
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        bl      fk_self
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        mov     x4, x23
        bl      fk_parent_has
        cbnz    x0, 9f
        mov     x0, x19
        bl      fk_counter
        ldr     x9, [x0]
        add     x9, x9, #1
        str     x9, [x0]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_child_old(x0 foreign key, x1 values, x2 rowid): a row as it leaves the child table: one
// violation fewer if its parent was missing. With none counted there is nothing to look up.
fn fk_child_old
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      fk_counter
        mov     x22, x0
        ldr     x9, [x22]
        cmp     x9, #0
        b.le    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, #0
        mov     x4, #0
        bl      fk_parent_has
        cbnz    x0, 9f
        ldr     x9, [x22]
        sub     x9, x9, #1
        str     x9, [x22]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// fk_child_ix(x0 foreign key) -> x0 = how the child rows are found, looked up once: an index
// whose first columns are the child columns (FK_cimap maps them), -1 the rowid, -2 none
fn fk_child_ix
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x0, [x19, #FK_cix]
        cbnz    x0, 9f
        ldr     x20, [x19, #FK_child]
        ldr     x21, [x19, #FK_n]
        cmp     x21, #1
        b.ne    1f
        ldr     x9, [x19, #FK_cols]
        ldr     x10, [x20, #TB_ipk]
        cmp     x9, x10
        b.ne    1f
        mov     x0, #-1
        b       8f
1:      ldr     x22, [x20, #TB_index]
2:      cbz     x22, 7f
        ldr     x9, [x22, #IX_flags]
        cbnz    x9, 6f
        ldr     x9, [x22, #IX_ncols]
        cmp     x9, x21
        b.lo    6f
        mov     x23, #0
3:      cmp     x23, x21
        b.hs    5f
        add     x9, x22, #IX_cols
        ldr     x10, [x9, x23, lsl #3]
        mov     x24, #0
4:      cmp     x24, x21
        b.hs    6f
        add     x9, x19, #FK_cols
        ldr     x11, [x9, x24, lsl #3]
        cmp     x11, x10
        b.eq    41f
        add     x24, x24, #1
        b       4b
41:     add     x9, x19, #FK_cimap
        str     x24, [x9, x23, lsl #3]
        add     x23, x23, #1
        b       3b
5:      mov     x0, x22
        b       8f
6:      ldr     x22, [x22, #IX_next]
        b       2b
7:      mov     x0, #-2
8:      str     x0, [x19, #FK_cix]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_children(x0 foreign key, x1 parent values, x2 parent rowid, x3 1 to skip a row, x4 its
// rowid) -> x0 = the rowids of the child rows that reference the parent key, x1 = how many
fn fk_children
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x27, x3
        mov     x28, x4
        la      x9, fk_vec
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        ldr     x22, [x19, #FK_child]
        ldr     x9, [x22, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.ne    .Lfc_unusable
        ldr     x23, [x19, #FK_n]
        ldr     x25, [x19, #FK_ptab]
        mov     x24, #0                 // the key, with the child columns' affinity
1:      cmp     x24, x23
        b.hs    2f
        la      x0, fk_kv
        add     x0, x0, x24, lsl #5
        mov     x1, x25
        mov     x2, x20
        mov     x3, x21
        add     x9, x19, #FK_pslots
        ldr     x4, [x9, x24, lsl #3]
        bl      fk_get
        la      x9, fk_kv
        add     x9, x9, x24, lsl #5
        ldr     x10, [x9, #SV_type]
        cbz     x10, .Lfc_done          // a NULL key has no children
        mov     x0, x22
        add     x9, x19, #FK_cols
        ldr     x1, [x9, x24, lsl #3]
        bl      fk_aff
        mov     x1, x0
        la      x0, fk_kv
        add     x0, x0, x24, lsl #5
        bl      sv_affinity_store
        add     x24, x24, #1
        b       1b
2:      mov     x0, x19
        bl      fk_child_ix
        cmn     x0, #1
        b.eq    .Lfc_rowid
        cmn     x0, #2
        b.eq    .Lfc_scan
        mov     x24, x0                 // the index: the key in its order
        mov     x25, #0
3:      cmp     x25, x23
        b.hs    4f
        add     x9, x19, #FK_cimap
        ldr     x10, [x9, x25, lsl #3]
        la      x1, fk_kv
        add     x1, x1, x10, lsl #5
        la      x0, fk_kv2
        add     x0, x0, x25, lsl #5
        svcopy  x0, x1
        add     x25, x25, #1
        b       3b
4:      la      x0, fk_kv2
        mov     x1, x23
        bl      fk_key_of
        mov     x20, x0
        mov     x21, x1
        ldr     x0, [x24, #IX_root]
        mov     x1, x20
        mov     x2, x21
        mov     x3, x23
        bl      ix_seek
        cbz     x0, .Lfc_done
5:      bl      ix_entry
        mov     x24, x0
        mov     x25, x1
        mov     x2, x0
        mov     x3, x1
        mov     x0, x20
        mov     x1, x21
        mov     x4, x23
        mov     x5, #0
        bl      rec_cmp
        cbnz    x0, .Lfc_done
        mov     x0, x24
        mov     x1, x25
        bl      ix_key_rowid
        cbz     x27, 51f
        cmp     x0, x28
        b.eq    6f
51:     bl      fk_push
6:      bl      ix_next
        cbnz    x0, 5b
        b       .Lfc_done
.Lfc_rowid:
        la      x0, fk_kv
        bl      fk_mustbeint
        cbz     x0, .Lfc_done
        cbz     x27, 1f
        cmp     x1, x28
        b.eq    .Lfc_done
1:      mov     x20, x1
        ldr     x0, [x22, #TB_root]
        mov     x2, #0
        bl      bt_seek
        cbz     x1, .Lfc_done
        mov     x0, x20
        bl      fk_push
        b       .Lfc_done
.Lfc_scan:
        la      x9, fk_scan
        stp     x19, x22, [x9]
        stp     x27, x28, [x9, #16]
        ldr     x0, [x22, #TB_root]
        la      x1, fk_scan_cb
        bl      bt_each
.Lfc_done:
        la      x9, fk_vec
        ldp     x0, x1, [x9]
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfc_unusable:
        mov     x0, x22
        lit     x1, x2, "read "
        bl      fk_refuse

// fk_scan_cb(x0 page, x1 header): bt_each callback: the rows on the leaf whose child columns
// hold the key in fk_kv, onto fk_vec. Payloads are assembled in pl_fetch's buffer 2, so a row
// the caller holds in buffer 0 stays as it is.
fn fk_scan_cb
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
        la      x9, fk_scan
        ldp     x23, x24, [x9]          // the foreign key, the child table
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #2
        bl      pl_fetch
        mov     x25, x2                 // the rowid
        la      x2, fk_rowbuf
        ldr     x3, [x24, #TB_ncols]
        bl      rec_decode
        mov     x26, x0                 // the columns the record has
        mov     x27, #0
2:      ldr     x9, [x23, #FK_n]
        cmp     x27, x9
        b.hs    5f
        add     x9, x23, #FK_cols
        ldr     x10, [x9, x27, lsl #3]
        ldr     x11, [x24, #TB_ipk]
        cmp     x10, x11
        b.eq    3f
        cmp     x10, x26
        b.hs    31f
        la      x0, fk_rowbuf
        add     x0, x0, x10, lsl #5
        b       4f
3:      la      x0, ck_val              // the INTEGER PRIMARY KEY: the rowid
        mov     x9, #SV_INT
        stp     x9, x25, [x0]
        stp     xzr, xzr, [x0, #16]
        b       4f
31:     ldr     x9, [x24, #TB_cols]     // a column added after the row: its default
        mov     x11, #CO_SIZE
        madd    x9, x10, x11, x9
        ldr     x11, [x9, #CO_dkind]
        cmp     x11, #1
        b.ne    6f
        add     x0, x9, #CO_dval
4:      ldr     x9, [x0, #SV_type]
        cbz     x9, 6f                  // NULL references nothing
        la      x1, fk_kv
        add     x1, x1, x27, lsl #5
        bl      sv_cmp
        cbnz    x0, 6f
        add     x27, x27, #1
        b       2b
5:      la      x9, fk_scan
        ldp     x10, x11, [x9, #16]
        cbz     x10, 51f
        cmp     x11, x25
        b.eq    6f
51:     mov     x0, x25
        bl      fk_push
6:      add     x22, x22, #1
        b       1b
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Foreign keys: INSERT, UPDATE and DELETE (Write.s calls these for tables that have foreign keys
// or are referenced by some)
// ---------------------------------------------------------------------------------------------

// fk_insert(x0 table, x1 values, x2 rowid): a row about to be inserted (after wr_check)
fn fk_insert
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      fk_enabled
        cbz     x0, 9f
        ldr     x22, [x19, #TB_fk]      // as a child: its parent must be there
        ldr     x23, [x19, #TB_nfk]
1:      cbz     x23, 2f
        mov     x0, x22
        bl      fk_parent_ix
        mov     x0, x22
        mov     x1, x20
        mov     x2, x21
        mov     x3, #0
        mov     x4, #0
        bl      fk_child_new
        add     x22, x22, #FK_SIZE
        sub     x23, x23, #1
        b       1b
2:      ldr     x22, [x19, #TB_refs]    // as a parent: rows that were waiting for it, if any
3:      cbz     x22, 9f                 // are (a new parent row cannot cause a violation)
        mov     x0, x22
        bl      fk_counter
        mov     x24, x0
        ldr     x9, [x24]
        cmp     x9, #0
        b.le    4f
        mov     x0, x22
        bl      fk_parent_ix
        mov     x0, x22
        mov     x1, x20
        mov     x2, x21
        mov     x3, #0
        mov     x4, #0
        bl      fk_children
        ldr     x9, [x24]
        sub     x9, x9, x1
        str     x9, [x24]
4:      ldr     x22, [x22, #FK_nextref]
        b       3b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_delete(x0 table, x1 values, x2 rowid): a row about to be deleted. The actions that run
// once it is gone are left in fk_hold, for fk_after.
fn fk_delete
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      fk_enabled
        cbz     x0, 9f
        ldr     x22, [x19, #TB_fk]      // as a child
        ldr     x23, [x19, #TB_nfk]
1:      cbz     x23, 2f
        mov     x0, x22
        bl      fk_parent_ix
        mov     x0, x22
        mov     x1, x20
        mov     x2, x21
        bl      fk_child_old
        add     x22, x22, #FK_SIZE
        sub     x23, x23, #1
        b       1b
2:      mov     x25, #0                 // as a parent: its children are violations now, unless
        ldr     x22, [x19, #TB_refs]    // an action puts them right
3:      cbz     x22, 6f
        mov     x0, x22
        bl      fk_parent_ix
        ldr     x9, [x22, #FK_child]    // the row is no child of its own
        cmp     x9, x19
        cset    x3, eq
        mov     x0, x22
        mov     x1, x20
        mov     x2, x21
        mov     x4, x21
        bl      fk_children
        cbz     x1, 5f
        ldr     x9, [x22, #FK_ondel]
        cmp     x9, #FKA_RESTRICT
        b.eq    .Lfd_restrict
        cmp     x9, #FKA_SETNULL
        cinc    x25, x25, hs
        mov     x23, x1
        mov     x0, x22
        bl      fk_counter
        ldr     x9, [x0]
        add     x9, x9, x23
        str     x9, [x0]
5:      ldr     x22, [x22, #FK_nextref]
        b       3b
6:      cbz     x25, 9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, #1
        mov     x4, #0
        mov     x5, #0
        bl      fk_keep
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfd_restrict:
        bl      fk_fail

// fk_required(x0 table, x1 UPDATE statement) -> x0 = 1 if an assignment names a column of one of
// the table's foreign keys, as the child or as the parent (sqlite3FkRequired). When none does,
// SQLite leaves the keys alone, even one it could not look up.
fn fk_required
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0                 // each assignment
.Lfr_next:
        ldr     x9, [x20, #ST_ncol]
        cmp     x21, x9
        b.hs    .Lfr_no
        ldr     x9, [x20, #ST_cols]
        add     x9, x9, x21, lsl #5
        ldr     x22, [x9, #AS_slot]     // its column; the rowid is the INTEGER PRIMARY KEY
        add     x21, x21, #1
        ldr     x9, [x19, #TB_ncols]
        cmp     x22, x9
        b.ne    1f
        ldr     x22, [x19, #TB_ipk]
        tbnz    x22, #63, .Lfr_next
1:      ldr     x23, [x19, #TB_fk]      // as the child: one of its columns
        ldr     x24, [x19, #TB_nfk]
2:      cbz     x24, 4f
        ldr     x10, [x23, #FK_n]
        mov     x11, #0
3:      cmp     x11, x10
        b.hs    31f
        add     x12, x23, #FK_cols
        ldr     x12, [x12, x11, lsl #3]
        add     x11, x11, #1
        cmp     x12, x22
        b.eq    .Lfr_yes
        b       3b
31:     add     x23, x23, #FK_SIZE
        sub     x24, x24, #1
        b       2b
4:      ldr     x23, [x19, #TB_refs]    // as the parent: a column it names, or the PRIMARY KEY
5:      cbz     x23, .Lfr_next
        ldr     x9, [x23, #FK_named]
        cbz     x9, 7f
        ldr     x25, [x23, #FK_n]
        mov     x26, #0
6:      cmp     x26, x25
        b.hs    8f
        add     x9, x23, #FK_pnames
        add     x9, x9, x26, lsl #4
        add     x26, x26, #1
        ldp     x2, x3, [x9]
        ldr     x9, [x19, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x9, x22, x10, x9
        ldp     x0, x1, [x9, #CO_name]
        bl      memieq
        cbnz    x0, .Lfr_yes
        b       6b
7:      ldr     x9, [x19, #TB_ipk]
        cmp     x9, x22
        b.eq    .Lfr_yes
        ldr     x10, [x19, #TB_npk]
        ldr     x11, [x19, #TB_pk]
        mov     x12, #0
71:     cmp     x12, x10
        b.hs    8f
        ldr     x9, [x11, x12, lsl #3]
        add     x12, x12, #1
        cmp     x9, x22
        b.eq    .Lfr_yes
        b       71b
8:      ldr     x23, [x23, #FK_nextref]
        b       5b
.Lfr_yes:
        mov     x0, #1
        b       9f
.Lfr_no:
        mov     x0, #0
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_update(x0 table, x1 old values, x2 old rowid, x3 new values, x4 new rowid, x5 the UPDATE):
// a row about to change (after wr_check). The actions that run once it is written are left in
// fk_hold.
fn fk_update
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        bl      fk_enabled
        cbz     x0, 9f
        mov     x0, x19
        mov     x1, x24
        bl      fk_required
        cbz     x0, 9f
        ldr     x24, [x19, #TB_fk]      // as a child, where its columns change
        ldr     x25, [x19, #TB_nfk]
1:      cbz     x25, 2f
        mov     x0, x19
        add     x1, x24, #FK_cols
        ldr     x2, [x24, #FK_n]
        mov     x3, x20
        mov     x4, x21
        mov     x5, x22
        mov     x6, x23
        bl      fk_differ
        cbz     x0, 11f
        mov     x0, x24
        bl      fk_parent_ix
        mov     x0, x24
        mov     x1, x20
        mov     x2, x21
        bl      fk_child_old
        ldr     x9, [x24, #FK_ptab]     // a parent being itself, as it was, does not count
        cmp     x9, x19
        cset    x3, eq
        mov     x0, x24
        mov     x1, x22
        mov     x2, x23
        mov     x4, x21
        bl      fk_child_new
11:     add     x24, x24, #FK_SIZE
        sub     x25, x25, #1
        b       1b
2:      mov     x26, #0                 // as a parent, where its key changes
        ldr     x24, [x19, #TB_refs]
3:      cbz     x24, 6f
        mov     x0, x24
        bl      fk_parent_ix
        mov     x0, x19
        add     x1, x24, #FK_pslots
        ldr     x2, [x24, #FK_n]
        mov     x3, x20
        mov     x4, x21
        mov     x5, x22
        mov     x6, x23
        bl      fk_differ
        cbz     x0, 5f
        ldr     x9, [x24, #FK_child]    // the row is no child of its own
        cmp     x9, x19
        cset    x27, eq
        mov     x0, x24                 // the old key's children: violations, unless an action
        mov     x1, x20                 // puts them right
        mov     x2, x21
        mov     x3, x27
        mov     x4, x21
        bl      fk_children
        cbz     x1, 4f
        ldr     x9, [x24, #FK_onupd]
        cmp     x9, #FKA_RESTRICT
        b.eq    .Lfu_restrict
        cmp     x9, #FKA_SETNULL
        cinc    x26, x26, hs
        mov     x25, x1
        mov     x0, x24
        bl      fk_counter
        ldr     x9, [x0]
        add     x9, x9, x25
        str     x9, [x0]
4:      mov     x0, x24                 // the new key's: rows that were waiting for it
        bl      fk_counter
        mov     x25, x0
        ldr     x9, [x25]
        cmp     x9, #0
        b.le    5f
        mov     x0, x24
        mov     x1, x22
        mov     x2, x23
        mov     x3, x27
        mov     x4, x21
        bl      fk_children
        ldr     x9, [x25]
        sub     x9, x9, x1
        str     x9, [x25]
5:      ldr     x24, [x24, #FK_nextref]
        b       3b
6:      cbz     x26, 9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, #2
        mov     x4, x22
        mov     x5, x23
        bl      fk_keep
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfu_restrict:
        bl      fk_fail

// fk_keep(x0 table, x1 values, x2 rowid, x3 kind, x4 new values, x5 new rowid): the frame
// fk_after acts on, with copies of the rows: theirs point at pages about to change
fn fk_keep
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x0, #HF_SIZE
        bl      arena_alloc
        la      x9, fk_hold
        str     x0, [x9]
        stp     x19, x22, [x0, #HF_tb]
        str     x21, [x0, #HF_oldrowid]
        str     x24, [x0, #HF_newrowid]
        str     xzr, [x0, #HF_new]
        mov     x0, x19
        mov     x1, x20
        bl      fk_rowcopy
        la      x9, fk_hold
        ldr     x9, [x9]
        str     x0, [x9, #HF_old]
        cmp     x22, #2
        b.ne    9f
        mov     x0, x19
        mov     x1, x23
        bl      fk_rowcopy
        la      x9, fk_hold
        ldr     x9, [x9]
        str     x0, [x9, #HF_new]
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// fk_after(): the row fk_delete or fk_update kept is written. The ON DELETE or ON UPDATE actions
// run on its children: DELETE for CASCADE on delete, UPDATE for the rest (ex_delete_rows,
// ex_update_rows), which check the child rows and act on their own children in turn.
fn fk_after
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        la      x9, fk_hold
        ldr     x19, [x9]
        str     xzr, [x9]
        la      x9, fk_depth
        ldr     x10, [x9]
        cmp     x10, #FK_MAXDEPTH
        b.hs    .Lfa_deep
        add     x10, x10, #1
        str     x10, [x9]
        ldr     x20, [x19, #HF_tb]
        ldr     x21, [x19, #HF_kind]
        ldr     x22, [x20, #TB_refs]
1:      cbz     x22, 8f
        ldr     x23, [x22, #FK_ondel]
        cmp     x21, #1
        b.eq    2f
        ldr     x23, [x22, #FK_onupd]   // UPDATE: where the key changed
        mov     x0, x20
        add     x1, x22, #FK_pslots
        ldr     x2, [x22, #FK_n]
        ldr     x3, [x19, #HF_old]
        ldr     x4, [x19, #HF_oldrowid]
        ldr     x5, [x19, #HF_new]
        ldr     x6, [x19, #HF_newrowid]
        bl      fk_differ
        cbz     x0, 7f
2:      cmp     x23, #FKA_SETNULL
        b.lo    7f
        mov     x0, x22
        ldr     x1, [x19, #HF_old]
        ldr     x2, [x19, #HF_oldrowid]
        mov     x3, #0
        mov     x4, #0
        bl      fk_children
        cbz     x1, 7f
        mov     x24, x0
        mov     x25, x1
        ldr     x26, [x22, #FK_child]
        ldr     x9, [x26, #TB_flags]
        mov     x10, #(TBF_READONLY | TBF_UNUSABLE | TBF_SYSTEM)
        tst     x9, x10
        b.ne    .Lfa_readonly
        cmp     x23, #FKA_CASCADE
        b.ne    3f
        cmp     x21, #1
        b.ne    3f
        mov     x0, x26
        mov     x1, x24
        mov     x2, x25
        bl      ex_delete_rows
        b       7f
3:      mov     x0, x22
        mov     x1, x23
        mov     x2, x19
        bl      fk_set_stmt
        mov     x1, x24
        mov     x2, x25
        bl      ex_update_rows
7:      ldr     x22, [x22, #FK_nextref]
        b       1b
8:      la      x9, fk_depth
        ldr     x10, [x9]
        sub     x10, x10, #1
        str     x10, [x9]
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lfa_deep:
        sq_error "SQLSTATE[HY000]: General error: 1 too many levels of trigger recursion"
.Lfa_readonly:
        mov     x0, x26
        lit     x1, x2, "write to "
        bl      fk_refuse

// fk_set_stmt(x0 foreign key, x1 action, x2 frame) -> x0 = an UPDATE of the child table that
// sets the child columns to the parent's new key (CASCADE), to NULL, or to their defaults
fn fk_set_stmt
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #FK_n]
        mov     x0, #ST_SIZE
        bl      arena_alloc
        mov     x23, x0
        mov     w1, #0
        mov     x2, #ST_SIZE
        bl      memset
        mov     x9, #SK_UPDATE
        str     x9, [x23, #ST_kind]
        ldr     x9, [x19, #FK_child]
        str     x9, [x23, #ST_table]
        str     x22, [x23, #ST_ncol]
        lsl     x0, x22, #5
        bl      arena_alloc
        str     x0, [x23, #ST_cols]
        cmp     x20, #FKA_SETDEFAULT
        b.ne    1f
        ldr     x0, [x19, #FK_child]
        bl      wr_defaults             // into wr_vals
1:      mov     x24, #0
2:      cmp     x24, x22
        b.hs    9f
        mov     x0, #(SV_SIZE + EX_SIZE)
        bl      arena_alloc
        mov     x25, x0                 // the value, then a literal node for it
        svnull  x25
        cmp     x20, #FKA_SETNULL
        b.eq    5f
        cmp     x20, #FKA_SETDEFAULT
        b.eq    4f
        mov     x0, x25                 // CASCADE: the parent's new value (the frame's copy)
        ldr     x1, [x19, #FK_ptab]
        ldr     x2, [x21, #HF_new]
        ldr     x3, [x21, #HF_newrowid]
        add     x9, x19, #FK_pslots
        ldr     x4, [x9, x24, lsl #3]
        bl      fk_get
        b       5f
4:      add     x9, x19, #FK_cols       // SET DEFAULT: its text copied, wr_vals is reused
        ldr     x10, [x9, x24, lsl #3]
        la      x1, wr_vals
        add     x1, x1, x10, lsl #5
        svcopy  x25, x1
        ldr     x9, [x25, #SV_type]
        cmp     x9, #SV_TEXT
        b.lo    5f
        ldr     x0, [x25, #SV_n]
        bl      arena_alloc
        ldp     x1, x2, [x25, #SV_i]
        str     x0, [x25, #SV_i]
        bl      memcpy
5:      add     x26, x25, #SV_SIZE
        mov     x9, #EK_LIT
        stp     x9, x25, [x26, #EX_op]
        stp     xzr, xzr, [x26, #EX_b]
        stp     xzr, xzr, [x26, #EX_d]
        ldr     x9, [x23, #ST_cols]
        add     x9, x9, x24, lsl #5
        stp     xzr, xzr, [x9, #AS_name]
        add     x10, x19, #FK_cols
        ldr     x10, [x10, x24, lsl #3]
        stp     x26, x10, [x9, #AS_expr]
        add     x24, x24, #1
        b       2b
9:      mov     x0, x23
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
