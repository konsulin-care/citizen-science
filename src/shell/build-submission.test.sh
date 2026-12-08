#!/bin/sh
# Fixture-based test suite for build-submission.sh.
#
# The fixtures hold an already-rendered article.spl plus article.tex and stub
# mise, pdflatex, lualatex and bibtex binaries, so the suite proves packaging,
# path rewriting and the two-engine compile check without a TeX installation.
# One fixture is deliberately incomplete to prove the negative case.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/build-submission.sh
fail=0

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

# expect_fail <name> — assert status is non-zero.
expect_fail() {
    if [ "$status" -ne 0 ]; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  expected: non-zero exit, actual: %s\n' "$status"
        fail=1
    fi
}

# make_stubs <dir> — write PATH stubs for mise, pdflatex, lualatex and bibtex.
# pdflatex and lualatex honour FAIL_ENGINE to force a build failure.
make_stubs() {
    mkdir -p "$1"

    cat > "$1/mise" <<'STUB'
#!/bin/sh
exit 0
STUB

    cat > "$1/pdflatex" <<'STUB'
#!/bin/sh
name=${0##*/}
if [ "${FAIL_ENGINE:-}" = "$name" ]; then
    printf 'stub %s: forced failure\n' "$name" >&2
    exit 1
fi
job=
for arg in "$@"; do
    case $arg in
    -*) ;;
    *.tex) job=${arg%.tex} ;;
    esac
done
[ -n "$job" ] || exit 0
printf '%% stub pdf\n' > "$job.pdf"
exit 0
STUB

    cat > "$1/lualatex" <<'STUB'
#!/bin/sh
name=${0##*/}
if [ "${FAIL_ENGINE:-}" = "$name" ]; then
    printf 'stub %s: forced failure\n' "$name" >&2
    exit 1
fi
job=
for arg in "$@"; do
    case $arg in
    -*) ;;
    *.tex) job=${arg%.tex} ;;
    esac
done
[ -n "$job" ] || exit 0
printf '%% stub pdf\n' > "$job.pdf"
exit 0
STUB

    cat > "$1/bibtex" <<'STUB'
#!/bin/sh
printf '%% stub bbl\n' > "${1}.bbl"
exit 0
STUB

    chmod +x "$1/mise" "$1/pdflatex" "$1/lualatex" "$1/bibtex"
}

# make_manuscript <root> — build a compliant fixture: the gate passes on
# article.spl, while article.tex still carries a numbered style and a
# parent-directory bibliography path that the packager must rewrite.
make_manuscript() {
    root=$1
    dir=$root/manuscripts/fixture
    mkdir -p "$dir"

    {
        printf 'abstract: |\n  '
        i=0
        while [ "$i" -lt 80 ]; do
            printf 'word '
            i=$((i + 1))
        done
        printf '\n'
    } > "$dir/_abstract.yml"

    cat > "$dir/_frontmatter.yml" <<'YAML'
title: Fixture manuscript
keywords:
  - Citizen science
  - Mental health
  - Appraisal
YAML

    cat > "$dir/article.qmd" <<'QMD'
---
title: Fixture manuscript
---
QMD

    cat > "$dir/article.spl" <<'SPL'
\begin{highlights}
\item A transferable appraisal framework guides citizen involvement.
\item Eight cases show how participation changes research priorities.
\item The framework travels beyond its Indonesian setting.
\end{highlights}
\section*{Declaration of competing interest}
The authors declare no competing interests.
Body text \citep{alpha2020}.
\bibliographystyle{elsarticle-harv}
\bibliography{../../references.bib}
SPL

    cat > "$dir/article.tex" <<'TEX'
\documentclass[
  preprint]{elsarticle}
\begin{document}
Body text \citep{alpha2020}.
\bibliographystyle{elsarticle-num-names}
\bibliography{../../references.bib}
\end{document}
TEX

    : > "$dir/elsarticle.cls"
    : > "$dir/elsarticle-harv.bst"
    printf '%% pdf\n' > "$dir/supplementary.pdf"
    printf '%% pdf\n' > "$dir/cover-letter.pdf"
    printf '%% pdf\n' > "$dir/graphical-abstract.pdf"

    cat > "$root/references.bib" <<'BIB'
@article{alpha2020,
  author = {Author, A.},
  title  = {A fixture reference},
  year   = {2020}
}
BIB
}

# run_build <root> [engine] — package the fixture and capture status.
run_build() {
    if [ "${2:-}" = "" ]; then
        PATH="$fixture/bin:$PATH" sh "$script" "$1/manuscripts/fixture" "$1" \
            > "$fixture/out" 2> "$fixture/err"
    else
        FAIL_ENGINE=$2 PATH="$fixture/bin:$PATH" \
            sh "$script" "$1/manuscripts/fixture" "$1" \
            > "$fixture/out" 2> "$fixture/err"
    fi
    status=$?
}

make_stubs "$fixture/bin"
make_manuscript "$fixture/root"
cp -R "$fixture/root" "$fixture/incomplete"
rm -f "$fixture/incomplete/manuscripts/fixture/supplementary.pdf"

run_build "$fixture/root"
check "complete bundle exits 0" 0 "$status"

archive=$fixture/root/submissions/fixture.tar.gz
if [ -f "$archive" ]; then
    printf 'ok - writes submissions/fixture.tar.gz\n'
else
    printf 'not ok - writes submissions/fixture.tar.gz\n'
    fail=1
fi

# Extract the archive once and compare its members with the manifest.
mkdir -p "$fixture/check"
tar -xzf "$archive" -C "$fixture/check"

members=$(tar -tzf "$archive" | sort)
manifest=$(
    awk -F'|' '/^\|/ {
        name = $2
        gsub(/^[ \t]+|[ \t]+$/, "", name)
        if (name == "File" || name ~ /^-+$/) next
        print name
    }' "$fixture/check/MANIFEST.md" | sort
)
check "archive members equal the MANIFEST.md listing" "$manifest" "$members"

if printf '%s\n' "$members" | grep -q '/'; then
    printf 'not ok - every archive member sits at the archive root\n'
    fail=1
else
    printf 'ok - every archive member sits at the archive root\n'
fi

if printf '%s\n' "$members" | grep -q '\.\./'; then
    printf 'not ok - no archive member carries a parent-directory path\n'
    fail=1
else
    printf 'ok - no archive member carries a parent-directory path\n'
fi

if grep -q '\\bibliography{article.bib}' "$fixture/check/article.tex"; then
    printf 'ok - article.tex reads its bibliography from article.bib\n'
else
    printf 'not ok - article.tex reads its bibliography from article.bib\n'
    printf '  article.tex: %s\n' "$(cat "$fixture/check/article.tex")"
    fail=1
fi

if [ -f "$fixture/check/article.bib" ]; then
    printf 'ok - article.bib is packaged next to article.tex\n'
else
    printf 'not ok - article.bib is packaged next to article.tex\n'
    fail=1
fi

run_build "$fixture/root" pdflatex
expect_fail "pdflatex error fails the build"

run_build "$fixture/root" lualatex
expect_fail "lualatex error fails the build"

run_build "$fixture/incomplete"
expect_fail "deliberately incomplete bundle fails the build"

# The packager is exposed as a mise task so the pipeline can call it.
if grep -q '^\[tasks\.build-submission\]' mise.toml; then
    printf 'ok - mise registers the build-submission task\n'
else
    printf 'not ok - mise registers the build-submission task\n'
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
