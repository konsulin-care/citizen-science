#!/bin/sh
# Assemble a manuscript into a self-contained tarball for Editorial Manager.
#
# Usage: sh src/shell/build-submission.sh <manuscript-dir> <archive-path> [root]
#   $1   manuscript directory, for example manuscripts/case-series-review
#   $2   archive to write, for example build/submission/<id>.tar.gz
#   $3   optional repo root override (used by tests); defaults to the repo
#        inferred from this script's location
#
# The assembler packages existing render output and validates the bibliography
# with bibtex inside its own bundle: it never runs LaTeX, checks nothing and
# stages nothing.  Quarto keeps its TinyTeX off PATH and a mise task dependency
# cannot export PATH to the tasks that follow it, so bibtex is resolved through
# tex-path.sh like every other TeX tool this pipeline calls.  The caller renders
# first, checks the archive under its own staging directory and publishes the
# archive last.
#
# Members, all at the archive root, are article.tex with its bibliography
# rewritten to a local references.bib pruned to the cited entries, the LaTeX
# class file, the author-year bibliography style, article.pdf, highlights.txt
# extracted from the rendered highlight bullets, the optional title-page.pdf,
# and the optional supplementary.pdf, cover-letter.pdf and
# graphical-abstract.pdf.  An optional PDF is included only when its source
# exists (title-page.qmd, supplementary.qmd, cover-letter.md,
# graphical-abstract.tex); a stale PDF alone never qualifies.  The archive
# carries no compiled .bbl: Editorial Manager refuses LaTeX source files that
# share one basename, so article.tex, article.pdf and references.bib keep
# distinct stems and the journal builds the bibliography from the .bib.
# MANIFEST.md maps every member to an Editorial Manager item type.
#
# Exit status: 0 when the archive is written, otherwise 1.

set -eu

. "$(dirname "$0")/tex-path.sh"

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

# cite_keys_from_rendered <file> — print every \cite-family key in <file>, one
# per line.  Mirrors the extractor in check-submission.sh.
cite_keys_from_rendered() {
    [ -f "${1:-}" ] || return 0
    awk '{
        line = $0
        while (match(line, /\\cite[a-zA-Z]*\*?(\[[^]]*\])*\{[^}]*\}/)) {
            call = substr(line, RSTART, RLENGTH)
            line = substr(line, RSTART + RLENGTH)
            sub(/^\\cite[a-zA-Z]*\*?(\[[^]]*\])*\{/, "", call)
            sub(/\}$/, "", call)
            count = split(call, parts, ",")
            for (i = 1; i <= count; i++) {
                gsub(/^[ \t]+|[ \t]+$/, "", parts[i])
                if (parts[i] != "" && parts[i] != "*") print parts[i]
            }
        }
    }' "$1"
}

# prune_bibliography <file> <cited-keys> — print <file> with only the entry
# records whose key is listed in <cited-keys>.  Non-entry records (@comment,
# @string, @preamble) and any text outside a record are kept verbatim.  A
# record only starts on a line that opens with @type{key, so an @ inside a
# field value, on a wrapped continuation line, is never mistaken for one.
prune_bibliography() {
    awk -v keys="$2" '
        BEGIN {
            while ((getline key < keys) > 0) cited[key] = 1
            close(keys)
        }
        /^[ \t]*@/ {
            if (open) {
                if (keep) print record
            }
            open = 1
            keep = 1
            record = $0
            if ($0 ~ /^[ \t]*@[ \t]*(comment|string|preamble)[ \t]*[\{\(]/) next
            if ($0 ~ /^[ \t]*@[ \t]*[A-Za-z]+[ \t]*[\{\(][ \t]*[^,]+[ \t]*,/) {
                key = $0
                sub(/^[ \t]*@[ \t]*[A-Za-z]+[ \t]*[\{\(][ \t]*/, "", key)
                sub(/[ \t]*,.*$/, "", key)
                keep = (key in cited)
            }
            next
        }
        {
            if (open) {
                record = record "\n" $0
            } else {
                print $0
            }
        }
        END {
            if (open && keep) print record
        }
    ' "$1"
}

# compile_bibliography <bundle> <style> - validate references.bib inside
# <bundle> and leave no member behind.  bibtex is resolved through tex-path.sh
# first: an unreachable bibtex fails the run with one line that names the setup
# task instead of reporting a rejected bibliography, and the validation never
# degrades into a skipped check.  The aux is written by hand because the
# assembler must not run LaTeX.  Every byproduct bibtex leaves behind, that aux
# and its own .blg log, is removed afterwards together with the compiled .bbl,
# so the archive ships bibliography source only.  Rendering leaves no
# article.bbl behind either, so nothing depends on one.
compile_bibliography() {
    bundle=$1
    style=$2
    tex_tool_on_path bibtex ||
        fail "no bibtex on PATH and no TinyTeX root provides it for $id; run mise run setup:tinytex"
    aux=$bundle/article.aux
    : > "$aux"
    for key in $(cite_keys_from_rendered "$bundle/article.tex" | sort -u); do
        printf '\\citation{%s}\n' "$key" >> "$aux"
    done
    printf '\\bibdata{references.bib}\n' >> "$aux"
    printf '\\bibstyle{%s}\n' "$style" >> "$aux"
    if ! (cd "$bundle" && bibtex article) > "$tmp/bibtex.log" 2>&1; then
        tail -n 20 "$tmp/bibtex.log" >&2 || true
        fail "bibtex rejected references.bib for $id"
    fi
    rm -f "$aux" "$bundle/article.blg"
    [ -s "$bundle/article.bbl" ] || fail "bibtex produced no article.bbl for $id"
    # The compiled bibliography must not become a member: article.tex and
    # article.pdf already share a stem and Editorial Manager refuses a third.
    rm -f "$bundle/article.bbl"
}

# highlights_from_rendered <file> — print each highlight bullet in <file>, one
# per line, dropping the \item markers and joining the hard-wrapped lines.  The
# rendered block puts \item inline inside text that wraps, for example
# "\begin{highlights}\item First bullet that wraps" followed by
# "across lines\item Second bullet\end{highlights}".
highlights_from_rendered() {
    [ -f "${1:-}" ] || return 0
    awk '
        /\\begin\{highlights\}/ { inside = 1; next }
        /\\end\{highlights\}/ { inside = 0; next }
        inside { block = block " " $0 }
        END {
            gsub(/[ \t\r\n]+/, " ", block)
            gsub(/ *\\item */, "\n", block)
            print block
        }
    ' "$1" |
        sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' |
        awk 'NF'
}

# has_source <component> — succeed when the component's authored source exists.
# Membership follows the source, never a leftover rendered PDF.
has_source() {
    case $1 in
    titlepage)
        [ -f "$manuscript/title-page.qmd" ] && return 0
        ;;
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

cp "$manuscript/article.tex" "$bundle/article.tex"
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

: > "$bundle/references.bib"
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
    cat "$candidate" >> "$bundle/references.bib"
    entries=$((entries + 1))
done
[ "$entries" -gt 0 ] || fail "article.tex declares no \\bibliography"
[ -s "$bundle/references.bib" ] || fail "references.bib is empty for $id"

# The declared pool is shared with other papers, so the archive carries only
# the records this article cites.  The pool files themselves are never touched.
cite_keys_from_rendered "$bundle/article.tex" | sort -u > "$tmp/cited-keys"
prune_bibliography "$bundle/references.bib" "$tmp/cited-keys" > "$tmp/references.bib"
mv "$tmp/references.bib" "$bundle/references.bib"
[ -s "$bundle/references.bib" ] || fail "no cited bibliography entry for $id"

sed \
    -e 's|\\bibliographystyle{[^}]*}|\\bibliographystyle{'"$style"'}|' \
    -e 's|\\bibliography{[^}]*}|\\bibliography{references.bib}|' \
    "$bundle/article.tex" > "$bundle/article.tex.tmp"
mv "$bundle/article.tex.tmp" "$bundle/article.tex"
if ! grep -Fq '\bibliography{references.bib}' "$bundle/article.tex"; then
    fail "failed to rewrite the bibliography path in article.tex"
fi

compile_bibliography "$bundle" "$style"

# The gate always wants three to five bullets, so a manuscript without a
# highlights block fails here, where the error can name its source.
highlights_from_rendered "$bundle/article.tex" > "$bundle/highlights.txt"
[ -s "$bundle/highlights.txt" ] || fail "article.tex declares no highlights"

if has_source titlepage; then
    [ -f "$manuscript/title-page.pdf" ] ||
        fail "title-page.qmd exists but title-page.pdf is missing"
    cp "$manuscript/title-page.pdf" "$bundle/title-page.pdf"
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
    manifest_row references.bib 'Bibliography'
    manifest_row article.pdf 'Manuscript'
    manifest_row highlights.txt 'Highlights'
    [ -f "$bundle/title-page.pdf" ] &&
        manifest_row title-page.pdf 'Title Page'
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
