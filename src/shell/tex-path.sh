#!/bin/sh
# Put a TinyTeX-managed TeX engine on PATH.
#
# Quarto installs TinyTeX without touching PATH on purpose, so a TeX
# installation never shadows another one, and a mise task dependency cannot
# export environment variables to the tasks that follow it.  Scripts that call
# an engine directly — render.sh compiles the graphical abstract with lualatex,
# check-submission.sh compiles the archive with pdflatex and lualatex — must
# therefore resolve the engine themselves.
#
# Usage: . "$(dirname "$0")/tex-path.sh"
#
# Environment:
#   TEX_ENGINE     engine binary to resolve (default: lualatex)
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

# tex_bin_dir — print the directory holding the resolved engine, or nothing
# when no probed root carries it.  Never fails: an empty result is the answer.
tex_bin_dir() {
    engine=$(tex_engine_name)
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
            [ -x "${dir%/}/$engine" ] || continue
            printf '%s\n' "${dir%/}"
            return 0
        done
    done <<ROOTS
$roots
ROOTS
    return 0
}

# tex_on_path — make the engine resolvable as a bare command.  Succeeds
# without touching anything when the engine is already on PATH, otherwise
# prepends tex_bin_dir to the exported PATH.  Returns 1 when neither PATH nor
# a probed root provides the engine, leaving PATH unchanged and printing
# nothing; the caller owns the error message.
tex_on_path() {
    engine=$(tex_engine_name)
    if command -v "$engine" >/dev/null 2>&1; then
        return 0
    fi
    dir=$(tex_bin_dir)
    if [ "$dir" = '' ]; then
        return 1
    fi
    PATH=$dir:$PATH
    export PATH
    return 0
}
