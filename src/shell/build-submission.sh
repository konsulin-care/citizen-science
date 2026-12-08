#!/bin/sh
# Assemble a manuscript into a self-contained tarball for Editorial Manager.
#
# Usage: sh src/shell/build-submission.sh <manuscript-dir> <archive-path> [root]
#   $1   manuscript directory, for example manuscripts/case-series-review
#   $2   archive to write, for example build/submission/<id>.tar.gz
#   $3   optional repo root override (used by tests); defaults to the repo
#        inferred from this script's location
#
# The assembler only packages existing render output.  It never renders,
# checks or stages a manuscript: the caller renders first, checks the archive
# under its own staging directory and publishes the archive last.
#
# Members, all at the archive root, are article.tex with its bibliography
# rewritten to a local article.bib, the LaTeX class file, the author-year
# bibliography style, article.bbl, article.pdf, and the optional
# supplementary.pdf, cover-letter.pdf and graphical-abstract.pdf.  An optional
# PDF is included only when its source exists (supplementary.qmd,
# cover-letter.md, graphical-abstract.tex); a stale PDF alone never qualifies.
# MANIFEST.md maps every member to an Editorial Manager item type.
#
# Exit status: 0 when the archive is written, otherwise 1.

set -eu

manuscript=${1:?usage: sh src/shell/build-submission.sh <manuscript directory> <archive path> [root]}
archive=${2:?usage: sh src/shell/build-submission.sh <manuscript directory> <archive path> [root]}
manuscript=${manuscript%/}
archive=${archive%/}

if [ "${3:-}" != "" ]; then
    root=$3
else
    root=$(dirname "$0")/../..
fi

# fail <message> — print one error line on stderr and exit 1.
fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

[ -d "$manuscript" ] || fail "$manuscript is not a directory"
[ -d "$root" ] || fail "$root is not a directory"

root=$(cd "$root" && pwd)
manuscript=$(cd "$manuscript" && pwd)
id=$(basename "$manuscript")

tmp=$(mktemp -d) || exit 1
archive_tmp=
trap 'rm -rf "$tmp"; if [ -n "$archive_tmp" ]; then rm -f "$archive_tmp"; fi' EXIT INT TERM

bundle=$tmp/bundle
mkdir -p "$bundle"

# bibliography_entries <file> — print each name listed by the last
# \bibliography command, one per line.
bibliography_entries() {
    sed -n 's/.*\\bibliography[[:space:]]*{\([^}]*\)}.*/\1/p' "$1" |
        tail -n 1 |
        tr ',' '\n' |
        sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# document_class <file> — print the class name declared by \documentclass,
# which Quarto may spread over several lines.
document_class() {
    tr '\n' ' ' < "$1" |
        sed -n 's/.*\\documentclass\(\[[^]]*\]\)*{\([^}]*\)}.*/\2/p' |
        tail -n 1
}

# author_year_style <dir> — print the basename of an author-year .bst in the
# directory, without its extension, or nothing when none is present.
author_year_style() {
    for candidate in "$1"/*.bst; do
        [ -f "$candidate" ] || continue
        name=${candidate##*/}
        name=${name%.bst}
        lower=$(printf '%s\n' "$name" | tr 'A-Z' 'a-z')
        case $lower in
        *harv* | *author-year* | *authoryear*)
            printf '%s\n' "$name"
            return 0
            ;;
        esac
    done
}

# has_source <component> — succeed when the component's authored source exists.
# Membership follows the source, never a leftover rendered PDF.
has_source() {
    case $1 in
    supplementary)
        for candidate in supplementary.qmd supplementary.tex; do
            [ -f "$manuscript/$candidate" ] && return 0
        done
        ;;
    cover)
        for candidate in cover-letter.qmd cover-letter.md cover-letter.tex; do
            [ -f "$manuscript/$candidate" ] && return 0
        done
        ;;
    graphic)
        for candidate in graphical-abstract.tex graphical-abstract.qmd; do
            [ -f "$manuscript/$candidate" ] && return 0
        done
        ;;
    esac
    return 1
}

# manifest_row <file> <item-type> — print one MANIFEST.md table row.
manifest_row() {
    printf '| %s | %s |\n' "$1" "$2"
}

[ -f "$manuscript/article.tex" ] || fail "no article.tex in $manuscript"
[ -f "$manuscript/article.pdf" ] || fail "no article.pdf in $manuscript"
[ -f "$manuscript/article.bbl" ] ||
    fail "no article.bbl in $manuscript; render the manuscript first"

cp "$manuscript/article.tex" "$bundle/article.tex"
cp "$manuscript/article.bbl" "$bundle/article.bbl"
cp "$manuscript/article.pdf" "$bundle/article.pdf"

class=$(document_class "$bundle/article.tex")
[ -n "$class" ] || fail "article.tex declares no \\documentclass"
class_source=$manuscript/$class.cls
if [ ! -f "$class_source" ]; then
    class_source=$root/$class.cls
fi
[ -f "$class_source" ] || fail "class file $class.cls not found for $id"
cp "$class_source" "$bundle/$class.cls"

style=$(author_year_style "$manuscript")
style_source=$manuscript/$style.bst
if [ -z "$style" ]; then
    style=$(author_year_style "$root")
    style_source=$root/$style.bst
fi
[ -n "$style" ] || fail "no author-year bibliography style (.bst) found for $id"
[ -f "$style_source" ] || fail "bibliography style $style.bst not found for $id"
cp "$style_source" "$bundle/$style.bst"

: > "$bundle/article.bib"
entries=0
for name in $(bibliography_entries "$bundle/article.tex"); do
    case $name in
    *.bib) file=$name ;;
    *) file=$name.bib ;;
    esac
    case $file in
    /*) candidate=$file ;;
    *) candidate=$manuscript/$file ;;
    esac
    [ -f "$candidate" ] || fail "bibliography $file not found for $id"
    cat "$candidate" >> "$bundle/article.bib"
    entries=$((entries + 1))
done
[ "$entries" -gt 0 ] || fail "article.tex declares no \\bibliography"
[ -s "$bundle/article.bib" ] || fail "article.bib is empty for $id"

sed \
    -e 's|\\bibliographystyle{[^}]*}|\\bibliographystyle{'"$style"'}|' \
    -e 's|\\bibliography{[^}]*}|\\bibliography{article.bib}|' \
    "$bundle/article.tex" > "$bundle/article.tex.tmp"
mv "$bundle/article.tex.tmp" "$bundle/article.tex"
if ! grep -Fq '\bibliography{article.bib}' "$bundle/article.tex"; then
    fail "failed to rewrite the bibliography path in article.tex"
fi

if has_source supplementary; then
    [ -f "$manuscript/supplementary.pdf" ] ||
        fail "supplementary.qmd exists but supplementary.pdf is missing"
    cp "$manuscript/supplementary.pdf" "$bundle/supplementary.pdf"
fi
if has_source cover; then
    [ -f "$manuscript/cover-letter.pdf" ] ||
        fail "cover-letter.md exists but cover-letter.pdf is missing"
    cp "$manuscript/cover-letter.pdf" "$bundle/cover-letter.pdf"
fi
if has_source graphic; then
    [ -f "$manuscript/graphical-abstract.pdf" ] ||
        fail "graphical-abstract.tex exists but graphical-abstract.pdf is missing"
    cp "$manuscript/graphical-abstract.pdf" "$bundle/graphical-abstract.pdf"
fi

{
    printf '# Submission manifest: %s\n\n' "$id"
    printf 'Every file below sits at the archive root and maps to one\n'
    printf 'Editorial Manager item type.\n\n'
    printf '| File | Editorial Manager item type |\n'
    printf '| --- | --- |\n'
    manifest_row article.tex 'Manuscript (LaTeX source)'
    manifest_row "$class.cls" 'LaTeX class file'
    manifest_row "$style.bst" 'Bibliography style (author-year)'
    manifest_row article.bib 'Bibliography'
    manifest_row article.bbl 'Bibliography (compiled)'
    manifest_row article.pdf 'Manuscript'
    [ -f "$bundle/supplementary.pdf" ] &&
        manifest_row supplementary.pdf 'Supplementary material'
    [ -f "$bundle/cover-letter.pdf" ] &&
        manifest_row cover-letter.pdf 'Cover letter'
    [ -f "$bundle/graphical-abstract.pdf" ] &&
        manifest_row graphical-abstract.pdf 'Graphical abstract'
    manifest_row MANIFEST.md 'Manifest (not submitted)'
} > "$bundle/MANIFEST.md"

archive_dir=$(dirname "$archive")
mkdir -p "$archive_dir"
archive_dir=$(cd "$archive_dir" && pwd)
archive=$archive_dir/$(basename "$archive")
archive_tmp=$archive.tmp.$$

if ! (cd "$bundle" && tar -czf "$archive_tmp" *); then
    fail "failed to write $archive"
fi
mv "$archive_tmp" "$archive"
archive_tmp=

printf 'build-submission: wrote %s\n' "$archive"
