#!/bin/sh
# Make sure a TeX engine and the declared LaTeX packages are available before
# Quarto renders a PDF.
#
# Usage: sh src/shell/ensure-tex.sh
#   TEX_ENGINE         optional engine binary to look for (default: lualatex)
#   TINYTEX_ROOT       TinyTeX distribution root (see tex-path.sh)
#   TEX_PACKAGES_FILE  package list to provision (default: src/tex/tex-packages.txt)
#
# Behaviour:
#   1. if the engine is on PATH, nothing to install;
#   2. else if a TinyTeX root already holds it — Quarto's own ~/.TinyTeX, which
#      CI restores from its cache, or TINYTEX_ROOT — nothing to install; the
#      scripts that call an engine add that directory to PATH themselves
#      through tex-path.sh, so an installed TinyTeX counts even though Quarto
#      keeps it off PATH on purpose;
#   3. else install TinyTeX through Quarto and verify the engine is findable
#      afterwards, so a silent install failure never reaches a lualatex call;
#   4. then provision packages: probe the declared list with kpsewhich, install
#      whatever is missing with the tree's own tlmgr, and re-probe.  Provisioning
#      runs `tlmgr update --self` first because a freshly downloaded TinyTeX
#      bundle can ship a tlmgr older than the live tlnet repository, and such a
#      stale tlmgr terminates with "tlmgr itself needs to be updated" instead
#      of installing anything.
#
# Step 4 exists because Quarto installs TinyTeX as scheme-infraonly plus a
# curated package list: a cold install carries the engine but not every package
# our documents load, and a missing package used to surface as a TeX log tail
# from deep inside a render (standalone.cls requires luatex85 under LuaTeX and
# a bare TinyTeX leaves it out).  Provisioning here makes a cache miss
# self-healing and turns an unrepairable gap into one line naming the package.
#
# The check reads the engine binary rather than `quarto list tools`, so it can
# only report what an actual compile would find.  The TinyTeX version is
# intentionally not pinned: `quarto install` has no version flag.
#
# Exit status: 0 when a TeX engine and every declared package are available,
# otherwise 1.

. "$(dirname "$0")/tex-path.sh"

here=$(dirname "$0")
packages_file=${TEX_PACKAGES_FILE:-$here/../tex/tex-packages.txt}

if [ ! -f "$packages_file" ]; then
    printf 'tex: package list not found at %s\n' "$packages_file" >&2
    exit 1
fi

# missing_packages <kpsewhich> — print the tlmgr packages whose probe file does
# not resolve, deduplicated and in list order; print nothing when the tree
# already carries every declared file.  Comments and blank lines in the list are
# skipped, and a line needs both columns to count.
missing_packages() {
    probe=$1
    missing=
    while IFS= read -r entry || [ -n "$entry" ]; do
        entry=${entry%%#*}
        set -f
        set -- $entry
        set +f
        [ $# -ge 2 ] || continue
        package=$1
        probe_file=$2
        [ -z "$("$probe" "$probe_file" 2>/dev/null)" ] || continue
        case " $missing " in
        *" $package "*) continue ;;
        esac
        missing=${missing:+$missing }$package
    done < "$packages_file"
    printf '%s' "$missing"
}

# ensure_packages <bin-dir> — verify the declared package list against the TeX
# tree that supplies the engine, install what is missing with that tree's own
# tlmgr, and fail with one line naming whatever is still absent.  <bin-dir> is
# empty when the engine came from a directory no TinyTeX root owns, in which
# case only PATH tools are available and nothing is installed.
ensure_packages() {
    bin=${1:-}
    if [ "$bin" != '' ] && [ -x "$bin/kpsewhich" ]; then
        probe=$bin/kpsewhich
    elif command -v kpsewhich >/dev/null 2>&1; then
        probe=kpsewhich
    else
        printf 'tex: no kpsewhich to verify the declared TeX packages\n' >&2
        return 1
    fi

    missing=$(missing_packages "$probe")
    if [ "$missing" = '' ]; then
        printf 'tex: packages present\n'
        return 0
    fi

    if [ "$bin" = '' ] || [ ! -x "$bin/tlmgr" ]; then
        printf 'tex: missing TeX packages: %s; install them with: tlmgr install %s\n' \
            "$missing" "$missing" >&2
        return 1
    fi

    printf 'tex: installing %s\n' "$missing"
    if ! "$bin/tlmgr" update --self; then
        printf 'tex: could not update tlmgr; reinstall TinyTeX with: quarto install tinytex --force\n' >&2
        return 1
    fi
    if ! "$bin/tlmgr" install $missing; then
        printf 'tex: could not install TeX packages: %s; install them with: tlmgr install %s\n' \
            "$missing" "$missing" >&2
        return 1
    fi

    missing=$(missing_packages "$probe")
    if [ "$missing" != '' ]; then
        printf 'tex: TeX packages still missing after install: %s; install them with: tlmgr install %s\n' \
            "$missing" "$missing" >&2
        return 1
    fi

    printf 'tex: packages present\n'
    return 0
}

engine=$(tex_engine_name)
engine_bin=

if command -v "$engine" >/dev/null 2>&1; then
    printf 'tex: %s found on PATH\n' "$engine"
    engine_bin=$(dirname "$(command -v "$engine")")
elif dir=$(tex_bin_dir) && [ "$dir" != '' ]; then
    printf 'tex: TinyTeX found at %s\n' "$dir"
    engine_bin=$dir
else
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
        engine_bin=$dir
    else
        printf 'tex: TinyTeX install left no %s under the probed roots\n' \
            "$engine" >&2
        exit 1
    fi
fi

if ! ensure_packages "$engine_bin"; then
    exit 1
fi

exit 0
