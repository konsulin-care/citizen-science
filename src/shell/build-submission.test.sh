#!/bin/sh
# Fixture-based test suite for build-submission.sh.
#
# A fixture holds an already-rendered manuscript directory: article.tex with a
# parent-directory bibliography path, a hard-wrapped highlights block and a
# numbered style, the author-year .bst, the class file, a stale article.bbl and
# article.pdf plus the three optional component PDFs.  Stubs for every
# rendering tool fail loudly if invoked, so the suite proves the assembler only
# packages and never renders or checks; bibtex is the one tool it does run, and
# only to validate the bibliography, never to ship a compiled .bbl.
# A second run removes the optional sources while leaving their PDFs behind to
# prove that membership follows the source, never a stale output file.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/build-submission.sh
bin=$fixture/bin
bibtex_log=$fixture/bibtex.log
fail=0

mkdir -p "$bin"

# Rendering tools must not run; each stub fails if the assembler calls it.
# bibtex is the one exception: the assembler compiles the bibliography itself,
# so its stub records the call and writes a bbl distinguishable from the
# pre-rendered one in the manuscript fixture.
for tool in mise quarto pdflatex lualatex; do
    cat > "$bin/$tool" <<'STUB'
#!/bin/sh
printf 'unexpected render tool: %s\n' "$0" >&2
exit 99
STUB
    chmod +x "$bin/$tool"
done

cat > "$bin/bibtex" <<'STUB'
#!/bin/sh
printf 'bibtex %s\n' "$*" >> "$BIBTEX_LOG"
printf 'cwd %s\n' "$(pwd)" >> "$BIBTEX_LOG"
if [ "${BIBTEX_EXIT:-0}" -ne 0 ]; then
    printf 'bibtex: stub failure\n' >&2
    exit "$BIBTEX_EXIT"
fi
printf '%% compiled bbl\n' > "${1}.bbl"
printf 'This is BibTeX, Version 0.99e\n' > "${1}.blg"
exit 0
STUB
chmod +x "$bin/bibtex"

# A TinyTeX root that carries bibtex and one that carries nothing, so a case
# can decide whether the tool is reachable through a root or not at all.
tex_root=$fixture/tinytex
tex_bin=$tex_root/bin/x86_64-linux
empty_root=$fixture/empty-root
mkdir -p "$tex_bin" "$empty_root"
cp "$bin/bibtex" "$tex_bin/bibtex"

# A hermetic PATH for the cases that care where bibtex comes from: every core
# utility the assembler needs is linked into one directory, the rendering tools
# stay stubbed, and no TeX tool is reachable, so a host installation can never
# decide a case.
nobib_bin=$fixture/nobib-bin
mkdir -p "$nobib_bin"
for util in awk basename cat chmod cp dirname grep gzip head mkdir mktemp mv rm \
    sed sh sort tail tar tr wc; do
    origin=$(command -v "$util" 2>/dev/null) || continue
    [ -n "$origin" ] || continue
    ln -s "$origin" "$nobib_bin/$util"
done
cp "$bin/mise" "$bin/quarto" "$bin/pdflatex" "$bin/lualatex" "$nobib_bin/"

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
\begin{highlights}
\item A first fixture highlight that runs past the wrap
point\item A second fixture highlight
\item A third fixture highlight
\item A fourth fixture highlight\item A fifth fixture highlight
\end{highlights}
Body text \citep{alpha2020, beta2021}.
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
    printf -- '---\ntitle: Title page\n---\n' > "$dir/title-page.qmd"
    printf '%% pdf\n' > "$dir/title-page.pdf"
    printf '%% graphical abstract\n' > "$dir/graphical-abstract.tex"
    printf '%% pdf\n' > "$dir/graphical-abstract.pdf"

    cat > "$root/manuscripts/references.bib" <<'BIB'
@article{alpha2020,
  author = {Author, A.},
  title  = {A fixture reference},
  year   = {2020}
}
@article{beta2021,
  author = {Second, B.},
  title  = {A cited fixture reference},
  note   = {Contact for the data request:
first.author@example.org and second.author@example.org},
  year   = {2021}
}
@article{orphan2021,
  author = {Nobody, N.},
  title  = {An uncited pool reference},
  year   = {2021}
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

# run_build_variant <manuscript> <archive> <path> <tinytex-root> — run the
# assembler with an explicit PATH and TeX root, capturing status and output.
run_build_variant() {
    : > "$bibtex_log"
    PATH="$3" TINYTEX_ROOT="$4" BIBTEX_LOG="$bibtex_log" \
        BIBTEX_EXIT="${BIBTEX_EXIT:-0}" \
        sh "$script" "$1" "$2" \
        > "$fixture/stdout" 2> "$fixture/stderr"
    status=$?
}

# run_build <manuscript> <archive> — the fixture default: the tool stubs on
# PATH, bibtex included, and a TeX root that carries nothing, so the host's own
# TinyTeX can never decide a case.
run_build() {
    run_build_variant "$1" "$2" "$bin:$PATH" "$empty_root"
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

if grep -q '\\bibliography{references.bib}' "$fixture/check/article.tex"; then
    printf 'ok - article.tex reads its bibliography from references.bib\n'
else
    printf 'not ok - article.tex reads its bibliography from references.bib\n'
    printf '  article.tex: %s\n' "$(cat "$fixture/check/article.tex")"
    fail=1
fi

if grep -q '\.\./' "$fixture/check/article.tex"; then
    printf 'not ok - article.tex keeps no parent-directory bibliography path\n'
    fail=1
else
    printf 'ok - article.tex keeps no parent-directory bibliography path\n'
fi

for member in article.tex references.bib article.pdf \
    elsarticle.cls elsarticle-harv.bst MANIFEST.md \
    supplementary.pdf cover-letter.pdf graphical-abstract.pdf title-page.pdf; do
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

# Editorial Manager refuses LaTeX source files that share one basename, so a
# compiled .bbl beside article.tex must never reach the archive; bibtex runs
# only to validate the bibliography.  The manuscript directory still carries a
# stale article.bbl, which the archive must ignore.
if printf '%s\n' "$members" | grep -q '\.bbl$'; then
    printf 'not ok - the archive carries no .bbl member\n'
    printf '  members: %s\n' "$members"
    fail=1
else
    printf 'ok - the archive carries no .bbl member\n'
fi
if grep -q '\.bbl' "$fixture/check/MANIFEST.md"; then
    printf 'not ok - MANIFEST.md lists no .bbl row\n'
    printf '  MANIFEST.md: %s\n' "$(cat "$fixture/check/MANIFEST.md")"
    fail=1
else
    printf 'ok - MANIFEST.md lists no .bbl row\n'
fi

# bibtex leaves its synthesised aux and its own .blg beside the bbl.  Neither
# may become a member: the gate compares MANIFEST.md to the member list
# exactly, so a stray byproduct blocks publication.
for byproduct in article.blg article.aux; do
    if printf '%s\n' "$members" | grep -qxF "$byproduct"; then
        printf 'not ok - the archive carries no %s\n' "$byproduct"
        printf '  members: %s\n' "$members"
        fail=1
    else
        printf 'ok - the archive carries no %s\n' "$byproduct"
    fi
done

# The highlights reach the archive as one unwrapped line per bullet, the shape
# check-submission.sh reads.
expected_highlights='A first fixture highlight that runs past the wrap point
A second fixture highlight
A third fixture highlight
A fourth fixture highlight
A fifth fixture highlight'
check "packages highlights.txt unwrapped from the rendered block" \
    "$expected_highlights" "$(cat "$fixture/check/highlights.txt")"
if grep -qxF '| highlights.txt | Highlights |' "$fixture/check/MANIFEST.md"; then
    printf 'ok - MANIFEST.md lists highlights.txt as Highlights\n'
else
    printf 'not ok - MANIFEST.md lists highlights.txt as Highlights\n'
    printf '  MANIFEST.md: %s\n' "$(cat "$fixture/check/MANIFEST.md")"
    fail=1
fi
if grep -qxF '| title-page.pdf | Title Page |' "$fixture/check/MANIFEST.md"; then
    printf 'ok - MANIFEST.md lists title-page.pdf as Title Page\n'
else
    printf 'not ok - MANIFEST.md lists title-page.pdf as Title Page\n'
    printf '  MANIFEST.md: %s\n' "$(cat "$fixture/check/MANIFEST.md")"
    fail=1
fi

# --- Case: the archive bibliography carries only the cited records ------
# The pool is shared with other papers, so pruning happens in the bundle:
# cited records survive, uncited pool records do not, and a field value whose
# continuation line carries an @ is not mistaken for a record start.
cited_bib=$fixture/check/references.bib
if grep -qF '@article{alpha2020,' "$cited_bib" &&
    grep -qF '@article{beta2021,' "$cited_bib"; then
    printf 'ok - the archive bibliography keeps every cited record\n'
else
    printf 'not ok - the archive bibliography keeps every cited record\n'
    printf '  references.bib: %s\n' "$(cat "$cited_bib")"
    fail=1
fi
if grep -qF 'orphan2021' "$cited_bib"; then
    printf 'not ok - the archive bibliography drops an uncited pool record\n'
    fail=1
else
    printf 'ok - the archive bibliography drops an uncited pool record\n'
fi
if grep -qF 'first.author@example.org and second.author@example.org},' \
    "$cited_bib" &&
    grep -qF 'year   = {2021' "$cited_bib"; then
    printf 'ok - a record with an @ in a field value survives intact\n'
else
    printf 'not ok - a record with an @ in a field value survives intact\n'
    printf '  references.bib: %s\n' "$(cat "$cited_bib")"
    fail=1
fi
if grep -qF '@article{orphan2021,' "$fixture/root/manuscripts/references.bib"; then
    printf 'ok - the repository pool keeps its uncited record\n'
else
    printf 'not ok - the repository pool keeps its uncited record\n'
    fail=1
fi

# --- Case: an article without a highlights block cannot be assembled ----
# The gate always wants three to five bullets, so a missing block fails here,
# where the message can name the source, rather than at the check stage.
cp "$manuscript/article.tex" "$fixture/article.tex.with-highlights"
sed -e '/\\begin{highlights}/,/\\end{highlights}/d' \
    "$fixture/article.tex.with-highlights" > "$manuscript/article.tex"
no_highlights_archive=$fixture/archives/no-highlights.tar.gz
run_build "$manuscript" "$no_highlights_archive"
expect_fail "an article without highlights fails the run"
if grep -q 'highlights' "$fixture/stderr"; then
    printf 'ok - a missing highlights block names highlights\n'
else
    printf 'not ok - a missing highlights block names highlights\n'
    printf '  stderr: %s\n' "$(cat "$fixture/stderr")"
    fail=1
fi
if [ -f "$no_highlights_archive" ]; then
    printf 'not ok - a missing highlights block writes no archive\n'
    fail=1
else
    printf 'ok - a missing highlights block writes no archive\n'
fi
cp "$fixture/article.tex.with-highlights" "$manuscript/article.tex"

# A manuscript directory with no article.bbl at all must assemble the same
# way: the assembler validates the bibliography with bibtex, and still ships no
# .bbl because Editorial Manager would reject the name collision.
mv "$manuscript/article.bbl" "$fixture/article.bbl.saved"
no_bbl_archive=$fixture/archives/no-bbl.tar.gz
run_build "$manuscript" "$no_bbl_archive"
check "a manuscript without article.bbl still assembles" 0 "$status"
if [ -f "$no_bbl_archive" ]; then
    extract_to "$no_bbl_archive" "$fixture/no-bbl"
    if printf '%s\n' "$(members_of "$no_bbl_archive")" | grep -q '\.bbl$'; then
        printf 'not ok - a manuscript without a bbl yields an archive without one\n'
        fail=1
    else
        printf 'ok - a manuscript without a bbl yields an archive without one\n'
    fi
    if grep -q '\\bibliography{references.bib}' "$fixture/no-bbl/article.tex"; then
        printf 'ok - the bbl-free archive still names references.bib\n'
    else
        printf 'not ok - the bbl-free archive still names references.bib\n'
        printf '  article.tex: %s\n' "$(cat "$fixture/no-bbl/article.tex")"
        fail=1
    fi
else
    printf 'not ok - a manuscript without article.bbl still writes an archive\n'
    fail=1
fi
mv "$fixture/article.bbl.saved" "$manuscript/article.bbl"

# Quarto keeps TinyTeX off PATH, so the assembler has to resolve bibtex itself:
# a bibliography compile that only works when the tool happens to be on PATH
# fails every CI run while passing on a workstation that has TeX installed.
root_archive=$fixture/archives/bibtex-root.tar.gz
run_build_variant "$manuscript" "$root_archive" "$nobib_bin" "$tex_root"
check "bibtex reachable only through a TinyTeX root assembles" 0 "$status"
if [ -f "$root_archive" ] && [ -s "$bibtex_log" ]; then
    printf 'ok - the resolved bibtex still validates the bibliography\n'
else
    printf 'not ok - the resolved bibtex still validates the bibliography\n'
    printf '  archive: %s\n  bibtex log: %s\n' \
        "$(cat "$bibtex_log" 2>/dev/null)" "$(cat "$fixture/stderr" 2>/dev/null)"
    fail=1
fi

# No bibtex on PATH and none in any probed root: the validation is never
# skipped, the run fails and names the setup task that would fix it.
missing_bibtex_archive=$fixture/archives/bibtex-missing.tar.gz
run_build_variant "$manuscript" "$missing_bibtex_archive" "$nobib_bin" \
    "$empty_root"
expect_fail "an unreachable bibtex fails the run"
if grep -q 'bibtex' "$fixture/stderr" &&
    grep -q 'setup:tinytex' "$fixture/stderr"; then
    printf 'ok - an unreachable bibtex names bibtex and the setup task\n'
else
    printf 'not ok - an unreachable bibtex names bibtex and the setup task\n'
    printf '  stderr: %s\n' "$(cat "$fixture/stderr")"
    fail=1
fi
if [ -f "$missing_bibtex_archive" ]; then
    printf 'not ok - an unreachable bibtex writes no archive\n'
    fail=1
else
    printf 'ok - an unreachable bibtex writes no archive\n'
fi

# A failing bibtex fails the run, names the bibliography it rejected and
# writes no archive: shipping unchecked bibliography source would fail at the
# journal, which builds the bibliography itself.
BIBTEX_EXIT=1
failed_archive=$fixture/archives/bibtex-failed.tar.gz
run_build "$manuscript" "$failed_archive"
expect_fail "a failing bibtex fails the run"
if grep -q 'references.bib' "$fixture/stderr"; then
    printf 'ok - a failing bibtex names references.bib\n'
else
    printf 'not ok - a failing bibtex names references.bib\n'
    printf '  stderr: %s\n' "$(cat "$fixture/stderr")"
    fail=1
fi
# The one-line error alone cannot say why: the tool's own message has to reach
# stderr, or a rejection and a missing tool would read exactly the same.
if grep -q 'bibtex: stub failure' "$fixture/stderr"; then
    printf 'ok - a failing bibtex prints its log tail\n'
else
    printf 'not ok - a failing bibtex prints its log tail\n'
    printf '  stderr: %s\n' "$(cat "$fixture/stderr")"
    fail=1
fi
if [ -f "$failed_archive" ]; then
    printf 'not ok - a failing bibtex writes no archive\n'
    fail=1
else
    printf 'ok - a failing bibtex writes no archive\n'
fi
BIBTEX_EXIT=0

# A title-page.qmd without its rendered PDF fails before packaging, so the
# archive never ships a title page that does not match its source.
mv "$manuscript/title-page.pdf" "$fixture/title-page.pdf.saved"
missing_title_archive=$fixture/archives/title-page-missing.tar.gz
run_build "$manuscript" "$missing_title_archive"
expect_fail "a title page source without its PDF fails the run"
if grep -q 'title-page.pdf' "$fixture/stderr"; then
    printf 'ok - a missing title page PDF is named\n'
else
    printf 'not ok - a missing title page PDF is named\n'
    printf '  stderr: %s\n' "$(cat "$fixture/stderr")"
    fail=1
fi
if [ -f "$missing_title_archive" ]; then
    printf 'not ok - a missing title page PDF writes no archive\n'
    fail=1
else
    printf 'ok - a missing title page PDF writes no archive\n'
fi
mv "$fixture/title-page.pdf.saved" "$manuscript/title-page.pdf"

# Remove the optional sources but keep their stale rendered PDFs.  The second
# archive must carry neither the PDFs nor their MANIFEST rows.
rm -f "$manuscript/supplementary.qmd" \
    "$manuscript/cover-letter.md" \
    "$manuscript/graphical-abstract.tex" \
    "$manuscript/title-page.qmd"

stale_archive=$fixture/archives/stale.tar.gz
run_build "$manuscript" "$stale_archive"
check "bundle without optional sources exits 0" 0 "$status"

if [ -f "$stale_archive" ]; then
    stale_members=$(members_of "$stale_archive")
    stale_manifest=$(manifest_of "$stale_archive")
    check "stale archive members equal its MANIFEST.md listing" \
        "$stale_manifest" "$stale_members"
    missed=
    for member in supplementary.pdf cover-letter.pdf graphical-abstract.pdf \
        title-page.pdf; do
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
