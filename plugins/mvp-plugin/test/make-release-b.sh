#!/usr/bin/env bash
# make-release-b.sh — derive a synthetic release B from a published plugin A, for
# acceptance.sh's fresh-B mode. B is a copy of A with two shipped payload files
# changed upstream (a line appended to each) and template/harness-manifest.txt
# regenerated with scripts/lib/manifest.sh (hp_write_manifest, which checks every
# entry against the bytes it hashed):
#   shipped  a file the fixture leaves alone: update must land the change;
#   edited   a file the fixture edits: update must keep the edit and write
#            <file>.template-new beside it.
# The two payload paths (relative to template/) are written to <out>/release-b.txt
# as `shipped<TAB><path>` and `edited<TAB><path>`; acceptance.sh reads them there.
# A is never written. <out> must not exist.
#
#   make-release-b.sh <A> <out>
#   RELEASE_B_SHIPPED / RELEASE_B_EDITED override the two payload paths.
set -euo pipefail
die() { printf 'make-release-b: %s\n' "$1" >&2; exit 1; }
[ "$#" -eq 2 ] || { printf 'usage: make-release-b.sh <A> <out>\n' >&2; exit 2; }
A="$1"; OUT="$2"
[ -d "$A/template" ] && [ -f "$A/template/harness-manifest.txt" ] && [ -f "$A/scripts/lib/manifest.sh" ] \
  || die "$A is not a published plugin (no template/harness-manifest.txt or scripts/lib/manifest.sh)"
[ ! -e "$OUT" ] && [ ! -L "$OUT" ] || die "$OUT exists; give a path that does not"
SHIPPED="${RELEASE_B_SHIPPED:-agents/skills/tdd/SKILL.md}"
EDITED="${RELEASE_B_EDITED:-agents/skills/grilling/SKILL.md}"
[ "$SHIPPED" != "$EDITED" ] || die "the shipped and edited paths must differ"
for p in "$SHIPPED" "$EDITED"; do
  [ -f "$A/template/$p" ] && [ ! -L "$A/template/$p" ] || die "not a regular payload file in $A/template: $p"
  grep -q "^$p"$'\t' "$A/template/harness-manifest.txt" || die "not in A's manifest: $p"
done

cp -a -- "$A" "$OUT"
TPL="$OUT/template"
printf '\n<!-- release-b: upstream change to a file the fixture leaves alone -->\n' >> "$TPL/$SHIPPED"
printf '\n<!-- release-b: upstream change to a file the fixture edits -->\n' >> "$TPL/$EDITED"

# Regenerate the manifest over B's exact file set (the manifest itself aside).
list="$(mktemp)"; trap 'rm -f -- "$list"' EXIT
(cd "$TPL" && find . -type f ! -path ./harness-manifest.txt | sed 's|^\./||' | LC_ALL=C sort) > "$list"
# shellcheck source=../scripts/lib/common.sh
. "$OUT/scripts/lib/common.sh"
# shellcheck source=../scripts/lib/manifest.sh
. "$OUT/scripts/lib/manifest.sh"
hp_write_manifest "$TPL" "$list" || die "manifest not regenerated (see above)"

# The two changes are the only manifest differences from A.
changed="$(LC_ALL=C comm -3 <(grep -v '^#' "$A/template/harness-manifest.txt" | LC_ALL=C sort) \
                            <(grep -v '^#' "$TPL/harness-manifest.txt" | LC_ALL=C sort) | sed $'s/^\t//' | cut -f1 | LC_ALL=C sort -u)"
want="$(printf '%s\n%s\n' "$SHIPPED" "$EDITED" | LC_ALL=C sort)"
[ "$changed" = "$want" ] || die "manifest differs from A in more than the two changed files: $(printf '%s' "$changed" | tr '\n' ' ')"
printf 'shipped\t%s\nedited\t%s\n' "$SHIPPED" "$EDITED" > "$OUT/release-b.txt"
printf 'release B at %s: changed %s, %s\n' "$OUT" "$SHIPPED" "$EDITED"
