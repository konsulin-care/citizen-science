#!/bin/sh
# Render a manuscript component by component.
#
# Usage: sh src/shell/render.sh [--dry-run] [<component>] <manuscript directory>
#   <component>      all (default), article, titlepage, supplementary, graphic or
#                    cover
#   <manuscript>     manuscript directory, for example manuscripts/<id>
#   --dry-run        resolve presence and print the plan without running a tool
#
# Components are rendered in dependency order: graphic, titlepage, article,
# supplementary, cover.  The graphical abstract is a build input of the article
# (the Elsevier journal config embeds graphical-abstract.pdf), so it renders
# first and the article always sees a fresh copy.  The title page is a separate
# artifact rendered from the shared author metadata; it carries no build input
# of its own and never feeds the article.  article.qmd is mandatory;
# its absence is an error.  An absent optional component is reported with one
# `[render] info:` line and skipped.  An article render without the compiled
# graphical abstract is refused before any tool runs, so a missing include
# never costs a TeX package update.
#
# Rendering is sequential on purpose: concurrent `quarto render` runs share the
# project cache and race.
#
# The components that compile TeX directly (graphic, and a cover letter that is
# already .tex) call lualatex themselves, and Quarto deliberately leaves its
# TinyTeX off PATH, so the engine is resolved through tex-path.sh before the
# first compile; a manuscript with no reachable engine fails with one line that
# names the setup task instead of a bare `lualatex: not found`.
#
# Exit status: 0 when every selected component rendered (or was skipped),
# otherwise 1.

set -eu

. "$(dirname "$0")/tex-path.sh"

# fail <message> — print one error line on stderr and exit 1.
fail() {
    printf '[render] error: %s\n' "$1" >&2
    exit 1
}

usage='usage: sh src/shell/render.sh [--dry-run] [all|article|titlepage|supplementary|graphic|cover] <manuscript directory>'
components='graphic titlepage article supplementary cover'

graphical_abstract_error='article needs graphical-abstract.pdf; run the graphical-abstract component first'

dry_run=no
component=
manuscript=

for arg in "$@"; do
    case $arg in
    --dry-run)
        dry_run=yes
        ;;
    -h | --help)
        printf '%s\n' "$usage"
        exit 0
        ;;
    -*)
        fail "unknown option: $arg"
        ;;
    *)
        case $arg in
        all | article | titlepage | supplementary | graphic | cover)
            if [ -z "$component" ]; then
                component=$arg
                continue
            fi
            ;;
        esac
        if [ -z "$manuscript" ]; then
            manuscript=$arg
        else
            fail "unexpected argument: $arg"
        fi
        ;;
    esac
done

if [ -z "$manuscript" ]; then
    printf '%s\n' "$usage" >&2
    exit 1
fi

component=${component:-all}
manuscript=${manuscript%/}

if [ ! -d "$manuscript" ]; then
    fail "$manuscript is not a directory"
fi

logs=$manuscript/build/logs

# source_for <component> — print the path of the component's source file, or
# nothing when the component is absent.  The first existing candidate wins.
source_for() {
    case $1 in
    article)
        if [ -f "$manuscript/article.qmd" ]; then
            printf '%s\n' "$manuscript/article.qmd"
        fi
        ;;
    titlepage)
        if [ -f "$manuscript/title-page.qmd" ]; then
            printf '%s\n' "$manuscript/title-page.qmd"
        fi
        ;;
    supplementary)
        for candidate in supplementary.qmd supplementary.tex; do
            if [ -f "$manuscript/$candidate" ]; then
                printf '%s\n' "$manuscript/$candidate"
                return 0
            fi
        done
        ;;
    graphic)
        for candidate in graphical-abstract.tex graphical-abstract.qmd; do
            if [ -f "$manuscript/$candidate" ]; then
                printf '%s\n' "$manuscript/$candidate"
                return 0
            fi
        done
        ;;
    cover)
        for candidate in cover-letter.qmd cover-letter.md cover-letter.tex; do
            if [ -f "$manuscript/$candidate" ]; then
                printf '%s\n' "$manuscript/$candidate"
                return 0
            fi
        done
        ;;
    esac
    return 0
}

# has_graphic_source — succeed when the manuscript carries a graphical
# abstract source, the same presence rule build-submission.sh uses.
has_graphic_source() {
    [ -n "$(source_for graphic)" ]
}

# compile_tex <file> <build-dir> <pdf-stem> — compile <file> with lualatex into
# <build-dir> and copy the resulting PDF to <pdf-stem>.pdf beside the
# manuscript.  Runs from the manuscript directory.  The status is the
# compiler's, so a failed compile is never masked by the copy.
compile_tex() {
    if ! tex_on_path; then
        printf '[render] error: no %s on PATH and no TinyTeX root provides it; run mise run setup:tinytex\n' \
            "$(tex_engine_name)" >&2
        return 1
    fi
    mkdir -p "$2"
    if ! lualatex \
        -interaction=nonstopmode \
        -halt-on-error \
        -file-line-error \
        -output-directory="$2" \
        "$1"; then
        return 1
    fi
    cp "$2/$3.pdf" "$3.pdf"
}

# render_one <component> <source> — run the component's tool, writing nothing
# to stdout except the tool's own output.  Runs from the manuscript directory.
render_one() {
    name=$1
    file=${2##*/}
    stem=${file%.*}
    case $name in
    graphic)
        compile_tex "$file" build/graphical-abstract "$stem"
        ;;
    cover)
        case $file in
        *.tex) compile_tex "$file" build/cover-letter "$stem" ;;
        *) quarto render "$file" ;;
        esac
        ;;
    *)
        quarto render "$file"
        ;;
    esac
}

# run_component <component> <source> — render one component into its log and
# print its status line; a failure prints the log tail and exits 1.
run_component() {
    name=$1
    log=$logs/$name.log
    if (cd "$manuscript" && render_one "$name" "$2") > "$log" 2>&1; then
        printf '[render] %s\n' "$name"
    else
        printf '[render] error: %s failed\n' "$name" >&2
        tail -n 20 "$log" >&2 || true
        exit 1
    fi
}

if [ "$dry_run" = no ]; then
    mkdir -p "$logs"
fi

for name in $components; do
    if [ "$component" != all ] && [ "$component" != "$name" ]; then
        continue
    fi

    source=$(source_for "$name")
    if [ -z "$source" ]; then
        if [ "$name" = article ]; then
            fail 'article.qmd not found'
        fi
        printf '[render] info: %s is not found\n' "$name"
        continue
    fi

    if [ "$dry_run" = yes ]; then
        printf '[render] %s\n' "$name"
    else
        # The article embeds graphical-abstract.pdf, so refuse it early when
        # the graphic component did not leave one behind.
        if [ "$name" = article ] &&
            has_graphic_source &&
            [ ! -f "$manuscript/graphical-abstract.pdf" ]; then
            fail "$graphical_abstract_error"
        fi
        run_component "$name" "$source"
    fi
done

exit 0
