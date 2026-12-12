#!/bin/sh
# Make sure a TeX engine is available before Quarto renders a PDF.
#
# Usage: sh src/shell/ensure-tex.sh
#   TEX_ENGINE     optional engine binary to look for (default: lualatex)
#   TINYTEX_ROOT   TinyTeX distribution root (see tex-path.sh)
#
# Behaviour:
#   1. if the engine is on PATH, nothing to do;
#   2. else if a TinyTeX root already holds it — Quarto's own ~/.TinyTeX, which
#      CI restores from its cache, or TINYTEX_ROOT — nothing to do; the scripts
#      that call an engine add that directory to PATH themselves through
#      tex-path.sh, so an installed TinyTeX counts even though Quarto keeps it
#      off PATH on purpose;
#   3. else install TinyTeX through Quarto and verify the engine is findable
#      afterwards, so a silent install failure never reaches a lualatex call.
#
# The check reads the engine binary rather than `quarto list tools`, so it can
# only report what an actual compile would find.  The TinyTeX version is
# intentionally not pinned: `quarto install` has no version flag.
#
# Exit status: 0 when a TeX engine is available, otherwise 1.

. "$(dirname "$0")/tex-path.sh"

engine=$(tex_engine_name)

if command -v "$engine" >/dev/null 2>&1; then
    printf 'tex: %s found on PATH\n' "$engine"
    exit 0
fi

if dir=$(tex_bin_dir) && [ "$dir" != '' ]; then
    printf 'tex: TinyTeX found at %s\n' "$dir"
    exit 0
fi

if ! command -v quarto >/dev/null 2>&1; then
    printf 'tex: no %s and no quarto to install TinyTeX with\n' "$engine" >&2
    exit 1
fi

printf 'tex: no %s and no TinyTeX found, installing TinyTeX via quarto\n' "$engine"
if ! quarto install tinytex --no-prompt; then
    printf 'tex: quarto could not install TinyTeX\n' >&2
    exit 1
fi

if dir=$(tex_bin_dir) && [ "$dir" != '' ]; then
    printf 'tex: TinyTeX installed at %s\n' "$dir"
    exit 0
fi

printf 'tex: TinyTeX install left no %s under the probed roots\n' "$engine" >&2
exit 1
