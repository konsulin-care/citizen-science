#!/bin/sh
# Run the whole submission workflow for one manuscript.
#
# Usage: sh src/shell/submission.sh [--no-render] <manuscript-dir> [root]
#   <manuscript-dir>  manuscript directory, for example manuscripts/<id>
#   [root]            optional repo root override (used by tests); defaults to
#                     the repo inferred from this script's location
#   --no-render       re-assemble already rendered output, skipping rendering
#
# Submission is the single entry point: render every component, assemble the
# archive into a staging directory under the manuscript build directory, gate
# the staged archive, and only then publish it as submissions/<id>.tar.gz.
# Staging under the build directory keeps the final move on one filesystem.
#
# A trap on exit, interrupt and termination removes the staging directory, so a
# failed run leaves no partial state.  A failed gate copies its log to
# <manuscript>/build/check-submission.log before the trap fires and leaves
# submissions/ untouched, so a failing run never overwrites a good archive.
#
# Environment: SUBMISSION_SHELLS overrides the directory holding render.sh,
# build-submission.sh and check-submission.sh (used by the test suite).
#
# Exit status: 0 when the archive is published, otherwise 1.

set -eu

usage='usage: sh src/shell/submission.sh [--no-render] <manuscript directory> [root]'
render=yes
manuscript=
root=

for arg in "$@"; do
    case $arg in
    --no-render)
        render=no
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
        if [ -z "$manuscript" ]; then
            manuscript=$arg
        elif [ -z "$root" ]; then
            root=$arg
        else
            printf '%s\n' "$usage" >&2
            exit 1
        fi
        ;;
    esac
done

if [ -z "$manuscript" ]; then
    printf '%s\n' "$usage" >&2
    exit 1
fi
manuscript=${manuscript%/}

if [ "$root" = "" ]; then
    root=$(dirname "$0")/../..
fi

if [ "${SUBMISSION_SHELLS:-}" != "" ]; then
    shells=$SUBMISSION_SHELLS
else
    shells=$(dirname "$0")
fi

# fail <message> — print one error line on stderr and exit 1.
fail() {
    printf '[submission] error: %s\n' "$1" >&2
    exit 1
}

[ -d "$manuscript" ] || fail "$manuscript is not a directory"

root=$(cd "$root" && pwd)
manuscript=$(cd "$manuscript" && pwd)
id=$(basename "$manuscript")
build=$manuscript/build

staging=
# cleanup — remove the staging directory; the trap guard keeps it idempotent.
cleanup() {
    if [ -n "$staging" ] && [ -d "$staging" ]; then
        rm -rf "$staging"
    fi
    staging=
}
trap 'cleanup' EXIT
trap 'cleanup; exit 1' INT TERM

mkdir -p "$build"
staging=$(mktemp -d "$build/submission.XXXXXX") ||
    fail "could not create a staging directory under $build"
staged_archive=$staging/$id.tar.gz

if [ "$render" = yes ]; then
    [ -f "$shells/render.sh" ] || fail "render.sh not found in $shells"
    if ! sh "$shells/render.sh" all "$manuscript"; then
        fail "render failed for $id"
    fi
fi

[ -f "$shells/build-submission.sh" ] ||
    fail "build-submission.sh not found in $shells"
if ! sh "$shells/build-submission.sh" "$manuscript" "$staged_archive"; then
    fail "assemble failed for $id"
fi

[ -f "$shells/check-submission.sh" ] ||
    fail "check-submission.sh not found in $shells"
check_log=$staging/check-submission.log
if ! sh "$shells/check-submission.sh" "$staged_archive" > "$check_log" 2>&1; then
    printf '[submission] error: check failed for %s\n' "$id" >&2
    tail -n 20 "$check_log" >&2 || true
    mkdir -p "$build"
    cp "$check_log" "$build/check-submission.log" ||
        printf '[submission] error: could not preserve the check log\n' >&2
    fail "not publishing $id"
fi

submissions=$root/submissions
mkdir -p "$submissions"
target=$submissions/$id.tar.gz
target_tmp=$target.tmp.$$
if ! mv "$staged_archive" "$target_tmp"; then
    fail "could not stage $target"
fi
mv "$target_tmp" "$target"

cleanup
trap - EXIT INT TERM

printf '[submission] published %s\n' "$target"
