// framework/src/Database/SQLite/Query.s
//
// SELECT beyond one table read row by row: aggregates and GROUP BY, DISTINCT, joins and
// subqueries.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .bss
        .balign 8
        .global ex_gen
ex_gen:         .skip 8                 // bumped by every statement: what was cached before is stale

        .text

// qx_resolve_agg(x0 node): an aggregate where none is allowed
fn qx_resolve_agg
        save    x19, x20
        mov     x19, x0
        bl      px_err_start
        lit     x1, x2, "misuse of aggregate function "
        bl      sq_append
        mov     x20, x0
        mov     x0, x19
        bl      fx_name
        mov     x2, x1
        mov     x1, x0
        mov     x0, x20
        bl      sq_append
        lit     x1, x2, "()"
        bl      sq_append
        bl      px_err_end

// qx_resolve_node(x0 node): subqueries
fn qx_resolve_node
        ret_fn

// qx_eval_node(x0 node, x1 out)
fn qx_eval_node
        mov     x0, x1
        bl      fx_null
        ret_fn
