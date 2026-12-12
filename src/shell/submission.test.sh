#!/bin/sh
# Fixture-based test suite for submission.sh.
#
# The orchestrator is driven with stub shell scripts through SUBMISSION_SHELLS:
# a render stub, an assemble stub that writes a real tarball and a gate stub
# that succeeds or fails on request.  Each stub records its argv, so the suite
# proves the sequencing, the staging location, the trap cleanup and the rule
# that a failed gate never touches an already published archive while still
# preserving the failing log.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/submission.sh
shells=$fixture/shells
stub_log=$fixture/stub.log
fail=0

mkdir -p "$shells"

cat > "$shells/render.sh" <<'STUB'
#!/bin/sh
printf 'render %s\n' "$*" >> "$STUB_LOG"
printf '[render] article\n'
exit "${STUB_RENDER_EXIT:-0}"
STUB

cat > "$shells/build-submission.sh" <<'STUB'
#!/bin/sh
printf 'assemble %s\n' "$2" >> "$STUB_LOG"
mkdir -p "$(dirname "$2")"
bundle=$(mktemp -d) || exit 1
printf 'manifest\n' > "$bundle/MANIFEST.md"
printf 'article\n' > "$bundle/article.tex"
(cd "$bundle" && tar -czf "$2" *) || exit 1
rm -rf "$bundle"
exit "${STUB_BUILD_EXIT:-0}"
STUB

cat > "$shells/check-submission.sh" <<'STUB'
#!/bin/sh
printf 'check %s\n' "$1" >> "$STUB_LOG"
[ -f "$1" ] || {
    printf 'error: archive: %s is not a file\n' "$1"
    exit 1
}
printf 'checking %s\n' "$1"
if [ "${STUB_CHECK_FAIL:-}" != "" ]; then
    printf 'error: abstract: 300 words exceeds the 250 limit\n'
    exit 1
fi
printf 'ok\n'
exit 0
STUB

chmod +x "$shells/render.sh" "$shells/build-submission.sh" \
    "$shells/check-submission.sh"

# check <name> <expected> <actual>
check() {
    if [ "$3" = "$2" ]; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  expected: %s\n  actual:   %s\n' "$2" "$3"
        fail=1
    fi
}

# expect_fail <name> — assert the last run exited non-zero.
expect_fail() {
    if [ "$status" -ne 0 ]; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  expected: non-zero exit, actual: %s\n' "$status"
        fail=1
    fi
}

# pass_if_file <name> <path> — assert a path exists as a regular file.
pass_if_file() {
    if [ -f "$2" ]; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  missing file: %s\n' "$2"
        fail=1
    fi
}

pass_if_missing() {
    if [ ! -e "$2" ]; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  unexpected path: %s\n' "$2"
        fail=1
    fi
}

# make_manuscript <root> <id> — create a fixture manuscript directory.
make_manuscript() {
    mkdir -p "$1/manuscripts/$2"
    printf -- '---\ntitle: Fixture\n---\n' > "$1/manuscripts/$2/article.qmd"
}

# staging_leftovers <manuscript> — print any staging directory left behind.
staging_leftovers() {
    find "$1/build" -maxdepth 1 -name 'submission.*' -print 2> /dev/null
}

# run_submission <manuscript> <root> [args...] — run the orchestrator with the
# stub shells on PATH, capturing output and status.
run_submission() {
    manuscript_arg=$1
    root_arg=$2
    shift 2
    : > "$stub_log"
    PATH="$shells:$PATH" SUBMISSION_SHELLS="$shells" STUB_LOG="$stub_log" \
        STUB_RENDER_EXIT="${STUB_RENDER_EXIT:-0}" \
        STUB_BUILD_EXIT="${STUB_BUILD_EXIT:-0}" \
        STUB_CHECK_FAIL="${STUB_CHECK_FAIL:-}" \
        sh "$script" "$@" "$manuscript_arg" "$root_arg" \
        > "$fixture/out" 2>&1
    status=$?
}

# --- Case 1: a passing gate publishes the archive -----------------------
root=$fixture/root
make_manuscript "$root" fixture
manuscript=$root/manuscripts/fixture

run_submission "$manuscript" "$root"
check "a passing gate exits 0" 0 "$status"
pass_if_file "a passing gate publishes submissions/fixture.tar.gz" \
    "$root/submissions/fixture.tar.gz"
check "the orchestrator renders before assembling" \
    'render' "$(sed -n '1s/ .*//p' "$stub_log")"
staged=$(sed -n 's/^assemble //p' "$stub_log")
case $staged in
"$manuscript"/build/submission.*/fixture.tar.gz)
    printf 'ok - the archive is assembled under the manuscript build directory\n'
    ;;
*)
    printf 'not ok - the archive is assembled under the manuscript build directory\n'
    printf '  staged path: %s\n' "$staged"
    fail=1
    ;;
esac
check "rendering runs before assembling and checking" \
    'render assemble check' "$(sed 's/ .*//' "$stub_log" | tr '\n' ' ' | sed 's/ $//')"
check "the staging directory is removed after publishing" "" \
    "$(staging_leftovers "$manuscript")"
pass_if_file "the published archive is a tarball" \
    "$root/submissions/fixture.tar.gz"
check "the published archive is not empty" \
    'yes' "$(tar -tzf "$root/submissions/fixture.tar.gz" > /dev/null 2>&1 && echo yes)"

# --- Case 2: --no-render re-assembles already rendered output -----------
run_submission "$manuscript" "$root" --no-render
check "--no-render exits 0" 0 "$status"
check "--no-render skips rendering" "" "$(sed -n 's/^render.*//p' "$stub_log")"
check "--no-render still assembles and checks" \
    'assemble check' "$(sed 's/ .*//' "$stub_log" | tr '\n' ' ' | sed 's/ $//')"

# --- Case 3: a failing gate leaves the published archive untouched ------
published=$root/submissions/fixture.tar.gz
printf 'previous archive\n' > "$published"
before=$(cat "$published")

STUB_CHECK_FAIL=1
run_submission "$manuscript" "$root"
expect_fail "a failing gate exits 1"
STUB_CHECK_FAIL=

check "a failing gate leaves the published archive untouched" \
    "$before" "$(cat "$published")"
check "a failing gate still removes the staging directory" "" \
    "$(staging_leftovers "$manuscript")"
pass_if_file "a failing gate copies its log into the build directory" \
    "$manuscript/build/check-submission.log"
if grep -qxF 'error: abstract: 300 words exceeds the 250 limit' \
    "$manuscript/build/check-submission.log"; then
    printf 'ok - the preserved log carries the gate failure\n'
else
    printf 'not ok - the preserved log carries the gate failure\n'
    printf '  log:\n%s\n' "$(cat "$manuscript/build/check-submission.log" 2> /dev/null)"
    fail=1
fi

# --- Case 4: a render failure stops before assembling -------------------
STUB_RENDER_EXIT=1
run_submission "$manuscript" "$root"
expect_fail "a failing render exits 1"
STUB_RENDER_EXIT=0

check "a failing render never assembles" "" \
    "$(sed -n 's/^assemble .*/found/p' "$stub_log")"
check "a failing render leaves no staging directory" "" \
    "$(staging_leftovers "$manuscript")"

# --- Case 5: an assemble failure stops before checking ------------------
STUB_BUILD_EXIT=1
run_submission "$manuscript" "$root"
expect_fail "a failing assemble exits 1"
STUB_BUILD_EXIT=0

check "a failing assemble never checks" "" \
    "$(sed -n 's/^check .*/found/p' "$stub_log")"
check "a failing assemble leaves no staging directory" "" \
    "$(staging_leftovers "$manuscript")"
check "a failing assemble leaves the published archive untouched" \
    "$before" "$(cat "$published")"

# --- Case 6: an unknown manuscript is an error --------------------------
run_submission "$fixture/absent" "$root"
expect_fail "a missing manuscript directory exits 1"

# --- Case 7: mise registers the submission tasks -----------------------
for task in submission 'submission:clean'; do
    if grep -qxF "[tasks.\"$task\"]" mise.toml || grep -qxF "[tasks.$task]" mise.toml; then
        printf 'ok - mise registers %s\n' "$task"
    else
        printf 'not ok - mise registers %s\n' "$task"
        fail=1
    fi
done

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
