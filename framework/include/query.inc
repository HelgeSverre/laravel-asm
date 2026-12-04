// framework/include/query.inc
//
// The general executor's structures (Query.s, Select.s, Aggregate.s): a SELECT that reads more
// than one table, groups, aggregates, removes duplicates or holds a subquery.

        .ifndef QUERY_INC
        .set    QUERY_INC, 1

// A SELECT, as Query.s resolves and plans it (ST_q points here)
        .set QX_stmt, 0
        .set QX_up, 8                   // the SELECT this one is a subquery of, or 0
        .set QX_nfrom, 16               // FROM items (FI_*)
        .set QX_from, 24
        .set QX_lo, 32                  // ex_row slots of its FROM items: lo up to hi
        .set QX_fhi, 40
        .set QX_refmax, 48              // the largest slot of an enclosing SELECT it reads, or -1
        .set QX_corr, 56                // 1 if it reads an enclosing SELECT's columns
        .set QX_naggs, 64               // aggregate nodes, one per distinct aggregate
        .set QX_aggs, 72
        .set QX_acap, 80
        .set QX_mm, 88                  // the min() or max() whose row bare columns come from, or -1
        .set QX_isagg, 96
        .set QX_nsnap, 104              // slots bare columns read, kept per group
        .set QX_snap, 112
        .set QX_alias, 120              // resolving: a result column's alias may stand for it
        .set QX_pre, 128                // WHERE terms that read none of its tables, or 0
        .set QX_needsort, 136           // ORDER BY needs a sort
        .set QX_gcoll, 144              // the collation of each GROUP BY term
        .set QX_rcoll, 152              // of each result column (DISTINCT)
        .set QX_ocoll, 160              // of each ORDER BY term
        .set QX_akind, 168              // AGK_* of each aggregate
        .set QX_acoll, 176              // the collation of each aggregate's argument
        .set QX_gen, 184                // the execution QX_obuf was made for
        .set QX_obuf, 192               // a result row
        .set QX_limit, 200              // rows still to deliver, or -1
        .set QX_offset, 208             // rows still to skip
        .set QX_stop, 216
        .set QX_nout, 224               // rows delivered
        .set QX_consumer, 232           // consumer(x0 context, x1 values, x2 count, x3 qx) -> 1 to stop
        .set QX_ctx, 240
        .set QX_groups, 248             // GROUP BY: a hash set of groups (HS_*)
        .set QX_glist, 256              // the groups in the order they were made
        .set QX_gn, 264
        .set QX_gcap, 272
        .set QX_single, 280             // aggregates without GROUP BY: the one group
        .set QX_dist, 288               // DISTINCT: a hash set of result rows
        .set QX_svec, 296               // rows waiting for the sort
        .set QX_sn, 304
        .set QX_scap, 312
        .set QX_cgen, 320               // subqueries: the execution QX_cval belongs to
        .set QX_cval, 328               // a scalar subquery's value, or EXISTS' answer (32 bytes)
        .set QX_cset, 360               // IN (SELECT ...): the values as a hash set
        .set QX_cnull, 368              // and whether one of them was NULL
        .set QX_cany, 376               // the subquery produced a row
        .set QX_ord, 384                // the FROM items in the order the loops run, outermost first
        .set QX_terms, 392              // WHERE's and inner joins' ON terms, AND split: array,
        .set QX_nterms, 400             // how many, capacity
        .set QX_tcap, 408
        .set QX_cord, 416               // a compound: the result column each ORDER BY term sorts by
        .set QX_caff, 424               // and each column's affinity, as a subquery in FROM
        .set QX_SIZE, 432

// A hash set: entries chained per bucket
        .set HS_buckets, 0
        .set HS_cap, 8
        .set HS_n, 16
        .set HS_SIZE, 24
        .set EN_next, 0
        .set EN_hash, 8
        .set EN_len, 16
        .set EN_user, 24
        .set EN_key, 32                 // the key's bytes

// A group: its GROUP BY values, the bare columns of the row they come from, the aggregates
        .set GR_keys, 0
        .set GR_snap, 8                 // SN_SIZE per QX_snap slot
        .set GR_aggs, 16                // AG_SIZE per aggregate
        .set GR_hassnap, 24
        .set GR_SIZE, 32

// A value kept past its row: the value, then a buffer of its own for TEXT and BLOB bytes
        .set SN_val, 0
        .set SN_buf, 32
        .set SN_cap, 40
        .set SN_SIZE, 48

// An aggregate's state in a group (func.c's SumCtx, the min/max Mem, the group_concat string)
        .set AG_cnt, 0
        .set AG_isum, 8
        .set AG_rsum, 16
        .set AG_rerr, 24
        .set AG_flags, 32
        .set AG_dset, 40                // DISTINCT: the values seen, as a hash set
        .set AG_val, 48                 // an SN: min/max's best, group_concat's text
        .set AG_SIZE, 96
        .set AGF_APPROX, 1
        .set AGF_OVRFL, 2
        .set AGF_HAS, 4

// Aggregate kinds
        .set AGK_COUNTSTAR, 0
        .set AGK_COUNT, 1
        .set AGK_SUM, 2
        .set AGK_TOTAL, 3
        .set AGK_AVG, 4
        .set AGK_MIN, 5
        .set AGK_MAX, 6
        .set AGK_GCONCAT, 7

// How a FROM item's rows are read (FI_access, Access.s)
        .set AX_SCAN, 0                 // every row, in rowid order
        .set AX_ROWID, 1                // rowid = or IN FI_keys[0], or between FI_lo and FI_hi
        .set AX_INDEX, 2                // the index's first FI_nkeys columns = or IN FI_keys, then
                                        // the next one (the rowid after the last) between FI_lo
                                        // and FI_hi
        .set AX_SUB, 3                  // a subquery's rows, made once per execution

        .endif  // QUERY_INC
