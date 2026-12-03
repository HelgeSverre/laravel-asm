# tests/Feature/QueueTest.sh: the file queue connection and queue:work, with real workers.
# A worker in the background runs as "$BIN", not through artisan(): $! must be the worker
# itself, not a subshell, for the signals sent to it.

QDIR=storage/framework/queue
MAIL_LOG=storage/logs/mail.log

fresh_queue() { rm -rf "$QDIR" "$MAIL_LOG"; }   # signing up in other suites queues jobs too
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
count_files() { find "$QDIR/$1" -type f ! -name '.*' 2>/dev/null | wc -l | tr -d ' '; }
mails_to() { cat "$MAIL_LOG" 2>/dev/null | grep -c -- "^To: $1"; }
now_ms() { echo $(($(date +%s%N) / 1000000)); }

create_user() { # create_user NAME EMAIL (form-encoded): the new id in USER_ID; it queues a job
    post /api/users -d "name=$1&email=$2"
    USER_ID=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    [ -n "$USER_ID" ] || fail "could not create $1: $STATUS $BODY"
}

alive() { # alive PID: running, and not a zombie waiting for wait
    local state
    state=$(awk '{print $3}' "/proc/$1/stat" 2>/dev/null)
    [ -n "$state" ] && [ "$state" != Z ]
}

wait_exit() { # wait_exit PID SECONDS: the process ends within SECONDS; its exit status in CODE
    local n=$(($2 * 50))
    while alive "$1" && [ $n -gt 0 ]; do
        sleep 0.02
        n=$((n - 1))
    done
    if alive "$1"; then
        kill -9 "$1"
        wait "$1" 2>/dev/null
        CODE=killed
        fail "process $1 was still running after $2 s"
        return
    fi
    wait "$1"
    CODE=$?
}

wait_reserved() { # wait_reserved N: until N jobs are reserved (a worker is in them), at most 3 s
    local n=150
    while [ "$(count_files reserved)" != "$1" ] && [ $n -gt 0 ]; do
        sleep 0.02
        n=$((n - 1))
    done
    [ "$(count_files reserved)" = "$1" ] || fail "expected $1 reserved job(s)"
}

test_signing_up_over_the_api_queues_the_welcome_email() {
    fresh_queue
    mkfifo "$MAIL_LOG"                                  # a mail sent in the request would block here
    post /api/users --max-time 2 -d 'name=Grace+Hopper&email=grace%40example.com'
    rm -f "$MAIL_LOG"
    assert_status 201
    assert_equals 1 "$(count_files jobs)"
    local out
    out=$(artisan queue:work --once | plain)
    assert_contains "$out" 'INFO  Processing jobs from the [default] queue.'
    grep -qE '^  [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} App\\Jobs\\SendWelcomeEmail \.+ RUNNING$' <<< "$out" ||
        fail "no RUNNING line in: $out"
    grep -qE '^  [0-9-]{10} [0-9:]{8} App\\Jobs\\SendWelcomeEmail \.+ [0-9]+\.[0-9]{2}ms DONE$' <<< "$out" ||
        fail "no DONE line in: $out"
    assert_equals 0 "$(count_files jobs)"
    assert_equals 0 "$(count_files reserved)"
    local mail
    mail=$(cat "$MAIL_LOG")
    grep -qE '^\[[0-9-]{10} [0-9:]{8}\] testing\.DEBUG: From: laravel-asm <hello@example\.com>$' <<< "$mail" ||
        fail "no log line in: $mail"
    assert_contains "$mail" 'To: Grace Hopper <grace@example.com>'
    assert_contains "$mail" 'Subject: Welcome to laravel-asm'
    assert_contains "$mail" 'Hello Grace Hopper,'
}

test_the_new_user_form_queues_the_welcome_email() {
    fresh_queue
    get /users/create
    post /users -d "_token=$(csrf_token)&name=Barbara+Liskov&email=barbara%40example.com"
    assert_status 302
    assert_equals 1 "$(count_files jobs)"
    artisan queue:work --once >/dev/null
    assert_equals 1 "$(mails_to 'Barbara Liskov <barbara@example.com>')"
}

test_registering_queues_the_welcome_email() {
    fresh_queue
    get /register
    post /register -H "Referer: $BASE/register" --data-urlencode "_token=$(csrf_token)" \
        --data-urlencode 'name=Rosalind Picard' --data-urlencode 'email=rosalind@example.com' \
        --data-urlencode 'password=affective-1997' --data-urlencode 'password_confirmation=affective-1997'
    assert_status 302
    assert_equals 1 "$(count_files jobs)"
    artisan queue:work --once >/dev/null
    assert_equals 1 "$(mails_to 'Rosalind Picard <rosalind@example.com>')"
}

test_the_sync_connection_runs_the_job_inside_the_request() {
    fresh_queue
    serve_also 8082 QUEUE_CONNECTION=sync
    BODY=$(curl -s -d 'name=Ada+Sync&email=ada.sync%40example.com' http://127.0.0.1:8082/api/users)
    stop_also
    assert_contains "$BODY" '"name":"Ada Sync"'
    assert_equals 1 "$(mails_to 'Ada Sync <ada.sync@example.com>')"
    assert_equals 0 "$(count_files jobs)"
    local id out
    id=$(grep -o '"id":[0-9]*' <<< "$BODY" | cut -d: -f2)
    out=$(QUEUE_CONNECTION=sync artisan mail:welcome "$id" | plain)
    assert_contains "$out" "Sent the welcome email to user [$id]."
    assert_equals 2 "$(mails_to 'Ada Sync')"
    assert_equals 0 "$(count_files jobs)"
}

test_an_unknown_connection_is_an_error() {
    fresh_queue
    create_user 'Rita+Redis' 'rita%40example.com'
    local out
    out=$(QUEUE_CONNECTION=redis artisan mail:welcome "$USER_ID" 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'ERROR  No connector for [redis].'
}

test_a_delayed_job_is_not_run_before_it_is_due() {
    fresh_queue
    create_user 'Dan+Delay' 'dan%40example.com'
    artisan queue:clear >/dev/null
    local out
    out=$(artisan mail:welcome "$USER_ID" --delay=2 | plain)
    grep -qE 'INFO  Job \[[0-9a-f-]{36}\] is queued' <<< "$out" || fail "not queued: $out"
    out=$(artisan queue:work --stop-when-empty | plain)
    ! grep -q RUNNING <<< "$out" || fail "ran early: $out"
    assert_equals 1 "$(count_files jobs)"
    assert_equals 0 "$(mails_to 'Dan Delay')"
    sleep 2.1
    out=$(artisan queue:work --stop-when-empty | plain)
    assert_contains "$out" ' DONE'
    assert_equals 1 "$(mails_to 'Dan Delay')"
}

test_a_waiting_worker_runs_a_delayed_job_when_it_is_due() {
    fresh_queue
    create_user 'Della+Waits' 'della%40example.com'
    artisan queue:clear >/dev/null
    "$BIN" queue:work --max-jobs=1 --sleep=30 >"$WORK/worker.log" 2>&1 &
    local w=$! t0 elapsed
    sleep 0.3
    t0=$(now_ms)
    artisan mail:welcome "$USER_ID" --delay=1 >/dev/null
    wait_exit $w 5
    elapsed=$(($(now_ms) - t0))
    [ $elapsed -ge 950 ] && [ $elapsed -lt 2000 ] || fail "it ran after ${elapsed}ms, not after 1 s"
    assert_contains "$(plain < "$WORK/worker.log")" ' DONE'
    assert_equals 1 "$(mails_to 'Della Waits')"
}

test_a_waiting_worker_picks_up_a_new_job_within_a_second() {
    fresh_queue
    "$BIN" queue:work --max-jobs=1 --sleep=30 >"$WORK/worker.log" 2>&1 &
    local w=$! t0 elapsed
    sleep 0.3                                           # asleep, on inotify, before any job exists
    t0=$(now_ms)
    post /api/users -d 'name=Ina+Notify&email=ina%40example.com'
    assert_status 201
    wait_exit $w 3
    elapsed=$(($(now_ms) - t0))
    [ $elapsed -lt 1000 ] || fail "the job ran ${elapsed}ms after it was dispatched"
    assert_equals 0 "$CODE"
    assert_equals 1 "$(mails_to 'Ina Notify')"
}

mail_order() { # mail_order FILE: who the mails in FILE went to, in order, first names only
    grep -o '^To: [A-Za-z]*' "$1" | paste -sd' ' -
}

test_a_job_on_a_queue_with_more_priority_goes_before_the_rest_of_the_batch() {
    fresh_queue
    local i ids=() w
    for i in 1 2 3; do
        create_user "Lowe+$i" "lowe$i%40example.com"
        ids+=("$USER_ID")
    done
    create_user 'Hugh+High' 'hugh%40example.com'
    artisan queue:clear >/dev/null
    for i in "${ids[@]}"; do artisan mail:welcome "$i" --queue=low >/dev/null; done
    mkfifo "$MAIL_LOG"
    rm -f "$WORK/order.out"
    "$BIN" queue:work --queue=high,low --stop-when-empty >"$WORK/worker.log" 2>&1 &
    w=$!
    wait_reserved 1
    sleep 0.2                                           # the first low job is writing its mail
    artisan mail:welcome "$USER_ID" --queue=high >/dev/null
    for i in 1 2 3 4; do timeout 5 cat "$MAIL_LOG" >>"$WORK/order.out"; done
    wait_exit $w 5
    rm -f "$MAIL_LOG"
    assert_equals 'To: Lowe To: Hugh To: Lowe To: Lowe' "$(mail_order "$WORK/order.out")"
}

test_a_delayed_job_that_falls_due_goes_before_jobs_dispatched_after_it() {
    fresh_queue
    local i ids=() w
    for i in Dee Ann Ben Cyd; do
        create_user "$i" "${i,,}%40example.com"
        ids+=("$USER_ID")
    done
    artisan queue:clear >/dev/null
    artisan mail:welcome "${ids[0]}" --delay=1 >/dev/null
    for i in 1 2 3; do artisan mail:welcome "${ids[$i]}" >/dev/null; done
    mkfifo "$MAIL_LOG"
    rm -f "$WORK/order.out"
    "$BIN" queue:work --stop-when-empty >"$WORK/worker.log" 2>&1 &
    w=$!
    wait_reserved 1
    sleep 1.2                                           # Dee's job falls due while Ann's runs
    for i in 1 2 3 4; do timeout 5 cat "$MAIL_LOG" >>"$WORK/order.out"; done
    wait_exit $w 5
    rm -f "$MAIL_LOG"
    assert_equals 'To: Ann To: Dee To: Ben To: Cyd' "$(mail_order "$WORK/order.out")"
}

test_named_queues_are_worked_in_the_order_given() {
    fresh_queue
    local low high out
    create_user Lowell 'lowell%40example.com'
    low=$USER_ID
    create_user Highley 'highley%40example.com'
    high=$USER_ID
    artisan queue:clear >/dev/null
    artisan mail:welcome "$low" --queue=low >/dev/null
    artisan mail:welcome "$high" --queue=high >/dev/null
    out=$(artisan queue:work --queue=other --stop-when-empty | plain)
    ! grep -q RUNNING <<< "$out" || fail "a worker on [other] ran: $out"
    assert_equals 2 "$(count_files jobs)"
    out=$(artisan queue:work --queue=high,low --stop-when-empty | plain)
    assert_contains "$out" 'Processing jobs from the [high,low] queues.'
    assert_equals 'To: Highley To: Lowell' "$(grep -o '^To: [A-Za-z]*' "$MAIL_LOG" | paste -sd' ' -)"
}

test_a_failing_job_is_retried_with_backoff_then_failed_then_retried() {
    fresh_queue
    create_user 'Rita+Retry' 'retry%40example.com'
    mkdir "$MAIL_LOG"                                   # the mailer cannot write to a directory
    local out t0 elapsed uuid
    t0=$(now_ms)
    out=$(artisan queue:work --tries=3 --backoff=1,2 --max-jobs=3)
    elapsed=$(($(now_ms) - t0))
    rmdir "$MAIL_LOG"
    assert_equals 2 "$(grep -c $'\e\\[33;1mFAIL' <<< "$out")"   # released: yellow
    assert_equals 1 "$(grep -c $'\e\\[31;1mFAIL' <<< "$out")"   # out of tries: red
    out=$(plain <<< "$out")
    assert_equals 3 "$(grep -c ' RUNNING$' <<< "$out")"
    assert_contains "$out" 'Failed to write storage/logs/mail.log.'
    [ $elapsed -ge 3000 ] && [ $elapsed -lt 5000 ] || fail "three tries took ${elapsed}ms; the backoff is 1 s, then 2 s"
    assert_equals 0 "$(count_files jobs)"
    assert_equals 1 "$(count_files failed)"
    uuid=$(ls "$QDIR/failed")
    out=$(artisan queue:failed | plain)
    grep -qE "^  [0-9-]{10} [0-9:]{8} $uuid \.* ?file@default App\\\\Jobs\\\\SendWelcomeEmail$" <<< "$out" ||
        fail "not listed: $out"
    out=$(artisan queue:retry "$uuid" | plain)
    assert_contains "$out" 'INFO  Pushing failed queue jobs back onto the queue.'
    grep -qE "^  $uuid \.+ [0-9.]+ms DONE$" <<< "$out" || fail "not retried: $out"
    assert_equals 0 "$(count_files failed)"
    assert_equals 1 "$(count_files jobs)"
    out=$(artisan queue:work --once | plain)               # the attempts start again from zero
    assert_contains "$out" ' DONE'
    assert_equals 1 "$(mails_to 'Rita Retry')"
    assert_contains "$(artisan queue:failed | plain)" 'No failed jobs found.'
}

test_a_job_that_throws_fails_and_the_worker_carries_on() {
    fresh_queue
    local gone out
    create_user 'Gone+Gary' 'gary%40example.com'
    gone=$USER_ID
    create_user 'Kept+Kim' 'kim%40example.com'
    request DELETE "/api/users/$gone"
    assert_status 204
    out=$(artisan queue:work --stop-when-empty | plain)
    assert_equals 0 "$?"
    assert_equals 1 "$(grep -c ' FAIL$' <<< "$out")"
    assert_equals 1 "$(grep -c ' DONE$' <<< "$out")"
    assert_contains "$out" '    udf #404 at model_find_or_fail'
    assert_equals 1 "$(count_files failed)"
    assert_equals 1 "$(mails_to 'Kept Kim')"
}

test_a_job_that_faults_fails_and_the_worker_carries_on() {
    fresh_queue
    create_user 'Fay+Fault' 'fay%40example.com'
    create_user 'Finn+Fine' 'finn%40example.com'
    mkfifo "$MAIL_LOG"
    "$BIN" queue:work --stop-when-empty >"$WORK/worker.log" 2>&1 &
    local w=$! out
    wait_reserved 1
    sleep 0.2                                           # in open(2) on the FIFO, inside mail_send
    rm "$MAIL_LOG"
    kill -SEGV $w
    wait_exit $w 5
    assert_equals 0 "$CODE"
    out=$(plain < "$WORK/worker.log")
    assert_equals 1 "$(grep -c ' FAIL$' <<< "$out")"
    assert_equals 1 "$(grep -c ' DONE$' <<< "$out")"
    assert_contains "$out" '    data abort on 0x'
    assert_contains "$out" ' at mail_send+0x'
    ! grep -q 'Hello Fay' <<< "$out" || fail "the half-written mail went to the console"
    assert_equals 1 "$(count_files failed)"
    assert_equals 0 "$(mails_to 'Fay Fault')"
    assert_equals 1 "$(mails_to 'Finn Fine')"
}

test_four_workers_run_200_jobs_exactly_once() {
    fresh_queue
    local i pids=() total busy=0 n
    for i in $(seq 200); do                             # 200 sign-ups, 8 at a time: 200 jobs
        [ "$i" = 1 ] || echo next
        printf 'url = "%s/api/users"\ndata = "name=Load+%d&email=load%d%%40example.com"\noutput = "/dev/null"\n' \
            "$BASE" "$i" "$i"
    done >"$WORK/curl-200"
    curl -s --parallel --parallel-max 8 -K "$WORK/curl-200"
    assert_equals 200 "$(count_files jobs)"
    for i in 1 2 3 4; do
        "$BIN" queue:work --stop-when-empty >"$WORK/worker-$i.log" 2>&1 &
        pids+=($!)
    done
    for i in "${pids[@]}"; do wait_exit "$i" 30; done
    total=$(cat "$WORK"/worker-*.log | plain | grep -c ' DONE$')
    assert_equals 200 "$total"
    assert_equals 200 "$(grep -c '^To: Load ' "$MAIL_LOG")"
    assert_equals 200 "$(grep '^To: Load ' "$MAIL_LOG" | sort -u | wc -l | tr -d ' ')"
    assert_equals 0 "$(cat "$WORK"/worker-*.log | plain | grep -c ' FAIL$')"
    assert_equals 0 "$(count_files jobs)"
    assert_equals 0 "$(count_files reserved)"
    for i in 1 2 3 4; do
        n=$(plain < "$WORK/worker-$i.log" | grep -c ' DONE$')
        [ "$n" -gt 0 ] && busy=$((busy + 1))
    done
    [ $busy -ge 2 ] || fail "only $busy worker(s) ran jobs"
}

test_sigterm_lets_the_running_job_finish_before_the_worker_exits() {
    fresh_queue
    create_user 'Terry+Term' 'terry%40example.com'
    create_user 'Tess+Next' 'tess%40example.com'
    mkfifo "$MAIL_LOG"
    "$BIN" queue:work >"$WORK/worker.log" 2>&1 &
    local w=$! out
    wait_reserved 1
    sleep 0.2                                           # the job is writing its mail
    kill -TERM $w
    sleep 0.5
    alive $w || fail "the worker quit in the middle of the job"
    cat "$MAIL_LOG" >"$WORK/mail.out"                   # let the job's write through
    wait_exit $w 3
    rm -f "$MAIL_LOG"
    assert_equals 0 "$CODE"
    out=$(plain < "$WORK/worker.log")
    assert_equals 1 "$(grep -c ' RUNNING$' <<< "$out")"
    assert_equals 1 "$(grep -c ' DONE$' <<< "$out")"
    assert_contains "$(cat "$WORK/mail.out")" 'To: Terry Term <terry@example.com>'
    assert_equals 0 "$(count_files reserved)"
    assert_equals 1 "$(count_files jobs)"               # the next job stays queued
}

test_a_job_whose_worker_died_is_run_again_after_retry_after() {
    fresh_queue
    create_user 'Della+Dead' 'dead%40example.com'
    mkfifo "$MAIL_LOG"
    "$BIN" queue:work >/dev/null 2>&1 &
    local w=$! out
    wait_reserved 1
    sleep 0.2
    kill -9 $w
    wait $w 2>/dev/null
    rm "$MAIL_LOG"
    out=$(QUEUE_RETRY_AFTER=60 artisan queue:work --stop-when-empty | plain)
    ! grep -q RUNNING <<< "$out" || fail "a fresh reservation was taken: $out"
    assert_equals 1 "$(count_files reserved)"
    sleep 1.1
    out=$(QUEUE_RETRY_AFTER=1 artisan queue:work --stop-when-empty --tries=2 | plain)
    assert_contains "$out" ' DONE'
    assert_equals 0 "$(count_files reserved)"
    assert_equals 1 "$(mails_to 'Della Dead')"
}

test_a_job_whose_worker_died_on_its_last_try_fails() {
    fresh_queue
    create_user 'Lester+Last' 'lester%40example.com'
    mkfifo "$MAIL_LOG"
    "$BIN" queue:work >/dev/null 2>&1 &
    local w=$! out
    wait_reserved 1
    sleep 0.2
    kill -9 $w
    wait $w 2>/dev/null
    rm "$MAIL_LOG"
    sleep 1.1
    out=$(QUEUE_RETRY_AFTER=1 artisan queue:work --stop-when-empty --tries=1 | plain)
    assert_contains "$out" ' FAIL'
    assert_contains "$out" '    App\Jobs\SendWelcomeEmail has been attempted too many times.'
    assert_equals 1 "$(count_files failed)"
    assert_equals 0 "$(mails_to 'Lester Last')"
}

test_failed_jobs_can_be_forgotten_and_flushed() {
    fresh_queue
    local i ids=() uuids out
    for i in 1 2 3; do
        create_user "Fenna+$i" "fenna$i%40example.com"
        ids+=("$USER_ID")
    done
    for i in "${ids[@]}"; do request DELETE "/api/users/$i"; done
    uuids=()
    for i in 1 2 3; do                                  # one at a time, to know the order they fail in
        artisan queue:work --once >/dev/null
        uuids=($(ls "$QDIR/failed" | grep -vxF -f <(printf '%s\n' "${uuids[@]}" x)) "${uuids[@]}")
    done
    assert_equals 3 "$(count_files failed)"
    out=$(artisan queue:failed | plain)
    assert_equals "${uuids[*]}" "$(grep -oE '[0-9a-f-]{36}' <<< "$out" | paste -sd' ' -)"
    out=$(artisan queue:forget "${uuids[0]}" | plain)
    assert_contains "$out" 'INFO  Failed job deleted successfully.'
    out=$(artisan queue:forget "${uuids[0]}" 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'ERROR  No failed job matches the given ID.'
    out=$(artisan queue:forget ../../../.env 2>&1 | plain)
    assert_contains "$out" 'No failed job matches the given ID.'
    [ -f .env ] || fail ".env was deleted"
    out=$(artisan queue:retry not-a-job 2>&1 | plain)
    assert_contains "$out" 'ERROR  Unable to find failed job with ID [not-a-job].'
    out=$(artisan queue:flush --hours=1 | plain)
    assert_contains "$out" 'INFO  All jobs that failed more than 1 hours ago have been deleted successfully.'
    assert_equals 2 "$(count_files failed)"
    out=$(artisan queue:flush | plain)
    assert_contains "$out" 'INFO  All failed jobs deleted successfully.'
    assert_equals 0 "$(count_files failed)"
    assert_contains "$(artisan queue:failed | plain)" 'No failed jobs found.'
}

test_queue_retry_takes_ids_or_a_queue() {
    fresh_queue
    local gone out
    create_user 'Rory+Retry' 'rory%40example.com'
    gone=$USER_ID
    artisan queue:clear >/dev/null
    artisan mail:welcome "$gone" --queue=emails >/dev/null
    artisan mail:welcome "$gone" --queue=emails >/dev/null
    artisan mail:welcome "$gone" --queue=sms >/dev/null
    artisan mail:welcome "$gone" >/dev/null
    request DELETE "/api/users/$gone"
    artisan queue:work --queue=emails,sms,default --stop-when-empty >/dev/null
    assert_equals 4 "$(count_files failed)"
    out=$(artisan queue:retry --queue=emails | plain)
    assert_equals 2 "$(grep -c ' DONE$' <<< "$out")"
    assert_equals 2 "$(find "$QDIR/jobs" -name '*.emails' | wc -l | tr -d ' ')"
    assert_equals 2 "$(count_files failed)"
    out=$(artisan queue:retry $(ls "$QDIR/failed") | plain)
    assert_equals 2 "$(grep -c ' DONE$' <<< "$out")"
    assert_equals 0 "$(count_files failed)"
    assert_equals 4 "$(count_files jobs)"
    out=$(artisan queue:retry all | plain)
    assert_contains "$out" 'INFO  No retryable jobs found.'
}

test_queue_clear_deletes_the_waiting_jobs_of_one_queue() {
    fresh_queue
    create_user 'Clara+Clear' 'clara%40example.com'
    artisan mail:welcome "$USER_ID" --delay=60 >/dev/null
    artisan mail:welcome "$USER_ID" --queue=emails >/dev/null
    artisan mail:welcome "$USER_ID" --queue=emails >/dev/null
    local out
    out=$(artisan queue:clear | plain)
    assert_contains "$out" 'INFO  Cleared 2 jobs from the [default] queue.'
    assert_equals 2 "$(count_files jobs)"
    out=$(artisan queue:clear --queue=emails | plain)
    assert_contains "$out" 'Cleared 2 jobs from the [emails] queue.'
    out=$(artisan queue:clear --queue=emails | plain)
    assert_contains "$out" 'Cleared 0 jobs from the [emails] queue.'
    assert_equals 0 "$(count_files jobs)"
}

test_bad_worker_options_are_reported() {
    local out
    out=$(artisan queue:work --tries=lots 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'ERROR  The "--tries" option requires a whole number.'
    out=$(artisan queue:work --queue=../../etc 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'Invalid queue name in [../../etc]'
    out=$(artisan queue:work --backoff=1,,2 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'The "--backoff" option requires seconds'
    create_user 'Quinn+Queue' 'quinn%40example.com'
    out=$(artisan mail:welcome "$USER_ID" --queue=a/b 2>&1 | plain)
    assert_equals 1 "$?"
    assert_contains "$out" 'Queue names are 1 to 32 letters, digits, dots, dashes, colons or underscores.'
}

test_make_job_writes_a_job_that_assembles() {
    local dir out
    dir=$(mktemp -d)
    mkdir "$dir/docker"
    cp "$APP/armtisan" "$dir/"
    cp "$APP/docker/dev.Dockerfile" "$dir/docker/"
    cp -r "$APP/stubs" "$dir/"
    out=$(bash "$dir/armtisan" make:job ProcessPodcast | plain)
    assert_contains "$out" 'INFO  Job [app/Jobs/ProcessPodcast.s] created successfully'
    assert_contains "$(cat "$dir/app/Jobs/ProcessPodcast.s")" 'job     ProcessPodcast'
    (cd "$APP" && as -I . -o "$dir/job.o" "$dir/app/Jobs/ProcessPodcast.s") || fail "the job does not assemble"
    out=$(nm "$dir/job.o")
    assert_contains "$out" ' ProcessPodcast_job'
    assert_contains "$out" ' ProcessPodcast_handle'
    out=$(bash "$dir/armtisan" make:job ProcessPodcast 2>&1 | plain)
    assert_contains "$out" 'ERROR  app/Jobs/ProcessPodcast.s already exists.'
    rm -rf "$dir"
}

test_one_worker_drains_8000_jobs_without_a_scan_per_job() {
    local dir i t0 elapsed server
    dir=$(mktemp -d)                                    # an app of its own: 8,000 users stay out of the other tests
    mkdir -p "$dir/storage/database" "$dir/storage/framework/sessions" "$dir/storage/logs"
    printf 'APP_NAME=laravel-asm\nAPP_ENV=testing\nWORKERS=2\n' >"$dir/.env"
    (cd "$dir" && "$BIN" migrate:fresh >/dev/null 2>&1)
    (cd "$dir" && PORT=8091 exec "$BIN" serve >/dev/null 2>&1) &
    server=$!
    for _ in $(seq 50); do
        curl -s -o /dev/null http://127.0.0.1:8091/up && break
        sleep 0.05
    done
    for i in $(seq 8000); do
        [ "$i" = 1 ] || echo next
        printf 'url = "http://127.0.0.1:8091/api/users"\ndata = "name=Bulk+%d&email=bulk%d%%40example.com"\noutput = "/dev/null"\n' \
            "$i" "$i"
    done >"$dir/curl.cfg"
    curl -s --parallel --parallel-max 16 -K "$dir/curl.cfg"
    kill "$server"
    wait "$server" 2>/dev/null
    assert_equals 8000 "$(find "$dir/$QDIR/jobs" -type f | wc -l | tr -d ' ')"
    t0=$(now_ms)
    (cd "$dir" && "$BIN" queue:work --stop-when-empty >"$dir/worker.log")
    elapsed=$(($(now_ms) - t0))
    assert_equals 8000 "$(grep -c 'DONE' "$dir/worker.log")"
    assert_equals 8000 "$(grep -c '^To: Bulk ' "$dir/$MAIL_LOG")"
    # Scanning jobs/ for every claim made this quadratic: over 5 s on a laptop, longer on Graviton.
    [ "$elapsed" -lt 2000 ] || fail "one worker took ${elapsed}ms to run 8,000 jobs"
    rm -rf "$dir"
}
