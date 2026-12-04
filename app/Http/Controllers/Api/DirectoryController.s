// app/Http/Controllers/Api/DirectoryController.s
//
// Raw SQL and transactions through the DB facade. Needs DB_CONNECTION=sqlite; on the flat-file
// driver every DB call is a 500.

        .include "framework/include/laravel.inc"
        .include "framework/include/sqlite.inc"

        .bss
        .balign 8
dir_now:        .skip 24

        .text

// dir_id(x0, x1 = an input) -> x0 = the id it holds, or a 404
fn dir_id
        cbz     x0, 1f
        bl      dec_to_u64
        cbz     x1, 1f
        cbz     x0, 1f
        ret_fn
1:      abort   404

// GET /api/directory?after=3
//
//   return [
//       'total' => DB::scalar('select count(*) from users'),
//       'users' => DB::select('select id, name, email from users where id > ? order by id limit 5',
//                             [$request->integer('after')]),
//   ];
controller Api_DirectoryController_index
        save    x19, x20
        db      scalar, "select count(*) from users"
        mov     x19, x1
        input   "after"
        cbz     x0, 1f
        bl      dec_to_u64
        cbnz    x1, 2f
1:      mov     x0, #0
2:      bind    int
        db      select, "select id, name, email from users where id > ? order by id limit 5"
        mov     x20, x0
        bl      response_json
        out     "{\"total\":"
        mov     x0, x19
        bl      out_u64
        out     ",\"users\":"
        mov     x0, x20
        bl      db_json
        mov     w0, #'}'
        bl      out_char
        restore x19, x20
        ret_fn

// POST /api/directory/swap-emails  user=2&other=3
//
//   DB::transaction(function () use ($user, $other) {
//       $email = DB::scalar('select email from users where id = ?', [$user]) ?? abort(404);
//       DB::update("update users set email = '' where id = ?", [$user]);    // out of the unique index's way
//       touch_users($user, $other);
//       $theirs = DB::scalar('select email from users where id = ?', [$other]) ?? abort(404);
//       DB::update('update users set email = ? where id = ?', [$email, $other]);
//       DB::update('update users set email = ? where id = ?', [$theirs, $user]);
//   }, attempts: 3);
//
//   return DB::select('select id, name, email from users where id in (?, ?) order by id', [$user, $other]);
//
// A 404 for the second user comes after the first has been changed and both touched: the
// transaction takes all of it back.
controller Api_DirectoryController_swapEmails
        save    x19, x20
        input   "user"
        bl      dir_id
        mov     x19, x0
        input   "other"
        bl      dir_id
        mov     x20, x0
        cmp     x19, x20
        b.ne    1f
        abort   422
1:      stp     x19, x20, [sp, #-16]!   // what the callback uses
        mov     x2, sp
        db      transaction, dir_swap, 3
        add     sp, sp, #16
        mov     x0, x19
        bind    int
        mov     x0, x20
        bind    int
        db      select, "select id, name, email from users where id in (?, ?) order by id"
        mov     x19, x0
        bl      response_json
        mov     x0, x19
        bl      db_json
        restore x19, x20
        ret_fn

// dir_swap(x0 = the two ids): the transaction's work
fn dir_swap
        save    x19, x20
        save    x21, x22
        save    x23, x24
        mov     x19, x0
        ldr     x0, [x19]
        bind    int
        db      scalar, "select email from users where id = ?"
        cmp     x0, #SV_TEXT
        b.ne    9f
        mov     x21, x1
        mov     x22, x2
        ldr     x0, [x19]
        bind    int
        db      update, "update users set email = '' where id = ?"
        mov     x0, x19
        bl      touch_users
        ldr     x0, [x19, #8]
        bind    int
        db      scalar, "select email from users where id = ?"
        cmp     x0, #SV_TEXT
        b.ne    9f
        mov     x23, x1
        mov     x24, x2
        mov     x0, x21
        mov     x1, x22
        bind    text
        ldr     x0, [x19, #8]
        bind    int
        db      update, "update users set email = ? where id = ?"
        mov     x0, x23
        mov     x1, x24
        bind    text
        ldr     x0, [x19]
        bind    int
        db      update, "update users set email = ? where id = ?"
        restore x23, x24
        restore x21, x22
        restore x19, x20
        ret_fn
9:      abort   404

// touch_users(x0 = two ids): set both users' updated_at to now, in a transaction of its own.
// Called inside another transaction, it is a savepoint (trans2) there.
fn touch_users
        mov     x2, x0
        db      transaction, touch_users_now
        ret_fn

fn touch_users_now
        save    x19, x20
        mov     x19, x0
        bl      now
        la      x1, dir_now
        bl      sq_fmt_datetime
        la      x0, dir_now
        mov     x1, #19
        bind    text
        ldr     x0, [x19]
        bind    int
        ldr     x0, [x19, #8]
        bind    int
        db      update, "update users set updated_at = ? where id in (?, ?)"
        restore x19, x20
        ret_fn
