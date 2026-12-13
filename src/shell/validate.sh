#!/bin/sh
# Validate the project with the OpenDraft CLI, tolerating the findings this
# project knowingly carries.
#
# Usage: sh src/shell/validate.sh [--release] [dir]
#   --release  escalate publish-level metadata issues to errors
#   [dir]      project root to validate; defaults to the repository root
#              inferred from this script's location
#
# The protocol pinned in opendraft.yml rejects the `.unnumbered` heading class
# that Quarto needs to leave this manuscript's back matter unnumbered.  Until
# the protocol accepts the class, the allowlist below suppresses exactly those
# findings and reports how many it suppressed, so every other finding still
# fails the gate.  Delete the allowlist, and with it this filter, once the
# protocol upgrade lands: the wrapper then reduces to `opendraft validate`.
#
# A draft manuscript — one whose _frontmatter.yml declares `draft: true` (see
# draft.sh) — is exempt from the publish-level metadata gaps a scaffold cannot
# help carrying: no authors and no abstract.  That exemption applies to the
# error list only, so a draft's commit-level warnings still reach the log, and
# it never covers a structural finding, which fails the gate inside a draft
# exactly as it does anywhere else.
#
# Exit status: 0 when no finding outside the allowlist is an error, 1
# otherwise.

set -eu

usage='usage: sh src/shell/validate.sh [--release] [dir]'

# Findings this project knowingly carries.  Matched as an extended regular
# expression against the CLI's own `location (path): message` line, so the
# allowlist cannot widen to a different file, class or message.
allow_pattern='^manuscripts/[a-z0-9-]+/article\.qmd \(blocks/_[a-z0-9-]+\.qmd\): unknown heading class \.unnumbered in '

release=
dir=

for arg in "$@"; do
    case $arg in
    --release)
        release=--release
        ;;
    -h | --help)
        printf '%s\n' "$usage"
        exit 0
        ;;
    -*)
        printf '%s\n' "$usage" >&2
        exit 1
        ;;
    *)
        if [ -n "$dir" ]; then
            printf '%s\n' "$usage" >&2
            exit 1
        fi
        dir=$arg
        ;;
    esac
done

# fail <message> — print one error line on stderr and exit 1.
fail() {
    printf '[validate] error: %s\n' "$1" >&2
    exit 1
}

if [ -z "$dir" ]; then
    dir=$(dirname "$0")/../..
fi
[ -d "$dir" ] || fail "$dir is not a directory"

. "$(dirname "$0")/draft.sh"

report=$(mktemp) || fail "could not create a temporary file"
cli_stderr=$(mktemp) || fail "could not create a temporary file"
errors=$(mktemp) || fail "could not create a temporary file"
warnings=$(mktemp) || fail "could not create a temporary file"

# cleanup — remove the temporary files; the trap guard keeps it idempotent.
cleanup() {
    rm -f "$report" "$cli_stderr" "$errors" "$warnings"
}
trap 'cleanup' EXIT
trap 'cleanup; exit 1' INT TERM

# jq reports the finding lines in the CLI's human format, which is what the
# allowlist is written against.
line='if (.path // "") == "" then "\(.location): \(.message)" else "\(.location) (\(.path)): \(.message)" end'

status=0
opendraft validate "$dir" $release --json > "$report" 2> "$cli_stderr" || status=$?

if [ ! -s "$report" ] || ! jq -e 'has("errors") and has("warnings")' "$report" > /dev/null 2>&1; then
    printf '[validate] error: opendraft produced no readable report for %s\n' "$dir" >&2
    if [ -s "$cli_stderr" ]; then
        tail -n 5 "$cli_stderr" >&2
    fi
    exit 1
fi

jq -r ".errors[] | $line" "$report" > "$errors"
jq -r ".warnings[] | $line" "$report" > "$warnings"
suppressed=0
draft_suppressed=0
remaining=0

# draft_finding <finding-line> — succeed when the finding is one of the
# publish-level metadata gaps a draft manuscript legitimately carries and the
# manuscript named by the line declares itself a draft.  Structural findings
# never match, so they keep failing the gate inside a draft.
draft_finding() {
    case $1 in
    *" (authors): no authors" | *" (abstract): missing abstract") ;;
    *) return 1 ;;
    esac
    seg=$(printf '%s\n' "$1" |
        sed -n 's|^manuscripts/\([a-z0-9][a-z0-9-]*\)/.*|\1|p')
    [ -n "$seg" ] || return 1
    is_draft "$dir/manuscripts/$seg"
}

while IFS= read -r finding; do
    if printf '%s\n' "$finding" | grep -Eq "$allow_pattern"; then
        suppressed=$((suppressed + 1))
    elif draft_finding "$finding"; then
        draft_suppressed=$((draft_suppressed + 1))
    else
        remaining=$((remaining + 1))
        printf '%s\n' "$finding" >&2
    fi
done < "$errors"

if [ -s "$warnings" ]; then
    cat "$warnings" >&2
fi

if [ "$remaining" -ne 0 ]; then
    printf '[validate] error: %s finding(s) failed validation\n' "$remaining" >&2
    exit 1
fi

if [ "$suppressed" -ne 0 ]; then
    printf '[validate] %s allowed findings suppressed\n' "$suppressed"
fi

if [ "$draft_suppressed" -ne 0 ]; then
    printf '[validate] %s draft findings suppressed\n' "$draft_suppressed"
fi

printf '[validate] project validation passed\n'
exit 0
