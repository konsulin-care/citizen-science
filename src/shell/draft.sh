#!/bin/sh
# Recognize a manuscript that is structurally present but not yet written.
#
# A manuscript marks itself a draft in its own frontmatter metadata:
#
#   draft: true
#
# The marker is inert for the renderer: no pdf template reads a `draft`
# variable, so a scaffold still renders.  It is inert for `opendraft validate`
# as well, because unknown metadata keys are ignored.  The marker therefore
# only steers this repository's own shell automation: the script that selects
# the manuscripts a pull request renders, the script that maps a release tag to
# manuscripts, and the release-level validation gate.
#
# Usage: . "$(dirname "$0")/draft.sh"

# is_draft <manuscript-dir> — succeed when the manuscript's _frontmatter.yml
# declares `draft: true`, the marker a scaffold carries until it has content.
# Any other shape — the key absent, `false`, a commented-out line, a longer
# key carrying the same value — is not a draft.
is_draft() {
    [ -f "$1/_frontmatter.yml" ] || return 1
    grep -Eq '^[[:space:]]*draft:[[:space:]]*true[[:space:]]*$' "$1/_frontmatter.yml"
}
