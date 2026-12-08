#!/bin/sh
# Check a manuscript against the journal's length limits.
#
# Usage: sh src/shell/check-submission.sh <manuscript-dir> [root]
#   $1   manuscript directory, for example manuscripts/case-series-review
#   $2   optional repo root override (used by tests); defaults to the repo
#        inferred from this script's location
#
# Rules:
#   1. the abstract is at most 250 words;
#   2. at most six keywords are declared;
#   3. between three and five highlight bullets are declared and none is
#      longer than 85 characters.
#
# Sources: the rendered LaTeX (article.spl when non-empty, otherwise
# article.tex) plus the manuscript YAML (_abstract.yml, _frontmatter.yml) and
# the project's _quarto.yml for the journal highlights.  Every violation prints
# one line naming its rule on stderr; exit status is 1 when any rule fails.

set -eu

manuscript=${1:?usage: sh src/shell/check-submission.sh <manuscript directory> [root]}
manuscript=${manuscript%/}

if [ "${2:-}" != "" ]; then
    root=$2
else
    root=$(dirname "$0")/../..
fi

abstract_limit=250
keyword_limit=6
highlight_min=3
highlight_max=5
highlight_chars=85

fail=0

# report <message> — print one rule violation on stderr and mark the run failed.
report() {
    printf 'error: %s\n' "$1" >&2
    fail=1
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

# abstract_from_rendered <file> — print the text inside the abstract
# environment of a rendered LaTeX file.
abstract_from_rendered() {
    [ -n "${1:-}" ] || return 0
    awk '
        /\\begin\{abstract\}/ { inside = 1; next }
        /\\end\{abstract\}/ { inside = 0; next }
        inside { print }
    ' "$1"
}

# abstract_from_yaml <file> — print the abstract block scalar from the
# manuscript YAML; returns nothing when the file or block is absent.
abstract_from_yaml() {
    [ -f "${1:-}" ] || return 0
    awk '
        /^abstract:[[:space:]]*[|>]?[[:space:]]*$/ { inside = 1; next }
        inside && /^[^[:space:]]/ { exit }
        inside { print }
    ' "$1"
}

# count_words <text> — print the whitespace-separated word count of the text.
count_words() {
    printf '%s\n' "${1:-}" | wc -w | tr -d ' '
}

# keywords_from_rendered <file> — print the body of the keyword environment.
keywords_from_rendered() {
    [ -n "${1:-}" ] || return 0
    awk '
        /\\begin\{keyword\}/ { inside = 1; next }
        /\\end\{keyword\}/ { inside = 0; next }
        inside { print }
    ' "$1"
}

# count_rendered_keywords <text> — count entries separated by \sep.
count_rendered_keywords() {
    if [ -z "${1:-}" ]; then
        printf '0\n'
        return 0
    fi
    printf '%s\n' "$1" | awk '
        { separators += gsub(/\\sep/, "&") }
        END { print separators + 1 }
    '
}

# yaml_list_count <file> <key> — count the "- item" entries of a YAML key.
yaml_list_count() {
    [ -f "${1:-}" ] || {
        printf '0\n'
        return 0
    }
    awk -v key="$2" '
        {
            line = $0
            if (!inside && line ~ ("^[[:space:]]*" key ":[[:space:]]*$")) {
                match(line, /[^ ]/)
                keyindent = RSTART - 1
                inside = 1
                next
            }
            if (inside) {
                if (line ~ /^[[:space:]]*-[[:space:]]/) {
                    count++
                    next
                }
                if (line ~ /^[[:space:]]*$/) next
                match(line, /[^ ]/)
                if (RSTART - 1 <= keyindent) inside = 0
            }
        }
        END { print count + 0 }
    ' "$1"
}

# yaml_list_items <file> <key> — print the text of each "- item" entry of a
# YAML key, one per line, with surrounding double quotes removed.
yaml_list_items() {
    [ -f "${1:-}" ] || return 0
    awk -v key="$2" '
        {
            line = $0
            if (!inside && line ~ ("^[[:space:]]*" key ":[[:space:]]*$")) {
                match(line, /[^ ]/)
                keyindent = RSTART - 1
                inside = 1
                next
            }
            if (inside) {
                if (line ~ /^[[:space:]]*-[[:space:]]/) {
                    sub(/^[[:space:]]*-[[:space:]]*/, "", line)
                    print line
                    next
                }
                if (line ~ /^[[:space:]]*$/) next
                match(line, /[^ ]/)
                if (RSTART - 1 <= keyindent) exit
            }
        }
    ' "$1" | sed 's/^"//; s/"$//'
}

# highlight_items_from_rendered <file> — print each \item of the highlights
# environment of a rendered LaTeX file.
highlight_items_from_rendered() {
    [ -n "${1:-}" ] || return 0
    awk '
        /\\begin\{highlights\}/ { inside = 1; next }
        /\\end\{highlights\}/ { inside = 0; next }
        inside && /\\item/ {
            sub(/^[[:space:]]*\\item[[:space:]]*/, "")
            print
        }
    ' "$1"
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

rendered=$(pick_rendered "$manuscript")

abstract=$(abstract_from_rendered "$rendered")
if [ -z "$abstract" ]; then
    abstract=$(abstract_from_yaml "$manuscript/_abstract.yml")
fi

if [ -z "$abstract" ]; then
    report "abstract: no abstract text found"
else
    words=$(count_words "$abstract")
    if [ "$words" -gt "$abstract_limit" ]; then
        report "abstract: $words words exceeds the $abstract_limit word limit"
    fi
fi

keyword_text=$(keywords_from_rendered "$rendered")
if [ -n "$keyword_text" ]; then
    keywords=$(count_rendered_keywords "$keyword_text")
else
    keywords=$(yaml_list_count "$manuscript/_frontmatter.yml" keywords)
fi

if [ "$keywords" -eq 0 ]; then
    report "keyword: no keywords declared"
elif [ "$keywords" -gt "$keyword_limit" ]; then
    report "keyword: $keywords keywords exceeds the $keyword_limit keyword limit"
fi

highlights=$(highlight_items_from_rendered "$rendered")
if [ -z "$highlights" ] && [ -f "$manuscript/_frontmatter.yml" ]; then
    highlights=$(yaml_list_items "$manuscript/_frontmatter.yml" highlights)
fi
if [ -z "$highlights" ] && [ -f "$root/_quarto.yml" ]; then
    highlights=$(yaml_list_items "$root/_quarto.yml" highlights)
fi

check_highlights "$highlights"

if [ "$fail" -ne 0 ]; then
    exit 1
fi

exit 0
