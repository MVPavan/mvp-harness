#!/usr/bin/env bash
# Shared payload genericisation for build-template.sh and publish-plugin.sh.
# Sourced, not executed. The source harness is developed inside one repo on one
# machine; nothing shipped may carry that repo's name, its sibling projects, or
# machine-local paths.

# Rewrite machine-local paths and project-specific EXAMPLE tokens in place, in
# every text file under $1.
hp_sweep_tree() {
  local tree="$1"
  while IFS= read -r -d '' f; do
    # Only rewrite files that contain a target token: perl -pi rewrites (and
    # re-stamps mtime on) every file it touches, which would make every publish
    # look like a full change set.
    grep -qiE 'pavanmv|/data/codes/|bodha|gastown|gascity' "$f" || continue
    perl -pi -e '
      s{/home/pavanmv}{\$HOME}g;
      s{/data/codes/orchestrators}{<repo-root>}g;
      s{/data/codes/coding-ritual}{<repo-root>}g;
      s/bodha-memory-eval/<eval-harness>/gi;
      s/bodha-chitta/<design-doc>/gi;
      s/\bgastown\b/<name>/g;
      s/\bgascity\b/<name>/g;
      s/\bBodha\b/the project/gi;
    ' "$f"
  done < <(find "$tree" -type f \( -name '*.md' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' -o -name '*.toml' -o -name '*.json' -o -name '*.sh' -o -name '*.mjs' -o -name '*.rules' -o -name '*.txt' \) -print0)
}

# Fail (return 1, LEAK lines on stderr) if any project/machine-specific string
# survived under $1 (a directory or a single file). Case-insensitive so Bodha/bodha are both caught.
hp_leak_check() {
  local tree="$1" fail=0 hits
  _check() {
    hits="$(grep -rnIi -- "$1" "$tree" 2>/dev/null || true)"
    if [ -n "$hits" ]; then printf 'LEAK (%s):\n%s\n' "$2" "$hits" >&2; fail=1; fi
  }
  _check 'Bodha'               'project name'
  _check '/orchestrators\b'    'old source-repo path (prose use of the English word is fine)'
  _check 'coding-ritual'       'source-harness repo name'
  _check 'gascity'             'submodule name'
  _check 'gastown'             'submodule name'
  _check '/home/pavanmv'       'machine path'
  _check '/data/codes'         'machine path'
  _check 'reference_harnesses' 'source-harness path'
  _check 'harness_learnings'   'source-harness path'
  _check 'harness_lifecycle'   'source-harness path'
  _check 'harness-staleness'   'curation hook'
  return $fail
}
