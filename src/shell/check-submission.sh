#!/bin/sh
# Check a rendered submission archive against the journal's rules.
#
# Usage: sh src/shell/check-submission.sh <archive>
#
# The archive is extracted into a temporary directory and checked on its own:
# no manuscript directory is needed.  Rules cover the abstract length, the
# keyword and highlight counts, the author-year bibliography closed over the
# text, the competing-interest declaration, a MANIFEST.md that matches the
# archive exactly, every member at the root without a parent-directory
# segment, and compilation with pdflatex and lualatex.
#
# Every violation prints one line naming its rule on stderr; exit status is 1
# when any rule fails.
#
# The engines are resolved through tex-path.sh before the compile checks, so a
# machine whose only TeX is the TinyTeX that Quarto installed off PATH still
# gates the archive; an engine no root provides stays a rule violation.

set -eu

. "$(dirname "$0")/tex-path.sh"

archive=${1:?usage: sh src/shell/check-submission.sh <archive>}

abstract_limit=250
keyword_limit=6
highlight_min=3
highlight_max=5
highlight_chars=85

fail=0
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM

# report <message> — print one rule violation on stderr and mark the run failed.
report() {
    printf 'error: %s\n' "$1" >&2
    fail=1
}

if [ ! -f "$archive" ]; then
    report "archive: $archive is not a file"
    exit 1
fi

bundle=$tmp/archive
mkdir -p "$bundle"

members=$tmp/members
if ! tar -tzf "$archive" > "$members"; then
    report "archive: $archive could not be listed"
    exit 1
fi

# Normalise the member list: drop the leading ./ tar writes and the archive
# root, then reject parent-directory segments and anything below the root.
sed -e 's|^\./||' -e 's|/$||' "$members" |
    grep -v -x -e '' -e '.' | sort -u > "$tmp/members.norm"

structure_ok=1
unsafe=0
while IFS= read -r member; do
    case "/$member/" in */../*)
        report "member: $member contains a parent-directory segment"
        unsafe=1
        ;;
    esac
    case $member in */*)
        report "member: $member is not at the archive root"
        structure_ok=0
        ;;
    esac
done < "$tmp/members.norm"

[ "$unsafe" -eq 0 ] || exit 1

if ! tar -xzf "$archive" -C "$bundle"; then
    report "archive: $archive could not be extracted"
    exit 1
fi

manifest=$bundle/MANIFEST.md
if [ ! -f "$manifest" ]; then
    report "manifest: no MANIFEST.md in the archive"
    structure_ok=0
else
    awk -F'|' '/^[[:space:]]*\|/ { n=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", n); \
        if (n != "" && n != "File" && n !~ /^-+$/) print n }' "$manifest" |
        sort -u > "$tmp/manifest.norm"
    while IFS= read -r member; do
        grep -Fxq "$member" "$tmp/manifest.norm" || {
            report "manifest: member $member is absent from MANIFEST.md"
            structure_ok=0
        }
    done < "$tmp/members.norm"
    while IFS= read -r member; do
        grep -Fxq "$member" "$tmp/members.norm" || {
            report "manifest: $member is listed in MANIFEST.md but absent from the archive"
            structure_ok=0
        }
    done < "$tmp/manifest.norm"
fi

# compile_archive <engine> — compile the extracted article with one engine.
compile_archive() {
    engine=$1
    log=$tmp/$engine.log
    command -v "$engine" >/dev/null 2>&1 || {
        report "compile: $engine is not available"
        return 0
    }
    if ! (cd "$bundle" && "$engine" -interaction=nonstopmode -halt-on-error \
        article.tex > "$log" 2>&1); then
        tail -n 5 "$log" >&2 || true
        report "compile: the archive fails to compile with $engine"
    fi
}

article=$bundle/article.tex
if [ ! -f "$article" ]; then
    report "article: no article.tex in the archive"
fi

# abstract_from_rendered <file> — print the text inside the abstract environment.
abstract_from_rendered() {
    [ -f "${1:-}" ] || return 0
    awk '
        /\\begin\{abstract\}/ { inside = 1; next }
        /\\end\{abstract\}/ { inside = 0; next }
        inside { print }
    ' "$1"
}

# count_words <text> — print the whitespace-separated word count of the text.
count_words() { printf '%s\n' "${1:-}" | wc -w | tr -d ' '; }

# keywords_from_rendered <file> — print the body of the keyword environment.
keywords_from_rendered() {
    [ -f "${1:-}" ] || return 0
    awk '
        /\\begin\{keyword\}/ { inside = 1; next }
        /\\end\{keyword\}/ { inside = 0; next }
        inside { print }
    ' "$1"
}

# count_rendered_keywords <text> — count entries separated by \sep.
count_rendered_keywords() {
    [ -z "${1:-}" ] && { printf '0\n'; return 0; }
    printf '%s\n' "$1" | awk '{ n += gsub(/\\sep/, "&") } END { print n + 1 }'
}

# highlight_items_from_file <file> — print each non-empty highlight bullet.
highlight_items_from_file() {
    [ -f "${1:-}" ] || return 0
    sed -e 's/\r$//' -e 's/^[[:space:]]*[-*][[:space:]][[:space:]]*//' "$1" |
        awk 'NF { sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); print }'
}

# bibliography_style <file> — print the last \bibliographystyle argument.
bibliography_style() {
    [ -f "${1:-}" ] || return 0
    sed -n 's/.*\\bibliographystyle[[:space:]]*{\([^}]*\)}.*/\1/p' "$1" | tail -n 1
}

# bibliography_entries <file> — print each \bibliography entry, one per line.
bibliography_entries() {
    [ -f "${1:-}" ] || return 0
    sed -n 's/.*\\bibliography[[:space:]]*{\([^}]*\)}.*/\1/p' "$1" |
        tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# cite_keys_from_rendered <file> — print every \cite-family key.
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

# bib_keys <file> — print the entry key of each BibTeX record.
bib_keys() {
    [ -f "${1:-}" ] || return 0
    awk '
        /^[ \t]*@/ {
            line = $0
            if (line ~ /^[ \t]*@[ \t]*(comment|string|preamble)[ \t]*[\{\(]/) next
            if (line !~ /^[ \t]*@[ \t]*[A-Za-z]+[ \t]*[\{\(][ \t]*[^,]+[ \t]*,/) next
            sub(/^[ \t]*@[ \t]*[A-Za-z]+[ \t]*[\{\(][ \t]*/, "", line)
            sub(/[ \t]*,.*$/, "", line)
            print line
        }
    ' "$1"
}

# find_bibliography <rendered> <dir> — print the bibliography file to inspect.
find_bibliography() {
    for name in $(bibliography_entries "$1") references.bib; do
        case "$name" in
            *.bib) file=$name ;;
            *) file=$name.bib ;;
        esac
        [ -f "$2/$file" ] && { printf '%s\n' "$2/$file"; return 0; }
    done
}

# check_citation_closure <rendered> <bibliography> — enforce closure both ways.
check_citation_closure() {
    cite_keys_from_rendered "$1" | sort -u > "$tmp/cited"
    bib_keys "$2" | sort -u > "$tmp/listed"
    for key in $(cat "$tmp/cited"); do
        grep -Fxq "$key" "$tmp/listed" ||
            report "citation: cite key $key is cited in the text but absent from the bibliography"
    done
    for key in $(cat "$tmp/listed"); do
        grep -Fxq "$key" "$tmp/cited" ||
            report "citation: cite key $key is listed in the bibliography but never cited"
    done
}

# check_highlights <items> — enforce the bullet count and bullet length rules.
check_highlights() {
    items=${1:-}
    count=$(printf '%s\n' "$items" | awk 'NF { n++ } END { print n + 0 }')
    if [ "$count" -lt "$highlight_min" ] || [ "$count" -gt "$highlight_max" ]; then
        report "highlight: $count bullets is outside the $highlight_min to $highlight_max range"
    fi
    over=$(printf '%s\n' "$items" | awk -v limit="$highlight_chars" '
        NF {
            n++
            if (length($0) > limit) {
                printf "highlight: bullet %d is %d characters, above the %d character limit\n", n, length($0), limit
                bad = 1
            }
        }
        END { exit bad ? 1 : 0 }
    ') || {
        [ -z "$over" ] || printf 'error: %s\n' "$over" >&2
        fail=1
    }
}

abstract=$(abstract_from_rendered "$article")
if [ -z "$abstract" ]; then
    report "abstract: no abstract text found"
else
    words=$(count_words "$abstract")
    if [ "$words" -gt "$abstract_limit" ]; then
        report "abstract: $words words exceeds the $abstract_limit word limit"
    fi
fi
keyword_text=$(keywords_from_rendered "$article")
keywords=$(count_rendered_keywords "$keyword_text")
if [ "$keywords" -eq 0 ]; then
    report "keyword: no keywords declared"
elif [ "$keywords" -gt "$keyword_limit" ]; then
    report "keyword: $keywords keywords exceeds the $keyword_limit keyword limit"
fi
highlights_file=$bundle/highlights.txt
if [ ! -f "$highlights_file" ]; then
    report "highlight: no highlights.txt in the archive"
else
    check_highlights "$(highlight_items_from_file "$highlights_file")"
fi
if [ ! -f "$article" ]; then
    report "citation: no rendered LaTeX found to inspect"
else
    style=$(bibliography_style "$article")
    if [ -z "$style" ]; then
        report "citation: no bibliography style declared, expected author-year"
    else
        style_lower=$(printf '%s\n' "$style" | tr 'A-Z' 'a-z')
        case "$style_lower" in
            *num* | unsrt* | plain* | ieeetr* | vancouver* | nature* | acm* | ieeetran*)
                report "citation: bibliography style $style is numbered, expected author-year"
                ;;
        esac
    fi
    bibliography=$(find_bibliography "$article" "$bundle")
    if [ -z "$bibliography" ]; then
        report "citation: no bibliography file found"
    else
        check_citation_closure "$article" "$bibliography"
    fi
    if ! grep -Eiq 'competing[ -]?interests?' "$article"; then
        report "declaration: no competing interest statement"
    fi
fi
if [ "$structure_ok" -eq 1 ] && [ -f "$article" ]; then
    tex_on_path || true
    compile_archive pdflatex
    compile_archive lualatex
fi
[ "$fail" -eq 0 ] || exit 1
exit 0
