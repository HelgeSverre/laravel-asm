# tests/Feature/ConsoleTest.sh: about, explain and inspire

test_explain_decodes_svc() {
    local out
    out=$(artisan explain 0xd4000001)
    assert_equals "0xd4000001  SVC  (SVC_EX_exception)" "$out"
}

test_explain_reads_words_without_0x() {
    local out
    out=$(artisan explain d65f03c0)
    assert_equals "0xd65f03c0  RET  (RET_64R_branch_reg)" "$out"
}

test_explain_puts_the_most_specific_match_first() {
    local out
    out=$(artisan explain 0xd503201f)
    assert_equals "0xd503201f  NOP  (NOP_HI_hints)" "$(head -1 <<< "$out")"
    assert_contains "$out" "also HINT  (HINT_HM_hints)"
    ! grep -q HINTE <<< "$out" || fail "HINTE leaves the hint space to HINT, but matched: $out"
}

test_explain_knows_the_frameworks_own_instructions() {
    local out
    out=$(artisan explain d503233f 00000194 0xD4201BA0)
    assert_contains "$out" "0xd503233f  PACIASP  (PACIASP_HI_hints)"
    assert_contains "$out" "0x00000194  UDF  (UDF_only_perm_undef)"
    assert_contains "$out" "0xd4201ba0  BRK  (BRK_EX_exception)"
}

test_explain_says_when_nothing_matches() {
    local out
    out=$(artisan explain ffffffff)
    assert_contains "$out" "0xffffffff  unallocated"
}

test_explain_without_an_argument_fails() {
    local out code
    out=$(artisan explain 2>&1)
    code=$?
    [ "$code" -ne 0 ] || fail "exit code was 0"
    assert_contains "$out" 'Not enough arguments (missing: "word")'
}

test_explain_rejects_what_is_not_a_word() {
    local out code
    for word in 0xnothex 123456789 0x; do
        out=$(artisan explain "$word" 2>&1)
        code=$?
        [ "$code" -ne 0 ] || fail "explain $word exited 0"
        assert_contains "$out" "\"$word\" is not an instruction word"
    done
}

test_about_describes_the_environment() {
    local out
    out=$(artisan about)
    assert_contains "$out" "Environment"
    assert_contains "$out" "laravel-asm"
    assert_contains "$out" "AArch64"
    assert_contains "$out" "not installed"
    assert_contains "$out" "testing"
    assert_contains "$out" "ENABLED"
}

test_about_reads_the_id_registers() {
    local out
    out=$(artisan about)
    if grep -qw cpuid /proc/cpuinfo; then
        assert_contains "$out" "MIDR_EL1"
        assert_contains "$out" "ID_AA64ISAR0_EL1"
        assert_contains "$out" "Implementer"
    else
        assert_contains "$out" "HWCAP_CPUID"
    fi
}

test_about_reports_pointer_authentication() {
    local out
    out=$(artisan about)
    assert_contains "$out" "Pointer authentication"
    assert_contains "$out" "Branch protection (BTI)"
    if ! grep -qw paca /proc/cpuinfo; then
        assert_contains "$out" "not available (security is a production feature)"
    fi
}

test_inspire_prints_a_quote() {
    local out
    out=$(artisan inspire)
    [ -n "$out" ] || fail "inspire printed nothing"
    assert_contains "$out" "—"
}

test_inspire_picks_at_random() {
    local seen
    seen=$(for _ in $(seq 12); do artisan inspire; done | grep -c '“' )
    [ "$seen" -eq 12 ] || fail "expected 12 quotes, saw $seen"
    seen=$(for _ in $(seq 12); do artisan inspire; done | grep '“' | sort -u | wc -l)
    [ "$seen" -gt 1 ] || fail "twelve runs, one quote"
}

test_list_shows_the_new_commands() {
    local out
    out=$(artisan list)
    assert_contains "$out" "about"
    assert_contains "$out" "explain"
    assert_contains "$out" "inspire"
}
