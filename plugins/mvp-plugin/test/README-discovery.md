# Discovery lab: which Claude view of `.agents/skills` loads

`discovery-run.sh` decides how the Claude view of the real `.agents/skills` copy is
linked, and records the answer in `scripts/skill-layout.txt` (one word: `dir` or
`per-skill`). The sync, the installer, fork and doctor read that file.

The runner makes a fixture repo with real `.agents/skills/probe-a` and `probe-b` for
each of three layouts:

| layout | Claude view |
|---|---|
| `dir` | `.claude/skills -> ../.agents/skills` |
| `per-skill` | `.claude/skills/<n> -> ../../.agents/skills/<n>` |
| `control` | none (only `.agents/skills`) |

Each tool reports two things per layout:

- **Claude.** The inventory is the `skills` array of the `system`/`init` event of
  `claude -p --output-format stream-json --verbose`. The same call invokes `/probe-a`,
  and its successful `result` event's text must be exactly the marker line.
- **Codex.** The inventory is the "Available skills" list from `codex debug
  prompt-input`, the model-visible prompt rendered locally: only the developer-role
  `<skills_instructions>` block, its complete entries, each probe's path resolving to the
  fixture's `.agents/skills/<probe>`. The invocation is `codex exec` with `$probe-b`, and
  its last message (`-o`) must be exactly the marker line.

The verdict reads the raw results (`<layout>.status`, the Claude stream, the Codex prompt
JSON and last message). It prefers `dir`, then `per-skill`. Every inventory, the
control's included, must be parsed (a Claude init event, the Codex block) from a call
that exited 0; an empty parsed inventory is valid, a missing one is a failure. A layout
passes when each probe is listed exactly once in each inventory and both invocations
exit 0 with exactly their marker. The control must show that Claude lists no probes
and Codex still lists them. The runner reports `wrote` only after both `verdict.txt`
and `skill-layout.txt` are written, and fails if either write fails. If no layout passes,
the runner exits non-zero with the reasons and leaves `skill-layout.txt` untouched.

## Host mode (default for owners without API keys)

`--host` runs the lab on this machine with your existing Claude Code and Codex logins
(subscriptions); it needs no API key or token.

```bash
# from the mvp-harness repo root
bash plugins/mvp-plugin/test/test-discovery-verdict.sh        # verdict rules, no provider call
bash plugins/mvp-plugin/test/test-discovery-host-dryrun.sh    # host dry run: read-only Codex, no call, fixtures removed
bash plugins/mvp-plugin/test/discovery-run.sh --host --dry-run  # fixtures + commands, no provider call
bash plugins/mvp-plugin/test/discovery-run.sh --host            # live: 3 Claude + 3 Codex calls
```

- The fixtures live under `mktemp -d` and are removed when the runner exits.
- Codex runs as `codex exec -s read-only`. Host mode never passes
  `--dangerously-bypass-approvals-and-sandbox`.
- Claude uses `DISCOVERY_CLAUDE_MODEL` (default `haiku`). Codex uses the login's
  default model unless `DISCOVERY_CODEX_MODEL` is set.
- Your user-level skills and hooks also load on the host, so the inventories hold more
  than the probes. The verdict counts only `probe-a` and `probe-b`.

Each live run writes its raw output and `verdict.txt` to
`test/.discovery-results/host-<UTC stamp>/`, which Git ignores. On a pass it writes
`scripts/skill-layout.txt`.

## Docker mode (API-key users)

With no mode flag the runner builds `Dockerfile.discovery` (node:22-bookworm with
Claude Code 2.1.332 and Codex 0.172.0, the versions it was written against) and starts
one fresh container per layout. No home directory is mounted, so user-level skills and
hooks do not load.

```bash
bash plugins/mvp-plugin/test/discovery-run.sh --dry-run     # build + fixtures + commands, no provider call
CLAUDE_CODE_OAUTH_TOKEN=... CODEX_API_KEY=... \
  bash plugins/mvp-plugin/test/discovery-run.sh             # live: 3 Claude + 3 Codex calls
```

Credentials reach the container only as `docker run -e NAME`. They are never put in
the image or a file, and no home or config directory is mounted. Claude reads
`CLAUDE_CODE_OAUTH_TOKEN` (from `claude setup-token`). `codex exec` reads
`CODEX_API_KEY`. The models default to the cheap ones: `DISCOVERY_CLAUDE_MODEL=haiku`
and `DISCOVERY_CODEX_MODEL=gpt-6-luna`; override them if the account lacks one.
Inside the throwaway container, and only there, Codex runs with
`--dangerously-bypass-approvals-and-sandbox`, because the container is the sandbox. The
image bakes in `/opt/discovery/container-marker`; `--inside` refuses without it.

Each live run writes its raw output and `verdict.txt` to
`test/.discovery-results/<UTC stamp>/`, which Git ignores.
