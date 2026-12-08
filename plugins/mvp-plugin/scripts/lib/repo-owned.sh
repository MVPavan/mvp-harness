#!/usr/bin/env bash
# The repo-owned set: units of a repository's .agents/skills that are its own and
# never ship (the workshop's curation skills, its routes.md, nested companions
# such as mvp-mode/playbooks/skill-curation/). Listed as `repo-owned<TAB><path>`
# lines in .repo-context/harness-settings.txt, each path relative to
# .agents/skills; a trailing `/` marks a directory. Sourced, not executed.

# hp_read_repo_owned <settings-file>: sets HP_REPO_OWNED to the listed paths, in
# file order. Fails (message on stderr) when the file is missing, or a path is
# empty, absolute, or holds an empty, `.` or `..` segment.
hp_read_repo_owned() {
  local f="$1" key val seg rest
  HP_REPO_OWNED=()
  [ -f "$f" ] || { printf 'settings file not found: %s\n' "$f" >&2; return 1; }
  while IFS=$'\t' read -r key val || [ -n "$key" ]; do
    val="${val%$'\r'}"
    [ "$key" = repo-owned ] || continue
    rest="${val%/}"
    case "$rest" in ''|/*) printf 'repo-owned path is empty or absolute: %q\n' "$val" >&2; return 1 ;; esac
    while [ -n "$rest" ]; do
      seg="${rest%%/*}"
      case "$seg" in ''|.|..) printf 'repo-owned path has an empty, . or .. segment: %q\n' "$val" >&2; return 1 ;; esac
      [ "$rest" = "$seg" ] && break
      rest="${rest#*/}"
    done
    HP_REPO_OWNED+=("$val")
  done < "$f"
}

# hp_repo_owned_leaks <payload-dir>: prints each HP_REPO_OWNED path present under
# <payload-dir>, one per line; returns 1 when any is, 0 when none is.
hp_repo_owned_leaks() {
  local dir="$1" p found=0
  for p in ${HP_REPO_OWNED[@]+"${HP_REPO_OWNED[@]}"}; do
    if [ -e "$dir/${p%/}" ] || [ -L "$dir/${p%/}" ]; then printf '%s\n' "$p"; found=1; fi
  done
  [ "$found" -eq 0 ]
}

# hp_is_repo_owned <rel>: true when <rel> (relative to .agents/skills) is an
# HP_REPO_OWNED path or lies beneath one.
hp_is_repo_owned() {
  local p q
  for p in ${HP_REPO_OWNED[@]+"${HP_REPO_OWNED[@]}"}; do
    q="${p%/}"
    case "$1" in "$q"|"$q"/*) return 0 ;; esac
  done
  return 1
}
