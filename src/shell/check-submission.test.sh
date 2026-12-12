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
shell=$(command -v sh)

mkdir -p "$fixture/sources" "$fixture/archives" "$fixture/bin"

# Stub the TeX engines so structural and compliance fixtures compile
# deterministically without a real TeX installation.  The stubs only fail when
# a fixture asks them to, which isolates the compile half of the gate.
for engine in pdflatex lualatex; do
    cat > "$fixture/bin/$engine" <<'STUB'
#!/bin/sh
engine=${0##*/}
case $engine in
    pdflatex) fail=${STUB_PDFLATEX_FAIL:-0} ;;
    lualatex) fail=${STUB_LUALATEX_FAIL:-0} ;;
    *) fail=0 ;;
esac
if [ "$fail" -eq 1 ]; then
    printf '%s: simulated compile failure\n' "$engine" >&2
    exit 1
fi
exit 0
STUB
    chmod +x "$fixture/bin/$engine"
done
PATH=$fixture/bin:$PATH
export PATH

# A PATH with the shell tools the gate shells out to but no TeX engine, so a
# machine that installed TinyTeX through Quarto (off PATH) is reproduced: only
# a TinyTeX root can supply pdflatex and lualatex.
sysbin=$fixture/sysbin
mkdir -p "$sysbin"
for tool in mktemp rm mkdir tar gzip sed grep sort awk tail wc tr cat dirname; do
    tool_path=$(command -v "$tool") || continue
    ln -s "$tool_path" "$sysbin/$tool"
done

empty_root=$fixture/empty-tinytex
mkdir -p "$empty_root"
tinytex_root=$fixture/tinytex
tinytex_bin=$tinytex_root/bin/x86_64-linux
mkdir -p "$tinytex_bin"
for engine in pdflatex lualatex; do
    cp "$fixture/bin/$engine" "$tinytex_bin/$engine"
    chmod +x "$tinytex_bin/$engine"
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

    {
        printf '| File | Editorial Manager item type |\n'
        printf '| --- | --- |\n'
        printf '| article.tex | Manuscript (LaTeX source) |\n'
        printf '| article.bib | Bibliography |\n'
        printf '| highlights.txt | Highlights |\n'
        printf '| MANIFEST.md | Manifest (not submitted) |\n'
    } > "$dir/MANIFEST.md"

    retar "$name"
}

# retar <name> — rebuild one fixture archive after editing its source
# directory, so the archive and its MANIFEST.md stay in step.
retar() {
    (cd "$fixture/sources/$1" && tar -czf "$fixture/archives/$1.tar.gz" .)
}

# run <archive> — run the gate over an archive and capture stdout, stderr and
# status.
run() {
    sh "$script" "$1" > "$fixture/out" 2> "$fixture/err"
    status=$?
}

# run_without_engines <tinytex-root> <archive> — run the gate where the given
# TinyTeX root is the only place an engine can come from.
run_without_engines() {
    PATH="$sysbin" TINYTEX_ROOT="$1" "$shell" "$script" "$2" \
        > "$fixture/out" 2> "$fixture/err"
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

# Structural half of the gate: every member must be listed in MANIFEST.md and
# every listed member must exist, all at the archive root with no
# parent-directory segment.
make_archive manifest-missing-member 200 4 4
printf 'stray\n' > "$fixture/sources/manifest-missing-member/stray.txt"
retar manifest-missing-member
check_rule "archive member absent from MANIFEST.md" \
    "$fixture/archives/manifest-missing-member.tar.gz" stray.txt

make_archive manifest-ghost 200 4 4
printf '| ghost.tex | Ghost |\n' >> "$fixture/sources/manifest-ghost/MANIFEST.md"
retar manifest-ghost
check_rule "MANIFEST.md entry absent from the archive" \
    "$fixture/archives/manifest-ghost.tar.gz" ghost.tex

make_archive nested-member 200 4 4
mkdir -p "$fixture/sources/nested-member/sub"
printf 'nested\n' > "$fixture/sources/nested-member/sub/extra.txt"
printf '| sub/extra.txt | Extra |\n' >> "$fixture/sources/nested-member/MANIFEST.md"
retar nested-member
check_rule "archive member outside the root" \
    "$fixture/archives/nested-member.tar.gz" 'sub/extra.txt'

make_archive parent-member 200 4 4
(cd "$fixture/sources/parent-member" && \
    tar --transform='s|^\./|../|' -czf \
    "$fixture/archives/parent-member.tar.gz" .)
check_rule "archive member with a parent-directory segment" \
    "$fixture/archives/parent-member.tar.gz" article.tex

# The archive must compile with both engines; each failure names the engine.
export STUB_PDFLATEX_FAIL=1
make_archive compile-pdflatex 200 4 4
check_rule "archive failing pdflatex" \
    "$fixture/archives/compile-pdflatex.tar.gz" pdflatex
unset STUB_PDFLATEX_FAIL

export STUB_LUALATEX_FAIL=1
make_archive compile-lualatex 200 4 4
check_rule "archive failing lualatex" \
    "$fixture/archives/compile-lualatex.tar.gz" lualatex
unset STUB_LUALATEX_FAIL

# The engines a submission is compiled with often live under a Quarto-managed
# TinyTeX that is not on PATH, so the gate resolves them itself.
run_without_engines "$tinytex_root" "$fixture/archives/valid.tar.gz"
check "an archive compiles when only a TinyTeX root provides the engines" \
    0 "$status"
check "a resolved engine run prints no stderr" "" "$(cat "$fixture/err")"

run_without_engines "$empty_root" "$fixture/archives/valid.tar.gz"
check "an archive with no reachable engine exits 1" 1 "$status"
for engine in pdflatex lualatex; do
    if grep -q "compile: $engine is not available" "$fixture/err"; then
        printf 'ok - an unreachable %s is named as a rule violation\n' "$engine"
    else
        printf 'not ok - an unreachable %s is named as a rule violation\n' "$engine"
        printf '  stderr: %s\n' "$(cat "$fixture/err")"
        fail=1
    fi
done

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
