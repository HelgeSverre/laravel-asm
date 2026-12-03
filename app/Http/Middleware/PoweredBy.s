// app/Http/Middleware/PoweredBy.s

        .include "framework/include/laravel.inc"

middleware PoweredBy
        header  "X-Powered-By", "AArch64"
        next
        ret_fn
