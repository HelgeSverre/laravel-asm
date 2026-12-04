// framework/src/Database/SQLite/Alter.s
//
// ALTER TABLE, as SQLite 3.45 runs it (lang_altertable.html, alter.c):
//
//   RENAME TO name           the table's sqlite_schema row, its indexes' rows (autoindexes are
//                            renamed with it), its sqlite_sequence row, and every REFERENCES to
//                            it in another table
//   RENAME [COLUMN] a TO b   the column's name in the CREATE TABLE text (its definition, keys,
//                            CHECKs and foreign keys), in the table's indexes, and in other
//                            tables' REFERENCES t (a)
//   ADD [COLUMN] definition  the definition goes into the CREATE TABLE text after the last
//                            column. Rows already written keep their shorter records, which read
//                            the new column's DEFAULT.
//   DROP [COLUMN] a          the definition comes out of the text, and every row is written again
//                            without the column
//
// The CREATE statements are edited as text, token by token, the way sqlite_rename_table(),
// sqlite_rename_column() and sqlite_drop_column() edit them: a new name is written "quoted",
// except a column's, which stays bare where the old name was bare and the statement wrote the
// new one bare. Each change bumps the schema cookie. Views and triggers are not rewritten, so an
// ALTER that would have to change one is refused.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

// The parser's tokens, as Parser.s lays them out
        .set TK_ID, 1
        .set TK_QID, 2
        .set TK_STR, 3
        .set TK_OP, 7
        .set TKF_type, 0
        .set TKF_ptr, 8
        .set TKF_len, 16
        .set TKF_sptr, 24
        .set TKF_slen, 32
        .set TKF_ival, 40
        .set TKF_prev, 56
        .set TKF_SIZE, 64
        .set OP_LP, 0x28
        .set OP_RP, 0x29
        .set OP_COMMA, 0x2c
        .set OP_DOT, 0x2e
        .set PD_used, 8

// A token of the statement being edited
        .set AT_type, 0
        .set AT_resv, 8                 // 1: a word that is never a name (px_reserved)
        .set AT_off, 16                 // where it starts in al_src
        .set AT_len, 24
        .set AT_sptr, 32                // a name's text, unquoted
        .set AT_slen, 40
        .set AT_ival, 48
        .set AT_SIZE, 56
        .set AL_MAXTOK, 16384
        .set AL_PAD, 4                  // end tokens after the last: a walk that steps past the
                                        // end of a malformed statement still finds the end

// What a walk over the tokens found: (kind, token, aux)
        .set EV_TNAME, 1                // CREATE TABLE's name, or CREATE INDEX's table
        .set EV_COLDEF, 2               // a column definition's name; aux = the column's number
        .set EV_KEYCOL, 3               // a column of a table PRIMARY KEY (aux 2) or UNIQUE (aux 1)
        .set EV_FKCHILD, 4              // a column of FOREIGN KEY (...)
        .set EV_REFTAB, 5               // the table after REFERENCES
        .set EV_REFCOL, 6               // a column of REFERENCES t (...)
        .set EV_EXPRCOL, 7              // a name in an expression: CHECK, AS, an index's
        .set EV_QUAL, 8                 // a name before a dot in an expression: t.a
        .set EV_ADDPOS, 9               // the comma before the table constraints, or the ")"
        .set EV_kind, 0
        .set EV_tok, 8
        .set EV_aux, 16
        .set EV_SIZE, 24
        .set AL_MAXEV, 16384

        .bss
        .balign 16
al_src:         .skip 8                 // the text being edited (the parser's copy of it)
al_len:         .skip 8
al_ntok:        .skip 8
al_nev:         .skip 8
al_nrep:        .skip 8
al_found:       .skip 8                 // al_any_cb: the table has a row
al_mark:        .skip 8                 // pd_stmt's use before a schema entry was read
al_cktb:        .skip 8                 // al_ck_cb: the table as it is after ADD COLUMN
al_seqname:     .skip 16                // a name where wr_seq_find and wr_seq_put read a table's
al_tk:          .skip TKF_SIZE
        .balign 16
al_mv:          .skip SV_SIZE * 5       // a sqlite_schema row
al_vals:        .skip SV_SIZE * (SQ_MAXCOL + 1)
al_out:         .skip SV_SIZE * (SQ_MAXCOL + 1)
al_rep:         .skip 8 * AL_MAXEV      // the tokens al_edit replaces, in order
al_ev:          .skip EV_SIZE * AL_MAXEV
al_tok:         .skip AT_SIZE * (AL_MAXTOK + AL_PAD)

        .text

        .macro  accept text
        lit     x0, x1, "\text"
        bl      px_accept
        .endm

        .macro  expect text
        lit     x0, x1, "\text"
        bl      px_expect
        .endm

// ldpo/stpo r1, r2, base, offset: ldp and stp for the statement fields past 504
        .macro  ldpo r1, r2, base, off
        add     x16, \base, #\off
        ldp     \r1, \r2, [x16]
        .endm

        .macro  stpo r1, r2, base, off
        add     x16, \base, #\off
        stp     \r1, \r2, [x16]
        .endm

// tkw idx, "WORD" -> x0 = 1 if token idx is that word, in any case
        .macro  tkw idx, text
        mov     x0, \idx
        lit     x1, x2, "\text"
        bl      al_iskw
        .endm

// top idx, OP -> x0 = 1 if token idx is that operator
        .macro  top idx, op
        mov     x0, \idx
        mov     x1, #\op
        bl      al_isop
        .endm

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

// px_alter(x0 stmt) -> x0 = 1 if the statement at the current token is one of these:
//
//   ALTER TABLE [main.]name RENAME TO name
//   ALTER TABLE [main.]name RENAME [COLUMN] name TO name
//   ALTER TABLE [main.]name ADD [COLUMN] column-def
//   ALTER TABLE [main.]name DROP [COLUMN] name
fn px_alter
        save    x19, x20
        mov     x19, x0
        accept  "ALTER"
        cbz     x0, 9f
        expect  "TABLE"
        mov     x9, #SK_ALTER
        str     x9, [x19, #ST_kind]
        mov     x0, x19
        bl      px_table
        accept  "RENAME"
        cbz     x0, 3f
        accept  "TO"
        mov     x9, #AL_RENAME
        cbnz    x0, 2f
        accept  "COLUMN"
        mov     x0, x19
        bl      al_colname
        expect  "TO"
        mov     x9, #AL_RENAMECOL
2:      str     x9, [x19, #ST_alter]
        la      x0, al_tk               // the new name, and whether it was quoted
        bl      px_mark
        la      x9, al_tk
        ldr     x10, [x9, #TKF_type]
        cmp     x10, #TK_QID
        ccmp    x10, #TK_STR, #4, ne
        cset    x10, eq
        str     x10, [x19, #ST_aquote]
        bl      px_name
        stpo    x0, x1, x19, ST_aname
        b       8f
3:      accept  "ADD"
        cbz     x0, 5f
        accept  "COLUMN"
        mov     x9, #AL_ADD
        str     x9, [x19, #ST_alter]
        la      x0, al_tk
        bl      px_mark
        la      x9, al_tk
        ldr     x20, [x9, #TKF_ptr]     // the definition's text, from its name on
        bl      px_column_alone         // read as the one column of a table (Parser.s)
        str     x0, [x19, #ST_def]
        la      x0, al_tk
        bl      px_mark
        la      x9, al_tk
        ldr     x10, [x9, #TKF_prev]
        sub     x10, x10, x20
        stpo    x20, x10, x19, ST_acol
        b       8f
5:      expect  "DROP"
        accept  "COLUMN"
        mov     x9, #AL_DROP
        str     x9, [x19, #ST_alter]
        mov     x0, x19
        bl      al_colname
8:      mov     x0, #1
9:      restore x19, x20
        ret_fn

// al_colname(x0 stmt): the column RENAME COLUMN or DROP COLUMN names, unquoted and as written
fn al_colname
        save    x19, x20
        mov     x19, x0
        la      x0, al_tk
        bl      px_mark
        la      x9, al_tk
        ldp     x10, x11, [x9, #TKF_ptr]
        stpo    x10, x11, x19, ST_aoldw
        bl      px_name
        stpo    x0, x1, x19, ST_aold
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Running it
// ---------------------------------------------------------------------------------------------

// ex_alter(x0 stmt) (ex_ddl)
fn ex_alter
        save    x19, x20
        mov     x19, x0
        la      x0, pd_stmt             // the tokens are read into the statement pool
        bl      px_pool_set
        ldr     x9, [x19, #ST_alter]
        mov     x0, x19
        cmp     x9, #AL_RENAME
        b.ne    1f
        bl      al_rename
        b       9f
1:      cmp     x9, #AL_RENAMECOL
        b.ne    2f
        bl      al_rename_column
        b       9f
2:      cmp     x9, #AL_ADD
        b.ne    3f
        bl      al_add
        b       9f
3:      bl      al_drop
9:      bl      sq_bump_schema
        restore x19, x20
        ret_fn

// al_target(x0 stmt) -> x0 = the table to change, once the checks SQLite makes first pass: it
// exists, is not a view, is not sqlite_*, and this driver can read it
fn al_target
        save    x19, x20
        mov     x19, x0
        ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        mov     x20, x0
        cbnz    x20, 3f
        ldp     x0, x1, [x19, #ST_name]
        bl      al_view
        cbz     x0, 2f
        ldp     x2, x3, [x0, #SE_name]
        lit     x4, x5, "\""
        mov     x6, #0
        mov     x7, #0
        mov     x8, #0
        mov     x9, #0
        ldr     x10, [x19, #ST_alter]
        cmp     x10, #AL_ADD
        b.eq    11f
        cmp     x10, #AL_DROP
        b.eq    12f
        lit     x0, x1, "cannot rename columns of view \""
        bl      al_fail1
11:     lit     x0, x1, "Cannot add a column to a view"
        mov     x3, #0
        mov     x5, #0
        bl      al_fail1
12:     lit     x0, x1, "cannot drop column from view \""
        bl      al_fail1
2:      lit     x0, x1, "no such table: "
        ldp     x2, x3, [x19, #ST_name]
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
3:      mov     x0, x20
        bl      al_system
        ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.eq    4f
        mov     x0, x20
        lit     x1, x2, "alter "
        bl      fk_refuse
4:      mov     x0, x20
        restore x19, x20
        ret_fn

// al_system(x0 table): "table sqlite_x may not be altered" for SQLite's own tables
fn al_system
        save    x19, x20
        ldp     x19, x20, [x0, #TB_name]
        ldr     x9, [x0, #TB_flags]
        tst     x9, #TBF_SYSTEM
        b.eq    1f
        lit     x19, x20, "sqlite_master"
1:      mov     x0, x19
        mov     x1, x20
        bl      wr_reserved
        cbz     x0, 9f
        lit     x0, x1, "table "
        mov     x2, x19
        mov     x3, x20
        lit     x4, x5, " may not be altered"
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
9:      restore x19, x20
        ret_fn

// al_view(x0 name, x1 len) -> x0 = the view's schema entry, or 0
leaf al_view
        mov     x2, #4
        b       al_find_entry

// al_entry(x0 table) -> x0 = the table's schema entry
leaf al_entry
        ldp     x9, x1, [x0, #TB_name]
        mov     x0, x9
        mov     x2, #1
        b       al_find_entry

// al_find_entry(x0 name, x1 len, x2 type) -> x0 = the schema entry of that type and name, or 0
fn al_find_entry
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        mov     x23, x2
        mov     x21, #0
1:      la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x21, x9
        b.hs    8f
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x22, x21, x10, x9
        add     x21, x21, #1
        ldr     x9, [x22, #SE_type]
        cmp     x9, x23
        b.ne    1b
        ldp     x0, x1, [x22, #SE_name]
        mov     x2, x19
        mov     x3, x20
        bl      memieq
        cbz     x0, 1b
        mov     x0, x22
        b       9f
8:      mov     x0, #0
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// al_nocol(x0 stmt): no such column: "name as written"
fn al_nocol
        mov     x9, x0
        lit     x0, x1, "no such column: \""
        ldpo    x2, x3, x9, ST_aoldw
        lit     x4, x5, "\""
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1

// al_unshared(x0 table): no view or trigger names the table, since they are not rewritten
fn al_unshared
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
1:      la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x20, x9
        b.hs    9f
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x21, x20, x10, x9
        add     x20, x20, #1
        ldr     x9, [x21, #SE_type]
        cmp     x9, #3
        b.lo    1b
        ldr     x0, [x21, #SE_sql]
        cbz     x0, 1b
        bl      al_pool_mark
        ldp     x0, x1, [x21, #SE_sql]
        bl      al_tokens
        mov     x22, #0
2:      mov     x0, x22
        bl      al_eof
        cbnz    x0, 3f
        mov     x0, x22
        ldp     x1, x2, [x19, #TB_name]
        bl      al_nameeq
        add     x22, x22, #1
        cbz     x0, 2b
        lit     x0, x1, "alter "
        ldp     x2, x3, [x19, #TB_name]
        lit     x4, x5, ": it does not rewrite the view "
        ldr     x9, [x21, #SE_type]
        cmp     x9, #3
        b.ne    21f
        lit     x4, x5, ": it does not rewrite the trigger "
21:     ldp     x6, x7, [x21, #SE_name]
        lit     x8, x9, ", which uses it"
        bl      al_faild
3:      bl      al_pool_back
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// RENAME TO
// ---------------------------------------------------------------------------------------------

// al_rename(x0 stmt)
fn al_rename
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        ldp     x0, x1, [x19, #ST_name]
        bl      sc_table
        mov     x20, x0                 // the table
        mov     x21, #0                 // or the view
        cbnz    x20, 1f
        ldp     x0, x1, [x19, #ST_name]
        bl      al_view
        mov     x21, x0
        cbnz    x21, 1f
        lit     x0, x1, "no such table: "
        ldp     x2, x3, [x19, #ST_name]
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
1:      ldpo    x0, x1, x19, ST_aname // the new name is free
        bl      sc_table
        cbnz    x0, 2f
        ldpo    x0, x1, x19, ST_aname
        bl      sc_index
        cbnz    x0, 2f
        ldpo    x0, x1, x19, ST_aname
        bl      al_view
        cbz     x0, 3f
2:      lit     x0, x1, "there is already another table or index with this name: "
        ldpo    x2, x3, x19, ST_aname
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
3:      cbz     x20, 31f                // the old name, as the schema has it
        mov     x0, x20
        bl      al_system
        ldp     x22, x23, [x20, #TB_name]
        b       32f
31:     ldp     x22, x23, [x21, #SE_name]
        mov     x0, x22
        mov     x1, x23
        bl      wr_reserved
        cbz     x0, 32f
        lit     x0, x1, "table "
        mov     x2, x22
        mov     x3, x23
        lit     x4, x5, " may not be altered"
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
32:     ldpo    x0, x1, x19, ST_aname
        bl      wr_reserved
        cbz     x0, 4f
        ldpo    x0, x1, x19, ST_aname
        bl      wr_reserved_fail
4:      cbz     x21, 5f
        lit     x0, x1, "view "
        mov     x2, x22
        mov     x3, x23
        lit     x4, x5, " may not be altered"
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
5:      ldr     x9, [x20, #TB_flags]
        tst     x9, #TBF_UNUSABLE
        b.eq    6f
        mov     x0, x20
        lit     x1, x2, "alter "
        bl      fk_refuse
6:      mov     x0, x20
        bl      al_unshared
        mov     x24, #0                 // each schema entry
.Lrn_entry:
        la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x24, x9
        b.hs    .Lrn_seq
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x25, x24, x10, x9
        add     x24, x24, #1
        ldr     x9, [x25, #SE_type]
        cmp     x9, #2
        b.eq    .Lrn_index
        b.hi    .Lrn_entry
        ldr     x0, [x25, #SE_sql]      // a table: itself, or one whose REFERENCES name it
        cbz     x0, .Lrn_entry
        ldp     x0, x1, [x25, #SE_name]
        bl      wr_reserved
        cbnz    x0, .Lrn_entry
        bl      al_pool_mark
        ldp     x0, x1, [x25, #SE_sql]
        bl      al_tokens
        bl      al_walk_table
        ldp     x0, x1, [x25, #SE_name]
        mov     x2, x22
        mov     x3, x23
        bl      memieq
        mov     x26, x0                 // 1: the table itself
        la      x9, al_nrep
        str     xzr, [x9]
        mov     x27, #0
1:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x27, x9
        b.hs    3f
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x27, x10, x9
        add     x27, x27, #1
        ldp     x10, x28, [x9]          // kind, token
        cmp     x10, #EV_TNAME
        b.ne    11f
        cbz     x26, 1b
        b       2f
11:     cmp     x10, #EV_REFTAB
        b.eq    12f
        cmp     x10, #EV_QUAL
        b.ne    1b
        cbz     x26, 1b
12:     mov     x0, x28
        mov     x1, x22
        mov     x2, x23
        bl      al_nameeq
        cbz     x0, 1b
2:      mov     x0, x28
        bl      al_rep_add
        b       1b
3:      la      x9, al_nrep
        ldr     x9, [x9]
        orr     x9, x9, x26
        cbz     x9, 5f
        ldp     x5, x6, [x25, #SE_sql]
        la      x9, al_nrep
        ldr     x9, [x9]
        cbz     x9, 4f
        ldpo    x0, x1, x19, ST_aname
        mov     x2, #1
        bl      al_edit
        mov     x5, x0
        mov     x6, x1
4:      ldp     x1, x2, [x25, #SE_name]
        ldp     x3, x4, [x25, #SE_tbl]
        cbz     x26, 41f
        ldpo    x1, x2, x19, ST_aname
        ldpo    x3, x4, x19, ST_aname
41:     mov     x0, x25
        bl      al_master_put
5:      bl      al_pool_back
        b       .Lrn_entry
.Lrn_index:
        ldp     x0, x1, [x25, #SE_tbl]  // an index of the table: tbl_name, and the name of an
        mov     x2, x22                 // autoindex, are the new name
        mov     x3, x23
        bl      memieq
        cbz     x0, .Lrn_entry
        ldp     x26, x27, [x25, #SE_name]
        cmp     x27, #16
        b.lo    1f
        mov     x0, x26
        mov     x1, #16
        lit     x2, x3, "sqlite_autoindex"
        bl      memieq
        cbz     x0, 1f
        add     x0, x23, #17            // sqlite_autoindex_<new><what followed the old name>
        sub     x28, x27, x0
        cmp     x28, #0
        csel    x28, x28, xzr, gt
        ldr     x9, [x19, #ST_anlen]
        add     x0, x9, x28
        add     x0, x0, #17
        bl      arena_alloc
        mov     x26, x0
        lit     x1, x2, "sqlite_autoindex_"
        bl      sq_append
        ldpo    x1, x2, x19, ST_aname
        bl      sq_append
        ldr     x1, [x25, #SE_name]
        ldr     x9, [x25, #SE_nlen]
        add     x1, x1, x9
        sub     x1, x1, x28
        mov     x2, x28
        bl      sq_append
        sub     x27, x0, x26
1:      ldp     x5, x6, [x25, #SE_sql]
        cbz     x5, 3f
        bl      al_pool_mark
        ldp     x0, x1, [x25, #SE_sql]
        bl      al_tokens
        bl      al_walk_index
        la      x9, al_nrep
        str     xzr, [x9]
        mov     x28, #0
2:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x28, x9
        b.hs    22f
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x28, x10, x9
        add     x28, x28, #1
        ldp     x10, x11, [x9]
        cmp     x10, #EV_TNAME
        b.eq    21f
        cmp     x10, #EV_QUAL
        b.ne    2b
21:     str     x11, [sp, #-16]!
        mov     x0, x11
        mov     x1, x22
        mov     x2, x23
        bl      al_nameeq
        ldr     x11, [sp], #16
        cbz     x0, 2b
        mov     x0, x11
        bl      al_rep_add
        b       2b
22:     ldp     x5, x6, [x25, #SE_sql]
        la      x9, al_nrep
        ldr     x9, [x9]
        cbz     x9, 3f
        ldpo    x0, x1, x19, ST_aname
        mov     x2, #1
        bl      al_edit
        mov     x5, x0
        mov     x6, x1
3:      mov     x0, x25
        mov     x1, x26
        mov     x2, x27
        ldpo    x3, x4, x19, ST_aname
        bl      al_master_put
        ldr     x9, [x25, #SE_sql]
        cbz     x9, .Lrn_entry
        bl      al_pool_back
        b       .Lrn_entry
.Lrn_seq:
        la      x9, al_seqname          // sqlite_sequence's row, by the name as it was
        stp     x22, x23, [x9]
        mov     x0, x9
        bl      wr_seq_find
        cbz     x1, 9f
        mov     x20, x0
        mov     x21, x1
        la      x9, al_seqname
        ldpo    x10, x11, x19, ST_aname
        stp     x10, x11, [x9]
        mov     x0, x9
        mov     x1, x20
        mov     x2, x21
        bl      wr_seq_put
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// RENAME COLUMN
// ---------------------------------------------------------------------------------------------

// al_rename_column(x0 stmt)
fn al_rename_column
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        bl      al_target
        mov     x20, x0                 // the table
        ldpo    x0, x1, x19, ST_aold
        mov     x2, x20
        bl      sc_column
        mov     x21, x0                 // the column
        tbz     x21, #63, 1f
        mov     x0, x19
        bl      al_nocol
1:      ldr     x22, [x20, #TB_cols]    // no other column may have the new name
        mov     x23, #0
2:      ldr     x9, [x20, #TB_ncols]
        cmp     x23, x9
        b.hs    4f
        cmp     x23, x21
        b.eq    3f
        mov     x9, #CO_SIZE
        madd    x9, x23, x9, x22
        ldp     x0, x1, [x9, #CO_name]
        ldpo    x2, x3, x19, ST_aname
        bl      memieq
        cbz     x0, 3f
        ldpo    x6, x7, x19, ST_aname   // the parser meets the later of the two second
        cmp     x23, x21
        b.lo    21f
        mov     x9, #CO_SIZE
        madd    x9, x23, x9, x22
        ldp     x6, x7, [x9, #CO_name]
21:     lit     x0, x1, "error in table "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, " after rename: duplicate column name: "
        mov     x9, #0
        bl      al_fail1
3:      add     x23, x23, #1
        b       2b
4:      mov     x0, x20                 // what this driver does not rewrite
        bl      al_unshared
        mov     x9, #CO_SIZE            // the old name, as the schema has it
        madd    x9, x21, x9, x22
        ldp     x23, x24, [x9, #CO_name]
        mov     x25, #0                 // each schema entry
.Lrc_entry:
        la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x25, x9
        b.hs    .Lrc_done
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x26, x25, x10, x9
        add     x25, x25, #1
        ldr     x0, [x26, #SE_sql]
        cbz     x0, .Lrc_entry
        ldp     x0, x1, [x26, #SE_name]
        bl      wr_reserved
        cbnz    x0, .Lrc_entry
        ldr     x9, [x26, #SE_type]
        cmp     x9, #2
        b.hi    .Lrc_entry
        b.eq    .Lrc_index
        bl      al_pool_mark            // a table: the table itself, or one whose REFERENCES
        ldp     x0, x1, [x26, #SE_sql]  // name it and the column
        bl      al_tokens
        bl      al_walk_table
        ldp     x0, x1, [x26, #SE_name]
        ldp     x2, x3, [x20, #TB_name]
        bl      memieq
        mov     x27, x0                 // 1: the table itself
        mov     x28, #0                 // 1 while REFERENCES names the table
        la      x9, al_nrep
        str     xzr, [x9]
        mov     x22, #0
1:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x22, x9
        b.hs    .Lrc_write
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x22, x10, x9
        add     x22, x22, #1
        ldp     x10, x11, [x9]          // kind, token
        ldr     x12, [x9, #EV_aux]
        cmp     x10, #EV_REFTAB
        b.ne    2f
        mov     x0, x11
        ldp     x1, x2, [x20, #TB_name]
        bl      al_nameeq
        mov     x28, x0
        b       1b
2:      cmp     x10, #EV_REFCOL
        b.ne    3f
        cbz     x28, 1b
        b       5f
3:      cbz     x27, 1b                 // the rest only in the table itself
        cmp     x10, #EV_COLDEF
        b.ne    4f
        cmp     x12, x21
        b.ne    1b
        mov     x0, x11
        bl      al_rep_add
        b       1b
4:      cmp     x10, #EV_KEYCOL
        b.eq    5f
        cmp     x10, #EV_FKCHILD
        b.eq    5f
        cmp     x10, #EV_EXPRCOL
        b.ne    1b
5:      str     x11, [sp, #-16]!
        mov     x0, x11
        mov     x1, x23
        mov     x2, x24
        bl      al_nameeq
        ldr     x11, [sp], #16
        cbz     x0, 1b
        mov     x0, x11
        bl      al_rep_add
        b       1b
.Lrc_index:
        ldp     x0, x1, [x26, #SE_tbl]  // an index of the table: the column in its terms
        ldp     x2, x3, [x20, #TB_name]
        bl      memieq
        cbz     x0, .Lrc_entry
        bl      al_pool_mark
        ldp     x0, x1, [x26, #SE_sql]
        bl      al_tokens
        bl      al_walk_index
        la      x9, al_nrep
        str     xzr, [x9]
        mov     x22, #0
1:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x22, x9
        b.hs    .Lrc_write
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x22, x10, x9
        add     x22, x22, #1
        ldp     x10, x11, [x9]
        cmp     x10, #EV_EXPRCOL
        b.ne    1b
        str     x11, [sp, #-16]!
        mov     x0, x11
        mov     x1, x23
        mov     x2, x24
        bl      al_nameeq
        ldr     x11, [sp], #16
        cbz     x0, 1b
        mov     x0, x11
        bl      al_rep_add
        b       1b
.Lrc_write:
        la      x9, al_nrep
        ldr     x9, [x9]
        cbz     x9, 1f
        ldpo    x0, x1, x19, ST_aname
        ldr     x2, [x19, #ST_aquote]
        bl      al_edit
        mov     x5, x0
        mov     x6, x1
        mov     x0, x26
        ldp     x1, x2, [x26, #SE_name]
        ldp     x3, x4, [x26, #SE_tbl]
        bl      al_master_put
1:      bl      al_pool_back
        b       .Lrc_entry
.Lrc_done:
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// ADD COLUMN
// ---------------------------------------------------------------------------------------------

// al_add(x0 stmt)
fn al_add
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        bl      al_target
        mov     x20, x0                 // the table
        ldr     x21, [x19, #ST_def]     // the column, as the one column of a table
        ldr     x22, [x21, #TB_cols]
        ldp     x0, x1, [x22, #CO_name]
        mov     x2, x20
        bl      sc_column
        tbnz    x0, #63, 1f
        lit     x0, x1, "duplicate column name: "
        ldp     x2, x3, [x22, #CO_name]
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
1:      ldr     x9, [x21, #TB_npk]
        cbz     x9, 2f
        lit     x0, x1, "Cannot add a PRIMARY KEY column"
        b       .Lad_fail
2:      ldr     x9, [x21, #TB_nuq]
        cbz     x9, 3f
        lit     x0, x1, "Cannot add a UNIQUE column"
        b       .Lad_fail
3:      mov     x0, x20                 // what SQLite checks only when there are rows
        bl      al_has_rows
        mov     x23, x0
        cbz     x23, .Lad_text
        ldr     x9, [x22, #CO_dkind]    // the DEFAULT: x24 = 0 none or NULL, 1 a value, 2 not
        mov     x24, #1                 // constant
        cmp     x9, #1
        b.eq    5f
        mov     x24, #2
        cbnz    x9, 5f
        ldr     x10, [x22, #CO_dtlen]   // none, NULL, or an expression this driver cannot read
        mov     x24, #0
        cbz     x10, 5f
        ldp     x0, x1, [x22, #CO_dtext]
        lit     x2, x3, "NULL"
        bl      memieq
        mov     x24, #0
        cbnz    x0, 5f
        mov     x24, #2
5:      ldr     x9, [x21, #TB_nfk]
        cbz     x9, 51f
        cbz     x24, 51f
        bl      fk_enabled
        cbz     x0, 51f
        lit     x0, x1, "Cannot add a REFERENCES column with non-NULL default value"
        b       .Lad_fail19
51:     ldr     x9, [x22, #CO_notnull]
        cbz     x9, 52f
        cbnz    x24, 52f
        lit     x0, x1, "Cannot add a NOT NULL column with default value NULL"
        b       .Lad_fail19
52:     cmp     x24, #2
        b.ne    .Lad_text
        lit     x0, x1, "Cannot add a column with non-constant default"
        b       .Lad_fail19
.Lad_text:
        ldr     x9, [x21, #TB_flags]    // nor a column that would stop this driver writing the
        tst     x9, #(TBF_UNUSABLE | TBF_READONLY) // table
        b.eq    1f
        lit     x0, x1, "add a column to "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, " because of "
        ldp     x6, x7, [x21, #TB_why]
        mov     x9, #0
        bl      al_faild
1:      mov     x0, x20                 // the definition goes in after the last column
        bl      al_entry
        mov     x25, x0
        ldp     x0, x1, [x25, #SE_sql]
        bl      al_tokens
        bl      al_walk_table
        mov     x26, #-1
        mov     x9, #0
1:      la      x10, al_nev
        ldr     x10, [x10]
        cmp     x9, x10
        b.hs    2f
        la      x10, al_ev
        mov     x11, #EV_SIZE
        madd    x10, x9, x11, x10
        add     x9, x9, #1
        ldp     x11, x12, [x10]
        cmp     x11, #EV_ADDPOS
        b.ne    1b
        mov     x0, x12
        bl      al_at
        ldr     x26, [x0, #AT_off]
2:      tbz     x26, #63, 3f
        lit     x0, x1, "alter "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, ": it cannot find the end of its columns"
        mov     x7, #0
        mov     x9, #0
        bl      al_faild
3:      la      x9, al_len
        ldr     x27, [x9]
        ldr     x9, [x19, #ST_aclen]
        add     x0, x27, x9
        add     x0, x0, #2
        bl      arena_alloc
        mov     x28, x0
        la      x1, al_src
        ldr     x1, [x1]
        mov     x2, x26
        bl      sq_append
        lit     x1, x2, ", "
        bl      sq_append
        ldpo    x1, x2, x19, ST_acol
        bl      sq_append
        la      x1, al_src
        ldr     x1, [x1]
        add     x1, x1, x26
        sub     x2, x27, x26
        bl      sq_append
        sub     x27, x0, x28            // the new text: x28, x27 bytes
        mov     x0, x25
        ldp     x1, x2, [x25, #SE_name]
        ldp     x3, x4, [x25, #SE_tbl]
        mov     x5, x28
        mov     x6, x27
        bl      al_master_put
        mov     x0, #1                  // schema format 3 at least (it has ADD COLUMN)
        bl      sq_write
        ldbe32  w9, [x0, #44]
        cmp     w9, #3
        b.hs    4f
        mov     w9, #3
        stbe32  w9, [x0, #44]
4:      ldr     x9, [x21, #TB_nchk]     // a CHECK on the new column: the rows already there
        cbz     x9, 9f                  // must pass every CHECK of the table as it is now
        cbz     x23, 9f
        mov     x0, x28
        mov     x1, x27
        bl      px_statement
        ldr     x0, [x0, #ST_def]
        la      x10, al_cktb
        str     x0, [x10]
        bl      al_defaults
        mov     x9, #1
        la      x10, ck_anon
        str     x9, [x10]
        ldr     x0, [x20, #TB_root]
        la      x1, al_ck_cb
        bl      bt_each
        la      x10, ck_anon
        str     xzr, [x10]
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Lad_fail:
        mov     x3, #0
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
.Lad_fail19:
        mov     x3, #0
        mov     x5, #0
        mov     x7, #0
        mov     x9, #0
        bl      al_fail19

// al_defaults(x0 table): each DEFAULT value as the column's affinity makes it, as a record
// written before ADD COLUMN reads the column: sqlite3ColumnDefault applies the affinity
// (REAL 3 is 3.0, TEXT 5 is '5', INTEGER '0' is 0). Schema.s calls it for every table it
// reads; a value made TEXT is copied into the current pool, which outlives the arena.
fn al_defaults
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, #0
1:      ldr     x9, [x19, #TB_ncols]
        cmp     x20, x9
        b.hs    9f
        ldr     x21, [x19, #TB_cols]
        mov     x10, #CO_SIZE
        madd    x21, x20, x10, x21
        add     x20, x20, #1
        ldr     x9, [x21, #CO_dkind]
        cmp     x9, #1
        b.ne    1b
        ldr     x22, [x21, #(CO_dval + SV_type)]
        add     x0, x21, #CO_dval
        ldr     x1, [x21, #CO_aff]
        bl      sv_affinity_store
        cmp     x22, #SV_TEXT           // a number made TEXT: its bytes are in the arena
        b.eq    1b
        ldr     x9, [x21, #(CO_dval + SV_type)]
        cmp     x9, #SV_TEXT
        b.ne    1b
        ldp     x0, x1, [x21, #(CO_dval + SV_i)]
        bl      px_dup
        stp     x0, x1, [x21, #(CO_dval + SV_i)]
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// al_ck_cb(x0 page, x1 header): bt_each: every row on the leaf through al_cktb's CHECKs
fn al_ck_cb
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
        la      x9, al_cktb
        ldr     x23, [x9]
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        mov     x24, x2
        mov     x3, x23
        bl      ex_load
        mov     x0, x23
        la      x1, ex_row
        mov     x2, x24
        bl      ck_row
        add     x22, x22, #1
        b       1b
9:      restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// al_any_cb(x0 page, x1 header): bt_each: a leaf with a cell means the table has a row
fn al_any_cb
        ldbe16  w9, [x1, #3]
        cbz     w9, 9f
        mov     x9, #1
        la      x10, al_found
        str     x9, [x10]
        la      x10, bt_stop
        str     x9, [x10]
9:      ret_fn

// al_has_rows(x0 table) -> x0 = 1 if it has a row
fn al_has_rows
        la      x9, al_found
        str     xzr, [x9]
        ldr     x0, [x0, #TB_root]
        la      x1, al_any_cb
        bl      bt_each
        la      x9, al_found
        ldr     x0, [x9]
        ret_fn

// ---------------------------------------------------------------------------------------------
// DROP COLUMN
// ---------------------------------------------------------------------------------------------

// al_drop(x0 stmt)
fn al_drop
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        bl      al_target
        mov     x20, x0                 // the table
        ldpo    x0, x1, x19, ST_aold
        mov     x2, x20
        bl      sc_column
        mov     x21, x0                 // the column
        tbz     x21, #63, 1f
        mov     x0, x19
        bl      al_nocol
1:      ldr     x9, [x20, #TB_ipk]      // not a PRIMARY KEY column
        cmp     x9, x21
        b.eq    .Ldc_pk
        ldr     x10, [x20, #TB_npk]
        ldr     x11, [x20, #TB_pk]
        mov     x12, #0
2:      cmp     x12, x10
        b.hs    3f
        ldr     x9, [x11, x12, lsl #3]
        add     x12, x12, #1
        cmp     x9, x21
        b.eq    .Ldc_pk
        b       2b
3:      ldr     x10, [x20, #TB_nuq]     // nor one with a UNIQUE of its own
        ldr     x11, [x20, #TB_uq]
        mov     x12, #0
4:      cmp     x12, x10
        b.hs    5f
        mov     x13, #UQ_SIZE
        madd    x13, x12, x13, x11
        add     x12, x12, #1
        ldp     x14, x15, [x13]
        cmp     x14, #1
        b.ne    4b
        cmp     x15, x21
        b.eq    .Ldc_unique
        b       4b
5:      ldr     x9, [x20, #TB_ncols]
        cmp     x9, #1
        b.ls    .Ldc_only
        ldr     x9, [x20, #TB_cols]     // its name, as the schema has it
        mov     x10, #CO_SIZE
        madd    x9, x21, x10, x9
        ldp     x25, x26, [x9, #CO_name]
        mov     x0, x20
        bl      al_entry
        mov     x22, x0                 // the table's schema entry
        bl      al_pool_mark
        ldp     x0, x1, [x22, #SE_sql]
        bl      al_tokens
        bl      al_walk_table
        mov     x0, #EV_COLDEF          // the definition's text: from its name to the next
        mov     x1, x21                 // column's name, or for the last column from the comma
        bl      al_event                // before it to the table constraints
        tbnz    x0, #63, .Ldc_lost
        bl      al_at
        ldr     x23, [x0, #AT_off]
        mov     x0, #EV_COLDEF
        add     x1, x21, #1
        bl      al_event
        tbnz    x0, #63, 6f
        bl      al_at
        ldr     x24, [x0, #AT_off]
        b       7f
6:      mov     x0, #EV_ADDPOS
        mov     x1, #-1
        bl      al_event
        tbnz    x0, #63, .Ldc_lost
        bl      al_at
        ldr     x24, [x0, #AT_off]
        la      x9, al_src
        ldr     x9, [x9]
61:     cbz     x23, 7f
        ldrb    w10, [x9, x23]
        cmp     w10, #','
        b.eq    7f
        sub     x23, x23, #1
        b       61b
7:      mov     x27, #0                 // what is left must not name the column: foreign keys and
.Ldc_scan1:                             // UNIQUE first, as the parser meets them
        la      x9, al_nev
        ldr     x9, [x9]
        cmp     x27, x9
        b.hs    .Ldc_scan2
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x27, x10, x9
        add     x27, x27, #1
        ldp     x10, x28, [x9]
        ldr     x12, [x9, #EV_aux]
        cmp     x10, #EV_FKCHILD
        b.eq    1f
        cmp     x10, #EV_KEYCOL
        b.ne    .Ldc_scan1
1:      mov     x0, x28
        bl      .Ldc_names              // x0 = 1 if the token outside the definition names it
        cbz     x0, .Ldc_scan1
        sub     x9, x27, #1             // the event's kind
        la      x10, al_ev
        mov     x11, #EV_SIZE
        madd    x9, x9, x11, x10
        ldr     x22, [x9, #EV_kind]
        mov     x0, x28
        bl      al_at
        ldp     x6, x7, [x0, #AT_sptr]
        lit     x0, x1, "error in table "
        ldp     x2, x3, [x20, #TB_name]
        cmp     x22, #EV_FKCHILD
        b.eq    2f
        lit     x4, x5, " after drop column: no such column: "
        mov     x9, #0
        bl      al_fail1
2:      lit     x4, x5, " after drop column: unknown column \""
        lit     x8, x9, "\" in foreign key definition"
        bl      al_fail1
.Ldc_scan2:                             // then the CHECKs
        mov     x27, #0
1:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x27, x9
        b.hs    .Ldc_text
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x27, x10, x9
        add     x27, x27, #1
        ldp     x10, x28, [x9]
        cmp     x10, #EV_EXPRCOL
        b.ne    1b
        mov     x0, x28
        bl      .Ldc_names
        cbz     x0, 1b
        mov     x0, x28
        bl      al_at
        ldp     x6, x7, [x0, #AT_sptr]
        lit     x0, x1, "error in table "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, " after drop column: no such column: "
        mov     x9, #0
        bl      al_fail1
.Ldc_text:
        la      x9, al_len              // the text without the definition
        ldr     x27, [x9]
        mov     x0, x27
        bl      arena_alloc
        mov     x28, x0
        la      x1, al_src
        ldr     x1, [x1]
        mov     x2, x23
        bl      sq_append
        la      x1, al_src
        ldr     x1, [x1]
        add     x1, x1, x24
        sub     x2, x27, x24
        bl      sq_append
        sub     x27, x0, x28            // the new text: x28, x27 bytes
        bl      al_pool_back
        mov     x23, #0                 // no index may use the column
.Ldc_index:
        la      x9, sc_nent
        ldr     x9, [x9]
        cmp     x23, x9
        b.hs    .Ldc_write
        la      x9, sc_ent
        mov     x10, #SE_SIZE
        madd    x24, x23, x10, x9
        add     x23, x23, #1
        ldr     x9, [x24, #SE_type]
        cmp     x9, #2
        b.ne    .Ldc_index
        ldr     x9, [x24, #SE_sql]
        cbz     x9, .Ldc_index
        ldp     x0, x1, [x24, #SE_tbl]
        ldp     x2, x3, [x20, #TB_name]
        bl      memieq
        cbz     x0, .Ldc_index
        bl      al_pool_mark
        ldp     x0, x1, [x24, #SE_sql]
        bl      al_tokens
        bl      al_walk_index
        mov     x22, #0
1:      la      x9, al_nev
        ldr     x9, [x9]
        cmp     x22, x9
        b.hs    2f
        la      x9, al_ev
        mov     x10, #EV_SIZE
        madd    x9, x22, x10, x9
        add     x22, x22, #1
        ldp     x10, x11, [x9]
        cmp     x10, #EV_EXPRCOL
        b.ne    1b
        str     x11, [sp, #-16]!
        mov     x0, x11
        mov     x1, x25
        mov     x2, x26
        bl      al_nameeq
        ldr     x11, [sp], #16
        cbz     x0, 1b
        mov     x0, x11
        bl      al_at
        ldp     x6, x7, [x0, #AT_sptr]
        lit     x0, x1, "error in index "
        ldp     x2, x3, [x24, #SE_name]
        lit     x4, x5, " after drop column: no such column: "
        mov     x9, #0
        bl      al_fail1
2:      bl      al_pool_back
        b       .Ldc_index
.Ldc_write:
        mov     x0, x20                 // what this driver does not rewrite
        bl      al_unshared
        mov     x0, x20
        bl      al_entry
        ldp     x1, x2, [x0, #SE_name]
        ldp     x3, x4, [x0, #SE_tbl]
        mov     x5, x28
        mov     x6, x27
        bl      al_master_put
        mov     x0, x20
        mov     x1, x21
        bl      al_drop_rows
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
.Ldc_names:     // x0 a token -> x0 = 1 if it is outside [x23, x24) and names the column
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        str     x0, [sp, #-16]!
        bl      al_at
        ldr     x9, [x0, #AT_off]
        ldr     x0, [sp], #16
        cmp     x9, x23
        b.lo    1f
        cmp     x9, x24
        b.hs    1f
        mov     x0, #0
        b       2f
1:      mov     x1, x25
        mov     x2, x26
        bl      al_nameeq
2:      ldp     x29, x30, [sp], #16
        ret
.Ldc_pk:
        lit     x0, x1, "cannot drop PRIMARY KEY column: \""
        b       1f
.Ldc_unique:
        lit     x0, x1, "cannot drop UNIQUE column: \""
1:      ldpo    x2, x3, x19, ST_aold
        lit     x4, x5, "\""
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
.Ldc_only:
        lit     x0, x1, "cannot drop column \""
        ldpo    x2, x3, x19, ST_aold
        lit     x4, x5, "\": no other columns exist"
        mov     x7, #0
        mov     x9, #0
        bl      al_fail1
.Ldc_lost:
        lit     x0, x1, "alter "
        ldp     x2, x3, [x20, #TB_name]
        lit     x4, x5, ": it cannot find the column in its CREATE statement"
        mov     x7, #0
        mov     x9, #0
        bl      al_faild

// al_event(x0 kind, x1 aux, or -1 for any) -> x0 = the token of the first event of that kind, or
// -1
fn al_event
        mov     x9, #0
        la      x10, al_nev
        ldr     x10, [x10]
1:      cmp     x9, x10
        b.hs    8f
        la      x11, al_ev
        mov     x12, #EV_SIZE
        madd    x11, x9, x12, x11
        add     x9, x9, #1
        ldp     x12, x13, [x11]
        cmp     x12, x0
        b.ne    1b
        tbnz    x1, #63, 2f
        ldr     x12, [x11, #EV_aux]
        cmp     x12, x1
        b.ne    1b
2:      mov     x0, x13
        ret_fn
8:      mov     x0, #-1
        ret_fn

// al_rowid_cb(x0 page, x1 header): bt_each: every rowid on the leaf onto ex_rvec
fn al_rowid_cb
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x20, x1
        ldbe16  w21, [x20, #3]
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    9f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x22
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        bl      cell_key
        bl      ex_rv_push
        add     x22, x22, #1
        b       1b
9:      restore x21, x22
        restore x19, x20
        ret_fn

// al_drop_rows(x0 table, x1 column): every row written again without the column, as
// sqlite3AlterDropColumn writes them: the values as stored, a missing one as its DEFAULT, and
// the INTEGER PRIMARY KEY as NULL
fn al_drop_rows
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        la      x9, ex_rvec
        stp     xzr, xzr, [x9]
        str     xzr, [x9, #16]
        ldr     x0, [x19, #TB_root]
        la      x1, al_rowid_cb
        bl      bt_each
        la      x9, ex_rvec
        ldp     x21, x22, [x9]
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    9f
        ldr     x24, [x21, x23, lsl #3] // the rowid
        add     x23, x23, #1
        ldr     x0, [x19, #TB_root]
        mov     x1, x24
        mov     x2, #0
        bl      bt_seek
        cbz     x1, 1b
        mov     x25, x0
        bl      bt_leaf
        mov     x2, x25
        bl      bt_cell
        mov     x1, #PG_LEAF_TABLE
        mov     x2, #0
        bl      pl_fetch
        la      x2, al_vals
        ldr     x3, [x19, #TB_ncols]
        bl      rec_decode
        mov     x25, x0                 // the values the record has
        mov     x26, #0                 // the new record's
        mov     x27, #0                 // the column
2:      ldr     x9, [x19, #TB_ncols]
        cmp     x27, x9
        b.hs    5f
        cmp     x27, x20
        b.eq    4f
        la      x10, al_out
        add     x10, x10, x26, lsl #5
        add     x26, x26, #1
        ldr     x9, [x19, #TB_ipk]
        cmp     x27, x9
        b.eq    3f
        cmp     x27, x25
        b.hs    31f
        la      x11, al_vals
        add     x11, x11, x27, lsl #5
        svcopy  x10, x11
        b       4f
31:     ldr     x11, [x19, #TB_cols]
        mov     x12, #CO_SIZE
        madd    x11, x27, x12, x11
        ldr     x12, [x11, #CO_dkind]
        cmp     x12, #1
        b.ne    3f
        add     x11, x11, #CO_dval
        svcopy  x10, x11
        b       4f
3:      svnull  x10
4:      add     x27, x27, #1
        b       2b
5:      ldr     x0, [x19, #TB_root]
        mov     x1, x24
        bl      wr_drop_overflow
        la      x0, al_out
        mov     x1, x26
        mov     x2, x24
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        ldr     x0, [x19, #TB_root]
        mov     x1, x24
        bl      bt_replace
        b       1b
9:      restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Tokens and walks
// ---------------------------------------------------------------------------------------------

// al_pool_mark() and al_pool_back(): what reading one schema entry took from pd_stmt, given back
fn al_pool_mark
        la      x9, pd_stmt
        ldr     x10, [x9, #PD_used]
        la      x9, al_mark
        str     x10, [x9]
        ret_fn

fn al_pool_back
        la      x9, al_mark
        ldr     x10, [x9]
        la      x9, pd_stmt
        str     x10, [x9, #PD_used]
        ret_fn

// al_tokens(x0 text, x1 len): the text's tokens into al_tok, end tokens last
fn al_tokens
        save    x19, x20
        save    x21, x22
        mov     x20, x1
        bl      px_begin
        la      x0, al_tk
        bl      px_mark
        la      x9, al_tk
        ldr     x10, [x9, #TKF_prev]    // before the first token: where the copy starts
        la      x9, al_src
        str     x10, [x9]
        la      x9, al_len
        str     x20, [x9]
        mov     x19, #0
1:      cmp     x19, #AL_MAXTOK
        b.hs    .Lat_many
        la      x0, al_tk
        bl      px_mark
        bl      px_reserved
        mov     x22, x0
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x21, x19, x10, x9
        la      x9, al_tk
        ldr     x10, [x9, #TKF_type]
        str     x10, [x21, #AT_type]
        str     x22, [x21, #AT_resv]
        ldp     x11, x12, [x9, #TKF_ptr]
        la      x13, al_src
        ldr     x13, [x13]
        sub     x11, x11, x13
        stp     x11, x12, [x21, #AT_off]
        ldp     x11, x12, [x9, #TKF_sptr]
        stp     x11, x12, [x21, #AT_sptr]
        ldr     x11, [x9, #TKF_ival]
        str     x11, [x21, #AT_ival]
        add     x19, x19, #1
        cbz     x10, 2f
        bl      px_next
        b       1b
2:      la      x9, al_ntok
        str     x19, [x9]
        mov     x9, #AL_PAD             // the end, and the padding after it
3:      str     xzr, [x21, #AT_type]
        str     x20, [x21, #AT_off]
        str     xzr, [x21, #AT_len]
        add     x21, x21, #AT_SIZE
        subs    x9, x9, #1
        b.ne    3b
        restore x21, x22
        restore x19, x20
        ret_fn
.Lat_many:
        sq_error "SQLSTATE[HY000]: General error: this driver cannot alter a table whose CREATE statement is this long"

// al_at(x0 i) -> x0 = token i
leaf al_at
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x0, x0, x10, x9
        ret

// al_eof(x0 i) -> x0 = 1 if token i is the end
leaf al_eof
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x9, x0, x10, x9
        ldr     x10, [x9, #AT_type]
        cmp     x10, #0
        cset    x0, eq
        ret

// al_isop(x0 i, x1 op) -> x0 = 1 if token i is that operator
leaf al_isop
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x9, x0, x10, x9
        ldr     x10, [x9, #AT_type]
        cmp     x10, #TK_OP
        b.ne    8f
        ldr     x10, [x9, #AT_ival]
        cmp     x10, x1
        cset    x0, eq
        ret
8:      mov     x0, #0
        ret

// al_iskw(x0 i, x1 word, x2 len) -> x0 = 1 if token i is that word, in any case
fn al_iskw
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x9, x0, x10, x9
        ldr     x10, [x9, #AT_type]
        cmp     x10, #TK_ID
        b.ne    8f
        ldr     x11, [x9, #AT_len]
        cmp     x11, x2
        b.ne    8f
        la      x10, al_src
        ldr     x10, [x10]
        ldr     x12, [x9, #AT_off]
        add     x0, x10, x12
        mov     x3, x2
        mov     x2, x1
        mov     x1, x11
        bl      memieq
        ret_fn
8:      mov     x0, #0
        ret_fn

// al_nameeq(x0 i, x1 name, x2 len) -> x0 = 1 if token i is that name: a word, "quoted" or
// 'string', unquoted, in any case
fn al_nameeq
        la      x9, al_tok
        mov     x10, #AT_SIZE
        madd    x9, x0, x10, x9
        ldr     x10, [x9, #AT_type]
        sub     x10, x10, #TK_ID
        cmp     x10, #(TK_STR - TK_ID)
        b.hi    8f
        mov     x3, x2
        mov     x2, x1
        ldp     x0, x1, [x9, #AT_sptr]
        bl      memieq
        ret_fn
8:      mov     x0, #0
        ret_fn

// al_emit(x0 kind, x1 token, x2 aux)
fn al_emit
        la      x9, al_nev
        ldr     x10, [x9]
        cmp     x10, #AL_MAXEV
        b.hs    .Lat_many
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, al_ev
        mov     x11, #EV_SIZE
        madd    x9, x10, x11, x9
        stp     x0, x1, [x9]
        str     x2, [x9, #EV_aux]
        ret_fn

// al_rep_add(x0 token): a token al_edit replaces; they come in order
fn al_rep_add
        la      x9, al_nrep
        ldr     x10, [x9]
        cmp     x10, #AL_MAXEV
        b.hs    .Lat_many
        add     x11, x10, #1
        str     x11, [x9]
        la      x9, al_rep
        str     x0, [x9, x10, lsl #3]
        ret_fn

// al_skipgroup(x0 i) -> x0: token i is "(": the token after its ")"
fn al_skipgroup
        save    x19, x20
        mov     x19, x0
        mov     x20, #0
1:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_LP
        cbz     x0, 2f
        add     x20, x20, #1
        b       3f
2:      top     x19, OP_RP
        cbz     x0, 3f
        add     x19, x19, #1
        subs    x20, x20, #1
        b.le    9f
        b       1b
3:      add     x19, x19, #1
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// al_iscons(x0 i) -> x0 = 1 if token i starts a table constraint
fn al_iscons
        save    x19, x20
        mov     x19, x0
        tkw     x19, "CONSTRAINT"
        cbnz    x0, 9f
        tkw     x19, "PRIMARY"
        cbnz    x0, 9f
        tkw     x19, "UNIQUE"
        cbnz    x0, 9f
        tkw     x19, "CHECK"
        cbnz    x0, 9f
        tkw     x19, "FOREIGN"
9:      restore x19, x20
        ret_fn

// al_walk_table(): the CREATE TABLE in al_tok, into al_ev
fn al_walk_table
        save    x19, x20
        save    x21, x22
        la      x9, al_nev
        str     xzr, [x9]
        mov     x19, #0
1:      mov     x0, x19                 // CREATE [TEMP] TABLE [IF NOT EXISTS] [schema.]name
        bl      al_eof
        cbnz    x0, 9f
        tkw     x19, "TABLE"
        add     x19, x19, #1
        cbz     x0, 1b
        tkw     x19, "IF"
        cbz     x0, 2f
        add     x19, x19, #3
2:      add     x0, x19, #1
        mov     x1, #OP_DOT
        bl      al_isop
        cbz     x0, 3f
        add     x19, x19, #2
3:      mov     x0, #EV_TNAME
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
        add     x19, x19, #1
        top     x19, OP_LP
        cbz     x0, 9f
        add     x19, x19, #1
        mov     x20, #0                 // the next column's number
        mov     x21, #0                 // 1 once the table constraints have begun
4:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        cbnz    x21, 6f
        mov     x0, x19
        bl      al_iscons
        cbz     x0, 5f
        mov     x21, #1
        mov     x0, #EV_ADDPOS          // the comma before them
        sub     x1, x19, #1
        mov     x2, #0
        bl      al_emit
        b       6f
5:      mov     x0, #EV_COLDEF
        mov     x1, x19
        mov     x2, x20
        bl      al_emit
        add     x20, x20, #1
        add     x0, x19, #1
        bl      al_walk_cons
        mov     x19, x0
        b       7f
6:      mov     x0, x19
        bl      al_walk_tcons
        mov     x19, x0
7:      top     x19, OP_COMMA
        cbz     x0, 71f
        add     x19, x19, #1
        b       4b
71:     top     x19, OP_RP
        cbnz    x0, 8f
        cbnz    x21, 4b                 // the comma between table constraints is optional
        b       9f
8:      cbnz    x21, 9f
        mov     x0, #EV_ADDPOS          // no table constraints: the ")"
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
9:      restore x21, x22
        restore x19, x20
        ret_fn

// al_walk_cons(x0 i) -> x0: a column's type and constraints, up to the "," or ")" after them
fn al_walk_cons
        save    x19, x20
        mov     x19, x0
1:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_COMMA
        cbnz    x0, 9f
        top     x19, OP_RP
        cbnz    x0, 9f
        top     x19, OP_LP
        cbz     x0, 2f
        mov     x0, x19                 // a type's size, DEFAULT (expr)
        bl      al_skipgroup
        mov     x19, x0
        b       1b
2:      tkw     x19, "CHECK"
        cbnz    x0, 3f
        tkw     x19, "AS"
        cbz     x0, 4f
3:      add     x19, x19, #1            // CHECK (expr), [GENERATED ALWAYS] AS (expr)
        top     x19, OP_LP
        cbz     x0, 1b
        mov     x0, x19
        mov     x1, #0
        bl      al_walk_expr
        mov     x19, x0
        b       1b
4:      tkw     x19, "REFERENCES"
        cbz     x0, 5f
        add     x0, x19, #1
        bl      al_walk_refs
        mov     x19, x0
        b       1b
5:      tkw     x19, "COLLATE"
        add     x19, x19, #1
        cbz     x0, 1b
        mov     x0, x19                 // and the collation's name
        bl      al_eof
        cbnz    x0, 9f
        add     x19, x19, #1
        b       1b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// al_walk_tcons(x0 i) -> x0: a table constraint, up to the "," or ")" after it or the next
// constraint
fn al_walk_tcons
        save    x19, x20
        mov     x19, x0
        tkw     x19, "CONSTRAINT"
        cbz     x0, 1f
        add     x19, x19, #1            // and its name
        mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        add     x19, x19, #1
1:      tkw     x19, "PRIMARY"
        cbz     x0, 2f
        add     x19, x19, #2            // PRIMARY KEY
        mov     x20, #2
        b       3f
2:      tkw     x19, "UNIQUE"
        cbz     x0, 4f
        add     x19, x19, #1
        mov     x20, #1
3:      top     x19, OP_LP
        cbz     x0, 7f
        mov     x0, x19
        mov     x1, #EV_KEYCOL
        mov     x2, x20
        bl      al_list
        mov     x19, x0
        b       7f
4:      tkw     x19, "CHECK"
        cbz     x0, 5f
        add     x19, x19, #1
        top     x19, OP_LP
        cbz     x0, 7f
        mov     x0, x19
        mov     x1, #0
        bl      al_walk_expr
        mov     x19, x0
        b       7f
5:      tkw     x19, "FOREIGN"
        cbz     x0, 6f
        add     x19, x19, #2            // FOREIGN KEY
        top     x19, OP_LP
        cbz     x0, 7f
        mov     x0, x19
        mov     x1, #EV_FKCHILD
        mov     x2, #0
        bl      al_list
        mov     x19, x0
        tkw     x19, "REFERENCES"
        cbz     x0, 7f
        add     x0, x19, #1
        bl      al_walk_refs
        mov     x19, x0
        b       7f
6:      mov     x0, x19                 // a constraint this walk does not know: past its word
        bl      al_eof
        cbnz    x0, 9f
        add     x19, x19, #1
7:      mov     x0, x19                 // ON CONFLICT, ON DELETE, DEFERRABLE ...: to its end
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_COMMA
        cbnz    x0, 9f
        top     x19, OP_RP
        cbnz    x0, 9f
        mov     x0, x19
        bl      al_iscons
        cbnz    x0, 9f
        top     x19, OP_LP
        cbz     x0, 8f
        mov     x0, x19
        bl      al_skipgroup
        mov     x19, x0
        b       7b
8:      add     x19, x19, #1
        b       7b
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// al_list(x0 i, x1 kind, x2 aux) -> x0: token i is "(": the first token of each item is an event
// of that kind; returns the token after the ")"
fn al_list
        save    x19, x20
        save    x21, x22
        add     x19, x0, #1
        mov     x20, x1
        mov     x21, x2
1:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_RP
        cbnz    x0, 8f
        mov     x0, x20
        mov     x1, x19
        mov     x2, x21
        bl      al_emit
        add     x19, x19, #1
2:      mov     x0, x19                 // COLLATE, ASC, DESC: to the "," or ")"
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_COMMA
        cbz     x0, 3f
        add     x19, x19, #1
        b       1b
3:      top     x19, OP_RP
        cbnz    x0, 8f
        top     x19, OP_LP
        cbz     x0, 4f
        mov     x0, x19
        bl      al_skipgroup
        mov     x19, x0
        b       2b
4:      add     x19, x19, #1
        b       2b
8:      add     x19, x19, #1
9:      mov     x0, x19
        restore x21, x22
        restore x19, x20
        ret_fn

// al_walk_refs(x0 i) -> x0: after REFERENCES: the table, and its columns if they are named
fn al_walk_refs
        save    x19, x20
        mov     x19, x0
        bl      al_eof
        cbnz    x0, 9f
        mov     x0, #EV_REFTAB
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
        add     x19, x19, #1
        top     x19, OP_LP
        cbz     x0, 9f
        mov     x0, x19
        mov     x1, #EV_REFCOL
        mov     x2, #0
        bl      al_list
        mov     x19, x0
9:      mov     x0, x19
        restore x19, x20
        ret_fn

// al_walk_expr(x0 i, x1 0: token i is "(" and the expression ends at its ")", 1: it runs to the
// end) -> x0 = the token after it. Every name that can be a column is an event; a function's
// name, a collation's and a word that is never a name are not.
fn al_walk_expr
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        mov     x21, x1
        mov     x20, #0                 // depth
        cbnz    x21, 1f
        mov     x20, #1
        add     x19, x19, #1
1:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        top     x19, OP_LP
        cbz     x0, 2f
        add     x20, x20, #1
        add     x19, x19, #1
        b       1b
2:      top     x19, OP_RP
        cbz     x0, 3f
        sub     x20, x20, #1
        add     x19, x19, #1
        cbnz    x21, 1b
        cbz     x20, 9f
        b       1b
3:      mov     x0, x19
        bl      al_at
        ldr     x9, [x0, #AT_type]
        cmp     x9, #TK_QID
        b.eq    4f
        cmp     x9, #TK_ID
        b.ne    8f
        ldr     x9, [x0, #AT_resv]
        cbnz    x9, 8f
4:      add     x0, x19, #1             // a function: name(
        mov     x1, #OP_LP
        bl      al_isop
        cbnz    x0, 8f
        add     x0, x19, #1             // a table: name.
        mov     x1, #OP_DOT
        bl      al_isop
        cbz     x0, 5f
        mov     x0, #EV_QUAL
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
        b       8f
5:      cbz     x19, 6f                 // a collation: COLLATE name
        sub     x22, x19, #1
        tkw     x22, "COLLATE"
        cbnz    x0, 8f
6:      mov     x0, #EV_EXPRCOL
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
8:      add     x19, x19, #1
        b       1b
9:      mov     x0, x19
        restore x21, x22
        restore x19, x20
        ret_fn

// al_walk_index(): the CREATE INDEX in al_tok, into al_ev
fn al_walk_index
        save    x19, x20
        la      x9, al_nev
        str     xzr, [x9]
        mov     x19, #0
1:      mov     x0, x19
        bl      al_eof
        cbnz    x0, 9f
        tkw     x19, "ON"
        add     x19, x19, #1
        cbz     x0, 1b
        mov     x0, #EV_TNAME
        mov     x1, x19
        mov     x2, #0
        bl      al_emit
        add     x19, x19, #1
        top     x19, OP_LP
        cbz     x0, 9f
        mov     x0, x19
        mov     x1, #0
        bl      al_walk_expr
        mov     x19, x0
        tkw     x19, "WHERE"
        cbz     x0, 9f
        add     x0, x19, #1
        mov     x1, #1
        bl      al_walk_expr
9:      restore x19, x20
        ret_fn

// ---------------------------------------------------------------------------------------------
// Writing
// ---------------------------------------------------------------------------------------------

// al_edit(x0 new name, x1 length, x2 1 to quote it everywhere) -> x0 = al_src with each token of
// al_rep replaced by the name, x1 = its length. Quoted, the name is "name" with each " doubled,
// and a space follows it when a quote comes next (renameEditSql).
fn al_edit
        save    x19, x20
        save    x21, x22
        save    x23, x24
        save    x25, x26
        save    x27, x28
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x0, x20, #1             // the quoted form
        add     x0, x0, #2
        bl      arena_alloc
        mov     x22, x0
        mov     w9, #'"'
        strb    w9, [x22]
        mov     x10, #1
        mov     x11, #0
1:      cmp     x11, x20
        b.hs    2f
        ldrb    w12, [x19, x11]
        strb    w12, [x22, x10]
        add     x10, x10, #1
        add     x11, x11, #1
        cmp     w12, #'"'
        b.ne    1b
        strb    w12, [x22, x10]
        add     x10, x10, #1
        b       1b
2:      strb    w9, [x22, x10]
        add     x23, x10, #1            // its length
        la      x9, al_nrep             // room: the text, and each replacement quoted and spaced
        ldr     x9, [x9]
        add     x10, x23, #1
        la      x11, al_len
        ldr     x11, [x11]
        madd    x0, x9, x10, x11
        add     x0, x0, #16
        bl      arena_alloc
        mov     x24, x0                 // the text
        mov     x25, x0                 // where it goes on
        mov     x26, #0                 // where the source goes on
        mov     x27, #0                 // the replacement
3:      la      x9, al_nrep
        ldr     x9, [x9]
        cmp     x27, x9
        b.hs    7f
        la      x9, al_rep
        ldr     x0, [x9, x27, lsl #3]
        add     x27, x27, #1
        bl      al_at
        ldp     x28, x9, [x0, #AT_off]  // the token: offset, length
        str     x9, [sp, #-16]!
        mov     x0, x25                 // the text before it
        la      x1, al_src
        ldr     x1, [x1]
        add     x1, x1, x26
        sub     x2, x28, x26
        bl      sq_append
        mov     x25, x0
        ldr     x9, [sp], #16
        add     x26, x28, x9
        cbnz    x21, 4f
        la      x10, al_src             // bare where it was bare
        ldr     x10, [x10]
        ldrb    w0, [x10, x28]
        bl      px_idchar
        cbz     x0, 4f
        mov     x0, x25
        mov     x1, x19
        mov     x2, x20
        bl      sq_append
        mov     x25, x0
        b       3b
4:      mov     x0, x25
        mov     x1, x22
        mov     x2, x23
        bl      sq_append
        mov     x25, x0
        la      x9, al_len
        ldr     x9, [x9]
        cmp     x26, x9
        b.hs    3b
        la      x10, al_src
        ldr     x10, [x10]
        ldrb    w11, [x10, x26]
        cmp     w11, #'"'
        b.ne    3b
        mov     w11, #' '
        strb    w11, [x25], #1
        b       3b
7:      mov     x0, x25                 // the rest
        la      x1, al_src
        ldr     x1, [x1]
        add     x1, x1, x26
        la      x2, al_len
        ldr     x2, [x2]
        sub     x2, x2, x26
        bl      sq_append
        sub     x1, x0, x24
        mov     x0, x24
        restore x27, x28
        restore x25, x26
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn

// al_master_put(x0 entry, x1 name, x2 nlen, x3 tbl_name, x4 tlen, x5 sql (0: NULL), x6 slen):
// the entry's sqlite_schema row written again, with its type and rootpage as they were
fn al_master_put
        save    x19, x20
        save    x21, x22
        mov     x19, x0
        la      x20, al_mv
        mov     x9, #SV_TEXT
        lit     x10, x11, "table"
        ldr     x12, [x19, #SE_type]
        cmp     x12, #2
        b.ne    1f
        lit     x10, x11, "index"
1:      str     x9, [x20, #SV_type]
        stp     x10, x11, [x20, #SV_i]
        add     x10, x20, #SV_SIZE
        str     x9, [x10, #SV_type]
        stp     x1, x2, [x10, #SV_i]
        add     x10, x20, #(2 * SV_SIZE)
        str     x9, [x10, #SV_type]
        stp     x3, x4, [x10, #SV_i]
        add     x10, x20, #(3 * SV_SIZE)
        mov     x11, #SV_INT
        ldr     x12, [x19, #SE_root]
        stp     x11, x12, [x10]
        stp     xzr, xzr, [x10, #16]
        add     x10, x20, #(4 * SV_SIZE)
        svnull  x10
        cbz     x5, 2f
        str     x9, [x10, #SV_type]
        stp     x5, x6, [x10, #SV_i]
2:      ldr     x21, [x19, #SE_rowid]
        mov     x0, #1
        mov     x1, x21
        bl      wr_drop_overflow
        la      x0, al_mv
        mov     x1, #5
        mov     x2, x21
        bl      wr_cell
        mov     x2, x0
        mov     x3, x1
        mov     x0, #1
        mov     x1, x21
        bl      bt_replace
        restore x21, x22
        restore x19, x20
        ret_fn

// al_fail1(x0..x9: five (text, length) parts): "SQLSTATE[HY000]: General error: 1 <parts>", as
// SQLite reports what it cannot prepare. al_fail19 words it as a constraint (23000, 19), as
// SQLite reports what raise(ABORT) stopped, and al_faild as what this driver does not do. None
// returns.
fn al_fail1
        bl      .Laf_keep
        bl      px_err_start
        b       .Laf_parts

fn al_fail19
        bl      .Laf_keep
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[23000]: Integrity constraint violation: 19 "
        bl      sq_append
        b       .Laf_parts

fn al_faild
        bl      .Laf_keep
        la      x0, px_msg
        lit     x1, x2, "SQLSTATE[HY000]: General error: this driver cannot "
        bl      sq_append
        b       .Laf_parts
.Laf_keep:
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        mov     x26, x7
        mov     x27, x8
        mov     x28, x9
        ret
.Laf_parts:
        mov     x1, x19
        mov     x2, x20
        bl      fk_app
        mov     x1, x21
        mov     x2, x22
        bl      fk_app
        mov     x1, x23
        mov     x2, x24
        bl      fk_app
        mov     x1, x25
        mov     x2, x26
        bl      fk_app
        mov     x1, x27
        mov     x2, x28
        bl      fk_app
        la      x1, px_msg
        sub     x1, x0, x1
        la      x0, px_msg
        bl      sq_fail
