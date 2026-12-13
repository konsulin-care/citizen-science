#!/bin/sh
# Fixture-based test suite for validate.sh.
#
# A stub `opendraft` in a temp directory is prepended to PATH: it records its
# argv to $STUB_LOG, prints the JSON report held in $STUB_REPORT and exits 1
# when that report holds errors, which is what the real CLI does.  jq stays
# real, so the allowlist filter is genuinely exercised.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/validate.sh
bin=$fixture/bin
report=$fixture/report.json
stub_log=$fixture/stub.log
stderr_file=$fixture/stderr.log
project=$fixture/project
fail=0

mkdir -p "$bin" "$project/manuscripts/id-a/blocks" \
    "$project/manuscripts/id-draft/blocks"
: > "$project/manuscripts/id-a/article.qmd"
: > "$project/manuscripts/id-a/blocks/_declarations.qmd"
: > "$project/manuscripts/id-draft/article.qmd"
printf 'draft: true\n' > "$project/manuscripts/id-draft/_frontmatter.yml"

cat > "$bin/opendraft" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
cat "$STUB_REPORT"
if [ "$(jq '.errors | length' "$STUB_REPORT")" -ne 0 ]; then
    exit 1
fi
exit 0
STUB
chmod +x "$bin/opendraft"

# run_validate [args...] — run the wrapper against the current fixture report.
# Sets $status and $out, and leaves the wrapper's stderr in $stderr_file.
run_validate() {
    status=0
    out=$(PATH="$bin:$PATH" STUB_REPORT="$report" STUB_LOG="$stub_log" \
        sh "$script" "$@" 2> "$stderr_file") || status=$?
}

# check_status <expected> <name> — assert the wrapper's exit status.
check_status() {
    if [ "$status" -eq "$1" ]; then
        printf 'ok - %s\n' "$2"
    else
        printf 'not ok - %s\n' "$2"
        printf '  expected status %s, got %s\n' "$1" "$status"
        printf '  stdout: %s\n' "${out:-<empty>}"
        printf '  stderr: %s\n' "$(cat "$stderr_file")"
        fail=1
    fi
}

# contains <haystack> <needle> <name> — assert haystack contains needle.
contains() {
    if printf '%s' "$1" | grep -qF -- "$2"; then
        printf 'ok - %s\n' "$3"
    else
        printf 'not ok - %s\n' "$3"
        printf '  missing: %s\n' "$2"
        printf '  actual:  %s\n' "$1"
        fail=1
    fi
}

# absent <haystack> <needle> <name> — assert haystack does not contain needle.
absent() {
    if printf '%s' "$1" | grep -qF -- "$2"; then
        printf 'not ok - %s\n' "$3"
        printf '  unexpected: %s\n' "$2"
        fail=1
    else
        printf 'ok - %s\n' "$3"
    fi
}

# --- Case 1: a tolerated .unnumbered finding never fails the gate --------
cat > "$report" <<'JSON'
{"errors":[{"location":"manuscripts/id-a/article.qmd","path":"blocks/_declarations.qmd","message":"unknown heading class .unnumbered in blocks/_declarations.qmd (allowed: .doco-section or .deo-<role> section role)"}],"warnings":[]}
JSON
: > "$stub_log"
run_validate "$project"
check_status 0 "a report holding only the .unnumbered finding passes"
contains "$out" "1 allowed findings suppressed" "the suppressed finding is reported"
absent "$(cat "$stderr_file")" "unknown heading class" "the tolerated finding is not printed as a failure"

# --- Case 2: any other error still fails the gate -----------------------
cat > "$report" <<'JSON'
{"errors":[{"location":"manuscripts/id-a/article.qmd","path":"blocks/_declarations.qmd","message":"unknown heading class .unnumbered in blocks/_declarations.qmd (allowed: .doco-section or .deo-<role> section role)"},{"location":"manuscripts/id-a/article.qmd","path":"blocks/_intro.qmd","message":"missing block file: blocks/_intro.qmd"}],"warnings":[]}
JSON
run_validate "$project"
check_status 1 "an error outside the allowlist fails the gate"
contains "$(cat "$stderr_file")" "missing block file: blocks/_intro.qmd" "the unexpected error is printed"
absent "$(cat "$stderr_file")" "unknown heading class" "the tolerated finding stays quiet"

# --- Case 3: the wrapper forwards its arguments -------------------------
cat > "$report" <<'JSON'
{"errors":[],"warnings":[]}
JSON
: > "$stub_log"
run_validate --release "$project"
check_status 0 "a clean report passes with --release"
forwarded=$(tail -n 1 "$stub_log")
if [ "$forwarded" = "validate $project --release --json" ]; then
    printf 'ok - the directory and --release reach opendraft validate\n'
else
    printf 'not ok - the directory and --release reach opendraft validate\n'
    printf '  expected: validate %s --release --json\n' "$project"
    printf '  actual:   %s\n' "$forwarded"
    fail=1
fi

# --- Case 4: a draft's publish-level gap no longer fails --release ------
cat > "$report" <<'JSON'
{"errors":[{"location":"manuscripts/id-draft/_author.yml","path":"authors","message":"no authors"},{"location":"manuscripts/id-draft/_abstract.yml","path":"abstract","message":"missing abstract"}],"warnings":[]}
JSON
run_validate --release "$project"
check_status 0 "a draft manuscript's metadata gaps pass with --release"
contains "$out" "2 draft findings suppressed" "the draft findings are reported as suppressed"
absent "$(cat "$stderr_file")" "no authors" "a suppressed draft finding is not printed as a failure"

# --- Case 5: a structural error inside a draft still fails --------------
cat > "$report" <<'JSON'
{"errors":[{"location":"manuscripts/id-draft/article.qmd","path":"blocks/_intro.qmd","message":"missing block file: blocks/_intro.qmd"}],"warnings":[]}
JSON
run_validate --release "$project"
check_status 1 "a structural error inside a draft still fails the gate"
contains "$(cat "$stderr_file")" "missing block file: blocks/_intro.qmd" "the structural draft error is printed"

# --- Case 6: the same gap in a non-draft manuscript still fails ---------
cat > "$report" <<'JSON'
{"errors":[{"location":"manuscripts/id-a/_author.yml","path":"authors","message":"no authors"}],"warnings":[]}
JSON
run_validate --release "$project"
check_status 1 "a non-draft manuscript's missing authors still fails"
contains "$(cat "$stderr_file")" "no authors" "the non-draft finding is printed"

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi
printf 'PASSED\n'
exit 0
