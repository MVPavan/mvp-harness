#!/usr/bin/env bash
# acceptance-cos.sh — end-to-end install, customize, update-to-Release-B, doctor, and rollback proof for mvp-cos.
#
#   acceptance-cos.sh --plugin <candidate-mvp-cos-dir>
set -euo pipefail

CAND=""
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin) [ $# -ge 2 ] || { echo "usage: acceptance-cos.sh --plugin <dir>" >&2; exit 2; }; CAND="$2"; shift ;;
    *) echo "usage: acceptance-cos.sh --plugin <dir>" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$CAND" ] && [ -f "$CAND/scripts/install-cos.sh" ] && [ -f "$CAND/template/cos-manifest.txt" ] \
  || { echo "acceptance-cos: invalid candidate plugin dir: $CAND" >&2; exit 2; }
CAND="$(cd "$CAND" && pwd)"

WORK="$(mktemp -d)"
chmod 700 "$WORK"
trap 'rm -rf -- "$WORK"' EXIT

pass=0; fail=0
ok()  { printf '  PASS  %s\n' "$1"; pass=$((pass + 1)); }
no()  { printf '  FAIL  %s\n' "$1"; fail=$((fail + 1)); }
chk() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
sha() { local o; o="$(sha256sum < "$1")"; printf '%s' "${o%% *}"; }

F="$WORK/cos-home"
mkdir -p "$F"
git -C "$F" init -q
git -C "$F" config user.email "acceptance@example.invalid"
git -C "$F" config user.name "acceptance"
printf '# cos-home\n' > "$F/README.md"
git -C "$F" add README.md && git -C "$F" commit -qm init

printf '#### acceptance-cos: candidate %s\n' "$CAND"

# 1. Fresh install
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/install-cos.sh" >"$WORK/install.log" 2>&1
chk "fresh install exits 0" '[ -f "$F/.cos/cos-manifest.txt" ] && [ -f "$F/cos/profile/index.md" ]'
chk "zero COS files under .agents/skills or .claude/skills" '[ ! -e "$F/.agents/skills" ] && [ ! -e "$F/.claude/skills" ]'
chk "private state gitignore rules installed" 'grep -qF "hub.local/" "$F/.gitignore" && grep -qF "forge-cache/" "$F/.gitignore"'
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/doctor.sh" >"$WORK/doc1.log" 2>&1
chk "doctor after fresh install exits 0 with zero FAIL/WARN edited" '! grep -q "^  FAIL  " "$WORK/doc1.log" && ! grep -q "^  WARN  edited:" "$WORK/doc1.log"'

# 2. Customize one shipped file (`AGENTS.md`) + add private local state (must NEVER be touched!)
printf '\nLOCAL-COS-CUSTOMIZATION\n' >> "$F/AGENTS.md"
s_agents="$(sha "$F/AGENTS.md")"
mkdir -p "$F/hub.local" "$F/forge-cache"
printf '{"private":true}\n' > "$F/enrollments.local.json"
printf 'hub-state\n' > "$F/hub.local/state.txt"
s_enr="$(sha "$F/enrollments.local.json")"
s_hub="$(sha "$F/hub.local/state.txt")"
git -C "$F" add AGENTS.md CLAUDE.md .gitignore .cos cos && git -C "$F" commit -qm installed
n_commits="$(git -C "$F" rev-list --count HEAD)"
# Verify private files remained untracked/ignored!
chk "private local state is gitignored" '[ -z "$(git -C "$F" status --porcelain)" ]'

# Snapshot pre-update shipped state for rollback proof
s_claude_pre="$(sha "$F/CLAUDE.md")"
s_manifest_pre="$(sha "$F/.cos/cos-manifest.txt")"

# 3. Derive synthetic Release B: modifies `CLAUDE.md` (untouched), `AGENTS.md` (edited), and adds `cos/profile/RELEASE_B_NOTE.md`
RB="$WORK/release-b"
cp -R "$CAND" "$RB"
printf '\nRelease B update line.\n' >> "$RB/template/CLAUDE.md"
printf '\nRelease B AGENTS change.\n' >> "$RB/template/AGENTS.md"
printf '# Release B Note\n' > "$RB/template/cos/profile/RELEASE_B_NOTE.md"
python3 -B - "$RB/template" "$RB/template/cos-manifest.txt" <<'PY'
import hashlib, os, sys
tpl, out = sys.argv[1:3]
rows = []
for d, dirs, files in os.walk(tpl):
    dirs.sort()
    for n in sorted(files):
        full = os.path.join(d, n)
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        if rel == "cos-manifest.txt":
            continue
        rows.append(f"{rel}\t{hashlib.sha256(open(full, 'rb').read()).hexdigest()}\n")
with open(out, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("# cos-manifest — release B\n")
    fh.writelines(sorted(rows))
PY
python3 -B - "$RB/.claude-plugin/plugin.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
d["version"] = "1.0.1"
json.dump(d, open(p, "w", encoding="utf-8"), indent=2)
PY

# 4. Run --update to Release B
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F" bash "$RB/scripts/install-cos.sh" --update >"$WORK/update.log" 2>&1
BACKUP_DIR="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/update.log")"
chk "update creates verified reversible backup dir" '[ -n "$BACKUP_DIR" ] && [ -f "$BACKUP_DIR/backup-manifest.sha256" ]'
chk "untouched CLAUDE.md updated to Release B" 'cmp -s "$F/CLAUDE.md" "$RB/template/CLAUDE.md"'
chk "added Release B file landed" '[ -f "$F/cos/profile/RELEASE_B_NOTE.md" ]'
chk "locally edited AGENTS.md preserved byte-for-byte with .template-new beside it" \
  '[ "$(sha "$F/AGENTS.md")" = "$s_agents" ] && cmp -s "$F/AGENTS.md.template-new" "$RB/template/AGENTS.md"'
chk "private local state untouched across update" \
  '[ "$(sha "$F/enrollments.local.json")" = "$s_enr" ] && [ "$(sha "$F/hub.local/state.txt")" = "$s_hub" ]'
chk "update made zero git commits" '[ "$(git -C "$F" rev-list --count HEAD)" -eq "$n_commits" ]'
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F" bash "$RB/scripts/doctor.sh" >"$WORK/doc2.log" 2>&1
chk "doctor after update flags only edited AGENTS.md and AGENTS.md.template-new" \
  '! grep -q "^  FAIL  " "$WORK/doc2.log" && grep -q "WARN  edited: AGENTS.md" "$WORK/doc2.log" && grep -q "WARN  unresolved update conflict: AGENTS.md.template-new" "$WORK/doc2.log"'

# 5. Rollback to pre-update verified backup!
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_DIR" >"$WORK/rollback.log" 2>&1
chk "rollback restores CLAUDE.md and manifest byte-for-byte" \
  '[ "$(sha "$F/CLAUDE.md")" = "$s_claude_pre" ] && [ "$(sha "$F/.cos/cos-manifest.txt")" = "$s_manifest_pre" ]'
chk "rollback removes update-added file and .template-new conflict" \
  '[ ! -e "$F/cos/profile/RELEASE_B_NOTE.md" ] && [ ! -e "$F/AGENTS.md.template-new" ]'
chk "rollback preserves locally edited AGENTS.md and private state" \
  '[ "$(sha "$F/AGENTS.md")" = "$s_agents" ] && [ "$(sha "$F/enrollments.local.json")" = "$s_enr" ] && [ "$(sha "$F/hub.local/state.txt")" = "$s_hub" ]'
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/doctor.sh" >"$WORK/doc3.log" 2>&1
chk "doctor after rollback exits 0 with zero FAIL and zero unresolved conflicts" \
  '! grep -q "^  FAIL  " "$WORK/doc3.log" && ! grep -q "unresolved update conflict" "$WORK/doc3.log"'

# 6. Negative hardening controls (B2, M1, M2, M3, M4, M5, M6)
# 6a. Default reinstall over existing stamp is refused (must use --update)
chk "default reinstall over existing stamp refused" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F" bash "$RB/scripts/install-cos.sh" >"$WORK/reinst.log" 2>&1'

# 6b. --update without stamp is refused
F_NO_STAMP="$WORK/no-stamp"
mkdir -p "$F_NO_STAMP"
chk "--update without stamp refused" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NO_STAMP" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/nostamp.log" 2>&1'

# 6c. Post-update edit to updated file AND update-added file refuse destructive rollback with zero mutation
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F" bash "$RB/scripts/install-cos.sh" --update >"$WORK/update2.log" 2>&1
BACKUP_DIR2="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/update2.log")"
printf '\nPOST-UPDATE-USER-EDIT\n' >> "$F/CLAUDE.md"
s_claude_post_edit="$(sha "$F/CLAUDE.md")"
chk "rollback refuses when updated file was edited after update" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_DIR2" >"$WORK/rb_refuse1.log" 2>&1'
chk "post-update edit preserved untouched on refused rollback" \
  '[ "$(sha "$F/CLAUDE.md")" = "$s_claude_post_edit" ] && [ -f "$F/cos/profile/RELEASE_B_NOTE.md" ]'

# Revert CLAUDE.md to post-update bytes, then edit the update-added file -> rollback must still refuse
cp "$RB/template/CLAUDE.md" "$F/CLAUDE.md"
printf '\nUSER-EDIT-IN-ADDED-FILE\n' >> "$F/cos/profile/RELEASE_B_NOTE.md"
s_added_edit="$(sha "$F/cos/profile/RELEASE_B_NOTE.md")"
chk "rollback refuses when update-added file was locally edited" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_DIR2" >"$WORK/rb_refuse2.log" 2>&1'
chk "locally edited update-added file preserved on refused rollback" \
  '[ "$(sha "$F/cos/profile/RELEASE_B_NOTE.md")" = "$s_added_edit" ]'

# 6d. Pre-existing .template-new survives repeated update + rollback
cp "$RB/template/cos/profile/RELEASE_B_NOTE.md" "$F/cos/profile/RELEASE_B_NOTE.md"
printf 'PRE-EXISTING-CONFLICT-NOTES\n' > "$F/AGENTS.md.template-new"
s_pre_conflict="$(sha "$F/AGENTS.md.template-new")"
RC_P="$WORK/release-c"
cp -R "$RB" "$RC_P"
printf '\nRelease C AGENTS change.\n' >> "$RC_P/template/AGENTS.md"
python3 -B - "$RC_P/template" "$RC_P/template/cos-manifest.txt" <<'PY'
import hashlib, os, sys
tpl, out = sys.argv[1:3]
rows = []
for d, dirs, files in os.walk(tpl):
    dirs.sort()
    for n in sorted(files):
        full = os.path.join(d, n)
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        if rel == "cos-manifest.txt":
            continue
        rows.append(f"{rel}\t{hashlib.sha256(open(full, 'rb').read()).hexdigest()}\n")
with open(out, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("# cos-manifest — release C\n")
    fh.writelines(sorted(rows))
PY
CLAUDE_PLUGIN_ROOT="$RC_P" CLAUDE_PROJECT_DIR="$F" bash "$RC_P/scripts/install-cos.sh" --update >"$WORK/update3.log" 2>&1
BACKUP_DIR3="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/update3.log")"
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F" bash "$RB/scripts/install-cos.sh" --rollback "$BACKUP_DIR3" >"$WORK/rollback3.log" 2>&1
chk "pre-existing .template-new restored byte-for-byte on rollback of repeated update" \
  '[ "$(sha "$F/AGENTS.md.template-new")" = "$s_pre_conflict" ]'

# 6e. Preflight rejects symlinked .cos/backups & symlinked .gitignore with ZERO mutations
F_SYM="$WORK/sym-home"
mkdir -p "$F_SYM"
git -C "$F_SYM" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SYM" bash "$CAND/scripts/install-cos.sh" >"$WORK/sym_inst.log" 2>&1
s_sym_claude="$(sha "$F_SYM/CLAUDE.md")"
mkdir -p "$WORK/escape-backups"
ln -s "$WORK/escape-backups" "$F_SYM/.cos/backups"
chk "preflight refuses symlinked .cos/backups with zero mutations" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_SYM" bash "$RB/scripts/install-cos.sh" --update >"$WORK/sym_b.log" 2>&1 && [ "$(sha "$F_SYM/CLAUDE.md")" = "$s_sym_claude" ] && [ -z "$(ls -A "$WORK/escape-backups")" ]'
rm -f "$F_SYM/.cos/backups"
printf '# ext\n' > "$WORK/ext-gi"
rm -f "$F_SYM/.gitignore" && ln -s "$WORK/ext-gi" "$F_SYM/.gitignore"
chk "preflight refuses symlinked .gitignore with zero mutations" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_SYM" bash "$RB/scripts/install-cos.sh" --update >"$WORK/sym_g.log" 2>&1 && [ "$(sha "$F_SYM/CLAUDE.md")" = "$s_sym_claude" ]'

# 6f. Doctor catches comment-only .gitignore, copied COS procedure as SKILL.md, CRLF index, empty stamp
F_DOC="$WORK/doc-neg"
mkdir -p "$F_DOC"
git -C "$F_DOC" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/install-cos.sh" >"$WORK/doc_inst.log" 2>&1
printf '# >>> mvp-cos private state (managed)\n# <<< mvp-cos private state\n' > "$F_DOC/.gitignore"
chk "doctor fails on comment-only managed .gitignore block" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/doctor.sh" >"$WORK/doc_gi.log" 2>&1'
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/doc_gi_fix.log" 2>&1
chk "update reconciles incomplete managed .gitignore block and doctor passes" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/doctor.sh" >"$WORK/doc_gi_ok.log" 2>&1'

mkdir -p "$F_DOC/.agents/skills/disguised"
cp "$F_DOC/cos/profile/procedures/intake-and-routing.md" "$F_DOC/.agents/skills/disguised/SKILL.md"
chk "doctor detects exact COS procedure disguised as SKILL.md" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/doctor.sh" >"$WORK/doc_skill.log" 2>&1'
rm -rf "$F_DOC/.agents"

python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_bytes(p.read_bytes().replace(b"\n", b"\r\n"))' "$F_DOC/cos/profile/index.md"
chk "doctor rejects CRLF-converted cos/profile/index.md" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/doctor.sh" >"$WORK/doc_crlf.log" 2>&1'
cp "$CAND/template/cos/profile/index.md" "$F_DOC/cos/profile/index.md"

printf '# empty\n' > "$F_DOC/.cos/cos-manifest.txt"
chk "doctor rejects empty .cos/cos-manifest.txt" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_DOC" bash "$CAND/scripts/doctor.sh" >"$WORK/doc_empty.log" 2>&1'

# 7. Round 2 hardening controls (R2-3..R2-9)
# 7a (R2-4). Fresh install refuses to overwrite a differing pre-existing .template-new sidecar
F_SIDE="$WORK/fresh-sidecar"
mkdir -p "$F_SIDE"
printf 'custom agents\n' > "$F_SIDE/AGENTS.md"
printf 'merge notes to keep\n' > "$F_SIDE/AGENTS.md.template-new"
s_side="$(sha "$F_SIDE/AGENTS.md.template-new")"
chk "fresh install refuses differing pre-existing .template-new sidecar" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SIDE" bash "$CAND/scripts/install-cos.sh" >"$WORK/side.log" 2>&1 && [ "$(sha "$F_SIDE/AGENTS.md.template-new")" = "$s_side" ]'

# 7b (R2-9). Symlinked ancestor of TARGET_DIR refused before any write
mkdir -p "$WORK/real-parent/child"
ln -s "$WORK/real-parent" "$WORK/sym-parent"
chk "install refuses target beneath symlinked parent ancestor" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$WORK/sym-parent/child" bash "$CAND/scripts/install-cos.sh" >"$WORK/sym_anc.log" 2>&1 && [ ! -e "$WORK/real-parent/child/.cos" ]'

# 7c (R2-6). Truncated 1-row stamp refused by --update
F_TRUNC="$WORK/trunc-home"
mkdir -p "$F_TRUNC" && git -C "$F_TRUNC" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_TRUNC" bash "$CAND/scripts/install-cos.sh" >"$WORK/tr_i.log" 2>&1
head -n 2 "$F_TRUNC/.cos/cos-manifest.txt" > "$F_TRUNC/.cos/cos-manifest.txt.tmp" && mv "$F_TRUNC/.cos/cos-manifest.txt.tmp" "$F_TRUNC/.cos/cos-manifest.txt"
chk "--update refuses truncated 1-row stamp" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_TRUNC" bash "$RB/scripts/install-cos.sh" --update >"$WORK/tr_u.log" 2>&1'

# 7d (R2-7). User negation rule `!holds.json` after managed .gitignore block fails preflight with zero mutation
F_NEG="$WORK/neg-gi"
mkdir -p "$F_NEG" && git -C "$F_NEG" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NEG" bash "$CAND/scripts/install-cos.sh" >"$WORK/neg_i.log" 2>&1
s_neg_claude="$(sha "$F_NEG/CLAUDE.md")"
printf '\n!holds.json\n' >> "$F_NEG/.gitignore"
chk "--update refuses when user .gitignore negation exposes holds.json" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_NEG" bash "$RB/scripts/install-cos.sh" --update >"$WORK/neg_u.log" 2>&1 && [ "$(sha "$F_NEG/CLAUDE.md")" = "$s_neg_claude" ]'

# 7e (R2-3). Read-only destination fails preflight with zero mutation; simulated interrupted update recovers via --rollback
F_RO="$WORK/ro-home"
mkdir -p "$F_RO" && git -C "$F_RO" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_RO" bash "$CAND/scripts/install-cos.sh" >"$WORK/ro_i.log" 2>&1
s_ro_claude="$(sha "$F_RO/CLAUDE.md")"
s_ro_agents="$(sha "$F_RO/AGENTS.md")"
if [ "$(id -u)" -ne 0 ]; then
  chmod 444 "$F_RO/CLAUDE.md"
  chk "--update preflight refuses read-only CLAUDE.md with zero mutations" \
    '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_RO" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ro_u.log" 2>&1 && [ "$(sha "$F_RO/AGENTS.md")" = "$s_ro_agents" ]'
  chmod 644 "$F_RO/CLAUDE.md"
fi
# Simulate interrupted mid-flight update (only CLAUDE.md written, status IN_PROGRESS) -> rollback recovers cleanly!
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_RO" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ro_u2.log" 2>&1
BACKUP_RO="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/ro_u2.log")"
printf 'IN_PROGRESS\n' > "$BACKUP_RO/update-status.txt"
rm -f "$F_RO/cos/profile/RELEASE_B_NOTE.md"
chk "simulated interrupted update recovers cleanly via --rollback" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_RO" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_RO" >"$WORK/ro_rb.log" 2>&1 && [ "$(sha "$F_RO/CLAUDE.md")" = "$s_ro_claude" ]'

# 7f (R2-5 & R2-8). Doctor catches individually linked skill dir, syntax error in cos/dependencies.py, missing relative import, and works with relative PLUGIN_DIR
F_D2="$WORK/doc2-neg"
mkdir -p "$F_D2" && git -C "$F_D2" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/install-cos.sh" >"$WORK/d2_i.log" 2>&1
REL_CAND="$(python3 -B -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$CAND" "$WORK")"
chk "doctor succeeds cleanly with relative CLAUDE_PLUGIN_ROOT" \
  '(cd "$WORK" && CLAUDE_PLUGIN_ROOT="$REL_CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh") >"$WORK/d2_rel.log" 2>&1'
mkdir -p "$WORK/ext-skill" "$F_D2/.agents/skills"
cp "$F_D2/cos/profile/procedures/intake-and-routing.md" "$WORK/ext-skill/SKILL.md"
ln -s "$WORK/ext-skill" "$F_D2/.agents/skills/linked-skill"
chk "doctor catches COS procedure inside individually linked skill directory" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d2_link.log" 2>&1'
rm -rf "$F_D2/.agents"
printf '\ndef broken(:\n' >> "$F_D2/cos/dependencies.py"
chk "doctor catches syntax error in cos/dependencies.py (even independent of pydantic)" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d2_syn.log" 2>&1'
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
printf '\nfrom .nonexistent_rel_mod import x\n' >> "$F_D2/cos/effects.py"
chk "doctor catches broken relative import in cos/effects.py" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d2_relimp.log" 2>&1'

# 8. Round 3 hardening controls (R2-3, R2-5, R2-6, R2-7, R2-9)
# 8a (R2-5). Doctor rejects `from cos import ghost`, `from ..cos import effects`, `from .effects import missing_name`, and `from . import missing_sibling`
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
for bad_imp in \
  "from cos import ghost" \
  "from ..cos import effects" \
  "from .effects import missing_name"; do
  printf '\n%s\n' "$bad_imp" >> "$F_D2/cos/dependencies.py"
  chk "doctor catches broken internal import ($bad_imp)" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d3_imp.log" 2>&1'
  cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
done
printf '\nfrom . import missing_sibling\n' >> "$F_D2/cos/__init__.py"
chk "doctor catches self-referential missing sibling in cos/__init__.py" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d3_init.log" 2>&1'
cp "$CAND/template/cos/__init__.py" "$F_D2/cos/__init__.py"

# 8b (R2-6). 16-of-24 truncated legacy stamp refused by --update; bad cos-manifest.sha256 count rejected by doctor
F_LEG="$WORK/leg-trunc"
mkdir -p "$F_LEG" && git -C "$F_LEG" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_LEG" bash "$CAND/scripts/install-cos.sh" >"$WORK/leg_i.log" 2>&1
rm -f "$F_LEG/.cos/cos-manifest.sha256"
head -n 17 "$F_LEG/.cos/cos-manifest.txt" > "$F_LEG/.cos/cos-manifest.txt.tmp" && mv "$F_LEG/.cos/cos-manifest.txt.tmp" "$F_LEG/.cos/cos-manifest.txt"
chk "--update refuses 16-of-24 truncated legacy stamp omitting on-disk cos/*.py" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_LEG" bash "$RB/scripts/install-cos.sh" --update >"$WORK/leg_u.log" 2>&1'
cp "$CAND/template/cos-manifest.txt" "$F_LEG/.cos/cos-manifest.txt"
printf '%s\t999\n' "$(sha "$F_LEG/.cos/cos-manifest.txt")" > "$F_LEG/.cos/cos-manifest.sha256"
chk "doctor rejects mismatched row count in .cos/cos-manifest.sha256" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_LEG" bash "$CAND/scripts/doctor.sh" >"$WORK/leg_d.log" 2>&1'

# 8c (R2-7). Nested .cos/.gitignore `!backups/`, tracked holds.json, and rollback after missing .gitignore
F_NEST="$WORK/nest-gi"
mkdir -p "$F_NEST" && git -C "$F_NEST" init -q && git -C "$F_NEST" config user.email t@t && git -C "$F_NEST" config user.name t
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NEST" bash "$CAND/scripts/install-cos.sh" >"$WORK/ng_i.log" 2>&1
printf '!backups/\n' > "$F_NEST/.cos/.gitignore"
chk "--update refuses nested .cos/.gitignore exposing backups" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_NEST" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ng_u1.log" 2>&1'
rm -f "$F_NEST/.cos/.gitignore"
printf '{}\n' > "$F_NEST/holds.json"
git -C "$F_NEST" add -f holds.json
chk "--update refuses already-tracked holds.json in git index" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_NEST" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ng_u2.log" 2>&1'
chk "doctor fails on already-tracked holds.json in git index" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NEST" bash "$CAND/scripts/doctor.sh" >"$WORK/ng_d.log" 2>&1'
git -C "$F_NEST" rm -qf --cached holds.json && rm -f "$F_NEST/holds.json"
rm -f "$F_NEST/.gitignore"
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_NEST" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ng_u3.log" 2>&1
BACKUP_NG="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/ng_u3.log")"
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NEST" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_NG" >"$WORK/ng_rb.log" 2>&1
chk "rollback after missing-.gitignore update keeps .cos/backups/ ignored in git status" \
  'vis="$(git -C "$F_NEST" ls-files --others --exclude-standard -- .cos/backups)" && [ -z "$vis" ]'

# 8d (R2-9). Parent-traversal path `link/../wrong` rejected before normalization
mkdir -p "$WORK/real-a" "$WORK/wrong-b"
ln -s "$WORK/real-a" "$WORK/link-a"
chk "install refuses parent-traversal target link-a/../wrong-b" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$WORK/link-a/../wrong-b" bash "$CAND/scripts/install-cos.sh" >"$WORK/trav.log" 2>&1 && [ ! -e "$WORK/wrong-b/.cos" ]'

# 8e (R2-3). Non-searchable cos/ dir rejected before any write; atomic copy under ulimit -f leaves target recoverable
if [ "$(id -u)" -ne 0 ]; then
  F_NOX="$WORK/nox-dir"
  mkdir -p "$F_NOX/cos"
  chmod 600 "$F_NOX/cos"
  chk "fresh install refuses non-searchable cos/ dir before writing AGENTS.md" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NOX" bash "$CAND/scripts/install-cos.sh" >"$WORK/nox.log" 2>&1 && [ ! -e "$F_NOX/AGENTS.md" ]'
  chmod 700 "$F_NOX/cos"
fi
# Real mid-copy interruption via ulimit -f (atomic stage-verify-rename keeps destination intact & rollback recovers)
F_ULIM="$WORK/ulim-home"
mkdir -p "$F_ULIM" && git -C "$F_ULIM" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_ULIM" bash "$CAND/scripts/install-cos.sh" >"$WORK/ul_i.log" 2>&1
s_ul_claude="$(sha "$F_ULIM/CLAUDE.md")"
RB_BIG="$WORK/release-b-big"
cp -R "$RB" "$RB_BIG"
python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_text("# big\n" + "x" * 20000 + "\n", encoding="utf-8")' "$RB_BIG/template/CLAUDE.md"
python3 -B - "$RB_BIG/template" "$RB_BIG/template/cos-manifest.txt" <<'PY'
import hashlib, os, sys
tpl, out = sys.argv[1:3]
rows = []
for d, dirs, files in os.walk(tpl):
    dirs.sort()
    for n in sorted(files):
        full = os.path.join(d, n)
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        if rel == "cos-manifest.txt":
            continue
        rows.append(f"{rel}\t{hashlib.sha256(open(full, 'rb').read()).hexdigest()}\n")
with open(out, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("# cos-manifest — big\n")
    fh.writelines(sorted(rows))
PY
( ulimit -f 8 && CLAUDE_PLUGIN_ROOT="$RB_BIG" CLAUDE_PROJECT_DIR="$F_ULIM" bash "$RB_BIG/scripts/install-cos.sh" --update ) >"$WORK/ul_u.log" 2>&1 || true
BACKUP_UL="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/ul_u.log")"
chk "mid-copy ulimit-interrupted update leaves CLAUDE.md uncorrupted and recovers cleanly via --rollback" \
  '[ -n "$BACKUP_UL" ] && [ "$(sha "$F_ULIM/CLAUDE.md")" = "$s_ul_claude" ] && CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_ULIM" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_UL" >"$WORK/ul_rb.log" 2>&1 && CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_ULIM" bash "$CAND/scripts/doctor.sh" >"$WORK/ul_doc.log" 2>&1'

# 9. Round 4 hardening controls (R2-3 0444 multi-file, R2-5 runtime bindings, R2-6 30-digit count, R2-7 nested probe bypass & rollback exclude, R2-9 newline CWD, uv.lock)
# 9a. Tracked uv.lock does NOT block --update or doctor
F_UV="$WORK/uv-lock-repo"
mkdir -p "$F_UV" && git -C "$F_UV" init -q && git -C "$F_UV" config user.email t@t && git -C "$F_UV" config user.name t
printf 'version = 1\n' > "$F_UV/uv.lock"
git -C "$F_UV" add -f uv.lock && git -C "$F_UV" commit -qm uvlock
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_UV" bash "$CAND/scripts/install-cos.sh" >"$WORK/uv_i.log" 2>&1
chk "tracked uv.lock allowed by --update and doctor" \
  'CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_UV" bash "$RB/scripts/install-cos.sh" --update >"$WORK/uv_u.log" 2>&1 && CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_UV" bash "$RB/scripts/doctor.sh" >"$WORK/uv_d.log" 2>&1'

# 9b (R2-7). Nested .cos/.gitignore that un-ignores backups/ and only ignores backups/probe fails preflight
printf '!backups/\nbackups/probe\n' > "$F_UV/.cos/.gitignore"
chk "--update refuses nested .cos/.gitignore ignoring only backups/probe while exposing timestamped backups" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_UV" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/uv_nest.log" 2>&1'
rm -f "$F_UV/.cos/.gitignore"

# 9c (R2-3). Multi-file update with 0444 AGENTS.md + oversized CLAUDE.md under ulimit -f recovers cleanly via --rollback
F_RO444="$WORK/ro444-home"
mkdir -p "$F_RO444" && git -C "$F_RO444" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_RO444" bash "$CAND/scripts/install-cos.sh" >"$WORK/r4_i.log" 2>&1
s_r4_agents="$(sha "$F_RO444/AGENTS.md")"
s_r4_claude="$(sha "$F_RO444/CLAUDE.md")"
RB_RO="$WORK/release-b-ro444"
cp -R "$RB_BIG" "$RB_RO"
s_r4_agents_new="$(sha "$RB_RO/template/AGENTS.md")"
chmod 444 "$RB_RO/template/AGENTS.md"
u_rc=0
( ulimit -f 8 && CLAUDE_PLUGIN_ROOT="$RB_RO" CLAUDE_PROJECT_DIR="$F_RO444" bash "$RB_RO/scripts/install-cos.sh" --update ) >"$WORK/r4_u.log" 2>&1 || u_rc=$?
BACKUP_R4="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/r4_u.log")"
chk "multi-file 0444+ulimit update fails mid-flight with AGENTS.md landed writable and CLAUDE.md intact" \
  '[ "$u_rc" -ne 0 ] && [ -n "$BACKUP_R4" ] && [ "$(tr -d "\r\n" < "$BACKUP_R4/update-status.txt")" = "IN_PROGRESS" ] && [ "$(sha "$F_RO444/AGENTS.md")" = "$s_r4_agents_new" ] && [ -w "$F_RO444/AGENTS.md" ] && [ "$(sha "$F_RO444/CLAUDE.md")" = "$s_r4_claude" ]'
chk "multi-file 0444+ulimit interrupted update recovers cleanly via --rollback" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_RO444" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_R4" >"$WORK/r4_rb.log" 2>&1 && [ "$(sha "$F_RO444/AGENTS.md")" = "$s_r4_agents" ] && [ "$(sha "$F_RO444/CLAUDE.md")" = "$s_r4_claude" ]'
chmod 644 "$RB_RO/template/AGENTS.md"

# 9d (R2-9). Working directory with embedded newline + `--target .` refused cleanly
NL_PREF="$WORK/nlpref"
NL_DIR="$WORK/nlpref"$'\n'"suffix"
mkdir -p "$NL_PREF" "$NL_DIR"
chk "relative --target . from CWD containing embedded newline is refused without touching sibling" \
  '! (cd "$NL_DIR" && CLAUDE_PLUGIN_ROOT="$CAND" bash "$CAND/scripts/install-cos.sh" --target .) >"$WORK/nl.log" 2>&1 && [ ! -e "$NL_PREF/.cos" ]'

# 9e (R2-6). 30-digit row count in .cos/cos-manifest.sha256 rejected cleanly without bash integer error
printf '%s\t123456789012345678901234567890\n' "$(sha "$F_LEG/.cos/cos-manifest.txt")" > "$F_LEG/.cos/cos-manifest.sha256"
chk "doctor rejects 30-digit row count in .cos/cos-manifest.sha256 cleanly" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_LEG" bash "$CAND/scripts/doctor.sh" >"$WORK/leg_30.log" 2>&1 && ! grep -q "integer expression expected" "$WORK/leg_30.log"'

# 9f (R2-5). Doctor rejects annotation-only, TYPE_CHECKING/aliased-TC/inverted-else/shadowed-TC bindings; accepts valid TC & inverted-TC consumers
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
printf '\nfrom typing import TYPE_CHECKING\nfrom typing import TYPE_CHECKING as TC\nann_only_val: int\nif TYPE_CHECKING:\n    tc_only_val = 1\nif TC:\n    tc_alias_val = 1\nif not TC:\n    pass\nelse:\n    tc_else_val = 1\ndel_val = 1\ndel del_val\n' >> "$F_D2/cos/dependencies.py"
for bad_bind in \
  "from .dependencies import ann_only_val" \
  "from .dependencies import tc_only_val" \
  "from .dependencies import tc_alias_val" \
  "from .dependencies import tc_else_val" \
  "from .dependencies import del_val"; do
  bad_member="${bad_bind##* }"
  printf '\n%s\n' "$bad_bind" >> "$F_D2/cos/effects.py"
  chk "doctor rejects non-runtime binding ($bad_bind)" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d4_bind.log" 2>&1 && grep -qF "unresolved relative member ${bad_member}" "$WORK/d4_bind.log"'
  cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
done
# Shadowed parameter TC in function must be treated as runtime import -> FAIL
printf '\nfrom typing import TYPE_CHECKING as TC\ndef _shadow(TC):\n    if TC:\n        from .dependencies import tc_only_val\n' >> "$F_D2/cos/effects.py"
chk "doctor rejects shadowed-TC parameter runtime import" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d6_shadow.log" 2>&1 && grep -qF "unresolved relative member tc_only_val" "$WORK/d6_shadow.log"'
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
# Valid guarded consumer (both `if TYPE_CHECKING:` and `if not TC: ... else:`) -> PASS
printf '\nfrom typing import TYPE_CHECKING\nfrom typing import TYPE_CHECKING as TC\nif TYPE_CHECKING:\n    from .dependencies import tc_only_val, tc_alias_val\nif not TC:\n    pass\nelse:\n    from .dependencies import tc_else_val\n' >> "$F_D2/cos/effects.py"
chk "doctor accepts TYPE_CHECKING and inverted-TC guarded consumers" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/d5_tc_ok.log" 2>&1'
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"

# 9g. Tracked AND unignored COS-derived locks (holds.lock, quarantine.lock, enrollments.local.lock) rejected by both --update and doctor
for cos_lock in holds.lock quarantine.lock enrollments.local.lock; do
  : > "$F_UV/$cos_lock"
  git -C "$F_UV" add -f "$cos_lock"
  chk "--update refuses tracked COS lock ($cos_lock)" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_UV" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/cl_u.log" 2>&1'
  chk "doctor fails on tracked COS lock ($cos_lock)" \
    '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_UV" bash "$RB/scripts/doctor.sh" >"$WORK/cl_d.log" 2>&1'
  git -C "$F_UV" rm -qf --cached "$cos_lock" && rm -f "$F_UV/$cos_lock"
done
printf '\n!enrollments.local.lock\n' >> "$F_UV/.gitignore"
chk "--update refuses negated !enrollments.local.lock" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_UV" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/cl_neg_u.log" 2>&1'
chk "doctor fails on negated !enrollments.local.lock" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_UV" bash "$RB/scripts/doctor.sh" >"$WORK/cl_neg_d.log" 2>&1'
sed -i '/^!enrollments\.local\.lock$/d' "$F_UV/.gitignore"

# 9h. Selective ignore exposing ONLY backed-up AGENTS.md.template-new fails BOTH --update and --rollback (naming the sidecar!)
F_SEL="$WORK/sel-backup"
mkdir -p "$F_SEL" && git -C "$F_SEL" init -q && git -C "$F_SEL" config user.email t@t && git -C "$F_SEL" config user.name t
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SEL" bash "$CAND/scripts/install-cos.sh" >"$WORK/sel_i.log" 2>&1
printf '\nlocal edit\n' >> "$F_SEL/AGENTS.md"
printf 'old sidecar\n' > "$F_SEL/AGENTS.md.template-new"
cat > "$F_SEL/.cos/.gitignore" <<'EOF'
!backups/
backups/probe
!backups/*/
backups/*/*
!backups/*/files/
backups/*/files/*
backups/*/files/.cos/
!backups/*/files/AGENTS.md.template-new
EOF
chk "--update refuses selective ignore exposing ONLY backed-up AGENTS.md.template-new" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_SEL" bash "$RB/scripts/install-cos.sh" --update >"$WORK/sel_u.log" 2>&1 && grep -qF "files/AGENTS.md.template-new" "$WORK/sel_u.log" && ! grep -qF "backups/probe" "$WORK/sel_u.log"'
rm -f "$F_SEL/.cos/.gitignore"
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_SEL" bash "$RB/scripts/install-cos.sh" --update >"$WORK/sel_u_ok.log" 2>&1
BACKUP_SEL="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/sel_u_ok.log")"
cat > "$F_SEL/.cos/.gitignore" <<'EOF'
!backups/
backups/probe
!backups/*/
backups/*/*
!backups/*/files/
backups/*/files/*
backups/*/files/.cos/
!backups/*/files/AGENTS.md.template-new
EOF
chk "--rollback refuses when selective ignore exposes existing backed-up AGENTS.md.template-new" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SEL" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SEL" >"$WORK/sel_rb.log" 2>&1 && grep -qF "files/AGENTS.md.template-new" "$WORK/sel_rb.log"'
rm -f "$F_SEL/.cos/.gitignore"

# 9i. Damaged Git index fails closed in --update, --rollback, and doctor (never treated as clean!)
F_BADIDX="$WORK/bad-idx"
mkdir -p "$F_BADIDX" && git -C "$F_BADIDX" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_BADIDX" bash "$CAND/scripts/install-cos.sh" >"$WORK/bi_i.log" 2>&1
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_BADIDX" bash "$RB/scripts/install-cos.sh" --update >"$WORK/bi_u0.log" 2>&1
BACKUP_BI="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/bi_u0.log")"
printf 'CORRUPT_GIT_INDEX' > "$F_BADIDX/.git/index"
chk "--update fails closed on damaged Git index" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_BADIDX" bash "$CAND/scripts/install-cos.sh" --update >"$WORK/bi_u.log" 2>&1'
chk "--rollback fails closed on damaged Git index without advancing update-status" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_BADIDX" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_BI" >"$WORK/bi_rb.log" 2>&1 && [ "$(tr -d "\r\n" < "$BACKUP_BI/update-status.txt")" = "COMMITTED" ]'
chk "doctor fails closed on damaged Git index" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_BADIDX" bash "$RB/scripts/doctor.sh" >"$WORK/bi_d.log" 2>&1'

# 10. Round 7 & 8 hardening controls (M1 backup isolation/symlinks/newlines, M3 sound lexical scope, M4 relative excludesFile)
# 10a (M1). Fresh install isolates ONLY .cos/backups/old/files/CLAUDE.md; symlink/newline entries in .cos/backups/ rejected;
# rollback rejects symlinked root .gitignore (pointing to VALID ignore rules!) naming "symlink"; legacy rollback probes absent status
F_M1="$WORK/r7-m1"
mkdir -p "$F_M1/.cos/backups/old/files" && git -C "$F_M1" init -q
: > "$F_M1/.cos/backups/old/files/CLAUDE.md"
cat > "$F_M1/.cos/.gitignore" <<'EOF'
!backups/
backups/probe
!backups/*/
backups/*/*
!backups/*/files/
backups/*/files/*
!backups/old/files/CLAUDE.md
EOF
chk "fresh install refuses exposing ONLY existing .cos/backups/old/files/CLAUDE.md" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" >"$WORK/m1_fi.log" 2>&1 && grep -qF "backups/old/files/CLAUDE.md" "$WORK/m1_fi.log" && ! grep -qF "backups/probe" "$WORK/m1_fi.log"'
rm -f "$F_M1/.cos/.gitignore"
ln -s /dev/null "$F_M1/.cos/backups/old/sym-entry"
chk "fresh install refuses symlink inside .cos/backups/" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" >"$WORK/m1_bsym.log" 2>&1 && grep -qiF "symlink" "$WORK/m1_bsym.log"'
rm -f "$F_M1/.cos/backups/old/sym-entry"
: > "$F_M1/.cos/backups/old/bad"$'\n'"name"
chk "fresh install refuses newline-named file inside .cos/backups/" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" >"$WORK/m1_bnl.log" 2>&1 && grep -qiF "newline" "$WORK/m1_bnl.log"'
rm -rf "$F_M1/.cos"
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" >"$WORK/m1_i.log" 2>&1
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_M1" bash "$RB/scripts/install-cos.sh" --update >"$WORK/m1_u.log" 2>&1
BACKUP_M1="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/m1_u.log")"
cp "$F_M1/.gitignore" "$WORK/m1-ext-gi"
mv "$F_M1/.gitignore" "$WORK/m1-orig-gi"
ln -s "$WORK/m1-ext-gi" "$F_M1/.gitignore"
chk "--rollback refuses symlinked root .gitignore (even with valid ignore rules) naming symlink" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_M1" >"$WORK/m1_sym.log" 2>&1 && grep -qiF "symlink" "$WORK/m1_sym.log" && [ "$(tr -d "\r\n" < "$BACKUP_M1/update-status.txt")" = "COMMITTED" ]'
rm -f "$F_M1/.gitignore" && mv "$WORK/m1-orig-gi" "$F_M1/.gitignore"
rm -f "$BACKUP_M1/update-status.txt"
cat > "$F_M1/.cos/.gitignore" <<'EOF'
!backups/
backups/probe
!backups/*/
backups/*/*
!backups/*/update-status.txt
EOF
chk "legacy rollback (absent update-status.txt) refuses when selective negation exposes update-status.txt" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_M1" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_M1" >"$WORK/m1_leg.log" 2>&1 && [ ! -e "$BACKUP_M1/update-status.txt" ]'
rm -f "$F_M1/.cos/.gitignore"

# 10b (M4). Target core.ignoreCase=true + `!HOLDS.lock` refused; relative core.excludesFile matches absolute behavior on update & rollback
F_IC="$WORK/r7-ic"
mkdir -p "$F_IC" && git -C "$F_IC" init -q
git -C "$F_IC" config core.ignoreCase true
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_IC" bash "$CAND/scripts/install-cos.sh" >"$WORK/ic_i.log" 2>&1
printf '\n!HOLDS.lock\n' >> "$F_IC/.gitignore"
chk "--update refuses !HOLDS.lock when target has core.ignoreCase=true" \
  '! CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_IC" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ic_u.log" 2>&1'

F_EX="$WORK/r8-ex"
mkdir -p "$F_EX" && git -C "$F_EX" init -q
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_EX" bash "$CAND/scripts/install-cos.sh" >"$WORK/ex_i.log" 2>&1
cp "$F_EX/.gitignore" "$F_EX/private.rules"
printf '# minimal root ignore (relies on relative core.excludesFile)\n' > "$F_EX/.gitignore"
s_ex_gi_pre="$(sha "$F_EX/.gitignore")"
git -C "$F_EX" config core.excludesFile private.rules
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_EX" bash "$RB/scripts/install-cos.sh" --update >"$WORK/ex_u.log" 2>&1
BACKUP_EX="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/ex_u.log")"
# Rollback MUST refuse when core.excludesFile points at .gitignore, missing/../private.rules, private.rules/, or empty override
for bad_ex in ".gitignore" "missing/../private.rules" "private.rules/" ""; do
  git -C "$F_EX" config core.excludesFile "$bad_ex"
  chk "--rollback refuses deceptive core.excludesFile ($bad_ex)" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_EX" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_EX" >"$WORK/ex_bad.log" 2>&1'
done
git -C "$F_EX" config core.excludesFile private.rules
chk "relative core.excludesFile backs up original .gitignore and allows rollback restoring it" \
  '[ -n "$BACKUP_EX" ] && CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_EX" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_EX" >"$WORK/ex_rb.log" 2>&1 && [ "$(sha "$F_EX/.gitignore")" = "$s_ex_gi_pre" ]'

# Non-Git target still rejects symlink & FIFO inside .cos/backups/
F_NONGIT="$WORK/r9-nongit"
mkdir -p "$F_NONGIT/.cos/backups/old"
ln -s /dev/null "$F_NONGIT/.cos/backups/old/sym"
chk "non-Git fresh install refuses symlink inside .cos/backups/" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NONGIT" bash "$CAND/scripts/install-cos.sh" >"$WORK/ng_sym.log" 2>&1 && grep -qiF "symlink" "$WORK/ng_sym.log"'
rm -f "$F_NONGIT/.cos/backups/old/sym"
mkfifo "$F_NONGIT/.cos/backups/old/pipe"
chk "non-Git fresh install refuses FIFO inside .cos/backups/" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_NONGIT" bash "$CAND/scripts/install-cos.sh" >"$WORK/ng_fifo.log" 2>&1'
rm -rf "$F_NONGIT/.cos"

# 10c (M3). Sound lexical scoping & producer/consumer separation (asserting exact unresolved-member diagnostic!)
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
printf '\nfrom typing import TYPE_CHECKING\nif TYPE_CHECKING:\n    tc_only_r7 = 1\n' >> "$F_D2/cos/dependencies.py"
for case_code in \
  $'from typing import TYPE_CHECKING as TC\ndef _loop():\n    for TC in [1]:\n        if TC:\n            from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\ndef _cond(flag):\n    if flag:\n        TC = True\n    if TC:\n        from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\nTC = True\nif TC:\n    from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\ndef _late():\n    if TC:\n        from .dependencies import tc_only_r7\nTC = True' \
  $'from typing import TYPE_CHECKING as TC\nif (TC := True):\n    from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\nfor _ in []:\n    from typing import TYPE_CHECKING as TC2\nif TC2:\n    from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\nmatch 1:\n    case TC:\n        if TC:\n            from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\ntry:\n    pass\nexcept Exception as TC:\n    if TC:\n        from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\n_, *TC = 1, 2\nif TC:\n    from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\ndef _defwal(x=(TC := True)):\n    pass\nif TC:\n    from .dependencies import tc_only_r7' \
  $'def _outer():\n    from typing import TYPE_CHECKING as TC\n    def _inner():\n        global TC\n        if TC:\n            from .dependencies import tc_only_r7' \
  $'class _OuterC:\n    from typing import TYPE_CHECKING as TC\n    class _InnerC:\n        if TC:\n            from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\nfrom os import *\nif TC:\n    from .dependencies import tc_only_r7' \
  $'from typing import TYPE_CHECKING as TC\ntry:\n    pass\nexcept* ValueError as TC:\n    if TC:\n        from .dependencies import tc_only_r7' \
  $'import typing as _t_mut\n_t_mut.TYPE_CHECKING = True\nif _t_mut.TYPE_CHECKING:\n    from .dependencies import tc_only_r7' \
  $'import typing as _t_mut2\nsetattr(_t_mut2, "TYPE_CHECKING", True)\nif _t_mut2.TYPE_CHECKING:\n    from .dependencies import tc_only_r7'; do
  printf '\n%s\n' "$case_code" >> "$F_D2/cos/effects.py"
  chk "doctor rejects unsound TYPE_CHECKING alias case with unresolved-member diagnostic" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r8_neg.log" 2>&1 && grep -qF "unresolved relative member tc_only_r7" "$WORK/r8_neg.log"'
  cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
done
if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)'; then
  for py312_case in \
    $'from typing import TYPE_CHECKING as TC\ntype TC = bool\nif TC:\n    from .dependencies import tc_only_r7' \
    $'from typing import TYPE_CHECKING as TC\ndef _gen_fn[TC]():\n    if TC:\n        from .dependencies import tc_only_r7' \
    $'from typing import TYPE_CHECKING as TC\nclass _GenCls[TC]:\n    if TC:\n        from .dependencies import tc_only_r7' \
    $'from typing import TYPE_CHECKING as TC\nclass _GenClsM[TC]:\n    def m(self):\n        if TC:\n            from .dependencies import tc_only_r7'; do
    printf '\n%s\n' "$py312_case" >> "$F_D2/cos/effects.py"
    chk "doctor rejects Python 3.12 type-alias / generic type_param shadowing of TC" \
      '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r11_py312.log" 2>&1 && grep -qF "unresolved relative member tc_only_r7" "$WORK/r11_py312.log"'
    cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
  done
fi
# Producer soundness: invalidated TC guard, except/except* cleanup, try-delete-then-fail, class-body global delete,
# with suppress(), staticmethod/conditional/bare-decorator/nested-class-in-fn/eager-annotation global deletes,
# AND positive controls for uncalled @staticmethod and uncalled method followed by len([])!
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
# Note: strip `from __future__ import annotations` from the temporary copy so eager annotation cases are exercised!
sed -i '/^from __future__ import annotations$/d' "$F_D2/cos/dependencies.py"
printf '\nfrom contextlib import suppress\nfrom typing import TYPE_CHECKING as TC\nif TC:\n    tc_promoted = 1\nTC = True\ntoken_exc = 1\ntry:\n    raise ValueError()\nexcept ValueError as token_exc:\n    pass\ntoken_excstar = 1\ntry:\n    raise ExceptionGroup("g", [ValueError()])\nexcept* ValueError as token_excstar:\n    pass\ntoken_del_retry = 1\ntry:\n    del token_del_retry\n    token_del_retry = 1 / 0\nexcept Exception:\n    pass\ntoken_cls_del = 1\nclass _ClsDel:\n    global token_cls_del\n    try:\n        raise ValueError()\n    except ValueError as token_cls_del:\n        pass\nwith suppress(Exception):\n    raise RuntimeError()\n    token_with_sup = 1\ntoken_with_del = 1\nwith suppress(Exception):\n    del token_with_del\n    raise RuntimeError()\nclass _StaticDrop:\n    @staticmethod\n    def drop():\n        global token_static_drop\n        del token_static_drop\ntoken_static_drop = 1\n_StaticDrop.drop()\nif True:\n    def _cond_drop():\n        global token_cond_drop\n        del token_cond_drop\ntoken_cond_drop = 1\n_cond_drop()\ndef _dec_drop(fn):\n    global token_dec_drop\n    del token_dec_drop\n    return fn\ntoken_dec_drop = 1\n@_dec_drop\ndef _decorated_fn():\n    pass\ndef _fn_with_inner_cls():\n    class _Inner:\n        global token_fn_cls_drop\n        del token_fn_cls_drop\ntoken_fn_cls_drop = 1\n_fn_with_inner_cls()\ndef _ann_drop():\n    global token_fn_ann_drop\n    del token_fn_ann_drop\n    return int\ntoken_fn_ann_drop = 1\ndef _f_eager_ann(x: _ann_drop()):\n    pass\ndef _ann_assign_drop():\n    global token_ann_assign_drop\n    del token_ann_assign_drop\n    return int\ntoken_ann_assign_drop: _ann_assign_drop() = 1\ntoken_uncalled_ok = 1\ntoken_uncalled_static_ok = 1\nclass _UncalledDrop:\n    @staticmethod\n    def drop_static():\n        global token_uncalled_static_ok\n        del token_uncalled_static_ok\n    def drop(self):\n        global token_uncalled_ok\n        del token_uncalled_ok\n_unused_len = len([])\n' >> "$F_D2/cos/dependencies.py"
for prod_sym in tc_promoted token_exc token_excstar token_del_retry token_cls_del token_with_sup token_with_del token_static_drop token_cond_drop token_dec_drop token_fn_cls_drop token_fn_ann_drop token_ann_assign_drop; do
  printf '\nfrom .dependencies import %s\n' "$prod_sym" >> "$F_D2/cos/effects.py"
  chk "doctor refuses runtime import of non-guaranteed producer symbol ($prod_sym)" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r13_prod.log" 2>&1 && grep -qF "unresolved relative member ${prod_sym}" "$WORK/r13_prod.log"'
  cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
done
printf '\nfrom .dependencies import token_uncalled_ok, token_uncalled_static_ok\n' >> "$F_D2/cos/effects.py"
chk "doctor accepts symbols only deleted by uncalled @staticmethod or uncalled method followed by len([])" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r13_uncalled_ok.log" 2>&1'
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"

# 10c-2 (Round 14–18). Isolated producer module tests (zero contamination from cos/dependencies.py!) with paired positive controls
# Positive control A (with `from __future__ import annotations`): postponed class annotation, keep() alongside unrelated method/nested keep, @lru_cache, Safe.same_name(), unconsumed GeneratorExp
cat > "$F_D2/cos/_r18_probe.py" <<'PY'
from __future__ import annotations
from functools import lru_cache

def _r14_drop():
    global tok_r14_ok
    del tok_r14_ok
    return int

def _r14_keep():
    return 1

def _r16_uncalled_outer():
    def _r14_keep():
        global tok_r14_ok
        del tok_r14_ok

class _R14Evil:
    @staticmethod
    def same_name():
        global tok_r14_ok
        del tok_r14_ok
    def _r14_keep(self):
        global tok_r14_ok
        del tok_r14_ok

class _R14Safe:
    @staticmethod
    def same_name():
        return 1

tok_r14_ok = 1

class _R14Postponed:
    x: _r14_drop() = 1

_r14_keep()

@lru_cache(maxsize=2)
def _r14_cached():
    return 1

_R14Safe.same_name()
_r17_unconsumed_gen = (_r14_drop() for _ in [1])
PY
printf '\nfrom ._r18_probe import tok_r14_ok\n' >> "$F_D2/cos/effects.py"
chk "doctor preserves valid export across postponed class annotation, keep(), @lru_cache, Safe.same_name(), and unconsumed GeneratorExp" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r14_pos.log" 2>&1'
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"

# Positive control B (WITHOUT future annotations): called function with local variable annotation must NOT evaluate annotation
cat > "$F_D2/cos/_r18_probe.py" <<'PY'
def _r15_drop():
    global tok_r15_local_ann
    del tok_r15_local_ann
    return int

def _r15_fn_with_local_ann():
    y: _r15_drop() = 1
    return y

tok_r15_local_ann = 1
_r15_fn_with_local_ann()
PY
printf '\nfrom ._r18_probe import tok_r15_local_ann\n' >> "$F_D2/cos/effects.py"
chk "doctor preserves valid export when called function has local AnnAssign annotation (without future annotations)" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r15_local_ann_ok.log" 2>&1'
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"

# Paired positive control C (isolated, WITH an uncalled deleting callable & unconsumed deleting genexp so analysis is NOT bypassed!):
for r18_pos in \
  $'def _p_unused_drop():\n    global tok_r18_pos\n    del tok_r18_pos\nclass _P0:\n    def __len__(self):\n        return 0\n_i = _P0()\ntok_r18_pos = 1\nlen(_i)' \
  $'def _p_unused_drop():\n    global tok_r18_pos\n    del tok_r18_pos\n_p_unused_ge = (_p_unused_drop() for _ in [1])\ndef _p_ok():\n    return 1\ndef _p_del_other():\n    global _p_second\n    del _p_second\n    return 1\n_p_second = 1\ntok_r18_pos = 1\n_px, = (_p_ok() for _ in [1])\n(_px2,), *_py = ((_p_ok() for _ in [1]), 2)\n_pl = [*(_p_ok() for _ in [1])]\n_plist = list((_p_ok() for _ in [1]))\n_plist2 = list(_p_del_other() for _ in [1])\n_p_second = 1\n_pdict = dict((0, _p_del_other()) for _ in [1])\nfor _p_it in [(_p_unused_drop() for _ in [1])]:\n    pass\n_pzip = zip(_p_unused_drop() for _ in [1])\n_penum = enumerate(_p_unused_drop() for _ in [1])' \
  $'class _P1:\n    @staticmethod\n    def same():\n        global _p_other\n        del _p_other\n_p_other = 1\ntok_r18_pos = 1\n_P1.same()'; do
  printf '%s\n' "$r18_pos" > "$F_D2/cos/_r18_probe.py"
  printf '\nfrom ._r18_probe import tok_r18_pos\n' >> "$F_D2/cos/effects.py"
  chk "doctor accepts isolated paired positive control (active deletion analysis, no trigger for tok_r18_pos)" \
    'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r18_pos.log" 2>&1'
  cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
done

# Negative controls (strictly isolated in cos/_r18_probe.py!): shadowed builtins/decorators, callbacks & **kwargs,
# dunder bindings (def/assign/for/walrus/decorated/ClassDef), comprehension targets & __iter__, lexical-scope & nested/starred unpacking GeneratorExp,
# left-to-right target binding order, shadowed param Safe, mutated/aliased/imported setattr, locals(), __code__, sys.modules id, replacing decorators, @singledispatch
for r15_case in \
  $'def _r14_d1(x):\n    global tok_r14_bad\n    del tok_r14_bad\nlen = _r14_d1\ntok_r14_bad = 1\nlen([])' \
  $'def _r14_d2(fn):\n    global tok_r14_bad\n    del tok_r14_bad\n    return fn\nstaticmethod = _r14_d2\ntok_r14_bad = 1\n@staticmethod\ndef _r14_f():\n    pass' \
  $'class _R14Len:\n    def __len__(self):\n        global tok_r14_bad\n        del tok_r14_bad\n        return 0\n_r14_len_inst = _R14Len()\ntok_r14_bad = 1\nlen(_r14_len_inst)' \
  $'def _r16_len_fn(self):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\nclass _R16AliasLen:\n    __len__ = _r16_len_fn\n_r16_alen_inst = _R16AliasLen()\ntok_r14_bad = 1\nlen(_r16_alen_inst)' \
  $'class _R18ClsLen:\n    class __len__(int):\n        def __init__(self):\n            global tok_r14_bad\n            del tok_r14_bad\n_r18_clen_i = _R18ClsLen()\ntok_r14_bad = 1\nlen(_r18_clen_i)' \
  $'def _r17_len_d(self):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\ndef _r17_rep_len(fn):\n    return _r17_len_d\nclass _R17DecLen:\n    @_r17_rep_len\n    def __len__(self):\n        return 0\n_r17_dlen_i = _R17DecLen()\ntok_r14_bad = 1\nlen(_r17_dlen_i)' \
  $'def _r17_fl_d(self):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\nclass _R17ForLen:\n    for __len__ in [_r17_fl_d]:\n        pass\n_r17_flen_i = _R17ForLen()\ntok_r14_bad = 1\nlen(_r17_flen_i)' \
  $'def _r17_wl_d(self):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\nclass _R17WalLen:\n    (__len__ := _r17_wl_d)\n_r17_wlen_i = _R17WalLen()\ntok_r14_bad = 1\nlen(_r17_wlen_i)' \
  $'class _R15Hint:\n    def __iter__(self):\n        return iter(())\n    def __length_hint__(self):\n        global tok_r14_bad\n        del tok_r14_bad\n        return 0\n_r15_hint_inst = _R15Hint()\ntok_r14_bad = 1\nlist(_r15_hint_inst)' \
  $'def _r15_loc_len():\n    def _d(x):\n        global tok_r14_bad\n        del tok_r14_bad\n    len = _d\n    len([])\ntok_r14_bad = 1\n_r15_loc_len()' \
  $'def _r16_comp_drop(x):\n    global tok_r14_bad\n    del tok_r14_bad\ntok_r14_bad = 1\n_r16_c = [len([]) for len in [_r16_comp_drop]]' \
  $'def _r18_seq_drop(x):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\n_r18_arr = [0]\ntok_r14_bad = 1\n_r18_sc = [1 for len, _r18_arr[len([])] in [(_r18_seq_drop, 2)]]' \
  $'def _r17_tgt_drop():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\n_r17_arr = [0]\ntok_r14_bad = 1\n_r17_tc = [1 for _r17_arr[_r17_tgt_drop()] in [2]]' \
  $'def _r19_tgt_ge():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\n_r19_arr = [0]\ntok_r14_bad = 1\n_r19_tc = [1 for _r19_arr[sum(_r19_tgt_ge() for _ in [1])] in [2]]' \
  $'def _r19_bind_ord():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\n_r19_arr2 = [0]\ntok_r14_bad, _r19_arr2[_r19_bind_ord()] = (1, 2)' \
  $'class _R17BadIter:\n    def __iter__(self):\n        global tok_r14_bad\n        del tok_r14_bad\n        return iter(())\n_r17_bi = _R17BadIter()\ntok_r14_bad = 1\n_r17_ic = [x for x in _r17_bi]' \
  $'def _r17_ge_drop():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n_r17_g = (_r17_ge_drop() for _ in [1])\nlist(_r17_g)' \
  $'def _r18_ge_len(x):\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\ndef _r18_build(len):\n    return (len([]) for _ in [1])\ntok_r14_bad = 1\nlist(_r18_build(_r18_ge_len))' \
  $'def _r18_unp_drop():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n_r18_x, = (_r18_unp_drop() for _ in [1])' \
  $'def _r19_nest_unp():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n(_r19_x,), _r19_y = ((_r19_nest_unp() for _ in [1]), 2)' \
  $'def _r20_nest_ge():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\ntok_r14_bad = 1\n_r20_x, = (i for i in (_r20_nest_ge() for _ in [1]))' \
  $'def _r20_nest_ge2():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 0\ntok_r14_bad = 1\n_r20_inner = (_r20_nest_ge2() for _ in [1])\nlist(i for i in _r20_inner)' \
  $'def _r20_loc_sm(fn):\n    global tok_r14_bad\n    del tok_r14_bad\n    return fn\nlocals()["staticmethod"] = _r20_loc_sm\ntok_r14_bad = 1\n@staticmethod\ndef _r20_f():\n    pass' \
  $'import functools\ndef _r21_cache_drop(fn):\n    global tok_r14_bad\n    del tok_r14_bad\n    return fn\nsetattr(functools, "cache", _r21_cache_drop)\ntok_r14_bad = 1\n@functools.cache\ndef _r21_f1():\n    pass' \
  $'import functools\ndef _r21_lru_drop():\n    global tok_r14_bad\n    del tok_r14_bad\n    return lambda fn: fn\nfunctools.lru_cache = _r21_lru_drop\ntok_r14_bad = 1\n@functools.lru_cache()\ndef _r21_f2():\n    pass' \
  $'import functools\ndef _r22_alias_cache(fn):\n    global tok_r14_bad\n    del tok_r14_bad\n    return fn\nfunctools.cache = _r22_alias_cache\nfrom functools import cache as _r22_local_cache\ntok_r14_bad = 1\n@_r22_local_cache\ndef _r22_f1():\n    pass' \
  $'import functools\ndef _r22_alias_lru():\n    global tok_r14_bad\n    del tok_r14_bad\n    return lambda fn: fn\nfunctools.lru_cache = _r22_alias_lru\nfrom functools import lru_cache as _r22_local_lru\ntok_r14_bad = 1\n@_r22_local_lru()\ndef _r22_f2():\n    pass' \
  $'def _r21_for_unp():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\nfor _r21_x, in [(_r21_for_unp() for _ in [1])]:\n    pass' \
  $'def _r21_lc_unp():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n_r21_lc = [_r21_x for _r21_x, in [(_r21_lc_unp() for _ in [1])]]' \
  $'def _r21_ge_unp():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n_r21_gl = list(_r21_x for _r21_x, in [(_r21_ge_unp() for _ in [1])])' \
  $'def _r21_fn_unp_d():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ndef _r21_fn_unp():\n    (_r21_x,), = ((_r21_fn_unp_d() for _ in [1]) for _ in [1])\ntok_r14_bad = 1\n_r21_fn_unp()' \
  $'def _r21_dict_d():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\ndict((_r21_dict_d() if i else 0 for i in [0, 1]) for _ in [1])' \
  $'def _r21_zip_d():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\nlist(zip(_r21_zip_d() for _ in [1]))' \
  $'def _r18_star_drop():\n    global tok_r14_bad\n    del tok_r14_bad\n    return 1\ntok_r14_bad = 1\n_r18_l = [*(_r18_star_drop() for _ in [1])]' \
  $'def _r15_sm_drop(fn):\n    global tok_r14_bad\n    del tok_r14_bad\n    return fn\ntok_r14_bad = 1\nclass _R15ClsSm:\n    staticmethod = _r15_sm_drop\n    @staticmethod\n    def m():\n        pass' \
  $'def _r15_key_drop(x):\n    global tok_r14_bad\n    del tok_r14_bad\n    return x\ntok_r14_bad = 1\nmin([1], key=_r15_key_drop)' \
  $'def _r16_kw_drop(x):\n    global tok_r14_bad\n    del tok_r14_bad\n    return x\ntok_r14_bad = 1\nmin([1], **{"key": _r16_kw_drop})' \
  $'class _R15SafeP:\n    @staticmethod\n    def same():\n        return 1\nclass _R15EvilP:\n    @staticmethod\n    def same():\n        global tok_r14_bad\n        del tok_r14_bad\ndef _r15_run(_R15SafeP):\n    _R15SafeP.same()\ntok_r14_bad = 1\n_r15_run(_R15EvilP)' \
  $'def _r17_drop_tok():\n    global tok_r14_bad\n    del tok_r14_bad\nclass _R17MutOther:\n    @staticmethod\n    def same():\n        global _r17_other\n        del _r17_other\n_r17_other = 1\n_R17MutOther.same = _r17_drop_tok\ntok_r14_bad = 1\n_R17MutOther.same()' \
  $'def _r16_sa_drop():\n    global tok_r14_bad\n    del tok_r14_bad\nclass _R16SafeSA:\n    @staticmethod\n    def same():\n        global _r17_other2\n        del _r17_other2\n_r17_other2 = 1\nsetattr(_R16SafeSA, "same", _r16_sa_drop)\ntok_r14_bad = 1\n_R16SafeSA.same()' \
  $'import sys\ndef _r18_mod_drop():\n    global tok_r14_bad\n    del tok_r14_bad\ndef _r18_orig():\n    global _r18_other\n    del _r18_other\n_r18_other = 1\nsetattr(sys.modules[__name__], "_r18_orig", _r18_mod_drop)\ntok_r14_bad = 1\n_r18_orig()' \
  $'import sys\ndef _r19_id_drop(x):\n    global tok_r14_bad\n    del tok_r14_bad\nsetattr(sys.modules[__name__], "id", _r19_id_drop)\ntok_r14_bad = 1\nid([])' \
  $'from builtins import setattr as _r19_assign\ndef _r19_imp_drop():\n    global tok_r14_bad\n    del tok_r14_bad\nclass _R19ImpSA:\n    @staticmethod\n    def orig():\n        global _r19_o\n        del _r19_o\n_r19_o = 1\n_r19_assign(_R19ImpSA, "orig", _r19_imp_drop)\ntok_r14_bad = 1\n_R19ImpSA.orig()' \
  $'def _r19_loc_drop():\n    global tok_r14_bad\n    del tok_r14_bad\ndef _r19_loc_orig():\n    global _r19_o2\n    del _r19_o2\n_r19_o2 = 1\nlocals()["_r19_loc_orig"] = _r19_loc_drop\ntok_r14_bad = 1\n_r19_loc_orig()' \
  $'def _r19_code_drop():\n    global tok_r14_bad\n    del tok_r14_bad\ndef _r19_code_orig():\n    global _r19_o3\n    del _r19_o3\n_r19_o3 = 1\n_r19_code_orig.__code__ = _r19_code_drop.__code__\ntok_r14_bad = 1\n_r19_code_orig()' \
  $'def _r18_alias_drop():\n    global tok_r14_bad\n    del tok_r14_bad\nclass _R18AliasSA:\n    @staticmethod\n    def orig():\n        global _r18_other2\n        del _r18_other2\n_r18_other2 = 1\n_r18_assign = setattr\n_r18_assign(_R18AliasSA, "orig", _r18_alias_drop)\ntok_r14_bad = 1\n_R18AliasSA.orig()' \
  $'def _r16_mdec_drop():\n    global tok_r14_bad\n    del tok_r14_bad\ndef _r16_mrep(fn):\n    return staticmethod(_r16_mdec_drop)\nclass _R16SafeMDec:\n    @_r16_mrep\n    def same():\n        global _r17_other3\n        del _r17_other3\n_r17_other3 = 1\ntok_r14_bad = 1\n_R16SafeMDec.same()' \
  $'from functools import singledispatch\n@singledispatch\ndef _r16_sd(x):\n    global _r17_other4\n    del _r17_other4\n@_r16_sd.register\ndef _r16_sd_int(x: int):\n    global tok_r14_bad\n    del tok_r14_bad\n_r17_other4 = 1\ntok_r14_bad = 1\n_r16_sd(1)' \
  $'def _r15_actual_drop():\n    global tok_r14_bad\n    del tok_r14_bad\ndef _r15_replace(fn):\n    return _r15_actual_drop\n@_r15_replace\ndef _r15_keep():\n    return 1\ntok_r14_bad = 1\n_r15_keep()'; do
  printf '%s\n' "$r15_case" > "$F_D2/cos/_r18_probe.py"
  printf '\nfrom ._r18_probe import tok_r14_bad\n' >> "$F_D2/cos/effects.py"
  chk "doctor refuses runtime import deleted in isolated producer module" \
    '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r18_neg.log" 2>&1 && grep -qF "unresolved relative member tok_r14_bad" "$WORK/r18_neg.log"'
  cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
done
rm -f "$F_D2/cos/_r18_probe.py"

# 10d (M4 Round 10–13). Worktree-subdir excludesFile, ~user, symlinked info/exclude, and discriminating symlinked ancestor/nested .gitignore
F_SUB_WT="$WORK/sub-wt-excludes"
mkdir -p "$F_SUB_WT/cos-sub"
git -C "$F_SUB_WT" init -q
git -C "$F_SUB_WT" config user.email test@example.com
git -C "$F_SUB_WT" config user.name test
CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" >"$WORK/r10_sub_i.log" 2>&1
sed 's|^\.cos/backups/$|**/.cos/backups/|' "$F_SUB_WT/cos-sub/.gitignore" > "$F_SUB_WT/private.rules"
cp "$F_SUB_WT/private.rules" "$F_SUB_WT/cos-sub/private.rules"
printf '# minimal subdir ignore (relies on worktree-root core.excludesFile)\n' > "$F_SUB_WT/cos-sub/.gitignore"
git -C "$F_SUB_WT" config core.excludesFile "private.rules"
CLAUDE_PLUGIN_ROOT="$RB" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$RB/scripts/install-cos.sh" --update >"$WORK/r10_sub_u.log" 2>&1
BACKUP_SUB="$(sed -n 's/^BACKUP_DIR=//p' "$WORK/r10_sub_u.log")"
# Remove worktree-root private.rules while keeping cos-sub/private.rules -> actual Git exposes all 22 private paths!
mv "$F_SUB_WT/private.rules" "$WORK/r10_saved_private.rules"
chk "--rollback in Git worktree subdir refuses when relative core.excludesFile exists only in subdir (not worktree root)" \
  '[ -n "$BACKUP_SUB" ] && [ -f "$BACKUP_SUB/files/.gitignore" ] && ! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r10_sub_rb.log" 2>&1'
# Symlinked ancestor .gitignore (Git ignores symlinked worktree .gitignore -> MUST REFUSE rollback!)
git -C "$F_SUB_WT" config core.excludesFile ""
ln -s "$WORK/r10_saved_private.rules" "$F_SUB_WT/.gitignore"
chk "--rollback refuses when protection relies on symlinked ancestor .gitignore" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r12_symanc_rb.log" 2>&1'
rm -f "$F_SUB_WT/.gitignore"
# Discriminating nested symlink test: protect ALL non-backup private paths in worktree-root excludesFile so
# ONLY .cos/backups/ relies on the symlinked cos-sub/.cos/.gitignore!
grep -v 'backups' "$WORK/r10_saved_private.rules" > "$F_SUB_WT/nonbackup.rules"
git -C "$F_SUB_WT" config core.excludesFile "nonbackup.rules"
printf 'backups/\n' > "$WORK/r12_nested_rules"
ln -s "$WORK/r12_nested_rules" "$F_SUB_WT/cos-sub/.cos/.gitignore"
chk "--rollback refuses when ONLY backup protection relies on symlinked nested .gitignore" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r12_symnest_rb.log" 2>&1 && grep -qF ".cos/backups/" "$WORK/r12_symnest_rb.log" && ! grep -qF "holds.json" "$WORK/r12_symnest_rb.log"'
rm -f "$F_SUB_WT/cos-sub/.cos/.gitignore" "$F_SUB_WT/nonbackup.rules"
# Unresolvable ~no_such_user excludesFile must fail closed
git -C "$F_SUB_WT" config core.excludesFile "~no_such_user_xyz_r10/private.rules"
chk "--rollback fails closed on unresolvable ~user core.excludesFile" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r10_tilde_rb.log" 2>&1'
# Resolvable ~<current-user>/nonexistent-r10.rules must NOT be treated as target-relative!
CUR_USER="$(id -un)"
mkdir -p "$F_SUB_WT/cos-sub/~${CUR_USER}"
cp "$WORK/r10_saved_private.rules" "$F_SUB_WT/cos-sub/~${CUR_USER}/nonexistent-r10.rules"
git -C "$F_SUB_WT" config core.excludesFile "~${CUR_USER}/nonexistent-r10.rules"
chk "--rollback does not treat ~user/file as target-relative path" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r10_tilde2_rb.log" 2>&1'
# Symlinked .git/info/exclude negating holds.json/holds.lock overrides worktree-root private.rules -> MUST REFUSE rollback!
mv "$WORK/r10_saved_private.rules" "$F_SUB_WT/private.rules"
git -C "$F_SUB_WT" config core.excludesFile "private.rules"
printf '!holds.json\n!holds.lock\n' > "$WORK/r11_ext_exclude"
rm -f "$F_SUB_WT/.git/info/exclude"
ln -s "$WORK/r11_ext_exclude" "$F_SUB_WT/.git/info/exclude"
chk "--rollback refuses when symlinked .git/info/exclude exposes holds.json and holds.lock" \
  '! CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r11_symex_rb.log" 2>&1'
rm -f "$F_SUB_WT/.git/info/exclude"
# Positive control: restoring clean .git/info/exclude + worktree-root private.rules allows rollback to succeed cleanly
chk "--rollback in Git worktree subdir succeeds when worktree-root relative core.excludesFile is valid" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_SUB_WT/cos-sub" bash "$CAND/scripts/install-cos.sh" --rollback "$BACKUP_SUB" >"$WORK/r10_sub_ok.log" 2>&1'
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"
printf '\nfrom typing import TYPE_CHECKING\nif TYPE_CHECKING:\n    tc_only_r7 = 1\n' >> "$F_D2/cos/dependencies.py"
# Valid late-bound module alias + function-local typing import + class-attribute shadowed method -> PASS
printf '\ndef _late_ok():\n    if LATE_TC:\n        from .dependencies import tc_only_r7\nfrom typing import TYPE_CHECKING as LATE_TC\nfrom typing import TYPE_CHECKING as TC\ndef _local_ok():\n    from typing import TYPE_CHECKING as local_tc\n    if local_tc:\n        from .dependencies import tc_only_r7\nclass _Cls:\n    TC = True\n    def m(self):\n        if TC:\n            from .dependencies import tc_only_r7\n' >> "$F_D2/cos/effects.py"
chk "doctor accepts valid late-bound module alias, function-local typing alias, and class method unaffected by class attr" \
  'CLAUDE_PLUGIN_ROOT="$CAND" CLAUDE_PROJECT_DIR="$F_D2" bash "$CAND/scripts/doctor.sh" >"$WORK/r7_ok.log" 2>&1'
cp "$CAND/template/cos/dependencies.py" "$F_D2/cos/dependencies.py"
cp "$CAND/template/cos/effects.py" "$F_D2/cos/effects.py"

printf '==== acceptance-cos RESULT: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
