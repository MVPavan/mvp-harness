"""Lean tests for models.py; temp dirs only, never a real CLI or network."""

from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

import models

NOW = datetime(2026, 10, 30, 12, 0, tzinfo=UTC)
FRESH = "2026-10-30T11:07:30.882173733Z"
SEED = {
    "vendor": "claude-cli",
    "source": "reviewed seed",
    "reviewed": "2026-10-30",
    "models": [{"id": "claude-opus-5-5", "efforts": ["low", "high"]}],
}


def codex_output(*entries: dict[str, object]) -> str:
    return json.dumps({"models": list(entries)})


def entry(slug: str, efforts: list[str], visibility: str = "list") -> dict[str, object]:
    levels = [{"effort": e, "description": ""} for e in efforts]
    return {
        "slug": slug,
        "visibility": visibility,
        "supported_reasoning_levels": levels,
    }


CATALOG = [
    entry("gpt-6.1-sol", ["low", "medium", "high"]),
    entry("gpt-reserve", ["low"], visibility="hide"),
]


def fake_runner(stdout: str) -> models.Runner:
    def run(cmd: list[str]) -> subprocess.CompletedProcess[str]:
        out = "codex-cli 0.164.0\n" if cmd == ["codex", "--version"] else stdout
        return subprocess.CompletedProcess(cmd, 0, out, "")

    return run


def no_network(url: str, headers: dict[str, str]) -> Any:
    raise AssertionError("network called")


T3_ROW = (
    '[roles.implementer]\nvendor = "t3"\nmodel = "claude-opus-5-5"\n'
    'options = { effort = "medium" }\n'
)
REVIEWER_ROW = (
    '[roles.reviewer]\nvendor = "codex-cli"\nmodel = "gpt-6.1-sol"\neffort = "high"\n'
)
T3_SEAT = '{ vendor = "t3", model = "claude-opus-5-5" }'
CODEX_SEAT = '{ vendor = "codex-cli", model = "gpt-6.1-sol", effort = "high" }'


def lens_seat(lens: str, seat: str = T3_SEAT) -> str:
    return seat.replace("{ ", f'{{ lens = "{lens}", ', 1)


MODEL_COUNCIL = (
    'default_model = "standard"\n[model.standard]\nmembers = ['
    + T3_SEAT.replace("{ ", '{ label = "A", ')
    + f", {CODEX_SEAT}]\njudge = {T3_SEAT}\n"
)
PERSPECTIVE_COUNCIL = (
    f"[perspective.pro]\nadvisors = [{lens_seat('Contrarian')}, "
    f"{lens_seat('Custom lens', CODEX_SEAT)}]\nchair = {T3_SEAT}\n"
)


class ModelsTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "repo"
        self.skill = Path(tmp.name) / "skill"
        self.codex_home = Path(tmp.name) / "codex"
        self.codex_home.mkdir()
        self.env: dict[str, str] = {"CODEX_HOME": str(self.codex_home)}
        for role in ("implementer", "reviewer"):
            (self.skill / "roles").mkdir(parents=True, exist_ok=True)
            (self.skill / "roles" / f"{role}.md").write_text("")
        for vendor in ("t3", "codex-cli", "claude-cli"):
            (self.skill / "vendors" / vendor).mkdir(parents=True)
            (self.skill / "vendors" / vendor / "dispatch.md").write_text("")
        (self.skill / "vendors" / "claude-cli" / "models.json").write_text(
            json.dumps(SEED)
        )

    def run_main(
        self,
        *argv: str,
        stdout: str = "",
        now: datetime = NOW,
        fetcher: models.Fetcher = no_network,
    ) -> tuple[int, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = models.main(
                ["--root", str(self.root), *argv],
                runner=fake_runner(stdout),
                skill_dir=self.skill,
                now=now,
                env=self.env,
                fetcher=fetcher,
            )
        return code, out.getvalue() + err.getvalue()

    def refresh(
        self,
        fetched_at: str | None = FRESH,
        client_version: str = "0.164.0",
        cached: list[dict[str, object]] = CATALOG,
    ) -> tuple[int, str]:
        if fetched_at is not None:
            cache = {
                "fetched_at": fetched_at,
                "client_version": client_version,
                "models": cached,
            }
            (self.codex_home / "models_cache.json").write_text(json.dumps(cache))
        printed = [{**e, "base_instructions": "x"} for e in CATALOG]
        return self.run_main("refresh", "codex-cli", stdout=codex_output(*printed))

    def write_roster(self, text: str, name: str = "roster.toml") -> None:
        (self.root / ".delegation").mkdir(parents=True, exist_ok=True)
        (self.root / ".delegation" / name).write_text(text)

    def test_parse_excludes_hidden(self) -> None:
        found, hidden = models.parse_codex_models(
            codex_output(entry("a", ["low"]), entry("b", ["low"], visibility="hide"))
        )
        self.assertEqual(found, [{"id": "a", "efforts": ["low"]}])
        self.assertEqual(hidden, 1)

    def test_parse_rejects_bad_output(self) -> None:
        null_level: dict[str, object] = {
            "slug": "a",
            "supported_reasoning_levels": [None],
        }
        bad = {
            "non-JSON": "not json",
            "duplicate": codex_output(entry("a", ["low"]), entry("a", ["high"])),
            "no efforts": codex_output(entry("a", [])),
            "empty": codex_output(),
            "null level": codex_output(null_level),
        }
        for label, text in bad.items():
            with self.subTest(label), self.assertRaises(models.ModelsError):
                models.parse_codex_models(text)

    def test_refresh_records_source_time(self) -> None:
        code, out = self.refresh()
        self.assertEqual(code, 0, out)
        self.assertIn("1 models, 1 hidden", out)
        data = json.loads(models.list_path(self.root, "codex-cli").read_text())
        self.assertEqual(data["refreshed_at"], "2026-10-30T12:00:00Z")
        self.assertEqual(data["source_fetched_at"], FRESH)
        self.assertEqual(data["source"], "codex debug models")

    def test_refresh_refuses_unrelated_cache(self) -> None:
        other = [entry("gpt-6.1-sol", ["low", "high"]), CATALOG[1]]
        cases = [
            ("0.163.0", CATALOG, "client_version"),
            ("0.164.0", other, "does not match the cache"),
        ]
        for version, cached, reason in cases:
            with self.subTest(reason):
                code, out = self.refresh(client_version=version, cached=cached)
                self.assertEqual(code, 0, out)
                data = json.loads(models.list_path(self.root, "codex-cli").read_text())
                self.assertIsNone(data["source_fetched_at"])
                self.assertIn(reason, data["source"])
                code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
                self.assertEqual(code, 1)
                self.assertIn(models.NO_SERVER_HINT, out)

    def test_codex_freshness_uses_server_fetch(self) -> None:
        cases = [
            (None, models.NO_SERVER_HINT),
            ("2026-10-01T00:00:00.5Z", models.REFRESH_HINT),
        ]
        for fetched_at, hint in cases:
            with self.subTest(fetched_at):
                (self.codex_home / "models_cache.json").unlink(missing_ok=True)
                self.refresh(fetched_at)
                code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
                self.assertEqual(code, 1)
                self.assertIn(hint, out)
        data = json.loads(models.list_path(self.root, "codex-cli").read_text())
        self.assertIsNotNone(data["source_fetched_at"])

    def test_custom_provider_without_cache_is_lower_trust(self) -> None:
        (self.codex_home / "config.toml").write_text('model_provider = "corp"\n')
        code, out = self.refresh(fetched_at=None)
        self.assertEqual(code, 0, out)
        data = json.loads(models.list_path(self.root, "codex-cli").read_text())
        self.assertIsNone(data["source_fetched_at"])
        self.assertEqual(data["model_provider"], "corp")
        self.assertIn("no models_cache.json", data["source"])
        code, out = self.run_main(
            "check", "codex-cli", "gpt-6.1-sol", "--effort", "high"
        )
        self.assertEqual(code, 0, out)
        self.assertIn("ok: codex-cli gpt-6.1-sol effort high", out)
        self.assertIn("model_provider 'corp'", out)
        self.assertIn("lower trust", out)
        self.write_roster(REVIEWER_ROW)
        code, out = self.run_main("roster")
        self.assertEqual(code, 0, out)
        self.assertIn("lower trust", out)
        # Its age counts from the refresh, as the CLI reported the catalog then.
        later = datetime(2026, 11, 8, tzinfo=UTC)
        code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol", now=later)
        self.assertEqual(code, 1)
        self.assertIn(models.REFRESH_HINT, out)

    def test_custom_provider_from_active_profile(self) -> None:
        (self.codex_home / "config.toml").write_text(
            'profile = "work"\n[profiles.work]\nmodel_provider = "corp"\n'
        )
        self.refresh(fetched_at=None)
        code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
        self.assertEqual(code, 0, out)
        self.assertIn("model_provider 'corp'", out)

    def test_missing_cache_without_custom_provider_stays_strict(self) -> None:
        configs = {
            "no config": None,
            "default provider": 'model_provider = "openai"\n',
            "blank provider": 'model_provider = ""\n',
            "whitespace provider": 'model_provider = "   "\n',
            "padded provider": 'model_provider = " corp "\n',
            "malformed": "model_provider = [unclosed\n",
            "non-string": "model_provider = 3\n",
            "list profile selector": 'profile = []\n[profiles.work]\nmodel_provider = "corp"\n',
            "table profile selector": 'profile = {}\n[profiles.work]\nmodel_provider = "corp"\n',
        }
        for label, text in configs.items():
            with self.subTest(label):
                config = self.codex_home / "config.toml"
                config.unlink(missing_ok=True)
                if text is not None:
                    config.write_text(text)
                code, out = self.refresh(fetched_at=None)
                self.assertEqual(code, 0, out)
                data = json.loads(models.list_path(self.root, "codex-cli").read_text())
                self.assertNotIn("model_provider", data)
                code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
                self.assertEqual(code, 1)
                self.assertIn(models.NO_SERVER_HINT, out)
        self.assertIn("sign in", models.NO_SERVER_HINT)
        self.assertIn("model_provider", models.NO_SERVER_HINT)

    def test_custom_provider_switch_invalidates_lower_trust_catalog(self) -> None:
        config = self.codex_home / "config.toml"
        config.write_text('model_provider = "corp"\n')
        self.refresh(fetched_at=None)
        self.write_roster(REVIEWER_ROW)
        self.write_roster(
            "[model.review]\n"
            "members = [\n"
            '  { vendor = "codex-cli", model = "gpt-6.1-sol", effort = "high" },\n'
            '  { vendor = "t3", model = "gemini-4-neon" },\n'
            "]\n"
            'judge = { vendor = "codex-cli", model = "gpt-6.1-sol", effort = "high" }\n',
            "councils.toml",
        )
        # Matching active custom provider passes check, roster, and councils.
        for cmd in (
            ("check", "codex-cli", "gpt-6.1-sol"),
            ("roster",),
            ("councils",),
        ):
            code, out = self.run_main(*cmd)
            self.assertEqual(code, 0, f"{cmd}: {out}")
            self.assertIn("lower trust", out)
        # Switching back to default openai or another custom provider fails all three.
        for label, cfg_text, expected in (
            ("switched to default", 'model_provider = "openai"\n', "'openai'"),
            ("removed config", None, "'openai'"),
            ("switched to other provider", 'model_provider = "other"\n', "'other'"),
        ):
            with self.subTest(label):
                config.unlink(missing_ok=True)
                if cfg_text is not None:
                    config.write_text(cfg_text)
                for cmd in (
                    ("check", "codex-cli", "gpt-6.1-sol"),
                    ("roster",),
                    ("councils",),
                ):
                    code, out = self.run_main(*cmd)
                    self.assertEqual(code, 1, f"{label} {cmd}: {out}")
                    self.assertIn(expected, out)
                    self.assertIn(models.REFRESH_HINT, out)

    def test_persisted_invalid_model_provider_rejected(self) -> None:
        self.refresh(fetched_at=None)
        path = models.list_path(self.root, "codex-cli")
        base = json.loads(path.read_text())
        for bad_provider in ("", "   ", " corp ", "openai", 42):
            with self.subTest(bad_provider=bad_provider):
                tampered = {**base, "model_provider": bad_provider}
                path.write_text(json.dumps(tampered))
                code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
                self.assertEqual(code, 1, out)
                self.assertIn("model_provider", out)

    def test_custom_provider_with_matching_cache_uses_server_fetch(self) -> None:
        (self.codex_home / "config.toml").write_text('model_provider = "corp"\n')
        code, out = self.refresh()
        self.assertEqual(code, 0, out)
        data = json.loads(models.list_path(self.root, "codex-cli").read_text())
        self.assertEqual(data["source_fetched_at"], FRESH)
        self.assertNotIn("model_provider", data)

    def test_check(self) -> None:
        self.refresh()
        cases = [
            (("gpt-6.1-sol", "--effort", "high"), 0, "ok"),
            (("gpt-9",), 1, "does not list model gpt-9"),
            (("gpt-6.1-sol", "--effort", "ultra"), 1, "does not list effort ultra"),
        ]
        for args, want, text in cases:
            with self.subTest(args):
                code, out = self.run_main("check", "codex-cli", *args)
                self.assertEqual(code, want, out)
                self.assertIn(text, out)

    def test_missing_list_message(self) -> None:
        code, out = self.run_main("check", "codex-cli", "gpt-6.1-sol")
        self.assertEqual(code, 1)
        self.assertIn(models.REFRESH_HINT, out)

    def test_command_failures_exit_2(self) -> None:
        def missing(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            raise FileNotFoundError(cmd[0])

        def slow(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            raise subprocess.TimeoutExpired(cmd, 60)

        for runner in (missing, slow):
            with self.subTest(runner.__name__):
                with contextlib.redirect_stderr(io.StringIO()):
                    code = models.main(
                        ["--root", str(self.root), "refresh", "codex-cli"],
                        runner=runner,
                        now=NOW,
                        env=self.env,
                    )
                self.assertEqual(code, 2)

    def test_list_validation(self) -> None:
        good = {"vendor": "codex-cli", "models": [{"id": "a", "efforts": []}]}
        bad = {
            "vendor": {**good, "vendor": "claude-cli"},
            "empty": {**good, "models": []},
            "duplicate": {**good, "models": [good["models"][0]] * 2},
            "effort type": {**good, "models": [{"id": "a", "efforts": [1]}]},
            "future": {**good, "refreshed_at": "2026-11-30T00:00:00Z"},
            "bad time": {**good, "source_fetched_at": "yesterday"},
        }
        models.validate_list(good, Path("x"), "codex-cli", NOW)
        for label, data in bad.items():
            with self.subTest(label), self.assertRaises(models.ModelsError):
                models.validate_list(data, Path("x"), "codex-cli", NOW)

    def test_claude_refresh_and_source(self) -> None:
        code, out = self.run_main("refresh", "claude-cli")
        self.assertEqual(code, 2)
        self.assertIn("no ANTHROPIC_API_KEY", out)
        code, out = self.run_main("check", "claude-cli", "claude-opus-5-5")
        self.assertEqual(code, 0, out)
        self.assertIn("reviewed seed, reviewed 2026-10-30", out)

        def level(ok: bool) -> dict[str, bool]:
            return {"supported": ok}

        effort = {
            "supported": level(True),
            "low": level(True),
            "medium": level(False),
            "high": level(True),
            "xhigh": None,
            "max": level(True),
        }
        pages = [
            {
                "data": [
                    {
                        "id": "claude-new",
                        "lifecycle": "active",
                        "capabilities": {"effort": effort},
                    },
                    {"id": "claude-old", "lifecycle": "deprecated"},
                ],
                "has_more": True,
                "last_id": "claude-old",
            },
            {
                "data": [{"id": "claude-plain", "lifecycle": "active"}],
                "has_more": False,
            },
        ]
        urls: list[str] = []

        def fetcher(url: str, headers: dict[str, str]) -> Any:
            urls.append(url)
            self.assertEqual(headers["Authorization"], "Bearer k")
            return pages[len(urls) - 1]

        self.env["ANTHROPIC_API_KEY"] = "k"
        code, out = self.run_main("refresh", "claude-cli", fetcher=fetcher)
        self.assertEqual(code, 0, out)
        self.assertIn("after_id=claude-old", urls[1])
        code, out = self.run_main("list", "claude-cli")
        self.assertIn("generated list", out)
        self.assertIn("claude-new: low, high, max\nclaude-plain: \n", out)
        self.assertNotIn("claude-old", out)

    def test_ran_codex(self) -> None:
        sid = "01a18d22-07d9-78c3-a9da-097df90aff2c"
        day = self.codex_home / "sessions" / "2026" / "10" / "30"
        day.mkdir(parents=True)
        context = {
            "type": "turn_context",
            "payload": {
                "model": "gpt-6-luna",
                "effort": "low",
                "sandbox_policy": {"type": "read-only"},
            },
        }
        (day / f"rollout-2026-10-30T14-06-20-{sid}.jsonl").write_text(
            '{"type": "session_meta"}\n' + json.dumps(context) + "\n"
        )
        code, out = self.run_main("ran", "codex-cli", sid)
        self.assertEqual(code, 0, out)
        for text in ("model: gpt-6-luna", "effort: low", "sandbox: read-only"):
            self.assertIn(text, out)
        code, out = self.run_main("ran", "codex-cli", "0000-missing")
        self.assertEqual(code, 1)

    def test_ran_claude(self) -> None:
        result = self.root / "result.json"
        self.root.mkdir()
        cases = [
            (
                {
                    "is_error": False,
                    "subtype": "success",
                    "session_id": "5f0c-sid",
                    "modelUsage": {"claude-haiku-5-5": {}},
                },
                0,
            ),
            (
                {
                    "is_error": True,
                    "subtype": "error_during_execution",
                    "modelUsage": {"claude-haiku-5-5": {}},
                },
                1,
            ),
            ({"is_error": False, "subtype": "success"}, 1),
        ]
        for data, want in cases:
            with self.subTest(data):
                result.write_text(json.dumps(data))
                code, out = self.run_main("ran", "claude-cli", str(result))
                self.assertEqual(code, want, out)
                self.assertIn("effort: requested-but-unverified", out)
                if want == 0:
                    self.assertIn("models: claude-haiku-5-5", out)
                    self.assertIn("session_id: 5f0c-sid", out)

    def test_roster_ok(self) -> None:
        self.refresh()
        self.write_roster(
            "[roles.implementer]\n"
            'vendor = "t3"\nmodel = "claude-opus-5-5"\n'
            'options = { effort = "medium", fastMode = false }\n'
            "[roles.reviewer]\n"
            'vendor = "codex-cli"\nmodel = "gpt-6.1-sol"\neffort = "high"\n'
        )
        code, out = self.run_main("roster")
        self.assertEqual(code, 0, out)
        self.assertIn("check against orchestrator_capabilities", out)

    def test_roster_failures(self) -> None:
        self.refresh()
        sol = 'vendor = "codex-cli"\nmodel = "gpt-6.1-sol"\neffort = "high"'
        cases = {
            "bad effort": ("reviewer", sol.replace('"high"', '"ultra"')),
            "unknown vendor": (
                "reviewer",
                'vendor = "gemini"\nmodel = "x"\neffort = "high"',
            ),
            "vendor traversal": ("reviewer", sol.replace("codex-cli", "../roles")),
            "unknown role": ("critic", sol),
            "role traversal": ('"../SKILL"', sol),
            "unknown key": ("reviewer", sol + "\nfast = true"),
        }
        (self.skill / "SKILL.md").write_text("")
        for label, (role, body) in cases.items():
            with self.subTest(label):
                self.write_roster(f"[roles.{role}]\n{body}\n")
                code, out = self.run_main("roster")
                self.assertEqual(code, 1, out)
                self.assertIn(f"{role.strip(chr(34))}: FAIL", out)

    def test_roster_missing_gives_the_fix(self) -> None:
        code, out = self.run_main("roster")
        self.assertEqual(code, 3, out)
        self.assertIn("roster.example.toml", out)

    def test_roster_missing_role_named(self) -> None:
        self.write_roster(T3_ROW)
        code, out = self.run_main("roster")
        self.assertEqual(code, 0, out)
        self.assertIn("reviewer: missing: no entry", out)

    def test_local_roster_replaces_committed(self) -> None:
        self.write_roster(T3_ROW + REVIEWER_ROW)
        self.write_roster(T3_ROW.replace("opus", "haiku"), "roster.local.toml")
        code, out = self.run_main("roster")
        self.assertEqual(code, 0, out)
        self.assertIn("roster.local.toml", out)
        self.assertIn("t3 claude-haiku-5-5", out)
        self.assertIn("reviewer: missing", out)

    def test_roster_refuses_credentials(self) -> None:
        cases = {
            "key": T3_ROW + 'apiKey = "x"\n',
            "nested key": T3_ROW.replace("medium", 'medium", auth_token = "x'),
            "value": T3_ROW.replace("claude-opus-5-5", "sk-ant-abc"),
            "endpoint": T3_ROW.replace("claude-opus-5-5", "https://llm.internal/v1"),
        }
        for label, text in cases.items():
            for name in ("roster.toml", "roster.local.toml"):
                with self.subTest(label, file=name):
                    self.write_roster(T3_ROW)
                    self.write_roster(text, name)
                    code, out = self.run_main("roster")
                    self.assertEqual(code, 1, out)
                    self.assertIn("credential-like", out)
                    (self.root / ".delegation" / name).unlink()

    def test_credential_values_anywhere(self) -> None:
        jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ4In0.c2lnbmF0dXJlLXByb2Jl"
        cases = {
            "leading space": " sk-ant-probe0000",
            "prefix inside": "key=ghp_probe0000",
            "jwt": jwt,
            "jwt inside": f"token {jwt}",
        }
        for label, value in cases.items():
            with self.subTest(label):
                self.write_roster(
                    T3_ROW.replace('"medium"', f'"medium", x = "{value}"')
                )
                code, out = self.run_main("roster", "--shape")
                self.assertEqual(code, 1, out)
                self.assertIn("credential-like value", out)
                self.assertNotIn(value.strip(), out)

    def test_real_model_ids_pass(self) -> None:
        rows = "".join(
            f'[roles.{role}]\nvendor = "t3"\nmodel = "{model}"\n'
            f"options = {{ {options} }}\n"
            for role, model, options in (
                (
                    "implementer",
                    "claude-opus-5-5",
                    'effort = "medium", fastMode = false',
                ),
                ("reviewer", "gpt-6.2-sol", 'reasoningEffort = "high"'),
                ("critic", "gemini-4-neon", 'thinkingLevel = "high"'),
                ("explorer", "claude-sonnet-4-5-20250929", 'serviceTier = "flex"'),
            )
        )
        for role in ("critic", "explorer"):
            (self.skill / "roles" / f"{role}.md").write_text("")
        self.write_roster(rows)
        code, out = self.run_main("roster", "--shape")
        self.assertEqual(code, 0, out)
        self.assertEqual(out.count(": ok: "), 4, out)

    def test_committed_roster_required(self) -> None:
        local = T3_ROW
        cases: dict[str, tuple[bytes | None, str | None, int, str]] = {
            "broken committed, valid local": (
                T3_ROW.replace('"claude-opus-5-5"', "false").encode(),
                local,
                1,
                "implementer (in .delegation/roster.toml): FAIL",
            ),
            "local only": (None, local, 3, "roster.local.toml alone is not one"),
            "invalid local only": (
                None,
                "[roles.",
                3,
                "roster.local.toml alone is not one",
            ),
            "directory": (b"", None, 1, "roster.toml is not a regular file"),
            "not UTF-8": (b'[roles.x]\nvendor = "\xff"\n', None, 1, "not valid UTF-8"),
        }
        delegation = self.root / ".delegation"
        for label, (committed, local_text, want, message) in cases.items():
            with self.subTest(label):
                self.addCleanup(shutil.rmtree, delegation, True)
                shutil.rmtree(delegation, ignore_errors=True)
                delegation.mkdir(parents=True)
                target = delegation / "roster.toml"
                if label == "directory":
                    target.mkdir()
                elif committed is not None:
                    target.write_bytes(committed)
                if local_text is not None:
                    self.write_roster(local_text, "roster.local.toml")
                code, out = self.run_main("roster", "--shape")
                self.assertEqual((code, "Traceback" in out), (want, False), out)
                self.assertIn(message, out)

    @unittest.skipIf(os.geteuid() == 0, "root can search any directory")
    def test_unsearchable_roster_dir_is_named(self) -> None:
        self.write_roster(T3_ROW)
        delegation = self.root / ".delegation"
        delegation.chmod(0)
        self.addCleanup(delegation.chmod, 0o755)
        code, out = self.run_main("roster", "--shape")
        self.assertEqual((code, "Traceback" in out), (1, False), out)
        self.assertIn("cannot be inspected", out)

    def test_linked_roster_dir_is_invalid(self) -> None:
        elsewhere = self.root.parent / "elsewhere"
        elsewhere.mkdir()
        self.root.mkdir()
        (self.root / ".delegation").symlink_to(elsewhere)
        code, out = self.run_main("roster", "--shape")
        self.assertEqual(code, 1, out)
        self.assertIn(".delegation is a link", out)

    def test_same_family_review(self) -> None:
        for value, want in (('"accepted"', 0), ('"yes"', 1), ("true", 1)):
            with self.subTest(value):
                self.write_roster(f"same_family_review = {value}\n" + T3_ROW)
                code, out = self.run_main("roster")
                self.assertEqual(code, want, out)

    def test_roster_shape_skips_model_lists(self) -> None:
        self.write_roster(REVIEWER_ROW)
        self.assertEqual(self.run_main("roster")[0], 1)
        code, out = self.run_main("roster", "--shape")
        self.assertEqual(code, 0, out)
        self.assertIn("list not checked", out)

    def councils(self, text: str, *flags: str, name: str = "councils.toml") -> str:
        """Write one councils file, check it, and return "<exit code> <output>"."""
        self.write_roster(text, name)
        code, out = self.run_main("councils", *flags)
        self.assertNotIn("Traceback", out)
        return f"{code} {out}"

    def test_councils_absent_is_ok(self) -> None:
        for flags in ((), ("--shape",)):
            code, out = self.run_main("councils", *flags)
            self.assertEqual(code, 0, out)
            self.assertIn("councils.toml is optional", out)

    def test_councils_ok(self) -> None:
        self.refresh()
        out = self.councils(MODEL_COUNCIL + PERSPECTIVE_COUNCIL)
        for text in (
            "0 # councils: ",
            "default_model: ok: standard",
            "model.standard: ok: 2 members",
            "model.standard.members[1] 'A': ok: shape ok: t3 claude-opus-5-5",
            "model.standard.members[2]: ok: ",
            "model.standard.judge: ok: ",
            "perspective.pro: ok: 2 advisors, peer review off",
            "perspective.pro.advisors[2] 'Custom lens': ok: ",
            "perspective.pro.chair: ok: ",
        ):
            self.assertIn(text, out)
        on = PERSPECTIVE_COUNCIL.replace("chair =", "peer_review = true\nchair =")
        self.assertIn("peer review on", self.councils(on))

    def test_councils_failures(self) -> None:
        model, view = MODEL_COUNCIL, PERSPECTIVE_COUNCIL
        judge = f"judge = {T3_SEAT}\n"
        chair = f"chair = {T3_SEAT}\n"
        cases = {
            "dangling model default": (
                model.replace('default_model = "standard"', 'default_model = "pro"'),
                "default_model: FAIL",
            ),
            "dangling perspective default": (
                'default_perspective = "standard"\n' + view,
                "default_perspective: FAIL",
            ),
            "default type": (
                model.replace('default_model = "standard"', "default_model = []"),
                "default_model: FAIL",
            ),
            "one member": (
                f"[model.x]\nmembers = [{T3_SEAT}]\n{judge}",
                "members must list at least 2",
            ),
            "one advisor": (
                f"[perspective.x]\nadvisors = [{lens_seat('A')}]\n{chair}",
                "advisors must list at least 2",
            ),
            "members type": (
                f'[model.x]\nmembers = "ab"\n{judge}',
                "members must list at least 2",
            ),
            "member type": (
                f"[model.x]\nmembers = [{T3_SEAT}, 1]\n{judge}",
                "members[2]: FAIL: entry is not a table",
            ),
            "duplicate lens": (
                view.replace("Custom lens", "contrarian "),
                "duplicate lens",
            ),
            "empty lens": (view.replace("Custom lens", " "), "advisors[2]: FAIL"),
            "missing lens": (
                view.replace('lens = "Custom lens", ', ""),
                "advisors[2]: FAIL",
            ),
            "empty label": (model.replace('"A"', '""'), "members[1]: FAIL"),
            "missing judge": (model.replace(judge, ""), "missing judge"),
            "missing chair": (view.replace(chair, ""), "missing chair"),
            "judge label": (
                model.replace(judge, f"judge = {T3_SEAT[:-2]}, label = 'J' }}\n"),
                "judge: FAIL: unknown key(s) for t3: label",
            ),
            "peer_review type": (
                view + 'peer_review = "yes"\n',
                "peer_review must be true or false",
            ),
            "peer_review on model": (
                model + "peer_review = true\n",
                "unknown key(s): peer_review",
            ),
            "member key": (
                model.replace('label = "A"', 'lens = "A"'),
                "unknown key(s) for t3: lens",
            ),
            "top-level key": ("other = 1\n" + model, "unknown top-level key"),
            "council name": (model.replace("[model.", "[model.X"), "invalid council"),
            "council type": ("[model]\nx = 1\n", "council is not a table"),
            "kind type": ("model = 1\n", "model must hold"),
            "empty file": ("", "has no [model.<name>]"),
            "invalid TOML": ("[model.", "not valid TOML"),
        }
        for label, (text, want) in cases.items():
            with self.subTest(label):
                out = self.councils(text, "--shape")
                self.assertEqual(out[0], "1", out)
                self.assertIn(want, out)

    def test_councils_refuse_credentials(self) -> None:
        cases = {
            "key": MODEL_COUNCIL + 'api_key = "x"\n',
            "member value": MODEL_COUNCIL.replace('"A"', '"sk-ant-probe0000"'),
            "lens value": PERSPECTIVE_COUNCIL.replace(
                "Custom lens", "https://llm.internal/v1"
            ),
        }
        for label, text in cases.items():
            for name in ("councils.toml", "councils.local.toml"):
                with self.subTest(label, file=name):
                    self.write_roster(MODEL_COUNCIL, "councils.toml")
                    out = self.councils(text, "--shape", name=name)
                    self.assertEqual(out[0], "1", out)
                    self.assertIn("credential-like", out)
                    (self.root / ".delegation" / name).unlink()

    def test_councils_refuse_links_and_non_files(self) -> None:
        delegation = self.root / ".delegation"
        elsewhere = self.root.parent / "elsewhere"
        elsewhere.mkdir()
        (elsewhere / "councils.toml").write_text(MODEL_COUNCIL)
        for name in ("councils.toml", "councils.local.toml"):
            for kind in ("link", "dangling link", "directory", "not UTF-8"):
                with self.subTest(kind, file=name):
                    shutil.rmtree(delegation, ignore_errors=True)
                    delegation.mkdir(parents=True)
                    target, want = delegation / name, "is a link"
                    if kind == "link":
                        target.symlink_to(elsewhere / "councils.toml")
                    elif kind == "dangling link":
                        target.symlink_to(elsewhere / "absent")
                    elif kind == "directory":
                        target.mkdir()
                        want = "is not a regular file"
                    else:
                        target.write_bytes(b'x = "\xff"\n')
                        want = "not valid UTF-8"
                    code, out = self.run_main("councils", "--shape")
                    self.assertEqual(code, 1, out)
                    self.assertIn(want, out)
        shutil.rmtree(delegation)
        delegation.symlink_to(elsewhere)
        code, out = self.run_main("councils", "--shape")
        self.assertEqual(code, 1, out)
        self.assertIn(".delegation is a link", out)

    def test_local_councils(self) -> None:
        out = self.councils(PERSPECTIVE_COUNCIL, "--shape", name="councils.local.toml")
        self.assertEqual(out[0], "0", out)
        self.assertIn("councils.local.toml", out)
        # Replaces the committed file whole, with no model-list check on it.
        self.write_roster(MODEL_COUNCIL, "councils.toml")
        local = PERSPECTIVE_COUNCIL.replace(
            lens_seat("Custom lens", CODEX_SEAT), lens_seat("Custom lens")
        )
        out = self.councils(local, name="councils.local.toml")
        self.assertEqual(out[0], "0", out)
        self.assertNotIn("model.standard", out)
        # A default resolves only within its own file.
        out = self.councils(
            'default_model = "standard"\n' + local, name="councils.local.toml"
        )
        self.assertIn("default_model: FAIL", out)
        self.write_roster(local, "councils.local.toml")
        for text, want in (
            (
                MODEL_COUNCIL.replace('"A"', '""'),
                "model.standard.members[1] (in .delegation/councils.toml): FAIL",
            ),
            ("[model.", "councils.toml is not valid TOML"),
        ):
            with self.subTest(want):
                out = self.councils(text)
                self.assertEqual(out[0], "1", out)
                self.assertIn(want, out)

    def test_councils_model_lists(self) -> None:
        self.assertIn(models.REFRESH_HINT, self.councils(MODEL_COUNCIL))
        out = self.councils(MODEL_COUNCIL, "--shape")
        self.assertEqual(out[0], "0", out)
        self.assertIn("list not checked", out)
        self.refresh()
        self.assertEqual(self.councils(MODEL_COUNCIL)[0], "0")
        out = self.councils(MODEL_COUNCIL.replace('"high"', '"ultra"'))
        self.assertEqual(out[0], "1", out)
        self.assertIn("does not list effort ultra", out)

    def test_councils_example_is_valid(self) -> None:
        example = Path(models.__file__).parent.parent / "councils.example.toml"
        out = self.councils(example.read_text(), "--shape")
        self.assertEqual(out[0], "0", out)

    def test_councils_whitespace_summary_and_auth_name(self) -> None:
        # Whitespace-only model or effort fails (effective and overridden committed).
        blank_model = MODEL_COUNCIL.replace(
            'judge = { vendor = "t3", model = "claude-opus-5-5"',
            'judge = { vendor = "t3", model = "   "',
        )
        assert blank_model != MODEL_COUNCIL
        out = self.councils(blank_model, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("model.standard: FAIL", out)
        self.assertNotIn("model.standard: ok", out)
        self.assertIn("model.standard.judge: FAIL", out)
        local = PERSPECTIVE_COUNCIL.replace(
            lens_seat("Custom lens", CODEX_SEAT), lens_seat("Custom lens")
        )
        self.write_roster(local, "councils.local.toml")
        blank_effort = MODEL_COUNCIL.replace('effort = "high"', 'effort = "   "')
        out = self.councils(blank_effort, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("(in .delegation/councils.toml): FAIL", out)
        (self.root / models.LOCAL_COUNCILS).unlink()
        # A council named after a domain word like "auth" is accepted, while a
        # credential-like key inside it is still refused.
        auth_council = MODEL_COUNCIL.replace(
            "[model.standard]", "[model.auth]"
        ).replace('default_model = "standard"', 'default_model = "auth"')
        out = self.councils(auth_council, "--shape")
        self.assertEqual(out[0], "0", out)
        out = self.councils(auth_council + 'api_key = "nope"\n', "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("credential-like key", out)
        # A credential-like value used as a key must be rejected without echoing the marker.
        marker = "sk-synthetic-redaction-probe-9999"
        bad_key = MODEL_COUNCIL.replace("[model.standard]", f'[model."{marker}"]')
        out = self.councils(bad_key, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("credential-like key under model", out)
        self.assertNotIn(marker, out)
        # Nested key matching both a credential word and a synthetic marker stays redacted.
        both_key = MODEL_COUNCIL + f'"api_key_{marker}" = "nope"\n'
        out = self.councils(both_key, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("credential-like key under model.standard", out)
        self.assertNotIn(marker, out)
        # Duplicate credential-shaped table rejected by TOML parser stays redacted.
        dup_table = f'[model."{marker}"]\n[model."{marker}"]\n'
        out = self.councils(dup_table, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("not valid TOML", out)
        self.assertNotIn(marker, out)
        # Location extraction anchors to the parser's terminal suffix, not table text.
        loc_spoof = (
            '[model."at line 818, column 928"]\n[model."at line 818, column 928"]\n'
        )
        out = self.councils(loc_spoof, "--shape")
        self.assertEqual(out[0], "1", out)
        self.assertIn("at line 2, column 33", out)
        self.assertNotIn("818", out)


if __name__ == "__main__":
    unittest.main()
