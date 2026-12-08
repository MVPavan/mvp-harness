#!/usr/bin/env bash
# Shared payload genericisation for build-template.sh and publish-plugin.sh.
# Sourced, not executed. The source harness is developed inside one repo on one
# machine; nothing shipped may carry that repo's name, its sibling projects, or
# machine-local paths.
#
# The strings themselves live in the source harness, not here, so this public
# plugin never carries them: harness_lifecycle/publish-scrub.txt (its header
# gives the format). Each builder calls hp_load_scrub once it has found the
# source harness; without a readable list with rules of both kinds it fails, and
# hp_sweep_tree / hp_leak_check refuse to run unloaded.

HP_SCRUB_REL="harness_lifecycle/publish-scrub.txt"
HP_SCRUB_FILE=""

# hp_load_scrub <source-harness-root>: validate the scrub list and remember it.
# Returns 1 with the reason on stderr when it is missing or malformed.
hp_load_scrub() {
  local f="$1/$HP_SCRUB_REL" bad
  [ -f "$f" ] && [ -r "$f" ] || { printf 'scrub list %s not found: publishing needs it\n' "$f" >&2; return 1; }
  bad="$(awk -F'\t' '
    /^[[:space:]]*(#|$)/ { next }
    $1 == "rewrite" && NF >= 3 && NF <= 4 && $2 != "" && (NF == 3 || $4 == "i" || $4 == "") { rw++; next }
    $1 == "leak" && NF == 3 && $2 != "" { lk++; next }
    { printf "line %d: %s\n", NR, $0 }
    END { if (!rw) print "no rewrite rule"; if (!lk) print "no leak rule" }' "$f")"
  [ -z "$bad" ] || { printf 'scrub list %s is malformed:\n%s\n' "$f" "$bad" >&2; return 1; }
  HP_SCRUB_FILE="$f"
}

_hp_scrub_loaded() {
  [ -n "$HP_SCRUB_FILE" ] && [ -f "$HP_SCRUB_FILE" ] && return 0
  printf 'genericize: no scrub list loaded (hp_load_scrub was not called)\n' >&2
  return 1
}

# Rewrite machine-local paths and project-specific EXAMPLE tokens in place, in
# every text file under $1 (a directory or a single file). A file is written only
# when a rule changed it, so an unchanged file keeps its mtime and a publish does
# not look like a full change set.
hp_sweep_tree() {
  local tree="$1"
  _hp_scrub_loaded || return 1
  find "$tree" -type f \( -name '*.md' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' -o -name '*.toml' -o -name '*.json' -o -name '*.sh' -o -name '*.mjs' -o -name '*.rules' -o -name '*.txt' \) -print0 \
    | perl -e '
        use strict; use warnings;
        my @rules;
        open(my $l, "<", $ARGV[0]) or die "scrub list: $!\n";
        while (<$l>) {
          chomp; next if /^\s*(#|$)/;
          my ($kind, $re, $to, $flag) = split /\t/, $_, -1;
          next unless $kind eq "rewrite";
          push @rules, [ (defined $flag && $flag eq "i") ? qr/$re/i : qr/$re/, $to ];
        }
        close $l;
        local $/ = "\0";
        while (my $f = <STDIN>) {
          chomp $f;
          open(my $in, "<:raw", $f) or die "$f: $!\n";
          my $text = do { local $/; <$in> }; close $in;
          my $new = $text;
          for my $r (@rules) { my ($re, $to) = @$r; $new =~ s/$re/$to/g; }
          next if $new eq $text;
          open(my $out, ">:raw", $f) or die "$f: $!\n";
          print $out $new; close $out or die "$f: $!\n";
        }' "$HP_SCRUB_FILE"
}

# Fail (return 1, LEAK lines on stderr) if any project/machine-specific string
# survived under $1 (a directory or a single file). Case-insensitive, so a
# capitalised or lower-case spelling is caught alike.
hp_leak_check() {
  local tree="$1" fail=0 hits kind pat label
  _hp_scrub_loaded || return 1
  while IFS=$'\t' read -r kind pat label; do
    [ "$kind" = "leak" ] || continue
    hits="$(grep -rnIi -- "$pat" "$tree" 2>/dev/null || true)"
    if [ -n "$hits" ]; then printf 'LEAK (%s):\n%s\n' "$label" "$hits" >&2; fail=1; fi
  done < "$HP_SCRUB_FILE"
  return $fail
}
