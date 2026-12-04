// framework/include/sqlite.inc
//
// The SQLite driver's constants and accessors, shared by framework/src/Database/SQLite/*.s.
// Everything here comes from https://www.sqlite.org/fileformat2.html and lockingv3.html.

        .ifndef SQLITE_INC
        .set    SQLITE_INC, 1

        .set SQ_MAXPAGE, 65536          // the largest page size the format allows
        .set SQ_MAXDEPTH, 20            // a b-tree deeper than this is corrupt, or the universe
        .set SQ_CL_MAX, 32776           // cells a cell list can hold: a 64 KiB page has at most 32767

// The lock-byte page: one byte for PENDING, one for RESERVED, 510 for SHARED (os_unix.c)
        .set SQ_PENDING, 0x40000000
        .set SQ_RESERVED, 0x40000001
        .set SQ_SHARED_FIRST, 0x40000002
        .set SQ_SHARED_SIZE, 510

// sq_lock
        .set LOCK_NONE, 0
        .set LOCK_SHARED, 1
        .set LOCK_RESERVED, 2
        .set LOCK_EXCLUSIVE, 4

// b-tree page types
        .set PG_INTERIOR_INDEX, 0x02
        .set PG_INTERIOR_TABLE, 0x05
        .set PG_LEAF_INDEX, 0x0a
        .set PG_LEAF_TABLE, 0x0d

// sq_begin flags
        .set TX_WRITE, 1
        .set TX_CREATE, 2

// fcntl(2) record locks
        .set F_GETLK, 5
        .set F_SETLK, 6
        .set F_RDLCK, 0
        .set F_WRLCK, 1
        .set F_UNLCK, 2

// ldbe16 w0, [x1, #3]: a big-endian u16. Every multi-byte integer in the format is big-endian.
        .macro  ldbe16 wd, addr:vararg
        ldrh    \wd, \addr
        rev16   \wd, \wd
        .endm

        .macro  ldbe32 wd, addr:vararg
        ldr     \wd, \addr
        rev     \wd, \wd
        .endm

// stbe16 w0, [x1, #3]. The stores clobber w16.
        .macro  stbe16 ws, addr:vararg
        rev16   w16, \ws
        strh    w16, \addr
        .endm

        .macro  stbe32 ws, addr:vararg
        rev     w16, \ws
        str     w16, \addr
        .endm

// ---------------------------------------------------------------------------------------------
// The SQL layer (Value.s, Parser.s, Schema.s, Index.s, Exec.s)
// ---------------------------------------------------------------------------------------------

// A value, as a register of SQLite's VDBE holds it: 32 bytes
        .set SV_type, 0
        .set SV_i, 8                    // the INTEGER, the REAL's bits, or where TEXT/BLOB bytes are
        .set SV_n, 16                   // bytes of TEXT/BLOB
        .set SV_SIZE, 32
        .set SV_NULL, 0
        .set SV_INT, 1
        .set SV_REAL, 2
        .set SV_TEXT, 3
        .set SV_BLOB, 4

// Type affinity (datatype3.html, 3). Numeric affinities are NUMERIC and above.
        .set AFF_NONE, 0
        .set AFF_BLOB, 1
        .set AFF_TEXT, 2
        .set AFF_NUMERIC, 3
        .set AFF_INTEGER, 4
        .set AFF_REAL, 5

        .set SQ_MAXCOL, 256             // columns in a table this driver reads
        .set SQ_MAXIDXCOL, 16           // columns in an index

// A table, as the schema cache holds it
        .set TB_name, 0
        .set TB_nlen, 8
        .set TB_root, 16
        .set TB_ncols, 24
        .set TB_cols, 32                // CO_SIZE each
        .set TB_ipk, 40                 // the INTEGER PRIMARY KEY column, or -1
        .set TB_flags, 48
        .set TB_why, 56                 // why writes (or everything) are refused: text, length
        .set TB_whylen, 64
        .set TB_index, 72               // the first of its indexes
        .set TB_next, 80
        .set TB_nuq, 88                 // UNIQUE and PRIMARY KEY constraints, for autoindexes
        .set TB_uq, 96                  // pointer to TB_nuq arrays of (n, columns[SQ_MAXIDXCOL])
        .set TB_nfk, 104                // its foreign keys: FK_SIZE each, at TB_fk (Constraint.s)
        .set TB_fk, 112
        .set TB_nchk, 120               // its CHECK constraints: CK_SIZE each, at TB_chk
        .set TB_chk, 128
        .set TB_refs, 136               // the first foreign key that references it (FK_nextref)
        .set TB_npk, 144                // PRIMARY KEY columns (the rowid's too), at TB_pk
        .set TB_pk, 152
        .set TB_SIZE, 160
        .set TBF_READONLY, 1            // reads only: TB_why says why
        .set TBF_UNUSABLE, 2            // neither: TB_why says why
        .set TBF_AUTOINC, 4
        .set TBF_SYSTEM, 8              // sqlite_schema itself
        .set UQ_SIZE, 8 * (SQ_MAXIDXCOL + 1)

// A column
        .set CO_name, 0
        .set CO_nlen, 8
        .set CO_aff, 16
        .set CO_notnull, 24
        .set CO_dkind, 32               // DEFAULT: 0 none (NULL), 1 the value, 2 CURRENT_TIMESTAMP,
        .set CO_dval, 40                // 3 CURRENT_DATE, 4 CURRENT_TIME
        .set CO_coll, 72                // 0 BINARY, 1 another collation
        .set CO_isint, 80               // 1 if the declared type is exactly INTEGER
        .set CO_type, 88                // the declared type, as written
        .set CO_tlen, 96
        .set CO_dtext, 104              // the DEFAULT, as written (PRAGMA table_info)
        .set CO_dtlen, 112
        .set CO_SIZE, 120
        .set DK_EXPR, 5                 // CO_dkind: an expression, its node at CO_dval + SV_i

// An index
        .set IX_name, 0
        .set IX_nlen, 8
        .set IX_root, 16
        .set IX_table, 24
        .set IX_unique, 32
        .set IX_ncols, 40
        .set IX_flags, 48               // IXF_*: an index this driver cannot keep or use
        .set IX_next, 56
        .set IX_cols, 64                // column numbers, SQ_MAXIDXCOL of them
        .set IX_SIZE, 64 + 8 * SQ_MAXIDXCOL
        .set IXF_PARTIAL, 1
        .set IXF_EXPR, 2
        .set IXF_DESC, 4
        .set IXF_COLLATE, 8
        .set IXF_UNKNOWN, 16            // an autoindex whose constraint was not found

// Statement kinds
        .set SK_SELECT, 1
        .set SK_INSERT, 2
        .set SK_UPDATE, 3
        .set SK_DELETE, 4
        .set SK_CREATE_TABLE, 5
        .set SK_CREATE_INDEX, 6
        .set SK_DROP_TABLE, 7
        .set SK_DROP_INDEX, 8

// A prepared statement
        .set ST_kind, 0
        .set ST_table, 8                // the table, once resolved
        .set ST_nparam, 16              // ? parameters
        .set ST_where, 24
        .set ST_ncol, 32                // result columns, insert columns or assignments
        .set ST_cols, 40
        .set ST_count, 48               // SELECT count(*)
        .set ST_norder, 56
        .set ST_order, 64               // (expression, 1 if DESC) pairs
        .set ST_limit, 72
        .set ST_offset, 80
        .set ST_access, 88              // AC_*
        .set ST_akeys, 96               // the seek's key expressions
        .set ST_anks, 104               // how many
        .set ST_aindex, 112
        .set ST_sorted, 120             // 1: the rows come in ORDER BY order already
        .set ST_nrows, 128              // INSERT: rows of ST_nvals expressions
        .set ST_rows, 136
        .set ST_name, 144               // the table (DML) or the object (DDL), as written
        .set ST_nlen, 152
        .set ST_ifx, 160                // IF [NOT] EXISTS
        .set ST_text, 168               // DDL: the statement from the name on, for sqlite_schema
        .set ST_tlen, 176
        .set ST_def, 184                // CREATE TABLE: the table; CREATE INDEX: the index
        .set ST_unique, 192
        .set ST_onname, 200             // CREATE INDEX: the table's name
        .set ST_onlen, 208
        .set ST_star, 216               // SELECT *: every column, in table order
        .set ST_ilist, 224              // INSERT: the column (slot) each value goes to
        .set ST_alias, 232              // FROM t AS alias
        .set ST_alen, 240
        .set ST_nvals, 248              // INSERT: values per row
        .set ST_SIZE, 768
        .set AC_SCAN, 0
        .set AC_ROWID, 1                // rowid = key
        .set AC_INDEX, 2                // the index's first ST_anks columns = keys

// Result column: (expression, name, name length, 1 if the name is an alias)
        .set RC_expr, 0
        .set RC_name, 8
        .set RC_nlen, 16
        .set RC_alias, 24
        .set RC_SIZE, 32

// Transactions, savepoints, PRAGMA, ALTER TABLE and the INSERT clauses (statement fields 512-760,
// statement kinds 20-39; Txn.s, Pragma.s, Alter.s and Upsert.s)
        .set SK_BEGIN, 20
        .set SK_COMMIT, 21              // COMMIT and END
        .set SK_ROLLBACK, 22            // ROLLBACK [TO name]
        .set SK_SAVEPOINT, 23
        .set SK_RELEASE, 24
        .set SK_PRAGMA, 25
        .set SK_ALTER, 26
        .set ST_txmode, 512             // BEGIN: 0 DEFERRED, 1 IMMEDIATE, 2 EXCLUSIVE
        .set ST_spname, 520             // SAVEPOINT, RELEASE, ROLLBACK TO: the savepoint's name
        .set ST_splen, 528
        .set ST_rbto, 536               // ROLLBACK: 1 for ROLLBACK TO
        .set ST_pname, 544              // PRAGMA: its name
        .set ST_plen, 552
        .set ST_parg, 560               // the argument, as written (0: none)
        .set ST_palen, 568
        .set ST_pset, 576               // 1: name = value, 0: name(value) or name alone
        .set ST_alter, 584              // ALTER TABLE: AL_*; ST_name is the table
        .set ST_aname, 592              // RENAME: the new name, unquoted
        .set ST_alen, 600
        .set ST_aquote, 608             // 1 if the new name was written quoted
        .set ST_aold, 616               // RENAME COLUMN, DROP COLUMN: the column, unquoted
        .set ST_aolen, 624
        .set ST_aoldw, 632              // and as written
        .set ST_aowlen, 640
        .set ST_acol, 648               // ADD COLUMN: the definition, as written (ST_def: it read
        .set ST_aclen, 656              // as the one column of a table)
        .set AL_RENAME, 1
        .set AL_RENAMECOL, 2
        .set AL_ADD, 3
        .set AL_DROP, 4
        .set ST_ins, 664                // INSERT: 1 when Upsert.s runs it (any of the next four)
        .set ST_onerr, 672              // INSERT OR ...: OE_*
        .set ST_sel, 680                // INSERT ... SELECT: the SELECT
        .set ST_ups, 688                // ON CONFLICT: the first clause (UC_*, Upsert.s)
        .set ST_dflt, 696               // 1: DEFAULT VALUES
        .set OE_ABORT, 0                // what a failed constraint does (lang_conflict.html)
        .set OE_ROLLBACK, 1
        .set OE_FAIL, 2
        .set OE_IGNORE, 3
        .set OE_REPLACE, 4
        .set OE_UPDATE, 5               // DO UPDATE
        .set UP_XBASE, SQ_MAXCOL + 1    // excluded.column reads ex_row at UP_XBASE + its slot

// A sqlite_schema row, as Schema.s collects them into sc_ent (sc_nent of them)
        .set SE_type, 0                 // 1 table, 2 index, 3 trigger, 4 view
        .set SE_name, 8
        .set SE_nlen, 16
        .set SE_tbl, 24
        .set SE_tlen, 32
        .set SE_root, 40
        .set SE_sql, 48
        .set SE_slen, 56
        .set SE_rowid, 64
        .set SE_SIZE, 72

// A foreign key (Constraint.s)
        .set FK_parent, 0               // the parent table's name, as written
        .set FK_plen, 8
        .set FK_n, 16                   // columns
        .set FK_ondel, 24               // FKA_*
        .set FK_onupd, 32
        .set FK_defer, 40               // 1: DEFERRABLE INITIALLY DEFERRED
        .set FK_named, 48               // 1: the parent's columns are named
        .set FK_child, 56               // the table it belongs to
        .set FK_ptab, 64                // the parent table, or 0 (schema load)
        .set FK_pix, 72                 // the parent key's index; -1 the rowid; 0 not looked up yet
        .set FK_cix, 80                 // an index on the child columns; -1 the rowid; -2 none
        .set FK_nextref, 88             // the next foreign key that references the same parent
        .set FK_cols, 96                // the child's column numbers (SQ_MAXIDXCOL)
        .set FK_pslots, 224             // the parent's column numbers, once looked up
        .set FK_pnames, 352             // the parent's columns as written: (name, length) each
        .set FK_imap, 608               // the parent index's column j is FK column FK_imap[j]
        .set FK_cimap, 736              // and the child index's column j is FK column FK_cimap[j]
        .set FK_SIZE, 864
        .set FKA_NONE, 0                // NO ACTION
        .set FKA_RESTRICT, 1
        .set FKA_SETNULL, 2
        .set FKA_SETDEFAULT, 3
        .set FKA_CASCADE, 4

// A CHECK constraint: its name (the expression's text when it has none) and expression
        .set CK_name, 0
        .set CK_nlen, 8
        .set CK_expr, 16
        .set CK_ready, 24               // 1 once its names are resolved
        .set CK_SIZE, 32

// UPDATE assignment: (column name, its length, expression, slot)
        .set AS_name, 0
        .set AS_nlen, 8
        .set AS_expr, 16
        .set AS_slot, 24
        .set AS_SIZE, 32

// An expression node
        .set EX_op, 0
        .set EX_a, 8
        .set EX_b, 16
        .set EX_c, 24
        .set EX_d, 32
        .set EX_e, 40
        .set EX_SIZE, 48
        .set EK_COL, 1                  // a: slot (a column, or ncols for the rowid); b: affinity
        .set EK_PARAM, 2                // a: parameter number, from 0
        .set EK_LIT, 3                  // a: the value
        .set EK_CMP, 4                  // a, b: operands; c: CMP_*; d: affinity for both
        .set EK_AND, 5
        .set EK_OR, 6
        .set EK_NOT, 7
        .set EK_ISNULL, 8               // a; c: 1 for NOT NULL
        .set EK_IN, 9                   // a; b: list of nodes; c: count; d: 1 for NOT IN; e: affinity
        .set EK_LIKE, 10                // a, b; c: 1 for NOT LIKE; d: ESCAPE node or 0
        .set EK_NEG, 11                 // a
        .set EK_COUNT, 12               // count(*)
        .set EK_NAME, 13                // a, b: a column name, before it is resolved; c, d: qualifier
        .set EK_IS, 14                  // a, b; c: 1 for IS NOT; d: affinity
        .set CMP_EQ, 0
        .set CMP_NE, 1
        .set CMP_LT, 2
        .set CMP_LE, 3
        .set CMP_GT, 4
        .set CMP_GE, 5

// svcopy x0, x1: the value at [x1] into [x0]. Clobbers x12 and x13.
        .macro  svcopy dst, src
        ldp     x12, x13, [\src]
        stp     x12, x13, [\dst]
        ldp     x12, x13, [\src, #16]
        stp     x12, x13, [\dst, #16]
        .endm

// svnull x0: NULL into [x0]
        .macro  svnull dst
        stp     xzr, xzr, [\dst]
        stp     xzr, xzr, [\dst, #16]
        .endm

// sq_error "text": abort 500 with an SQLSTATE-shaped message. Never returns.
        .macro  sq_error text
        lit     x0, x1, "\text"
        bl      sq_fail
        .endm

        .endif  // SQLITE_INC
