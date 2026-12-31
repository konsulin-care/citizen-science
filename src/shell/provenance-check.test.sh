#!/bin/sh
# Fixture test for provenance-check.sh.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

fail=0

# mk_fixture <dir> <mode>
#   mode: base | missing | extra | badtype | badindep | badcount
mk_fixture() {
    dir=$1
    mode=${2:-base}
    type=peer-reviewed
    count=0
    if [ "$mode" = badtype ]; then
        type=blog
    fi
    if [ "$mode" = badcount ]; then
        count=3
    fi
    indep=yes
    if [ "$mode" = badindep ]; then
        indep=maybe
    fi
    mkdir -p "$dir/blocks" "$dir/supplementaries"
    cat > "$dir/blocks/_results.qmd" <<RESULTS
We read 2 sources, of which 1 were peer-reviewed, 1 were standards or official documents and $count were other types of source (counts from S3).

Text cites [@alpha2020] and [@beta2019], with a cross reference @sec-p4 and @tbl-matrix.
RESULTS
    {
        printf '## Source provenance\n\n'
        printf '::: {.list-table header-rows=1}\n'
        printf 'Source provenance for the fixture.\n\n'
        printf -- '- - Source\n  - Type\n  - Platform\n  - Independent\n'
        printf -- '- - alpha2020\n  - %s\n  - —\n  - %s\n' "$type" "$indep"
        if [ "$mode" != missing ]; then
            printf -- '- - beta2019\n  - standards or official documents\n  - —\n  - no\n'
        fi
        if [ "$mode" = extra ]; then
            printf -- '- - gamma2018\n  - other\n  - —\n  - yes\n'
        fi
        printf ':::\n'
    } > "$dir/supplementaries/_provenance.qmd"
}

expect_pass() {
    name=$1
    dir=$2
    out=$(sh src/shell/provenance-check.sh "$dir" 2>&1)
    status=$?
    if [ "$status" -eq 0 ] && [ "$out" = "ok" ]; then
        printf 'ok - %s\n' "$name"
    else
        printf 'not ok - %s (status %s, output: %s)\n' "$name" "$status" "$out"
        fail=1
    fi
}

expect_fail() {
    name=$1
    dir=$2
    needle=$3
    out=$(sh src/shell/provenance-check.sh "$dir" 2>&1)
    status=$?
    if [ "$status" -ne 0 ] && printf '%s' "$out" | grep -q "$needle"; then
        printf 'ok - %s\n' "$name"
    else
        printf 'not ok - %s (status %s, output: %s)\n' "$name" "$status" "$out"
        fail=1
    fi
}

mk_fixture "$fixture/base" base
expect_pass "matching table and counts pass" "$fixture/base"

mk_fixture "$fixture/missing" missing
expect_fail "cited key without a provenance row fails" "$fixture/missing" "beta2019"

mk_fixture "$fixture/extra" extra
expect_fail "provenance row for an uncited key fails" "$fixture/extra" "gamma2018"

mk_fixture "$fixture/badtype" badtype
expect_fail "unknown source type fails" "$fixture/badtype" "bad source type"

mk_fixture "$fixture/badindep" badindep
expect_fail "unknown independence value fails" "$fixture/badindep" "bad independence"

mk_fixture "$fixture/badcount" badcount
expect_fail "overview count that disagrees with the tally fails" "$fixture/badcount" "overview counts"

exit "$fail"
