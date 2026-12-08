#!/bin/sh
# Fixture-based test suite for check-submission.sh.
#
# Every fixture carries a rendered article.spl plus the manuscript YAML, so
# the tests prove the gate reads both sources.  A failing fixture must exit 1
# and name the rule it broke in its stderr message.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/check-submission.sh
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

# words <n> — print n space-separated words without a trailing newline.
words() {
    i=0
    while [ "$i" -lt "$1" ]; do
        printf 'word '
        i=$((i + 1))
    done
}

# make_manuscript <dir> <abstract-words> <keywords> <bullets> [long-bullet-chars]
# Build a manuscript fixture whose rendered .spl declares the highlights and
# whose YAML declares the abstract and keywords.  The fixture is compliant by
# default: it uses the author-year style, closes its bibliography over the
# text and declares competing interests.  Set RENDERED_STYLE, CITE_KEYS,
# BIB_KEYS or COMPETING before the call to break exactly one rule.
make_manuscript() {
    dir=$1
    style=${RENDERED_STYLE:-elsarticle-harv}
    cites=${CITE_KEYS:-alpha2020}
    bibkeys=${BIB_KEYS:-alpha2020}
    competing=${COMPETING:-1}
    mkdir -p "$dir"

    {
        printf 'abstract: |\n  '
        words "$2"
        printf '\n'
    } > "$dir/_abstract.yml"

    {
        printf 'title: Fixture manuscript\nkeywords:\n'
        i=0
        while [ "$i" -lt "$3" ]; do
            printf '  - Keyword %s\n' "$i"
            i=$((i + 1))
        done
    } > "$dir/_frontmatter.yml"

    {
        printf '\\begin{highlights}\n'
        i=0
        while [ "$i" -lt "$4" ]; do
            printf '\\item Highlight bullet %s\n' "$i"
            i=$((i + 1))
        done
        if [ "${5:-0}" -gt 0 ]; then
            printf '\\item '
            i=0
            while [ "$i" -lt "$5" ]; do
                printf 'x'
                i=$((i + 1))
            done
            printf '\n'
        fi
        printf '\\end{highlights}\n'
        if [ "$competing" -eq 1 ]; then
            printf '\\section*{Declaration of competing interest}\n'
            printf 'The authors declare no competing interests.\n'
        fi
        printf 'Body text \\citep{%s}.\n' "$cites"
        printf '\\bibliographystyle{%s}\n' "$style"
        printf '\\bibliography{references}\n'
    } > "$dir/article.spl"

    : > "$dir/references.bib"
    for key in $bibkeys; do
        {
            printf '@article{%s,\n' "$key"
            printf '  author = {Author, A.},\n'
            printf '  title  = {A fixture reference},\n'
            printf '  year   = {2020}\n'
            printf '}\n'
        } >> "$dir/references.bib"
    done
}

# run <dir> — run the gate over a fixture and capture stdout, stderr and status.
run() {
    sh "$script" "$1" > "$fixture/out" 2> "$fixture/err"
    status=$?
}

# check_rule <name> <dir> <needle> — assert exit 1 and a rule name on stderr.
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

make_manuscript "$fixture/valid" 200 4 4
run "$fixture/valid"
check "valid manuscript exits 0" 0 "$status"
check "valid manuscript prints no stderr" "" "$(cat "$fixture/err")"

# The packager calls the gate through mise, so the task must stay registered.
if grep -q '^\[tasks\.check-submission\]' mise.toml; then
    printf 'ok - mise registers the check-submission task\n'
else
    printf 'not ok - mise registers the check-submission task\n'
    fail=1
fi

make_manuscript "$fixture/abstract-over" 251 4 4
check_rule "abstract over 250 words" "$fixture/abstract-over" abstract

make_manuscript "$fixture/abstract-edge" 250 4 4
run "$fixture/abstract-edge"
check "abstract at exactly 250 words passes" 0 "$status"

make_manuscript "$fixture/keywords-over" 200 7 4
check_rule "more than six keywords" "$fixture/keywords-over" keyword

make_manuscript "$fixture/highlights-few" 200 4 2
check_rule "fewer than three highlights" "$fixture/highlights-few" highlight

make_manuscript "$fixture/highlights-many" 200 4 6
check_rule "more than five highlights" "$fixture/highlights-many" highlight

make_manuscript "$fixture/highlights-long" 200 4 2 86
check_rule "highlight bullet over 85 characters" "$fixture/highlights-long" highlight

# One failure line per broken rule, so a manuscript with several faults
# reports all of them at once instead of one at a time.
make_manuscript "$fixture/multiple" 260 8 6
check_rule "multiple failures name the abstract rule" "$fixture/multiple" abstract
check_rule "multiple failures name the keyword rule" "$fixture/multiple" keyword
check_rule "multiple failures name the highlight rule" "$fixture/multiple" highlight

# Compliance half of the gate: author-year citation style, a bibliography
# closed over the text, and a competing-interest declaration.
RENDERED_STYLE=elsarticle-num make_manuscript "$fixture/style-numbered" 200 4 4
check_rule "numbered bibliography style" "$fixture/style-numbered" 'author-year'

RENDERED_STYLE=elsarticle-num-names make_manuscript "$fixture/style-number-name" 200 4 4
check_rule "numbered-name bibliography style" "$fixture/style-number-name" 'author-year'

CITE_KEYS="alpha2020 missing2024 missing2025" BIB_KEYS=alpha2020 \
    make_manuscript "$fixture/cite-missing" 200 4 4
check_rule "first cited key absent from bibliography" "$fixture/cite-missing" missing2024
check_rule "second cited key absent from bibliography" "$fixture/cite-missing" missing2025

CITE_KEYS=alpha2020 BIB_KEYS="alpha2020 orphan2021 orphan2022" \
    make_manuscript "$fixture/cite-orphan" 200 4 4
check_rule "first listed key never cited" "$fixture/cite-orphan" orphan2021
check_rule "second listed key never cited" "$fixture/cite-orphan" orphan2022

COMPETING=0 make_manuscript "$fixture/no-competing" 200 4 4
check_rule "missing competing-interest statement" "$fixture/no-competing" 'competing interest'

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
