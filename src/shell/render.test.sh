#!/bin/sh
# Fixture-based test suite for render.sh.
#
# Stub `quarto` and `lualatex` binaries in a temp directory are prepended to
# PATH: they record their argv to $STUB_LOG, write plausible output and fail
# when STUB_FAIL or STUB_EXIT asks them to.  No real renderer is needed, so the
# suite proves presence, order and failure decisions quickly.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/render.sh
bin=$fixture/bin
stub_log=$fixture/stub.log
fail=0
shell=$(command -v sh)

mkdir -p "$bin"

# A PATH with no TeX engine: only the externals render.sh itself shells out
# to, so a lualatex under $tinytex_root is the only one a run can find.
sysbin=$fixture/sysbin
mkdir -p "$sysbin"
for tool in dirname mkdir cp tail; do
    ln -s "$(command -v "$tool")" "$sysbin/$tool"
done

# An empty TinyTeX root and one holding the same lualatex stub as $bin.
empty_root=$fixture/empty-tinytex
mkdir -p "$empty_root"
tinytex_root=$fixture/tinytex
tinytex_bin=$tinytex_root/bin/x86_64-linux
mkdir -p "$tinytex_bin"

cat > "$bin/quarto" <<'STUB'
#!/bin/sh
target=
for arg in "$@"; do
    case $arg in
    -*) ;;
    *) target=$arg ;;
    esac
done
printf 'quarto %s\n' "$*" >> "$STUB_LOG"
printf 'quarto: rendering %s\n' "$target"
if [ "${STUB_FAIL:-}" = "$target" ]; then
    i=0
    while [ "$i" -lt 25 ]; do
        printf 'stub failure line %s\n' "$i"
        i=$((i + 1))
    done
    exit 1
fi
exit 0
STUB

cat > "$bin/lualatex" <<'STUB'
#!/bin/sh
outdir=
target=
for arg in "$@"; do
    case $arg in
    -output-directory=*) outdir=${arg#-output-directory=} ;;
    -*) ;;
    *.tex) target=$arg ;;
    esac
done
printf 'lualatex %s\n' "$*" >> "$STUB_LOG"
printf 'lualatex: rendering %s\n' "$target"
case $target in
*/*) job=${target##*/} ;;
*) job=$target ;;
esac
job=${job%.tex}
if [ -n "$outdir" ]; then
    mkdir -p "$outdir"
    printf '%% stub pdf\n' > "$outdir/$job.pdf"
fi
exit "${STUB_EXIT:-0}"
STUB

chmod +x "$bin/quarto" "$bin/lualatex"
cp "$bin/lualatex" "$tinytex_bin/lualatex"
chmod +x "$tinytex_bin/lualatex"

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

# contains <name> <needle> — assert the captured output contains a line equal
# to <needle>.
contains() {
    if grep -qxF -- "$2" "$fixture/out"; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  wanted line: %s\n  output:\n%s\n' "$2" "$(cat "$fixture/out")"
        fail=1
    fi
}

# count_line <name> <line> <expected> — assert how many times a line occurs.
count_line() {
    actual=$(grep -cxF -- "$2" "$fixture/out" || true)
    check "$1" "$3" "$actual"
}

# run_render [args...] — run the script with the stubs on PATH, capturing
# stdout and stderr into $fixture/out and the status into $status.
run_render() {
    : > "$stub_log"
    PATH="$bin:$PATH" STUB_LOG="$stub_log" STUB_FAIL="${STUB_FAIL:-}" \
        STUB_EXIT="${STUB_EXIT:-0}" sh "$script" "$@" \
        > "$fixture/out" 2>&1
    status=$?
}

# run_render_no_engine <tinytex-root> [args...] — run the script with a PATH
# that carries no TeX engine and no quarto, only the externals render.sh needs,
# so nothing but the given TinyTeX root can supply lualatex.
run_render_no_engine() {
    engine_root=$1
    shift
    : > "$stub_log"
    PATH="$sysbin" TINYTEX_ROOT="$engine_root" STUB_LOG="$stub_log" \
        "$shell" "$script" "$@" > "$fixture/out" 2>&1
    status=$?
}

# make_manuscript <name> <component>... — create a manuscript directory
# carrying the named component sources.
make_manuscript() {
    dir=$fixture/$1
    shift
    mkdir -p "$dir"
    for component in "$@"; do
        case $component in
        article) printf -- '---\ntitle: Fixture\n---\n' > "$dir/article.qmd" ;;
        titlepage) printf -- '---\ntitle: Title page\n---\n' > "$dir/title-page.qmd" ;;
        supplementary) printf -- '---\ntitle: Supplementary\n---\n' > "$dir/supplementary.qmd" ;;
        graphic) printf '%% graphical abstract\n' > "$dir/graphical-abstract.tex" ;;
        cover) printf -- '---\ntitle: Cover\n---\n' > "$dir/cover-letter.md" ;;
        esac
    done
}

# --- Case 1: article.qmd is mandatory -----------------------------------
make_manuscript empty
run_render "$fixture/empty"
expect_fail "missing article.qmd exits 1"
contains "missing article.qmd reports the error" \
    '[render] error: article.qmd not found'
check "missing article.qmd calls no tool" "" "$(cat "$stub_log")"

# The same error appears in a dry run, before any decision is printed.
run_render --dry-run "$fixture/empty"
expect_fail "missing article.qmd fails a dry run too"
contains "dry run reports the missing article" \
    '[render] error: article.qmd not found'

# --- Case 2: optional components are reported as absent ------------------
make_manuscript article-only article
run_render --dry-run "$fixture/article-only"
check "article-only manuscript exits 0" 0 "$status"
contains "article-only manuscript plans the article" '[render] article'
count_line "titlepage absence reported once" \
    '[render] info: titlepage is not found' 1
count_line "supplementary absence reported once" \
    '[render] info: supplementary is not found' 1
count_line "graphic absence reported once" \
    '[render] info: graphic is not found' 1
count_line "cover absence reported once" \
    '[render] info: cover is not found' 1
check "dry run invokes no tool" "" "$(cat "$stub_log")"

# A single-component request only reports that component.
run_render --dry-run cover "$fixture/article-only"
check "single cover request exits 0" 0 "$status"
count_line "single cover request reports the cover" \
    '[render] info: cover is not found' 1
count_line "single cover request ignores supplementary" \
    '[render] info: supplementary is not found' 0

# --- Case 3: components run in dependency order -------------------------
# The graphical abstract is a build input of the article, so it goes first.
make_manuscript complete article supplementary graphic cover titlepage
run_render --dry-run "$fixture/complete"
check "complete manuscript exits 0" 0 "$status"
check "dry run lists components in dependency order" \
    'graphic titlepage article supplementary cover' \
    "$(grep -F '[render] ' "$fixture/out" | sed 's/^\[render\] //' | tr '\n' ' ' | sed 's/ $//')"
check "complete dry run invokes no tool" "" "$(cat "$stub_log")"

# A single-component request plans only that component.
run_render --dry-run titlepage "$fixture/complete"
check "single titlepage request exits 0" 0 "$status"
check "single titlepage request plans only the title page" \
    'titlepage' \
    "$(grep -F '[render] ' "$fixture/out" | sed 's/^\[render\] //' | tr '\n' ' ' | sed 's/ $//')"
check "single titlepage dry run invokes no tool" "" "$(cat "$stub_log")"

# --- Case 4: a real run writes one log per component --------------------
run_render "$fixture/complete"
check "complete render exits 0" 0 "$status"
check "real run lists components in dependency order" \
    'graphic titlepage article supplementary cover' \
    "$(grep -F '[render] ' "$fixture/out" | sed 's/^\[render\] //' | tr '\n' ' ' | sed 's/ $//')"

for component in article titlepage supplementary graphic cover; do
    log=$fixture/complete/build/logs/$component.log
    if [ -s "$log" ]; then
        printf 'ok - %s writes a non-empty log\n' "$component"
    else
        printf 'not ok - %s writes a non-empty log\n' "$component"
        fail=1
    fi
done

if [ -f "$fixture/complete/graphical-abstract.pdf" ]; then
    printf 'ok - graphic leaves graphical-abstract.pdf beside the manuscript\n'
else
    printf 'not ok - graphic leaves graphical-abstract.pdf beside the manuscript\n'
    fail=1
fi

# --- Case 5: an article-only run refuses a missing graphical abstract ---
# Dependency order means a full run always has the PDF before the article
# needs it; an article-only run does not, so it stops instead of letting
# lualatex spend a TinyTeX package update on the missing file.
make_manuscript unrendered-graphic article graphic
run_render article "$fixture/unrendered-graphic"
expect_fail "an article without its graphical abstract PDF exits 1"
contains "the missing graphical abstract PDF is named" \
    '[render] error: article needs graphical-abstract.pdf; run the graphical-abstract component first'
check "the missing graphical abstract PDF calls no tool" "" "$(cat "$stub_log")"

# --- Case 6: the first failure stops the run with the log tail ----------
# Graphic-first means a failing article proves both halves of the rule: the
# components before it ran, the components after it did not.
STUB_FAIL=article.qmd
run_render "$fixture/complete"
expect_fail "a failing component fails the run"
contains "a failing component reports its failure" \
    '[render] error: article failed'
contains "a failing component prints its log tail" 'stub failure line 24'
if grep -q '^lualatex ' "$stub_log"; then
    printf 'ok - a failure keeps the components that already ran\n'
else
    printf 'not ok - a failure keeps the components that already ran\n'
    fail=1
fi
if grep -q 'supplementary.qmd\|cover-letter.md' "$stub_log"; then
    printf 'not ok - a failure skips the remaining components\n'
    fail=1
else
    printf 'ok - a failure skips the remaining components\n'
fi
STUB_FAIL=

# A failing lualatex fails the graphic component.
STUB_EXIT=1
run_render graphic "$fixture/complete"
expect_fail "a failing lualatex fails the graphic component"
contains "a failing lualatex reports the graphic" '[render] error: graphic failed'
STUB_EXIT=0

# --- Case 7: the engine is resolved from a TinyTeX root -----------------
# A machine that installed TinyTeX through Quarto has no lualatex on PATH, so
# the graphic component has to find it under the distribution root itself.
make_manuscript resolved-graphic article graphic
run_render_no_engine "$empty_root" graphic "$fixture/resolved-graphic"
expect_fail "no reachable engine fails the graphic component"
if grep -qF 'mise run setup:tinytex' "$fixture/out"; then
    printf 'ok - a missing engine names the setup task\n'
else
    printf 'not ok - a missing engine names the setup task\n'
    printf '  output:\n%s\n' "$(cat "$fixture/out")"
    fail=1
fi

run_render_no_engine "$tinytex_root" graphic "$fixture/resolved-graphic"
check "a TinyTeX root alone renders the graphic" 0 "$status"
if grep -q '^lualatex ' "$stub_log"; then
    printf 'ok - the resolved engine compiles the graphic\n'
else
    printf 'not ok - the resolved engine compiles the graphic\n'
    printf '  stub log: %s\n' "$(cat "$stub_log")"
    fail=1
fi

# --- Case 8: the manuscript path tolerates a trailing slash -------------
run_render --dry-run "$fixture/article-only/"
check "a trailing slash is stripped" 0 "$status"
contains "a trailing slash still plans the article" '[render] article'

# --- Case 9: mise registers the render family ---------------------------
for task in render 'render:article' 'render:titlepage' 'render:supplementary' 'render:graphic' 'render:cover'; do
    if grep -qxF "[tasks.\"$task\"]" mise.toml || grep -qxF "[tasks.$task]" mise.toml; then
        printf 'ok - mise registers %s\n' "$task"
    else
        printf 'not ok - mise registers %s\n' "$task"
        fail=1
    fi
done

if grep -q '^\[tasks\.figure\]' mise.toml; then
    printf 'not ok - the figure task is replaced by render:graphic\n'
    fail=1
else
    printf 'ok - the figure task is replaced by render:graphic\n'
fi

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
