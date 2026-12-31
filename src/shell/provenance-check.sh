#!/bin/sh
# Check the S3 source provenance table against the citation keys used in the
# manuscript and against the source counts reported in the Results overview.
#
# Usage: sh src/shell/provenance-check.sh [manuscript-dir]
#   $1   manuscript directory; defaults to manuscripts/citizen-centered-research
#
# The check holds when:
#   1. every @key cited in the qmd files under the manuscript directory has one
#      row in supplementaries/_provenance.qmd, and no row names an uncited key
#      (cross-reference labels such as @sec-p4 and @tbl-matrix are ignored);
#   2. every type is peer-reviewed, standards or official documents or other,
#      and every independence value is yes or no;
#   3. the overview sentence in blocks/_results.qmd reports the provenance row
#      count and the type tally.
#
# Prints "ok" and exits 0 when all three hold; otherwise prints the first
# failure to stderr and exits 1.

set -u

root=${1:-manuscripts/citizen-centered-research}
prov="$root/supplementaries/_provenance.qmd"
res="$root/blocks/_results.qmd"

if [ ! -f "$prov" ]; then
    printf 'missing provenance table: %s\n' "$prov" >&2
    exit 1
fi
if [ ! -f "$res" ]; then
    printf 'missing results block: %s\n' "$res" >&2
    exit 1
fi

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM

# 1. Cited keys. A token followed by "-" is a cross-reference label, not a key.
find "$root" -type f -name '*.qmd' -exec cat {} + | awk '
{
    line = $0
    while (match(line, /@[A-Za-z][A-Za-z0-9_]*/)) {
        key = substr(line, RSTART + 1, RLENGTH - 1)
        nextchar = substr(line, RSTART + RLENGTH, 1)
        if (nextchar != "-") print key
        line = substr(line, RSTART + RLENGTH)
    }
}' | LC_ALL=C sort -u > "$tmp/cited"

# 2. Provenance rows: "- - key" followed by three "  - cell" lines.
awk '
/^- - / {
    key = substr($0, 5)
    if (key == "Source") { state = 0; next }
    state = 1
    next
}
state == 1 && /^  - / { type = substr($0, 5); state = 2; next }
state == 2 && /^  - / { platform = substr($0, 5); state = 3; next }
state == 3 && /^  - / {
    printf "%s\t%s\t%s\t%s\n", key, type, platform, substr($0, 5)
    state = 0
    next
}
{ state = 0 }
' "$prov" > "$tmp/rows"

cut -f1 "$tmp/rows" | LC_ALL=C sort -u > "$tmp/prov"

missing=$(LC_ALL=C comm -23 "$tmp/cited" "$tmp/prov")
if [ -n "$missing" ]; then
    for key in $missing; do
        printf 'cited key without provenance row: %s\n' "$key" >&2
    done
    exit 1
fi

extra=$(LC_ALL=C comm -13 "$tmp/cited" "$tmp/prov")
if [ -n "$extra" ]; then
    for key in $extra; do
        printf 'provenance row for uncited key: %s\n' "$key" >&2
    done
    exit 1
fi

# 3. Allowed values, then the tally.
while IFS=$(printf '\t') read -r key type platform indep; do
    case "$type" in
        peer-reviewed|"standards or official documents"|other) ;;
        *)
            printf 'bad source type for %s: %s\n' "$key" "$type" >&2
            exit 1
            ;;
    esac
    case "$indep" in
        yes|no) ;;
        *)
            printf 'bad independence value for %s: %s\n' "$key" "$indep" >&2
            exit 1
            ;;
    esac
done < "$tmp/rows"

tally=$(awk -F'\t' '
{ n++ }
$2 == "peer-reviewed" { pr++ }
$2 == "standards or official documents" { so++ }
$2 == "other" { ot++ }
END { printf "%d %d %d %d\n", n, pr + 0, so + 0, ot + 0 }
' "$tmp/rows")

sentence=$(grep -m1 'We read [0-9][0-9]* sources, of which' "$res")
if [ -z "$sentence" ]; then
    printf 'overview sentence not found in %s\n' "$res" >&2
    exit 1
fi

counts=$(printf '%s\n' "$sentence" | grep -oE 'We read [0-9]+ sources, of which [0-9]+ were peer-reviewed, [0-9]+ were standards or official documents and [0-9]+ were other types of source' | grep -oE '[0-9]+' | tr '\n' ' ' | awk '{ printf "%s %s %s %s\n", $1, $2, $3, $4 }')
if [ -z "$counts" ]; then
    printf 'overview sentence not found in %s\n' "$res" >&2
    exit 1
fi

if [ "$counts" != "$tally" ]; then
    printf 'overview counts %s do not match provenance tally %s\n' "$(printf '%s' "$counts" | tr ' ' '/')" "$(printf '%s' "$tally" | tr ' ' '/')" >&2
    exit 1
fi

printf 'ok\n'
exit 0
