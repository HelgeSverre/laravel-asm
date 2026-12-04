# tests/Feature/BtiTest.sh: Branch Target Identification route guards
#
# Where the CPU has BTI (Graviton3 and newer), Linux guards the binary's code and GET /bti is a
# 403 raised by the CPU. Where it does not (the Linux VMs on Apple silicon, GitHub's arm64
# runners), the same binary runs the handler. The tests check whichever applies.

cpu_has_bti() { grep -m1 '^Features' /proc/cpuinfo | grep -qw bti; }

test_the_binary_says_bti_and_pac_in_its_elf_property_note() {
    assert_contains "$(readelf -n "$BIN")" 'AArch64 feature: BTI, PAC'
    assert_contains "$(readelf -lW "$BIN")" 'GNU_PROPERTY'
}

test_every_route_but_the_demo_leads_to_a_bti_j() {
    local out
    out=$(artisan route:list | sed 's/\x1b\[[0-9;]*m//g')
    assert_contains "$out" ' users.show › UserController@show  bti j'
    assert_contains "$out" ' health › HealthController@up  bti j'
    assert_equals 'GET|HEAD   bti' "$(grep ' no bti j$' <<< "$out" | grep -oE 'GET\|HEAD +bti')"
}

test_about_reports_bti_as_the_cpu_has_it() {
    local out
    out=$(artisan about | sed 's/\x1b\[[0-9;]*m//g' | grep 'Branch protection')
    if cpu_has_bti; then
        assert_contains "$out" 'enforced (a route can only lead to a bti j)'
    else
        assert_contains "$out" 'not available'
    fi
}

test_a_route_to_a_function_that_is_not_a_controller_is_403_where_bti_is_enforced() {
    get /bti
    if cpu_has_bti; then
        assert_status 403
        assert_see 'This action is unauthorized.'
        assert_see 'branch target exception at DebugController_unguarded'
        assert_dont_see 'the router got in'
    else
        assert_status 200
        assert_see 'BTI is not enforced here: this handler starts with paciasp, not bti j, and the router got in.'
    fi
}

test_the_403_is_json_for_an_api_client() {
    cpu_has_bti || { skip "the CPU has no BTI: the handler runs"; return; }
    get /bti -H 'Accept: application/json'
    assert_status 403
    assert_header 'Content-Type: application/json'
    assert_see '"message":"This action is unauthorized."'
}

test_workers_go_on_serving_after_a_branch_target_exception() {
    local i
    for i in 1 2 3 4 5 6 7 8; do get /bti; done
    get /up
    assert_status 200
    get /api/users/1
    assert_status 200
    assert_see '"id":1'
    get /users
    assert_status 200
}
