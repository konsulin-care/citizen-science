#!/bin/sh
# Fixture-based test suite for build-submission.sh.
#
# A fixture holds an already-rendered manuscript directory: article.tex with a
# parent-directory bibliography path and a numbered style, the author-year
# .bst, the class file, article.bbl and article.pdf plus the three optional
# component PDFs.  Stubs for every rendering tool fail loudly if invoked, so
# the suite proves the assembler only packages and never renders or checks.
# A second run removes the optional sources while leaving their PDFs behind to
# prove that membership follows the source, never a stale output file.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/build-submission.sh
bin=$fixture/bin
fail=0

mkdir -p "$bin"

# Rendering tools must not run; each stub fails if the assembler calls it.
for tool in mise quarto pdflatex lualatex bibtex; do
    cat > "$bin/$tool" <<'STUB'
#!/bin/sh
printf 'unexpected render tool: %s\n' "$0" >&2
exit 99
STUB
    chmod +x "$bin/$tool"
done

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

# make_manuscript <root> — build a manuscript with every component source and
# its rendered output, and a bibliography one directory above the manuscript.
make_manuscript() {
    root=$1
    dir=$root/manuscripts/fixture
    mkdir -p "$dir"

    cat > "$dir/article.qmd" <<'QMD'
---
title: Fixture manuscript
---
QMD

    cat > "$dir/article.tex" <<'TEX'
\documentclass[
  preprint]{elsarticle}
\begin{document}
Body text \citep{alpha2020}.
\bibliographystyle{elsarticle-num-names}
\bibliography{../references.bib}
\end{document}
TEX

    : > "$dir/elsarticle.cls"
    : > "$dir/elsarticle-harv.bst"
    printf '%% bbl\n' > "$dir/article.bbl"
    printf '%% pdf\n' > "$dir/article.pdf"

    printf -- '---\ntitle: Supplementary\n---\n' > "$dir/supplementary.qmd"
    printf '%% pdf\n' > "$dir/supplementary.pdf"
    printf -- '---\ntitle: Cover\n---\n' > "$dir/cover-letter.md"
    printf '%% pdf\n' > "$dir/cover-letter.pdf"
    printf '%% graphical abstract\n' > "$dir/graphical-abstract.tex"
    printf '%% pdf\n' > "$dir/graphical-abstract.pdf"

    cat > "$root/manuscripts/references.bib" <<'BIB'
@article{alpha2020,
  author = {Author, A.},
  title  = {A fixture reference},
  year   = {2020}
}
BIB
}

# members_of <archive> — print the sorted archive member names.
members_of() {
    tar -tzf "$1" | sort
}

# manifest_of <archive> — extract an archive and print its sorted manifest
# file column.
manifest_of() {
    dest=$fixture/extract.$$
    mkdir -p "$dest"
    tar -xzf "$1" -C "$dest"
    awk -F'|' '/^\|/ {
        name = $2
        gsub(/^[ \t]+|[ \t]+$/, "", name)
        if (name == "File" || name ~ /^-+$/) next
        print name
    }' "$dest/MANIFEST.md" | sort
    rm -rf "$dest"
}

# extract_to <archive> <dir> — extract an archive into a fresh directory.
extract_to() {
    mkdir -p "$2"
    tar -xzf "$1" -C "$2"
}

# run_build <manuscript> <archive> — run the assembler with only the fixture
# rendering stubs on PATH, capturing status and output.
run_build() {
    PATH="$bin:$PATH" sh "$script" "$1" "$2" \
        > "$fixture/stdout" 2> "$fixture/stderr"
    status=$?
}

make_manuscript "$fixture/root"
manuscript=$fixture/root/manuscripts/fixture
archive=$fixture/archives/fixture.tar.gz

# A caller-owned staging directory must survive the assembler untouched.
mkdir -p "$manuscript/build/staging"
printf 'keep\n' > "$manuscript/build/staging/sentinel"

run_build "$manuscript" "$archive"
check "complete bundle exits 0" 0 "$status"

if [ -f "$archive" ]; then
    printf 'ok - writes the requested archive path\n'
else
    printf 'not ok - writes the requested archive path\n'
    fail=1
fi

members=$(members_of "$archive")
manifest=$(manifest_of "$archive")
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

extract_to "$archive" "$fixture/check"

if grep -q '\\bibliography{article.bib}' "$fixture/check/article.tex"; then
    printf 'ok - article.tex reads its bibliography from article.bib\n'
else
    printf 'not ok - article.tex reads its bibliography from article.bib\n'
    printf '  article.tex: %s\n' "$(cat "$fixture/check/article.tex")"
    fail=1
fi

if grep -q '\.\./' "$fixture/check/article.tex"; then
    printf 'not ok - article.tex keeps no parent-directory bibliography path\n'
    fail=1
else
    printf 'ok - article.tex keeps no parent-directory bibliography path\n'
fi

for member in article.tex article.bib article.bbl article.pdf \
    elsarticle.cls elsarticle-harv.bst MANIFEST.md \
    supplementary.pdf cover-letter.pdf graphical-abstract.pdf; do
    if [ -f "$fixture/check/$member" ]; then
        printf 'ok - packages %s\n' "$member"
    else
        printf 'not ok - packages %s\n' "$member"
        fail=1
    fi
done

if [ -f "$manuscript/build/staging/sentinel" ]; then
    printf 'ok - leaves the caller staging directory alone\n'
else
    printf 'not ok - leaves the caller staging directory alone\n'
    fail=1
fi

# Remove the optional sources but keep their stale rendered PDFs.  The second
# archive must carry neither the PDFs nor their MANIFEST rows.
rm -f "$manuscript/supplementary.qmd" \
    "$manuscript/cover-letter.md" \
    "$manuscript/graphical-abstract.tex"

stale_archive=$fixture/archives/stale.tar.gz
run_build "$manuscript" "$stale_archive"
check "bundle without optional sources exits 0" 0 "$status"

if [ -f "$stale_archive" ]; then
    stale_members=$(members_of "$stale_archive")
    stale_manifest=$(manifest_of "$stale_archive")
    check "stale archive members equal its MANIFEST.md listing" \
        "$stale_manifest" "$stale_members"
    missed=
    for member in supplementary.pdf cover-letter.pdf graphical-abstract.pdf; do
        if printf '%s\n' "$stale_members" | grep -qxF "$member"; then
            missed="$missed $member"
        fi
        if printf '%s\n' "$stale_manifest" | grep -qxF "$member"; then
            missed="$missed $member"
        fi
    done
    check "omits components whose source is absent despite stale PDFs" \
        "" "$missed"
else
    printf 'not ok - writes the stale-source archive\n'
    fail=1
fi


if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
