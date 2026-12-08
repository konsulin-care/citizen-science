#!/bin/sh
# Fixture-based test suite for check-submission.sh.
#
# Every fixture is a self-contained submission archive: article.tex carries the
# abstract, the keyword list, the bibliography and the declaration, while
# highlights.txt carries the bullets.  No manuscript directory is involved, so
# the suite proves the gate reads the archive alone.  A failing fixture must
# exit 1 and name the rule it broke in its stderr message.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/check-submission.sh
fail=0

mkdir -p "$fixture/sources" "$fixture/archives"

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

# words <n> — print n space-separated words without a trailing newline.
words() {
    i=0
    while [ "$i" -lt "$1" ]; do
        printf 'word '
        i=$((i + 1))
    done
}

# make_archive <name> <abstract-words> <keywords> <bullets> [long-bullet-chars]
# Build a submission archive that is compliant by default.  The article source
# declares the abstract and keywords; highlights.txt declares the bullets.  Set
# RENDERED_STYLE, CITE_KEYS, BIB_KEYS or COMPETING before the call to break
# exactly one further rule.
make_archive() {
    name=$1
    dir=$fixture/sources/$name
    style=${RENDERED_STYLE:-elsarticle-harv}
    cites=${CITE_KEYS:-alpha2020}
    bibkeys=${BIB_KEYS:-alpha2020}
    competing=${COMPETING:-1}
    mkdir -p "$dir"

    {
        printf '\\documentclass{elsarticle}\n'
        printf '\\begin{frontmatter}\n'
        printf '\\begin{abstract}\n'
        words "$2"
        printf '\n\\end{abstract}\n'
        printf '\\begin{keyword}\n'
        i=0
        while [ "$i" -lt "$3" ]; do
            if [ "$i" -eq 0 ]; then
                printf 'Keyword %s' "$i"
            else
                printf ' \\sep Keyword %s' "$i"
            fi
            i=$((i + 1))
        done
        printf '\n\\end{keyword}\n'
        printf '\\end{frontmatter}\n'
        printf '\\begin{document}\n'
        if [ "$competing" -eq 1 ]; then
            printf '\\section*{Declaration of competing interest}\n'
            printf 'The authors declare no competing interests.\n'
        fi
        printf 'Body text \\citep{%s}.\n' "$cites"
        printf '\\bibliographystyle{%s}\n' "$style"
        printf '\\bibliography{article.bib}\n'
        printf '\\end{document}\n'
    } > "$dir/article.tex"

    : > "$dir/article.bib"
    for key in $bibkeys; do
        {
            printf '@article{%s,\n' "$key"
            printf '  author = {Author, A.},\n'
            printf '  title  = {A fixture reference},\n'
            printf '  year   = {2020}\n'
            printf '}\n'
        } >> "$dir/article.bib"
    done

    {
        i=0
        while [ "$i" -lt "$4" ]; do
            printf -- '- Highlight bullet %s\n' "$i"
            i=$((i + 1))
        done
        if [ "${5:-0}" -gt 0 ]; then
            printf -- '- '
            i=0
            while [ "$i" -lt "$5" ]; do
                printf 'x'
                i=$((i + 1))
            done
            printf '\n'
        fi
    } > "$dir/highlights.txt"

    (cd "$dir" && tar -czf "$fixture/archives/$name.tar.gz" .)
}

# run <archive> — run the gate over an archive and capture stdout, stderr and
# status.
run() {
    sh "$script" "$1" > "$fixture/out" 2> "$fixture/err"
    status=$?
}

# check_rule <name> <archive> <needle> — assert exit 1 and a rule name on
# stderr.
check_rule() {
    run "$2"
    check "$1 exits 1" 1 "$status"
    if grep -q "$3" "$fixture/err"; then
        printf 'ok - %s names the %s rule\n' "$1" "$3"
    else
        printf 'not ok - %s names the %s rule\n' "$1" "$3"
        printf '  stderr: %s\n' "$(cat "$fixture/err")"
        fail=1
    fi
}

make_archive valid 200 4 4
run "$fixture/archives/valid.tar.gz"
check "valid archive exits 0" 0 "$status"
check "valid archive prints no stderr" "" "$(cat "$fixture/err")"

# The pipeline calls the gate through mise under the submission family, so the
# task must stay registered under its new name.
if grep -qxF '[tasks."submission:check"]' mise.toml; then
    printf 'ok - mise registers the submission:check task\n'
else
    printf 'not ok - mise registers the submission:check task\n'
    fail=1
fi

make_archive abstract-over 251 4 4
check_rule "abstract over 250 words" \
    "$fixture/archives/abstract-over.tar.gz" abstract

make_archive abstract-edge 250 4 4
run "$fixture/archives/abstract-edge.tar.gz"
check "abstract at exactly 250 words passes" 0 "$status"

make_archive keywords-over 200 7 4
check_rule "more than six keywords" \
    "$fixture/archives/keywords-over.tar.gz" keyword

make_archive highlights-few 200 4 2
check_rule "fewer than three highlights" \
    "$fixture/archives/highlights-few.tar.gz" highlight

make_archive highlights-many 200 4 6
check_rule "more than five highlights" \
    "$fixture/archives/highlights-many.tar.gz" highlight

make_archive highlights-long 200 4 2 86
check_rule "highlight bullet over 85 characters" \
    "$fixture/archives/highlights-long.tar.gz" highlight

# One failure line per broken rule, so an archive with several faults reports
# all of them at once instead of one at a time.
make_archive multiple 260 8 6
check_rule "multiple failures name the abstract rule" \
    "$fixture/archives/multiple.tar.gz" abstract
check_rule "multiple failures name the keyword rule" \
    "$fixture/archives/multiple.tar.gz" keyword
check_rule "multiple failures name the highlight rule" \
    "$fixture/archives/multiple.tar.gz" highlight

# Compliance half of the gate: author-year citation style, a bibliography
# closed over the text, and a competing-interest declaration.
RENDERED_STYLE=elsarticle-num make_archive style-numbered 200 4 4
check_rule "numbered bibliography style" \
    "$fixture/archives/style-numbered.tar.gz" 'author-year'

RENDERED_STYLE=elsarticle-num-names make_archive style-number-name 200 4 4
check_rule "numbered-name bibliography style" \
    "$fixture/archives/style-number-name.tar.gz" 'author-year'

CITE_KEYS="alpha2020 missing2024 missing2025" BIB_KEYS=alpha2020 \
    make_archive cite-missing 200 4 4
check_rule "first cited key absent from bibliography" \
    "$fixture/archives/cite-missing.tar.gz" missing2024
check_rule "second cited key absent from bibliography" \
    "$fixture/archives/cite-missing.tar.gz" missing2025

CITE_KEYS=alpha2020 BIB_KEYS="alpha2020 orphan2021 orphan2022" \
    make_archive cite-orphan 200 4 4
check_rule "first listed key never cited" \
    "$fixture/archives/cite-orphan.tar.gz" orphan2021
check_rule "second listed key never cited" \
    "$fixture/archives/cite-orphan.tar.gz" orphan2022

COMPETING=0 make_archive no-competing 200 4 4
check_rule "missing competing-interest statement" \
    "$fixture/archives/no-competing.tar.gz" 'competing interest'

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
