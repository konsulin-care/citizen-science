#!/bin/sh
# Package a manuscript into a self-contained tarball for Editorial Manager.
#
# Usage: sh src/shell/build-submission.sh <manuscript-dir> [root]
#   $1   manuscript directory, for example manuscripts/case-series-review
#   $2   optional repo root override (used by tests); defaults to the repo
#        inferred from this script's location
#
# Steps:
#   1. render the manuscript through the existing `mise run render` task;
#   2. run the submission gate (src/shell/check-submission.sh) first, before
#      anything is flattened;
#   3. flatten the rendered LaTeX into a staging directory: article.tex with
#      its bibliography rewritten to a local article.bib and its style
#      rewritten to the author-year .bst, the class file, article.bbl,
#      article.pdf, supplementary.pdf, cover-letter.pdf,
#      graphical-abstract.pdf, highlights.txt and MANIFEST.md;
#   4. write submissions/<id>.tar.gz with every member at the archive root;
#   5. extract the archive into an empty directory and compile article.tex
#      with pdflatex and with lualatex, failing when either engine errors.
#
# Exit status: 0 when the archive exists and compiles under both engines,
# otherwise 1.

set -eu

manuscript=${1:?usage: sh src/shell/build-submission.sh <manuscript directory> [root]}
manuscript=${manuscript%/}

if [ "${2:-}" != "" ]; then
    root=$2
else
    root=$(dirname "$0")/../..
fi

root=$(cd "$root" && pwd)
manuscript=$(cd "$manuscript" && pwd)
script_dir=$(cd "$(dirname "$0")" && pwd)
id=$(basename "$manuscript")

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM

staging=$tmp/staging
verify=$tmp/verify
mkdir -p "$staging" "$verify"

log=$tmp/log

# fail <message> — print one error line on stderr and exit 1.
fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

# pick_rendered <manuscript-dir> — print the rendered LaTeX path to use, or
# nothing when neither article.spl nor article.tex has content.
pick_rendered() {
    for candidate in "$1/article.spl" "$1/article.tex"; do
        if [ -f "$candidate" ] && [ -s "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
}

# bibliography_entries <file> — print each name listed by a \bibliography
# command, one per line.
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

# compile <dir> <engine> <job> <logfile> — run a TeX engine on <job>.tex inside
# <dir>; returns the engine's exit status and keeps its output in <logfile>.
compile() {
    (cd "$1" && "$2" \
        -interaction=nonstopmode \
        -halt-on-error \
        -file-line-error \
        "$3.tex") > "$4" 2>&1
}

# show_log <logfile> — print the tail of a failed build log on stderr.
show_log() {
    printf -- '--- %s ---\n' "$1" >&2
    tail -n 20 "$1" >&2 || true
}

# stage_pdf <stem> <engine> — place <stem>.pdf in the staging directory: copy
# the manuscript PDF when it exists, otherwise compile <stem>.tex with the
# named engine.
stage_pdf() {
    stem=$1
    engine=$2
    source_pdf=$manuscript/$stem.pdf
    source_tex=$manuscript/$stem.tex

    if [ -f "$source_pdf" ]; then
        cp "$source_pdf" "$staging/$stem.pdf"
        return 0
    fi

    if [ ! -f "$source_tex" ]; then
        fail "missing $stem.pdf and $stem.tex for $id"
    fi

    cp "$source_tex" "$staging/$stem.tex"
    if ! compile "$staging" "$engine" "$stem" "$log"; then
        show_log "$log"
        fail "$stem.tex does not compile with $engine"
    fi
    rm -f "$staging/$stem.tex" "$staging/$stem.aux" "$staging/$stem.log" \
        "$staging/$stem.out"
    [ -f "$staging/$stem.pdf" ] || fail "$engine produced no $stem.pdf"
}

# highlights_from <file> — print one bullet per line from the highlights
# environment of a rendered LaTeX file.
highlights_from() {
    awk '
        /\\begin\{highlights\}/ { inside = 1; next }
        /\\end\{highlights\}/ { inside = 0; next }
        inside && /\\item/ {
            sub(/^[[:space:]]*\\item[[:space:]]*/, "")
            print
        }
    ' "$1"
}

printf 'build-submission: rendering %s\n' "$id"
if [ -f "$manuscript/article.qmd" ]; then
    if ! mise run render "$manuscript/article.qmd" > "$log" 2>&1; then
        show_log "$log"
        fail "render failed for $id"
    fi
fi

[ -f "$manuscript/article.tex" ] || fail "no article.tex in $manuscript"

printf 'build-submission: checking %s\n' "$id"
if ! sh "$script_dir/check-submission.sh" "$manuscript" "$root"; then
    fail "submission gate failed for $id"
fi

# Flatten the rendered LaTeX, rewriting the bibliography path and the
# bibliography style so the archive carries no parent-directory paths.
cp "$manuscript/article.tex" "$staging/article.tex"

class=$(document_class "$staging/article.tex")
[ -n "$class" ] || fail "article.tex declares no \\documentclass"
class_source=$manuscript/$class.cls
if [ ! -f "$class_source" ]; then
    class_source=$root/$class.cls
fi
[ -f "$class_source" ] || fail "class file $class.cls not found for $id"
cp "$class_source" "$staging/$class.cls"

style=$(author_year_style "$manuscript")
[ -n "$style" ] || fail "no author-year bibliography style (.bst) in $manuscript"
cp "$manuscript/$style.bst" "$staging/$style.bst"

: > "$staging/article.bib"
entries=0
for name in $(bibliography_entries "$staging/article.tex"); do
    case $name in
    *.bib) file=$name ;;
    *) file=$name.bib ;;
    esac
    case $file in
    /*) candidate=$file ;;
    *) candidate=$manuscript/$file ;;
    esac
    [ -f "$candidate" ] || fail "bibliography $file not found for $id"
    cat "$candidate" >> "$staging/article.bib"
    entries=$((entries + 1))
done
[ "$entries" -gt 0 ] || fail "article.tex declares no \\bibliography"
[ -s "$staging/article.bib" ] || fail "article.bib is empty for $id"

sed \
    -e 's|\\bibliographystyle{[^}]*}|\\bibliographystyle{'"$style"'}|' \
    -e 's|\\bibliography{[^}]*}|\\bibliography{article.bib}|' \
    "$staging/article.tex" > "$staging/article.tex.tmp"
mv "$staging/article.tex.tmp" "$staging/article.tex"

if ! grep -Fq '\bibliography{article.bib}' "$staging/article.tex"; then
    fail "failed to rewrite the bibliography path in article.tex"
fi

printf 'build-submission: compiling article.tex\n'
if ! compile "$staging" pdflatex article "$log"; then
    show_log "$log"
    fail "article.tex does not compile with pdflatex"
fi

if ! (cd "$staging" && bibtex article) > "$log" 2>&1; then
    show_log "$log"
    fail "bibtex failed for article.aux"
fi
[ -f "$staging/article.bbl" ] || fail "bibtex produced no article.bbl"

if ! compile "$staging" pdflatex article "$log"; then
    show_log "$log"
    fail "article.tex does not compile with pdflatex"
fi
[ -f "$staging/article.pdf" ] || fail "pdflatex produced no article.pdf"
rm -f "$staging/article.aux" "$staging/article.log" "$staging/article.out"

stage_pdf supplementary pdflatex
stage_pdf cover-letter pdflatex
stage_pdf graphical-abstract lualatex

rendered=$(pick_rendered "$manuscript")
[ -n "$rendered" ] || fail "no rendered LaTeX found for $id"
highlights_from "$rendered" > "$staging/highlights.txt"
[ -s "$staging/highlights.txt" ] || fail "no highlights found for $id"

{
    printf '# Submission manifest: %s\n\n' "$id"
    printf 'Every file below sits at the archive root and maps to one\n'
    printf 'Editorial Manager item type.\n\n'
    printf '| File | Editorial Manager item type |\n'
    printf '| --- | --- |\n'
    printf '| article.tex | Manuscript (LaTeX source) |\n'
    printf '| article.bib | Bibliography |\n'
    printf '| %s.cls | LaTeX class file |\n' "$class"
    printf '| %s.bst | Bibliography style (author-year) |\n' "$style"
    printf '| article.bbl | Bibliography (compiled) |\n'
    printf '| article.pdf | Manuscript |\n'
    printf '| supplementary.pdf | Supplementary material |\n'
    printf '| cover-letter.pdf | Cover letter |\n'
    printf '| graphical-abstract.pdf | Graphical abstract |\n'
    printf '| highlights.txt | Highlights |\n'
    printf '| MANIFEST.md | Manifest (not submitted) |\n'
} > "$staging/MANIFEST.md"

mkdir -p "$root/submissions"
archive=$root/submissions/$id.tar.gz
rm -f "$archive"
(cd "$staging" && tar -czf "$archive" *)
[ -f "$archive" ] || fail "failed to write $archive"

printf 'build-submission: verifying %s\n' "$archive"
tar -xzf "$archive" -C "$verify"

for engine in pdflatex lualatex; do
    if ! compile "$verify" "$engine" article "$log"; then
        show_log "$log"
        fail "$archive does not compile with $engine"
    fi
done

printf 'build-submission: wrote %s\n' "$archive"
