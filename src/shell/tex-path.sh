#!/bin/sh
# Put a TinyTeX-managed TeX tool on PATH.
#
# Quarto installs TinyTeX without touching PATH on purpose, so a TeX
# installation never shadows another one, and a mise task dependency cannot
# export environment variables to the tasks that follow it.  Scripts that call
# a TeX tool directly — render.sh compiles the graphical abstract with
# lualatex, check-submission.sh compiles the archive with pdflatex and
# lualatex, build-submission.sh validates the bibliography with bibtex — must
# therefore resolve the tool themselves.
#
# Usage: . "$(dirname "$0")/tex-path.sh"
#
# Environment:
#   TEX_ENGINE     engine binary tex_on_path resolves (default: lualatex)
#   TINYTEX_ROOT   TinyTeX distribution root, the directory holding bin/.
#                  When set it is the only root probed, which keeps the test
#                  suites independent of a real installation.
#
# Probed roots when TINYTEX_ROOT is unset: ~/.TinyTeX (Quarto's managed install
# and the CI cache), ~/Library/TinyTeX (the macOS installer default) and
# ${XDG_DATA_HOME:-$HOME/.local/share}/quarto/tinytex (Quarto's data dir).
# The architecture directory under bin/ is globbed rather than hardcoded, so
# x86_64-linux, arm64-darwin and future layouts all resolve.

# tex_engine_name — print the engine binary name to resolve.
tex_engine_name() {
    printf '%s\n' "${TEX_ENGINE:-lualatex}"
}

# tex_bin_dir_for <tool> — print the directory holding <tool>, or nothing when
# no probed root carries it.  Never fails: an empty result is the answer.
tex_bin_dir_for() {
    tool=$1
    if [ "${TINYTEX_ROOT:-}" != '' ]; then
        roots=$TINYTEX_ROOT
    else
        roots="$HOME/.TinyTeX
$HOME/Library/TinyTeX
${XDG_DATA_HOME:-$HOME/.local/share}/quarto/tinytex"
    fi
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        for dir in "$root"/bin/*/; do
            [ -x "${dir%/}/$tool" ] || continue
            printf '%s\n' "${dir%/}"
            return 0
        done
    done <<ROOTS
$roots
ROOTS
    return 0
}

# tex_bin_dir — print the directory holding the resolved engine, or nothing
# when no probed root carries it; the engine-specific spelling build callers
# keep using for kpsewhich and tlmgr.
tex_bin_dir() {
    tex_bin_dir_for "$(tex_engine_name)"
}

# tex_tool_on_path <tool> — make <tool> resolvable as a bare command.  Succeeds
# without touching anything when <tool> is already on PATH, otherwise prepends
# the bin directory that carries it to the exported PATH.  Returns 1 when
# neither PATH nor a probed root provides <tool>, leaving PATH unchanged and
# printing nothing; the caller owns the error message.
tex_tool_on_path() {
    tool=$1
    if command -v "$tool" >/dev/null 2>&1; then
        return 0
    fi
    dir=$(tex_bin_dir_for "$tool")
    if [ "$dir" = '' ]; then
        return 1
    fi
    PATH=$dir:$PATH
    export PATH
    return 0
}

# tex_on_path — make the engine resolvable as a bare command, the engine
# spelling of tex_tool_on_path.  Returns 1 when no engine is reachable.
tex_on_path() {
    tex_tool_on_path "$(tex_engine_name)"
}
