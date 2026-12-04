// framework/src/Database/SQLite/Pragma.s
//
// PRAGMA [schema.]name [= value | (value)] (pragma.html), for the pragmas a Laravel application
// and its tools ask for:
//
//   foreign_keys          whether foreign keys are enforced; = ON or OFF sets it, except inside a
//                         transaction, where SQLite ignores it too. A request or queued job starts
//                         with DB_FOREIGN_KEYS (on unless false, as Laravel reads it).
//   table_info(t)         cid, name, type, notnull, dflt_value, pk
//   index_list(t)         seq, name, unique, origin (c, u or pk), partial; newest first
//   foreign_key_list(t)   id, seq, table, from, to, on_update, on_delete, match; the last
//                         declared first
//
// Any other pragma does nothing and returns no rows, as SQLite does with one it does not know.
// Rows go to the statement's sink as a SELECT's do, with the column names SQLite gives them.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

// The parser's token, as Parser.s lays it out
        .set TK_QID, 2
        .set TK_STR, 3
        .set TK_OP, 7
        .set TKF_type, 0
        .set TKF_ptr, 8
        .set TKF_len, 16
        .set TKF_sptr, 24
        .set TKF_slen, 32
        .set TKF_ival, 40
        .set TKF_SIZE, 64
        .set OP_LP, 0x28
        .set OP_RP, 0x29
        .set OP_MINUS, 0x2d
        .set OP_DOT, 0x2e
        .set OP_EQ, 0x3d

        .set PR_MAXIX, 256              // indexes index_list lists

        .bss
        .balign 16
pr_tk:          .skip TKF_SIZE
pr_n:           .skip 8                 // rows delivered
pr_vals:        .skip SV_SIZE * 8
pr_ix:          .skip 8 * PR_MAXIX

        .section .rodata
        .balign 8
pr_n_fk:        .ascii "foreign_keys"
pr_n_ti:        .ascii "table_info"
pr_n_il:        .ascii "index_list"
pr_n_fkl:       .ascii "foreign_key_list"
pr_c_cid:       .ascii "cid"
pr_c_name:      .ascii "name"
pr_c_type:      .ascii "type"
pr_c_notnull:   .ascii "notnull"
pr_c_dflt:      .ascii "dflt_value"
pr_c_pk:        .ascii "pk"
pr_c_seq:       .ascii "seq"
pr_c_unique:    .ascii "unique"
pr_c_origin:    .ascii "origin"
pr_c_partial:   .ascii "partial"
pr_c_id:        .ascii "id"
pr_c_table:     .ascii "table"
pr_c_from:      .ascii "from"
pr_c_to:        .ascii "to"
pr_c_onupd:     .ascii "on_update"
pr_c_ondel:     .ascii "on_delete"
pr_c_match:     .ascii "match"
pr_v_none:      .ascii "NONE"
pr_v_c:         .ascii "c"
pr_v_u:         .ascii "u"
pr_v_pk:        .ascii "pk"
pr_auto:        .ascii "sqlite_autoindex_"
        .set pr_auto_len, . - pr_auto
pr_actions:                             // FKA_* as foreign_key_list shows them: text, length
        .quad pr_a_none, 9, pr_a_restrict, 8, pr_a_setnull, 8, pr_a_setdefault, 11, pr_a_cascade, 7
pr_a_none:      .ascii "NO ACTION"
pr_a_restrict:  .ascii "RESTRICT"
pr_a_setnull:   .ascii "SET NULL"
pr_a_setdefault: .ascii "SET DEFAULT"
pr_a_cascade:   .ascii "CASCADE"
pr_std_words:                           // sqlite3StdType
        .byte 3
        .ascii "ANY"
        .byte 4
        .ascii "BLOB"
        .byte 3
        .ascii "INT"
        .byte 7
        .ascii "INTEGER"
        .byte 4
        .ascii "REAL"
        .byte 4
        .ascii "TEXT"
        .byte 0
pr_on_words:                            // what turns a boolean pragma on (getSafetyLevel)
        .byte 3
        .ascii "yes"
        .byte 2
        .ascii "on"
        .byte 4
        .ascii "true"
        .byte 4
        .ascii "full"
        .byte 5
        .ascii "extra"
        .byte 0

        .balign 8
// The result columns: (expression, name, length, alias), RC_SIZE each
pr_rc_fk:
        .quad 0, pr_n_fk, 12, 0
pr_rc_ti:
        .quad 0, pr_c_cid, 3, 0
        .quad 0, pr_c_name, 4, 0
        .quad 0, pr_c_type, 4, 0
        .quad 0, pr_c_notnull, 7, 0
        .quad 0, pr_c_dflt, 10, 0
        .quad 0, pr_c_pk, 2, 0
pr_rc_il:
        .quad 0, pr_c_seq, 3, 0
        .quad 0, pr_c_name, 4, 0
        .quad 0, pr_c_unique, 6, 0
        .quad 0, pr_c_origin, 6, 0
        .quad 0, pr_c_partial, 7, 0
pr_rc_fkl:
        .quad 0, pr_c_id, 2, 0
        .quad 0, pr_c_seq, 3, 0
        .quad 0, pr_c_table, 5, 0
        .quad 0, pr_c_from, 4, 0
        .quad 0, pr_c_to, 2, 0
        .quad 0, pr_c_onupd, 9, 0
        .quad 0, pr_c_ondel, 9, 0
        .quad 0, pr_c_match, 5, 0

        .text

        .macro  accept text
        lit     x0, x1, "\text"
        bl      px_accept
        .endm

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

// px_pragma(x0 stmt) -> x0 = 1 if the statement at the current token is a PRAGMA, now parsed:
// ST_pname, and the value in ST_parg (ST_pset 1 for = value)
fn px_pragma
        save    x19, x20
        mov     x19, x0
        accept  "PRAGMA"
        cbz     x0, 9f
        mov     x9, #SK_PRAGMA
        str     x9, [x19, #ST_kind]
        bl      px_name
        add     x9, x19, #ST_pname
        stp     x0, x1, [x9]
        mov     x0, #OP_DOT             // main.name
        bl      px_acceptop
        cbz     x0, 1f
        bl      px_name
        add     x9, x19, #ST_pname
        stp     x0, x1, [x9]
1:      mov     x0, #OP_EQ
        bl      px_acceptop
        cbz     x0, 2f
        mov     x9, #1
        str     x9, [x19, #ST_pset]
        mov     x0, x19
        bl      px_pragma_value
        b       8f
2:      mov     x0, #OP_LP
        bl      px_acceptop
        cbz     x0, 8f
        mov     x0, x19
        bl      px_pragma_value
        mov     x0, #OP_RP
        bl      px_expectop
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// px_pragma_value(x0 stmt): the value: a name, a string (unquoted), or a number, maybe signed
fn px_pragma_value
        save    x19, x20
        mov     x19, x0
        mov     x20, #0                 // where a sign started
        la      x0, pr_tk
        bl      px_mark
        la      x9, pr_tk
        ldr     x10, [x9, #TKF_type]
        cbz     x10, 7f
        cmp     x10, #TK_OP
        b.ne    1f
        ldr     x11, [x9, #TKF_ival]
        cmp     x11, #OP_MINUS
        b.ne    7f
        ldr     x20, [x9, #TKF_ptr]
        bl      px_next
        la      x0, pr_tk
        bl      px_mark
        la      x9, pr_tk
        ldr     x10, [x9, #TKF_type]
        cbz     x10, 7f
1:      cmp     x10, #TK_STR
        b.eq    2f
        cmp     x10, #TK_QID
        b.eq    2f
        ldp     x0, x1, [x9, #TKF_ptr]
        b       3f
2:      ldp     x0, x1, [x9, #TKF_sptr]
3:      cbz     x20, 4f
        add     x1, x0, x1              // -N: from the sign
        sub     x1, x1, x20
        mov     x0, x20
4:      add     x9, x19, #ST_parg
        stp     x0, x1, [x9]
        bl      px_next
        restore x19, x20
        ret_fn
7:      bl      px_syntax

// ---------------------------------------------------------------------------------------------
// Running them
// ---------------------------------------------------------------------------------------------

// pragma_run(x0 stmt) -> x1 = the rows it delivered (tx_control, before any lock)
fn pragma_run
        save    x19, x20
        mov     x19, x0
        la      x9, pr_n
        str     xzr, [x9]
        add     x9, x19, #ST_pname
        ldp     x0, x1, [x9]
        la      x2, pr_n_fk
        mov     x3, #12
        bl      memieq
        cbz     x0, 1f
        mov     x0, x19
        bl      pr_foreign_keys
        b       8f
1:      add     x9, x19, #ST_pname
        ldp     x0, x1, [x9]
        la      x2, pr_n_ti
        mov     x3, #10
        bl      memieq
        cbz     x0, 2f
        la      x20, pr_table_info
        b       5f
2:      add     x9, x19, #ST_pname
        ldp     x0, x1, [x9]
        la      x2, pr_n_il
        mov     x3, #10
        bl      memieq
        cbz     x0, 3f
        la      x20, pr_index_list
        b       5f
3:      add     x9, x19, #ST_pname
        ldp     x0, x1, [x9]
        la      x2, pr_n_fkl
        mov     x3, #16
        bl      memieq
        cbz     x0, 8f                  // one SQLite does not know, or this driver does not keep
        la      x20, pr_fk_list
5:      ldr     x9, [x19, #ST_parg]     // a table's: read under a lock, as a SELECT reads
        cbz     x9, 8f
        mov     x0, #0
        bl      sq_begin
        bl      sc_check
        add     x9, x19, #ST_parg
        ldp     x0, x1, [x9]
        bl      sc_table
        cbz     x0, 6f                  // no such table: no rows
        mov     x1, x0
        mov     x0, x19
        blr     x20
6:      bl      sq_end
8:      la      x9, pr_n
        ldr     x1, [x9]
        restore x19, x20
        ret_fn

// pr_columns(x0 stmt, x1 result columns, x2 count): the statement returns rows from now on
fn pr_columns
        mov     x9, #SK_SELECT
        str     x9, [x0, #ST_kind]
        str     x2, [x0, #ST_ncol]
        str     x1, [x0, #ST_cols]
        ret_fn

// pr_emit(x0 stmt): the row in pr_vals to the sink
fn pr_emit
        la      x9, pr_n
        ldr     x10, [x9]
        add     x10, x10, #1
        str     x10, [x9]
        mov     x3, x0
        la      x9, ex_sink
        ldp     x10, x0, [x9]
        cbz     x10, 9f
        la      x1, pr_vals
        ldr     x2, [x3, #ST_ncol]
        blr     x10
9:      ret_fn

// pr_int(x0 slot, x1 value) and pr_text(x0 slot, x1 text, x2 len), pr_null(x0 slot): pr_vals
leaf pr_int
        la      x9, pr_vals
        add     x9, x9, x0, lsl #5
        mov     x10, #SV_INT
        stp     x10, x1, [x9]
        stp     xzr, xzr, [x9, #16]
        ret

leaf pr_text
        la      x9, pr_vals
        add     x9, x9, x0, lsl #5
        mov     x10, #SV_TEXT
        str     x10, [x9, #SV_type]
        stp     x1, x2, [x9, #SV_i]
        str     xzr, [x9, #24]
        ret

leaf pr_null
        la      x9, pr_vals
        add     x9, x9, x0, lsl #5
        stp     xzr, xzr, [x9]
        stp     xzr, xzr, [x9, #16]
        ret

// pr_foreign_keys(x0 stmt): PRAGMA foreign_keys, or = value
fn pr_foreign_keys
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        ldr     x9, [x19, #ST_pset]
        cbnz    x9, 3f
        ldr     x9, [x19, #ST_parg]
        cbnz    x9, 3f
        mov     x0, x19
        la      x1, pr_rc_fk
        mov     x2, #1
        bl      pr_columns
        bl      fk_enabled
        mov     x1, x0
        mov     x0, #0
        bl      pr_int
        mov     x0, x19
        bl      pr_emit
        b       9f
3:      la      x9, tx_open             // inside a transaction it changes nothing
        ldr     x9, [x9]
        cbnz    x9, 9f
        add     x9, x19, #ST_parg
        ldp     x20, x21, [x9]
        mov     x22, #2                 // off, unless it says on
        cbz     x21, 7f
        ldrb    w9, [x20]
        sub     w9, w9, #'0'
        cmp     w9, #9
        b.hi    4f
        mov     x0, x20                 // a number: on unless it is 0
        mov     x1, x21
        bl      pr_atoi
        cmp     x0, #0
        mov     x9, #1
        csel    x22, x9, x22, ne
        b       7f
4:      la      x19, pr_on_words
5:      ldrb    w3, [x19], #1
        cbz     w3, 7f
        mov     x0, x20
        mov     x1, x21
        mov     x2, x19
        add     x19, x19, x3
        bl      memieq
        cbz     x0, 5b
        mov     x22, #1
7:      la      x9, fk_state
        str     x22, [x9]
9:      restore x21, x22
        restore x19, x20
        ret_fn

// pr_atoi(x0 text, x1 len) -> x0 = its leading digits as a number
leaf pr_atoi
        mov     x9, #0
        mov     x12, #10
1:      cbz     x1, 9f
        ldrb    w10, [x0], #1
        sub     w10, w10, #'0'
        cmp     w10, #9
        b.hi    9f
        madd    x9, x9, x12, x10
        sub     x1, x1, #1
        b       1b
9:      mov     x0, x9
        ret

// pr_table_info(x0 stmt, x1 table): cid, name, type, notnull, dflt_value, pk for each column
fn pr_table_info
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x1, pr_rc_ti
        mov     x2, #6
        bl      pr_columns
        mov     x21, #0
1:      ldr     x9, [x20, #TB_ncols]
        cmp     x21, x9
        b.hs    9f
        ldr     x9, [x20, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x22, x21, x10, x9
        mov     x0, #0
        mov     x1, x21
        bl      pr_int
        mov     x0, #1
        ldp     x1, x2, [x22, #CO_name]
        bl      pr_text
        ldp     x0, x1, [x22, #CO_type]
        bl      pr_stdtype
        mov     x2, x1
        mov     x1, x0
        mov     x0, #2
        bl      pr_text
        mov     x0, #3
        ldr     x1, [x22, #CO_notnull]
        bl      pr_int
        mov     x0, #4
        bl      pr_null
        ldr     x9, [x22, #CO_dtext]    // as written, whether or not this driver evaluates it
        cbz     x9, 2f
        mov     x0, #4
        ldp     x1, x2, [x22, #CO_dtext]
        bl      pr_text
2:      mov     x23, #0                 // its place in the PRIMARY KEY, from 1
        mov     x24, #0
3:      ldr     x9, [x20, #TB_npk]
        cmp     x24, x9
        b.hs    4f
        ldr     x9, [x20, #TB_pk]
        ldr     x9, [x9, x24, lsl #3]
        add     x24, x24, #1
        cmp     x9, x21
        b.ne    3b
        mov     x23, x24
4:      mov     x0, #5
        mov     x1, x23
        bl      pr_int
        mov     x0, x19
        bl      pr_emit
        add     x21, x21, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// pr_stdtype(x0 type, x1 len) -> x0, x1: the type as table_info shows it. SQLite keeps ANY, BLOB,
// INT, INTEGER, REAL and TEXT in its own spelling, whatever the case they were written in.
fn pr_stdtype
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        la      x21, pr_std_words
1:      ldrb    w22, [x21], #1
        cbz     w22, 8f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        bl      memieq
        cbnz    x0, 7f
        add     x21, x21, x22
        b       1b
7:      mov     x19, x21
8:      mov     x0, x19
        mov     x1, x20
        restore x21, x22
        restore x19, x20
        ret_fn

// pr_index_list(x0 stmt, x1 table): seq, name, unique, origin, partial for each index, newest
// first
fn pr_index_list
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        mov     x19, x0
        mov     x20, x1
        la      x1, pr_rc_il
        mov     x2, #5
        bl      pr_columns
        mov     x21, #0                 // the indexes, oldest first, then backwards
        ldr     x9, [x20, #TB_index]
1:      cbz     x9, 2f
        cmp     x21, #PR_MAXIX
        b.hs    2f
        la      x10, pr_ix
        str     x9, [x10, x21, lsl #3]
        add     x21, x21, #1
        ldr     x9, [x9, #IX_next]
        b       1b
2:      mov     x22, #0                 // seq
3:      cbz     x21, 9f
        sub     x21, x21, #1
        la      x9, pr_ix
        ldr     x23, [x9, x21, lsl #3]
        mov     x0, #0
        mov     x1, x22
        bl      pr_int
        mov     x0, #1
        ldp     x1, x2, [x23, #IX_name]
        bl      pr_text
        mov     x0, #2
        ldr     x1, [x23, #IX_unique]
        bl      pr_int
        mov     x0, #4
        ldr     x1, [x23, #IX_flags]
        and     x1, x1, #IXF_PARTIAL
        bl      pr_int
        la      x24, pr_v_c             // origin: CREATE INDEX, or a UNIQUE or PRIMARY KEY's own
        ldp     x0, x1, [x23, #IX_name]
        cmp     x1, #pr_auto_len
        b.ls    5f
        mov     x1, #pr_auto_len
        la      x2, pr_auto
        mov     x3, #pr_auto_len
        bl      memieq
        cbz     x0, 5f
        la      x24, pr_v_u
        mov     x0, x20
        mov     x1, x23
        bl      pr_is_pk
        cbz     x0, 5f
        la      x24, pr_v_pk
5:      mov     x0, #3
        mov     x1, x24
        mov     x2, #1
        la      x9, pr_v_pk
        cmp     x24, x9
        b.ne    6f
        mov     x2, #2
6:      bl      pr_text
        mov     x0, x19
        bl      pr_emit
        add     x22, x22, #1
        b       3b
9:      restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// pr_is_pk(x0 table, x1 index) -> x0 = 1 if the index's columns are the PRIMARY KEY's
fn pr_is_pk
        ldr     x9, [x0, #TB_npk]
        ldr     x10, [x1, #IX_ncols]
        cmp     x9, x10
        b.ne    8f
        cbz     x9, 8f
        ldr     x11, [x0, #TB_pk]
        add     x12, x1, #IX_cols
        mov     x13, #0
1:      cmp     x13, x9
        b.hs    7f
        ldr     x14, [x11, x13, lsl #3]
        ldr     x15, [x12, x13, lsl #3]
        cmp     x14, x15
        b.ne    8f
        add     x13, x13, #1
        b       1b
7:      mov     x0, #1
        ret_fn
8:      mov     x0, #0
        ret_fn

// pr_fk_list(x0 stmt, x1 table): id, seq, table, from, to, on_update, on_delete, match for each
// column of each foreign key, the last declared first
fn pr_fk_list
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        la      x1, pr_rc_fkl
        mov     x2, #8
        bl      pr_columns
        ldr     x21, [x20, #TB_nfk]
        mov     x22, #0                 // id
1:      cbz     x21, 9f
        sub     x21, x21, #1
        ldr     x9, [x20, #TB_fk]
        mov     x10, #FK_SIZE
        madd    x23, x21, x10, x9
        mov     x24, #0                 // seq
2:      ldr     x9, [x23, #FK_n]
        cmp     x24, x9
        b.hs    8f
        mov     x0, #0
        mov     x1, x22
        bl      pr_int
        mov     x0, #1
        mov     x1, x24
        bl      pr_int
        mov     x0, #2
        ldp     x1, x2, [x23, #FK_parent]
        bl      pr_text
        add     x9, x23, #FK_cols       // from: the child column's name
        ldr     x9, [x9, x24, lsl #3]
        ldr     x10, [x20, #TB_cols]
        mov     x11, #CO_SIZE
        madd    x9, x9, x11, x10
        mov     x0, #3
        ldp     x1, x2, [x9, #CO_name]
        bl      pr_text
        mov     x0, #4                  // to: the parent column as written, or NULL
        bl      pr_null
        ldr     x9, [x23, #FK_named]
        cbz     x9, 3f
        add     x9, x23, #FK_pnames
        add     x9, x9, x24, lsl #4
        mov     x0, #4
        ldp     x1, x2, [x9]
        bl      pr_text
3:      la      x9, pr_actions
        ldr     x10, [x23, #FK_onupd]
        add     x10, x9, x10, lsl #4
        mov     x0, #5
        ldp     x1, x2, [x10]
        bl      pr_text
        la      x9, pr_actions
        ldr     x10, [x23, #FK_ondel]
        add     x10, x9, x10, lsl #4
        mov     x0, #6
        ldp     x1, x2, [x10]
        bl      pr_text
        mov     x0, #7
        la      x1, pr_v_none
        mov     x2, #4
        bl      pr_text
        mov     x0, x19
        bl      pr_emit
        add     x24, x24, #1
        b       2b
8:      add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
