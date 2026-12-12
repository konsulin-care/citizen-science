#!/bin/sh
# Fixture-based test suite for tex-path.sh.
#
# A probe script sources the helper in a child shell and reports the resulting
# PATH, the helper's own output and whether a bare engine call works.  The
# engine name is fixture-only, so a real lualatex on the host never decides a
# case, and TINYTEX_ROOT keeps every probe on a temp root.

set -u

fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT INT TERM

engine=fixture-tex-engine
root=$fixture/tinytex
engine_dir=$root/bin/x86_64-linux
empty_root=$fixture/empty-root
empty_path=$fixture/empty-path
probe_home=$fixture/home
probe=$fixture/probe.sh
tool=fixture-bibtex
tool_probe=$fixture/tool-probe.sh
helper_log=$fixture/helper.log
out=$fixture/out
fail=0

mkdir -p "$engine_dir" "$empty_root" "$empty_path"
shell=$(command -v sh)

# The stub engine the helper has to find and the probe has to run.
cat > "$engine_dir/$engine" <<'STUB'
#!/bin/sh
printf 'engine-run\n'
STUB
chmod +x "$engine_dir/$engine"

# A second binary in the same bin directory: the tool resolver has to look the
# requested name up rather than hand back whichever root happens to match.
cat > "$engine_dir/$tool" <<'STUB'
#!/bin/sh
printf 'tool-run\n'
STUB
chmod +x "$engine_dir/$tool"

# A home with its own TinyTeX root, so case 3 proves TINYTEX_ROOT is the only
# root probed rather than the first one that happens to win.
mkdir -p "$probe_home/.TinyTeX/bin/x86_64-linux"
cat > "$probe_home/.TinyTeX/bin/x86_64-linux/$engine" <<'STUB'
#!/bin/sh
printf 'home-root-engine\n'
STUB
chmod +x "$probe_home/.TinyTeX/bin/x86_64-linux/$engine"

# The probe sources the helper exactly as the real scripts do, then reports the
# status, the resulting PATH and the outcome of a bare engine call.
cat > "$probe" <<'PROBE'
. src/shell/tex-path.sh
engine=$(tex_engine_name)
: > "$STUB_HELPER_LOG"
tex_on_path >> "$STUB_HELPER_LOG" 2>&1
if [ "$?" -eq 0 ]; then
    printf 'status: ok\n'
else
    printf 'status: fail\n'
fi
printf 'path: %s\n' "$PATH"
if ran=$("$engine" 2>/dev/null); then
    :
else
    ran='not found'
fi
printf 'run: %s\n' "$ran"
PROBE

# The tool probe resolves a non-engine binary the same way, so a suite can
# prove the helper is not hardwired to TEX_ENGINE.
cat > "$tool_probe" <<'PROBE'
. src/shell/tex-path.sh
: > "$STUB_HELPER_LOG"
tex_tool_on_path "$PROBE_TOOL" >> "$STUB_HELPER_LOG" 2>&1
if [ "$?" -eq 0 ]; then
    printf 'status: ok\n'
else
    printf 'status: fail\n'
fi
printf 'path: %s\n' "$PATH"
if ran=$("$PROBE_TOOL" 2>/dev/null); then
    :
else
    ran='not found'
fi
printf 'run: %s\n' "$ran"
PROBE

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

# field <name> — the value of a `<name>: <value>` line the probe printed.
field() {
    sed -n "s/^$1: //p" "$out" | head -n 1
}

# run_probe <path> <tinytex-root> — run the probe with a fixed PATH and root,
# capturing its output into $out and its status into $status.  The probe runs
# under the absolute shell path, because a PATH that carries no engine carries
# no `sh` either.
run_probe() {
    PATH="$1" \
        HOME="$probe_home" \
        TINYTEX_ROOT="$2" \
        TEX_ENGINE="$engine" \
        STUB_HELPER_LOG="$helper_log" \
        "$shell" "$probe" > "$out" 2>&1
    status=$?
}

# run_tool_probe <path> <tinytex-root> — run the tool probe with the same
# fixed PATH and root, resolving $tool instead of the fixture engine.
run_tool_probe() {
    PATH="$1" \
        HOME="$probe_home" \
        TINYTEX_ROOT="$2" \
        PROBE_TOOL="$tool" \
        STUB_HELPER_LOG="$helper_log" \
        "$shell" "$tool_probe" > "$out" 2>&1
    status=$?
}

# Case 1: the engine exists only under TINYTEX_ROOT and nowhere on PATH.
run_probe "$empty_path" "$root"
check "a TinyTeX root alone satisfies tex_on_path" 'status: ok' \
    "$(printf 'status: %s' "$(field status)")"
check "the resolved engine runs as a bare command" 'run: engine-run' \
    "$(printf 'run: %s' "$(field run)")"
check "the TinyTeX bin directory is prepended to PATH" \
    "path: $engine_dir:$empty_path" \
    "$(printf 'path: %s' "$(field path)")"

# Case 2: the engine is already on PATH — the helper must not touch anything.
run_probe "$engine_dir:$empty_path" "$root"
check "an engine already on PATH succeeds" 'status: ok' \
    "$(printf 'status: %s' "$(field status)")"
check "an engine already on PATH leaves PATH untouched" \
    "path: $engine_dir:$empty_path" \
    "$(printf 'path: %s' "$(field path)")"
check "a no-op run prints nothing" '' "$(cat "$helper_log")"

# Case 3: no engine on PATH, and TINYTEX_ROOT holds none either — the home
# directory does, which must not count because TINYTEX_ROOT is authoritative.
run_probe "$empty_path" "$empty_root"
if [ "$(field status)" = 'fail' ]; then
    printf 'ok - an unreachable engine fails\n'
else
    printf 'not ok - an unreachable engine fails\n'
    printf '  expected: fail, actual: %s\n' "$(field status)"
    fail=1
fi
check "an unreachable engine leaves PATH unchanged" "path: $empty_path" \
    "$(printf 'path: %s' "$(field path)")"
check "an unreachable engine does not run" 'run: not found' \
    "$(printf 'run: %s' "$(field run)")"

# Case 4: a non-engine tool that exists only under TINYTEX_ROOT resolves the
# same way the engine does.
run_tool_probe "$empty_path" "$root"
check "a TinyTeX root alone satisfies tex_tool_on_path" 'status: ok' \
    "$(printf 'status: %s' "$(field status)")"
check "the resolved tool runs as a bare command" 'run: tool-run' \
    "$(printf 'run: %s' "$(field run)")"
check "the tool's bin directory is prepended to PATH" \
    "path: $engine_dir:$empty_path" \
    "$(printf 'path: %s' "$(field path)")"

# Case 5: no root carries the tool — the helper fails and leaves PATH alone.
run_tool_probe "$empty_path" "$empty_root"
check "an unreachable tool fails" 'status: fail' \
    "$(printf 'status: %s' "$(field status)")"
check "an unreachable tool leaves PATH unchanged" "path: $empty_path" \
    "$(printf 'path: %s' "$(field path)")"
check "an unreachable tool does not run" 'run: not found' \
    "$(printf 'run: %s' "$(field run)")"

if [ "$fail" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi

printf 'PASSED\n'
exit 0
