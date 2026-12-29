#!/bin/sh
# Fixture-based test suite for ensure-tex.sh.
#
# A stub `quarto` in a temp directory is prepended to PATH: it records its argv
# to $STUB_LOG and, when STUB_PLANT names a path, writes an executable engine
# there to stand in for a successful TinyTeX installation.  Engine presence is
# simulated with TEX_ENGINE and TINYTEX_ROOT, so a real lualatex or a real
# TinyTeX on the host has no effect on the result.
#
# Package provisioning is simulated by two more stubs in the same directory,
# copied next to the managed engine as well: `kpsewhich` prints a path unless
# the probed file sits in the miss list and has not been marked installed, and
# `tlmgr` records its argv to $texlog and marks every package it installs.  The
# fixture package list names package and file with one token, so a mark answers
# the probe without a package-to-file map.  STUB_TLMGR_STALE makes install fail
# until a self-update has been recorded, and STUB_TLMGR_SELF_EXIT fails the
# self-update itself, so both sides of the tlmgr self-update can be exercised.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

script=src/shell/ensure-tex.sh
engine=fixture-tex-engine
arch=x86_64-linux
bin=$fixture/bin
log=$fixture/quarto.log
texlog=$fixture/tlmgr.log
out=$fixture/out
sysbin=$fixture/sysbin
miss=$fixture/missing.txt
marks=$fixture/installed.txt
packages=$fixture/packages.txt
pkg=fixture-package
shell=$(command -v sh)
fail=0

mkdir -p "$bin" "$sysbin"
# The shell tools the script and the stand-in installer need under a PATH that
# carries no engine: dirname for the helper, mkdir and chmod for a fake install,
# grep for the package stubs.
for tool in dirname mkdir chmod grep; do
    ln -s "$(command -v "$tool")" "$sysbin/$tool"
done

# One fixture list, one token per column: the stubs answer a probe by name, so
# a package and its probe file need no mapping.
printf '# fixture list\n\n%s %s\n' "$pkg" "$pkg" > "$packages"
: > "$miss"
: > "$marks"

# misses [file...] — set the probe files the kpsewhich stub reports absent.
misses() {
    : > "$miss"
    for file in "$@"; do
        printf '%s\n' "$file" >> "$miss"
    done
}

cat > "$bin/kpsewhich" <<'STUB'
#!/bin/sh
if grep -Fxq -- "$1" "$STUB_MISS" 2>/dev/null &&
    ! grep -Fxq -- "$1" "$STUB_MARKS" 2>/dev/null; then
    exit 0
fi
printf '/stub/%s\n' "$1"
STUB
chmod +x "$bin/kpsewhich"

cat > "$bin/tlmgr" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG_TEX"
if [ "$1" = update ] && [ "${2:-}" = --self ]; then
    [ "${STUB_TLMGR_SELF_EXIT:-0}" = 0 ] || exit "$STUB_TLMGR_SELF_EXIT"
    exit 0
fi
if [ "$1" = install ]; then
    # STUB_TLMGR_STALE models a bundled tlmgr older than the live repository:
    # it refuses to install until a self-update has been recorded.
    if [ "${STUB_TLMGR_STALE:-0}" != 0 ] &&
        ! grep -Fxq 'update --self' "$STUB_LOG_TEX"; then
        printf 'tlmgr itself needs to be updated.\n' >&2
        exit 2
    fi
    [ "${STUB_TLMGR_EXIT:-0}" = 0 ] || exit "$STUB_TLMGR_EXIT"
    shift
    for name in "$@"; do
        printf '%s\n' "$name" >> "$STUB_MARKS"
    done
fi
exit 0
STUB
chmod +x "$bin/tlmgr"
cat > "$bin/quarto" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
if [ "$1" = "install" ] && [ -n "${STUB_PLANT:-}" ]; then
    mkdir -p "$(dirname "$STUB_PLANT")"
    printf '#!/bin/sh\nexit 0\n' > "$STUB_PLANT"
    chmod +x "$STUB_PLANT"
fi
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$bin/quarto"

# A stub engine that stands in for `lualatex` already being on PATH.  It lives
# in its own directory so every other case runs without an engine on PATH.
onpath=$fixture/onpath
mkdir -p "$onpath"
cat > "$onpath/$engine" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$onpath/$engine"

# Roots: one already carrying an engine, one the installer fills, one it does
# not, and one nothing ever fills.
managed=$fixture/managed
fresh=$fixture/fresh
hollow=$fixture/hollow
empty=$fixture/empty
mkdir -p "$managed/bin/$arch" "$empty"
cat > "$managed/bin/$arch/$engine" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$managed/bin/$arch/$engine"
# The managed tree carries the probe and install tools next to its engine, the
# way a real TinyTeX root does.
cp "$bin/kpsewhich" "$bin/tlmgr" "$managed/bin/$arch/"
chmod +x "$managed/bin/$arch/kpsewhich" "$managed/bin/$arch/tlmgr"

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

# contains <name> <needle> — assert the captured output contains <needle>.
contains() {
    if grep -qF -- "$2" "$out"; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1"
        printf '  wanted: %s\n  output:\n%s\n' "$2" "$(cat "$out")"
        fail=1
    fi
}

# run <path> <tinytex-root> [plant] — run the script, capturing stdout and
# stderr into $out and the status into $status.  <plant> is the engine path the
# quarto stub creates when it is asked to install.  The miss list is left as
# the case set it and the install marks are cleared for every run.
run() {
    : > "$log"
    : > "$texlog"
    : > "$marks"
    PATH="$1" \
        TINYTEX_ROOT="$2" \
        TEX_ENGINE="$engine" \
        TEX_PACKAGES_FILE="$packages" \
        STUB_LOG="$log" \
        STUB_LOG_TEX="$texlog" \
        STUB_MISS="$miss" \
        STUB_MARKS="$marks" \
        STUB_PLANT="${3:-}" \
        STUB_EXIT="${STUB_EXIT:-0}" \
        STUB_TLMGR_EXIT="${STUB_TLMGR_EXIT:-0}" \
        STUB_TLMGR_SELF_EXIT="${STUB_TLMGR_SELF_EXIT:-0}" \
        STUB_TLMGR_STALE="${STUB_TLMGR_STALE:-0}" \
        "$shell" "$script" > "$out" 2>&1
    status=$?
}

# Case 1: the engine is already on PATH — nothing to install.
run "$onpath:$bin:$sysbin" "$empty"
check "engine on PATH exits 0" 0 "$status"
check "engine on PATH does not invoke quarto" "" "$(cat "$log")"
contains "engine on PATH is reported" "tex: $engine found on PATH"

# Case 2: an installed TinyTeX root is accepted, even though its engine is not
# on PATH — Quarto keeps it off PATH on purpose.
run "$bin:$sysbin" "$managed"
check "an installed TinyTeX root exits 0" 0 "$status"
check "an installed TinyTeX root is not reinstalled" "" \
    "$(grep -i 'install' "$log")"
contains "the managed TinyTeX directory is reported" \
    "tex: TinyTeX found at $managed/bin/$arch"

# Case 3: no engine anywhere — installs once, then verifies the new engine.
run "$bin:$sysbin" "$fresh" "$fresh/bin/$arch/$engine"
check "a missing TinyTeX exits 0 once the install provides an engine" 0 \
    "$status"
check "a missing TinyTeX installs once" 1 \
    "$(grep -c 'install tinytex --no-prompt' "$log")"
check "install argv is exact" 'install tinytex --no-prompt' \
    "$(grep 'install' "$log")"
contains "the installed TinyTeX directory is reported" \
    "tex: TinyTeX installed at $fresh/bin/$arch"

# Case 4: the install reports success but leaves no engine behind — the run
# must fail rather than let a later lualatex call do it.
run "$bin:$sysbin" "$hollow"
check "an install without an engine exits 1" 1 "$status"
contains "an install without an engine says so" "tex: TinyTeX install left no"

# Case 5: no engine and no quarto to install one — its own error, not 127.
run "$sysbin" "$empty"
check "a host without quarto exits 1" 1 "$status"
contains "a host without quarto names quarto" quarto

# Case 6: a failed install does not report success.
STUB_EXIT=1
run "$bin:$sysbin" "$hollow"
STUB_EXIT=
check "a failed install exits 1" 1 "$status"

# Case 7: a declared package the tree lacks is installed once through the
# tree's own tlmgr, and the run succeeds because the re-probe now finds it.
# Provisioning self-updates tlmgr first, so a stale bundled tlmgr cannot block
# the install.
misses "$pkg"
run "$bin:$sysbin" "$managed"
check "a missing package exits 0 once tlmgr provides it" 0 "$status"
check "a missing package runs update --self then one install" \
    "$(printf 'update --self\ninstall %s' "$pkg")" "$(cat "$texlog")"
contains "a repaired package list is reported present" 'tex: packages present'
misses

# Case 10: a tree whose tlmgr rejects installs until it self-updates — the
# cold TinyTeX bundle case — is repaired by the same provisioning step.
misses "$pkg"
STUB_TLMGR_STALE=1
run "$bin:$sysbin" "$managed"
STUB_TLMGR_STALE=
check "a stale tlmgr tree exits 0 once self-updated" 0 "$status"
check "a stale tlmgr tree self-updates once then installs once" \
    "$(printf 'update --self\ninstall %s' "$pkg")" "$(cat "$texlog")"
contains "a stale tlmgr tree reports packages present" 'tex: packages present'
misses

# Case 11: when tlmgr cannot even self-update, the run fails with one line
# naming the reinstall command and never reaches install.
misses "$pkg"
STUB_TLMGR_SELF_EXIT=1
run "$bin:$sysbin" "$managed"
STUB_TLMGR_SELF_EXIT=
check "a failed tlmgr self-update exits 1" 1 "$status"
contains "a failed self-update names tlmgr" 'could not update tlmgr'
contains "a failed self-update names the reinstall command" \
    'quarto install tinytex --force'
check "a failed self-update never invokes install" 'update --self' \
    "$(cat "$texlog")"
misses

# Case 8: a tree that already carries every declared file never calls tlmgr.
run "$bin:$sysbin" "$managed"
check "a complete package set exits 0" 0 "$status"
check "a complete package set never invokes tlmgr" "" "$(cat "$texlog")"
contains "a complete package set is reported present" 'tex: packages present'

# Case 9: tlmgr cannot provide the package — one line naming the package and
# the command a human would run, never a bare TeX log tail.
misses "$pkg"
STUB_TLMGR_EXIT=1
run "$bin:$sysbin" "$managed"
STUB_TLMGR_EXIT=
check "an unrepairable package exits 1" 1 "$status"
contains "an unrepairable package is named" "$pkg"
contains "an unrepairable package names the manual command" \
    "tlmgr install $pkg"
misses

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
