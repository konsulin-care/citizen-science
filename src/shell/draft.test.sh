#!/bin/sh
# Fixture-based test suite for draft.sh.
#
# The helper reads one file per manuscript, so each case builds its own
# fixture directory and checks the function's exit status directly.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

# shellcheck source=src/shell/draft.sh
. src/shell/draft.sh

fail=0

# check_status <expected> <name> <manuscript-dir>
check_status() {
    status=0
    is_draft "$3" || status=$?
    if [ "$status" -eq "$1" ]; then
        printf 'ok - %s\n' "$2"
    else
        printf 'not ok - %s\n' "$2"
        printf '  expected status %s, got %s\n' "$1" "$status"
        fail=1
    fi
}

# make_manuscript <name> <frontmatter-content> — build one fixture directory
# and print its path.
make_manuscript() {
    dir=$fixture/$1
    mkdir -p "$dir"
    printf '%s\n' "$2" > "$dir/_frontmatter.yml"
    printf '%s\n' "$dir"
}

# A manuscript that declares the marker, with spaces around the value.
marker=$(make_manuscript marker 'title: "Article Title"
draft:  true  ')
check_status 0 "a manuscript declaring draft: true is a draft" "$marker"

# Every shape that must not count as a draft.
absent=$(make_manuscript absent 'title: "Article Title"
license: "CC BY 4.0"')
check_status 1 "a manuscript without the key is not a draft" "$absent"

false_marker=$(make_manuscript false-marker 'title: "Article Title"
draft: false')
check_status 1 "a manuscript declaring draft: false is not a draft" "$false_marker"

missing=$(make_manuscript missing 'title: "Article Title"')
rm -f "$missing/_frontmatter.yml"
check_status 1 "a manuscript without _frontmatter.yml is not a draft" "$missing"

# The marker must be the key itself, never a comment or a longer key.
comment=$(make_manuscript comment 'title: "Article Title"
# draft: true')
check_status 1 "a commented-out marker is not a draft" "$comment"

longer_key=$(make_manuscript longer-key 'title: "Article Title"
draft-status: true')
check_status 1 "a longer key carrying the same value is not a draft" "$longer_key"

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
