# Testing the harness plugin in isolation

No Claude Code account needed — the suite drives the plugin's scripts directly.

## Tier-1 suite (Docker, clean image)

Builds an image that installs only what a fresh machine needs (`git`, PyYAML for
doctor's pointer check, beads installed exactly as the plugin recommends), copies
the plugin, and runs the suite as an unprivileged user against a throwaway target
repo. To test a staging copy, pass its plugin directory as the build context.

```bash
# from the mvp-harness repo root
docker build -f plugins/mvp-plugin/test/Dockerfile -t mvp-plugin-test plugins/mvp-plugin
docker run --rm mvp-plugin-test
```

`run-tests.sh` adopts the harness into a fresh git repo and checks: the skills
land in `.agents/skills` with the Claude view; no agent folders; the `.claude` and
`.codex` residue (no `.codex/project` or `.codex/rules` links) and
`CLAUDE.md`/`AGENTS.md` land; `bd init` does **not** pollute `AGENTS.md`; hooks
are wired and executable; `settings.json` has no machine-local path; beads
initialises with `sync.remote` pointed at the repo origin; overlay skeletons in
`.repo-context/` + `.gitignore` block present; the payload carries **no**
project/machine strings; update keeps a local edit; doctor exits 0; the adopt is
idempotent on re-run; `claude plugin validate` passes (if the CLI is present); then
it runs the update-merge and installer-b suites.

## From-zero clean-room

Proves the bootstrap on a machine with **no beads installed**: the harness core
still copies and the installer guides the `bd` install, then after installing
beads the full suite goes green.

```bash
docker run --rm -v "$PWD/plugins/mvp-plugin:/opt/mvp-plugin:ro" \
  -e PLUGIN_DIR=/opt/mvp-plugin node:22-bookworm \
  bash /opt/mvp-plugin/test/from-zero.sh
```

## On the host (less isolated, fast)

Uses your real `bd`/`codex`/`claude`:

```bash
PLUGIN_DIR=plugins/mvp-plugin bash plugins/mvp-plugin/test/run-tests.sh
```

## Release acceptance (host)

`acceptance.sh` checks a candidate plugin tree end to end. It is the gate before the
real publish. It first prints the candidate's tree digest: the Git tree id the
candidate has when committed where it sits. Inside a checkout, that is the
checkout's `HEAD` plus the candidate's working files, under the checkout's ignore and
attribute rules. A standalone candidate is hashed on its own. The caller's working
directory does not change the digest.

```bash
# fresh-B: adopt, customise, update to release B (derived from the candidate), doctor
bash plugins/mvp-plugin/test/acceptance.sh --plugin <candidate>
# legacy: the pre-model-B release's own installer, then update with the candidate
git archive 196a3ce plugins/mvp-plugin | tar -x -C <extract>
bash plugins/mvp-plugin/test/acceptance.sh --plugin <candidate> --legacy <extract>/plugins/mvp-plugin
```

Fresh-B always derives release B from the candidate with `make-release-b.sh`. A
`--release-b <dir>` is accepted only if it matches that derivative file for file,
byte for byte and mode for mode; any other B fails with "release B was not derived
from this candidate".

The script writes only inside its mode-700 work directory. Every child gets `HOME`,
the XDG directories, `TMPDIR` and Git's global config inside it, and each pytest call
gets its own `--basetemp`. Inherited Git repository selectors and config overrides
(`GIT_DIR`, `GIT_INDEX_FILE`, `GIT_CONFIG_*` and the rest) are cleared at the start.
A failed fixture `init`, `add` or `commit` is a FAIL and stops that mode.

The mirror checks run the workshop's `tests/mirror/test_mirror_hook.py -k
not_opted_in` with `BEAD_MIRROR_HOOK_ROOT=<fixture>`. The workshop is this
repository's superproject, or `--workshop <dir>`, which may be relative. Without a
workshop the mirror checks fail. `--live` (the provider-CLI runs) is not run by the
script: it says so and exits 2.

## Files

- `Dockerfile` — clean-room image (documented installs + plugin + suite).
- `run-tests.sh` — the Tier-1 suite (host-runnable via `PLUGIN_DIR=`).
- `from-zero.sh` — clean-room bootstrap (no bd → install → green).
- `acceptance.sh` — release acceptance of a candidate tree (fresh-B and legacy modes).
- `make-release-b.sh` — a synthetic release B from a published plugin, for fresh-B mode
  (fixed paths: `agents/skills/tdd/SKILL.md` changed upstream, `agents/skills/grilling/SKILL.md` edited by the fixture).

## Note on the beads version

The image installs npm *latest* `@beads/bd`. The residue's SessionStart hook calls
`bd prime --hook-json`, which needs bd ≥ 1.1; `doctor` WARNs on an older bd.
