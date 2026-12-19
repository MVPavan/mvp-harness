"""Read-only single-file HTML portfolio dashboard generator for COS (zero spawns, zero target writes).

Renders verified local materialized views (`PortfolioDigestV1`, local Beads Hub rows,
and strictly metadata-only Forge Cache items) into an offline self-contained HTML
document compatible with T3 Code's `html_preview` / `html_render` theme variables.
"""

from __future__ import annotations

import argparse
import html
import json
import os
import tempfile
from collections.abc import Mapping, Sequence
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from cos.contracts import EnrollmentV1
from cos.hub_query import HubQueryError, load_verified_hub_snapshot
from cos.portfolio import (
    PortfolioDigestV1,
    ProjectPortfolioEntry,
    build_portfolio_digest,
)

MAX_TITLE_LEN = 96


def _esc(value: object) -> str:
    return html.escape(str(value), quote=True)


def _pill(text: str, tone: str = "muted") -> str:
    return f'<span class="pill pill-{tone}">{_esc(text)}</span>'


def _check_pill(state: str) -> str:
    tones = {
        "PASSED": "ok",
        "FAILED": "bad",
        "PENDING": "warn",
        "EMPTY": "muted",
        "UNKNOWN": "warn",
        "MISSING": "warn",
        "SKIPPED": "muted",
    }
    return _pill(state, tones.get(state, "muted"))


def _review_pill(state: str) -> str:
    tones = {
        "APPROVED": "ok",
        "CHANGES_REQUESTED": "bad",
        "REVIEW_REQUIRED": "warn",
        "NONE": "muted",
    }
    return _pill(state, tones.get(state, "muted"))


def _forge_badge_tone(status: str, overdue: bool) -> tuple[str, str]:
    if status == "ok" and not overdue:
        return "forge ok", "ok"
    if status == "ok" and overdue:
        return "forge overdue", "warn"
    if status == "never_synced":
        return "forge unsynced", "muted"
    return f"forge {status}", "bad"


def _row_brief(bid: str, hub_rows: Mapping[str, Mapping[str, Any]]) -> dict[str, Any]:
    raw = hub_rows.get(bid, {})
    raw_title = str(raw.get("title") or "(unavailable in snapshot)")
    if len(raw_title) > MAX_TITLE_LEN:
        raw_title = raw_title[: MAX_TITLE_LEN - 1] + "…"
    return {
        "id": bid,
        "title": raw_title,
        "priority": raw.get("priority"),
    }


def _project_counts(entry: ProjectPortfolioEntry) -> dict[str, int]:
    hs = entry.hub_summary
    if hs is None:
        return {
            "total_open": 0,
            "ready": 0,
            "backlog": 0,
            "due_snooze": 0,
            "dep_blocked": 0,
            "stored_blocked": 0,
            "human_decisions": 0,
            "open_gates": 0,
            "lease_anomalies": 0,
            "cross_held": 0,
            "active_prs": len(entry.active_forge_items),
        }
    return {
        "total_open": hs.total_open,
        "ready": len(hs.ready_ids),
        "backlog": len(hs.backlog_ids),
        "due_snooze": len(hs.due_snooze_ids),
        "dep_blocked": len(hs.dependency_blocked_ids),
        "stored_blocked": len(hs.stored_only_blocked_ids),
        "human_decisions": len(hs.human_decision_ids),
        "open_gates": len(hs.open_gate_ids),
        "lease_anomalies": len(hs.lease_unknown_or_expired_ids),
        "cross_held": len(hs.cross_project_held_ids),
        "active_prs": len(entry.active_forge_items),
    }


def render_dashboard_html(
    digest: PortfolioDigestV1,
    *,
    enrollments: Sequence[EnrollmentV1] = (),
    hub_rows: Mapping[str, Mapping[str, Any]] | None = None,
    waiting_t3_threads: Sequence[Mapping[str, str]] = (),
    hub_dir_label: str = "hub.local/cos-v1",
    forge_dir_label: str = "forge-cache/",
) -> str:
    """Render a self-contained read-only HTML dashboard from verified COS digest data."""
    rows_map: Mapping[str, Mapping[str, Any]] = hub_rows or {}
    enroll_by_key: dict[str, EnrollmentV1] = {e.logical_key: e for e in enrollments}
    proj_keys = sorted(digest.projects.keys())
    counts_by_proj: dict[str, dict[str, int]] = {
        k: _project_counts(digest.projects[k]) for k in proj_keys
    }

    tot_open = sum(c["total_open"] for c in counts_by_proj.values())
    tot_ready = sum(c["ready"] for c in counts_by_proj.values())
    tot_human = sum(c["human_decisions"] for c in counts_by_proj.values())
    tot_waiting_t3 = len(waiting_t3_threads)
    tot_waiting_all = tot_human + tot_waiting_t3
    tot_prs = sum(c["active_prs"] for c in counts_by_proj.values())
    tot_anomalies = sum(
        c["due_snooze"] + c["stored_blocked"] + c["lease_anomalies"] + c["open_gates"]
        for c in counts_by_proj.values()
    )

    gen_str = digest.generated_at.astimezone(UTC).strftime("%Y-%m-%d %H:%M UTC")
    forge_kpi_sub = (
        "Forge Cache overdue · metadata-only"
        if digest.forge_overdue
        else "Forge Cache fresh · metadata-only"
    )

    # Inline SVG horizontal stacked bar chart (fixed pixel height)
    svg_height = max(92, 42 + len(proj_keys) * 44)
    max_open = max((c["total_open"] for c in counts_by_proj.values()), default=1) or 1
    chart_rows: list[str] = []
    for idx, k in enumerate(proj_keys):
        c = counts_by_proj[k]
        y = 14 + idx * 44
        other_open = max(
            0,
            c["total_open"]
            - c["ready"]
            - c["backlog"]
            - c["dep_blocked"]
            - c["stored_blocked"]
            - c["due_snooze"],
        )
        segs = (
            ("Ready", c["ready"], "var(--chart-2, #10b981)"),
            ("Backlog", c["backlog"], "var(--chart-1, #3b82f6)"),
            ("Blocked", c["dep_blocked"] + c["stored_blocked"], "var(--destructive, #ef4444)"),
            ("Due snooze", c["due_snooze"], "var(--warning, #f59e0b)"),
            ("In progress / other", other_open, "var(--chart-4, #8b5cf6)"),
        )
        x = 112.0
        rects: list[str] = []
        for label, val, fill in segs:
            if val <= 0:
                continue
            w = max(3.0, (val / max_open) * 470.0)
            rects.append(
                f'<rect x="{x:.1f}" y="{y}" width="{w:.1f}" height="20" rx="3" fill="{fill}">'
                f"<title>{_esc(k)} · {label}: {val}</title></rect>"
            )
            x += w + 1.5
        chart_rows.append(
            f'<text x="0" y="{y + 14}" class="svg-label">{_esc(k)}</text>'
            + "".join(rects)
            + f'<text x="{min(648.0, x + 6):.1f}" y="{y + 14}" class="svg-num">{c["total_open"]} open</text>'
        )

    legend_y = svg_height - 14
    if proj_keys:
        svg_chart = (
            f'<svg viewBox="0 0 680 {svg_height}" width="100%" height="{svg_height}" '
            'role="img" aria-label="Open beads breakdown by project">'
            + "".join(chart_rows)
            + f'<g transform="translate(0, {legend_y})" class="svg-legend">'
            '<rect x="0" y="-8" width="10" height="10" rx="2" fill="var(--chart-2, #10b981)"/><text x="15" y="1">Ready</text>'
            '<rect x="78" y="-8" width="10" height="10" rx="2" fill="var(--chart-1, #3b82f6)"/><text x="93" y="1">Backlog</text>'
            '<rect x="168" y="-8" width="10" height="10" rx="2" fill="var(--destructive, #ef4444)"/><text x="183" y="1">Blocked</text>'
            '<rect x="256" y="-8" width="10" height="10" rx="2" fill="var(--warning, #f59e0b)"/><text x="271" y="1">Due snooze</text>'
            '<rect x="366" y="-8" width="10" height="10" rx="2" fill="var(--chart-4, #8b5cf6)"/><text x="381" y="1">In progress / other</text>'
            "</g></svg>"
        )
    else:
        svg_chart = '<p class="muted-note">No enrolled projects in this digest snapshot.</p>'

    # Unified Human Queue & Attention Inbox rows
    waiting_rows: list[tuple[str, str, str, str, str]] = []
    for t in waiting_t3_threads:
        waiting_rows.append(
            (
                str(t.get("project") or "-"),
                "T3 waiting",
                str(t.get("thread_id") or "-"),
                str(t.get("title") or "Thread waiting for input"),
                "bad",
            )
        )
    for k in proj_keys:
        hs = digest.projects[k].hub_summary
        if hs is None:
            continue
        for bid in hs.human_decision_ids:
            rb = _row_brief(bid, rows_map)
            waiting_rows.append((k, "bd human", rb["id"], rb["title"], "bad"))
        for bid in hs.open_gate_ids:
            rb = _row_brief(bid, rows_map)
            waiting_rows.append((k, "open gate", rb["id"], rb["title"], "bad"))
        for bid in hs.stored_only_blocked_ids:
            rb = _row_brief(bid, rows_map)
            waiting_rows.append((k, "stored-blocked", rb["id"], rb["title"], "warn"))
        for bid in hs.lease_unknown_or_expired_ids:
            rb = _row_brief(bid, rows_map)
            waiting_rows.append((k, "stale lease", rb["id"], rb["title"], "warn"))
        for bid in hs.due_snooze_ids[:5]:
            rb = _row_brief(bid, rows_map)
            waiting_rows.append((k, "due snooze", rb["id"], rb["title"], "info"))

    if waiting_rows:
        trs = "".join(
            f"<tr><td><strong>{_esc(proj)}</strong></td><td>{_pill(src, tone)}</td>"
            f"<td><code>{_esc(bid)}</code></td><td>{_esc(title)}</td></tr>"
            for proj, src, bid, title, tone in waiting_rows
        )
        waiting_html = (
            '<div class="table-wrap"><table><thead><tr>'
            "<th>Project</th><th>Source</th><th>Item</th><th>Summary (trusted local view)</th>"
            f"</tr></thead><tbody>{trs}</tbody></table></div>"
        )
    else:
        waiting_html = '<p class="muted-note">No items waiting on human across enrolled projects.</p>'

    # Overview cards & per-project panels
    overview_cards: list[str] = []
    project_panels: list[str] = []
    for k in proj_keys:
        entry = digest.projects[k]
        c = counts_by_proj[k]
        enroll = enroll_by_key.get(k)
        repo_id = enroll.repo_identity if enroll else k
        profile_ver = (
            enroll.lead_binding.profile_version
            if enroll and enroll.lead_binding
            else "unpinned"
        )
        lead_model = (
            enroll.lead_binding.model if enroll and enroll.lead_binding else "none"
        )
        hub_badge = (
            _pill("hub overdue", "warn")
            if entry.hub_overdue
            else (_pill("hub ok", "ok") if entry.hub_summary is not None else _pill("hub unavailable", "bad"))
        )
        f_label, f_tone = _forge_badge_tone(entry.forge_status, entry.forge_overdue)
        forge_badge = _pill(f_label, f_tone)
        obs_str = (
            entry.hub_observed_at.astimezone(UTC).strftime("%Y-%m-%d %H:%M UTC")
            if entry.hub_observed_at
            else "unavailable"
        )

        overview_cards.append(
            f"""
    <div class="card proj-card">
      <div class="proj-head">
        <div>
          <div class="proj-title">{_esc(k)}</div>
          <div class="sub">{_esc(repo_id)} · {_esc(profile_ver)}</div>
        </div>
        <div class="badges">{hub_badge}{forge_badge}</div>
      </div>
      <div class="mini-grid">
        <div><span class="mini-k">Open</span><span class="mini-v">{c["total_open"]}</span></div>
        <div><span class="mini-k">Ready</span><span class="mini-v v-ok">{c["ready"]}</span></div>
        <div><span class="mini-k">Blocked</span><span class="mini-v v-bad">{c["dep_blocked"] + c["stored_blocked"]}</span></div>
        <div><span class="mini-k">bd human</span><span class="mini-v">{c["human_decisions"]}</span></div>
        <div><span class="mini-k">Active PRs</span><span class="mini-v">{c["active_prs"]}</span></div>
        <div><span class="mini-k">Anomalies</span><span class="mini-v v-warn">{c["due_snooze"] + c["stored_blocked"] + c["lease_anomalies"] + c["open_gates"]}</span></div>
      </div>
      <div class="proj-foot">
        <span class="sub">Lead: {"pinned" if enroll and enroll.lead_binding else "unpinned"} · {_esc(lead_model)}</span>
        <button type="button" class="link-btn" data-jump="{_esc(k)}">Inspect project →</button>
      </div>
    </div>"""
        )

        # Strictly metadata-only PR table (never titles/bodies/comments/branch names)
        if entry.forge_status not in ("ok", "never_synced"):
            pr_block = (
                f'<p class="muted-note">Forge status: {_pill(entry.forge_status, "bad")} — '
                "PR availability withheld (quarantined or access-denied).</p>"
            )
        elif entry.active_forge_items:
            pr_trs = "".join(
                f'<tr><td><a href="{_esc(pr.url)}" target="_blank" rel="noopener">#{pr.number}</a></td>'
                f"<td>{_pill(pr.state, 'info')}</td>"
                f"<td>{_check_pill(pr.check_state)}</td>"
                f"<td>{_review_pill(pr.review_state)}</td>"
                f'<td class="mono">{_esc(pr.updated_at[:10])}</td></tr>'
                for pr in sorted(entry.active_forge_items, key=lambda x: x.number, reverse=True)
            )
            pr_block = (
                '<div class="table-wrap"><table><thead><tr>'
                "<th>PR</th><th>State</th><th>Checks</th><th>Review</th><th>Updated</th>"
                f"</tr></thead><tbody>{pr_trs}</tbody></table></div>"
            )
        else:
            pr_block = '<p class="muted-note">No active open PRs in Forge Cache.</p>'

        hs = entry.hub_summary
        attn_items: list[tuple[str, dict[str, Any], str]] = []
        ready_block = '<p class="muted-note">Beads Hub summary unavailable for this project.</p>'
        if hs is not None:
            attn_items = (
                [("bd human", _row_brief(bid, rows_map), "bad") for bid in hs.human_decision_ids]
                + [("open gate", _row_brief(bid, rows_map), "bad") for bid in hs.open_gate_ids]
                + [("stored-blocked", _row_brief(bid, rows_map), "warn") for bid in hs.stored_only_blocked_ids]
                + [("stale lease", _row_brief(bid, rows_map), "warn") for bid in hs.lease_unknown_or_expired_ids]
                + [("due snooze", _row_brief(bid, rows_map), "info") for bid in hs.due_snooze_ids[:10]]
                + [("dep-blocked", _row_brief(bid, rows_map), "muted") for bid in hs.dependency_blocked_ids[:6]]
            )
            if hs.ready_ids:
                ready_trs = "".join(
                    f'<tr><td><code>{_esc(rb["id"])}</code></td>'
                    f'<td>{_pill("P" + str(rb["priority"]) if rb["priority"] is not None else "-", "muted")}</td>'
                    f'<td>{_esc(rb["title"])}</td></tr>'
                    for rb in (_row_brief(bid, rows_map) for bid in hs.ready_ids[:8])
                )
                ready_block = (
                    '<div class="table-wrap"><table><thead><tr>'
                    f'<th>Bead</th><th>Pri</th><th>Ready Queue (top {min(8, c["ready"])} of {c["ready"]})</th>'
                    f"</tr></thead><tbody>{ready_trs}</tbody></table></div>"
                )
            else:
                ready_block = '<p class="muted-note">No ready beads in current snapshot.</p>'

        if attn_items:
            attn_trs = "".join(
                f'<tr><td>{_pill(kind, tone)}</td><td><code>{_esc(x["id"])}</code></td><td>{_esc(x["title"])}</td></tr>'
                for kind, x, tone in attn_items
            )
            attn_block = (
                '<div class="table-wrap"><table><thead><tr>'
                "<th>Bucket</th><th>Bead</th><th>Summary (local Beads)</th>"
                f"</tr></thead><tbody>{attn_trs}</tbody></table></div>"
            )
        else:
            attn_block = '<p class="muted-note">No blockers or anomalies.</p>'

        project_panels.append(
            f"""
    <section class="panel" id="panel-{_esc(k)}" data-panel="{_esc(k)}" role="tabpanel">
      <div class="card">
        <div class="proj-head">
          <div>
            <div class="proj-title">{_esc(k)}</div>
            <div class="sub">{_esc(repo_id)} · Hub observed {_esc(obs_str)} · Forge cursor {_esc(entry.forge_cursor or "-")}</div>
          </div>
          <div class="badges">{hub_badge}{forge_badge}</div>
        </div>
        <div class="mini-grid">
          <div><span class="mini-k">Open</span><span class="mini-v">{c["total_open"]}</span></div>
          <div><span class="mini-k">Ready</span><span class="mini-v v-ok">{c["ready"]}</span></div>
          <div><span class="mini-k">Backlog</span><span class="mini-v">{c["backlog"]}</span></div>
          <div><span class="mini-k">Dep blocked</span><span class="mini-v v-bad">{c["dep_blocked"]}</span></div>
          <div><span class="mini-k">Stored blocked</span><span class="mini-v v-warn">{c["stored_blocked"]}</span></div>
          <div><span class="mini-k">Due snooze</span><span class="mini-v v-warn">{c["due_snooze"]}</span></div>
        </div>
      </div>

      <div class="card">
        <h3>Active PRs <span class="sub">(metadata-only · zero raw GitHub titles/bodies/branches)</span></h3>
        {pr_block}
      </div>

      <div class="card">
        <h3>Waiting on Human &amp; Anomaly Buckets</h3>
        {attn_block}
      </div>

      <div class="card">
        <h3>Ready Work Sample</h3>
        {ready_block}
      </div>
    </section>"""
        )

    tab_buttons = [
        '<button type="button" class="tab active" role="tab" aria-selected="true" data-tab="overview">Overview</button>'
    ] + [
        f'<button type="button" class="tab" role="tab" aria-selected="false" data-tab="{_esc(k)}">'
        f'{_esc(k)} ({counts_by_proj[k]["total_open"]})</button>'
        for k in proj_keys
    ]

    hub_state_note = (
        f"Hub gen {digest.hub_generation}"
        if digest.hub_available
        else "Hub unavailable (fail-closed)"
    )
    failed_sources_banner = ""
    if digest.hub_failed_sources:
        fs_items = ", ".join(f"{k}: {code}" for k, code in sorted(digest.hub_failed_sources.items()))
        failed_sources_banner = (
            f'<div class="notice warn-notice">Failed hub sources on last attempt: {_esc(fs_items)}</div>'
        )

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>COS Portfolio Dashboard</title>
<style>
  :root {{ color-scheme: light dark; }}
  * {{ box-sizing: border-box; }}
  html, body {{
    margin: 0;
    padding: 0;
    font-family: var(--font-sans, system-ui, -apple-system, sans-serif);
    font-size: 13px;
    line-height: 1.45;
    color: var(--foreground, #111827);
  }}
  .wrap {{ display: flex; flex-direction: column; gap: 12px; }}
  .topbar {{ display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 8px; }}
  .tabs {{ display: flex; flex-wrap: wrap; gap: 6px; }}
  .tab {{
    appearance: none;
    border: 1px solid var(--border, #d1d5db);
    background: var(--card, rgba(127,127,127,0.06));
    color: var(--foreground, inherit);
    padding: 5px 11px;
    border-radius: var(--radius, 8px);
    font: inherit;
    font-weight: 500;
    cursor: pointer;
  }}
  .tab.active {{
    background: var(--primary, #2563eb);
    color: var(--primary-foreground, #ffffff);
    border-color: var(--primary, #2563eb);
  }}
  .tab:focus-visible, .link-btn:focus-visible {{ outline: 2px solid var(--ring, #2563eb); outline-offset: 1px; }}
  .meta-line {{ font-size: 11.5px; color: var(--muted-foreground, #6b7280); }}
  .kpi-row {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(125px, 1fr)); gap: 8px; }}
  .kpi {{
    background: var(--card, rgba(127,127,127,0.06));
    border: 1px solid var(--border, #d1d5db);
    border-radius: var(--radius, 8px);
    padding: 12px 14px;
  }}
  .kpi-label {{ font-size: 11px; color: var(--muted-foreground, #6b7280); text-transform: uppercase; letter-spacing: 0.04em; }}
  .kpi-val {{ font-size: 22px; font-weight: 700; margin-top: 2px; }}
  .kpi-sub {{ font-size: 11px; color: var(--muted-foreground, #6b7280); margin-top: 2px; }}
  .card {{
    background: var(--card, rgba(127,127,127,0.06));
    border: 1px solid var(--border, #d1d5db);
    border-radius: var(--radius, 8px);
    padding: 16px;
  }}
  .card h3 {{ margin: 0 0 10px 0; font-size: 13.5px; font-weight: 600; display: flex; flex-wrap: wrap; align-items: baseline; gap: 6px; }}
  .proj-grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(290px, 1fr)); gap: 10px; }}
  .proj-head {{ display: flex; justify-content: space-between; align-items: flex-start; gap: 8px; margin-bottom: 10px; }}
  .proj-title {{ font-size: 15px; font-weight: 700; }}
  .sub {{ font-size: 11.5px; font-weight: 400; color: var(--muted-foreground, #6b7280); }}
  .badges {{ display: flex; flex-wrap: wrap; gap: 4px; }}
  .mini-grid {{
    display: grid;
    grid-template-columns: repeat(3, 1fr);
    gap: 8px;
    padding: 8px 0;
    border-top: 1px solid var(--border, #e5e7eb);
    border-bottom: 1px solid var(--border, #e5e7eb);
  }}
  .mini-k {{ display: block; font-size: 10.5px; color: var(--muted-foreground, #6b7280); }}
  .mini-v {{ font-size: 15px; font-weight: 600; }}
  .v-ok {{ color: var(--success, #10b981); }}
  .v-warn {{ color: var(--warning, #d97706); }}
  .v-bad {{ color: var(--destructive, #ef4444); }}
  .proj-foot {{ display: flex; justify-content: space-between; align-items: center; margin-top: 10px; }}
  .link-btn {{ appearance: none; border: none; background: transparent; color: var(--primary, #2563eb); font: inherit; font-size: 12px; font-weight: 600; cursor: pointer; padding: 2px 4px; }}
  .pill {{ display: inline-block; font-size: 10.5px; font-weight: 600; padding: 1px 7px; border-radius: 999px; white-space: nowrap; }}
  .pill-ok {{ background: color-mix(in srgb, var(--success, #10b981) 16%, transparent); color: var(--success, #10b981); }}
  .pill-warn {{ background: var(--warning-surface, rgba(245,158,11,0.16)); color: var(--warning, #d97706); }}
  .pill-bad {{ background: var(--destructive-surface, rgba(239,68,68,0.16)); color: var(--destructive, #ef4444); }}
  .pill-info {{ background: var(--accent-surface, rgba(59,130,246,0.15)); color: var(--info, #3b82f6); }}
  .pill-muted {{ background: var(--secondary, rgba(127,127,127,0.14)); color: var(--muted-foreground, #6b7280); }}
  .table-wrap {{ overflow-x: auto; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 12px; }}
  th, td {{ text-align: left; padding: 6px 8px; border-bottom: 1px solid var(--border, #e5e7eb); vertical-align: top; }}
  th {{ font-size: 11px; color: var(--muted-foreground, #6b7280); font-weight: 600; }}
  tr:last-child td {{ border-bottom: none; }}
  td:first-child, td code {{ white-space: nowrap; }}
  code, .mono {{ font-family: var(--font-mono, ui-monospace, monospace); font-size: 11.5px; }}
  a {{ color: var(--primary, #2563eb); text-decoration: none; }}
  a:hover {{ text-decoration: underline; }}
  .svg-label {{ fill: var(--foreground, #111827); font-size: 12px; font-weight: 600; }}
  .svg-num, .svg-legend text {{ fill: var(--muted-foreground, #6b7280); font-size: 11px; }}
  .muted-note {{ margin: 0; color: var(--muted-foreground, #6b7280); font-size: 12px; }}
  .notice {{
    font-size: 11px;
    color: var(--muted-foreground, #6b7280);
    padding: 8px 12px;
    border-left: 3px solid var(--info, #3b82f6);
    background: var(--card, rgba(127,127,127,0.05));
    border-radius: 0 var(--radius, 8px) var(--radius, 8px) 0;
  }}
  .warn-notice {{ border-left-color: var(--warning, #d97706); }}
  .panel {{ display: flex; flex-direction: column; gap: 12px; }}
  .js-ready .panel {{ display: none; }}
  .js-ready .panel.active {{ display: flex; }}
  @media (prefers-reduced-motion: reduce) {{ * {{ transition: none !important; animation: none !important; }} }}
  @media print {{
    .panel {{ display: flex !important; break-inside: avoid; }}
    .tabs, .link-btn {{ display: none !important; }}
  }}
</style>
</head>
<body>
<div class="wrap">
  <div class="topbar">
    <div class="tabs" role="tablist" aria-label="COS Portfolio Views">
      {"".join(tab_buttons)}
    </div>
    <div class="meta-line">{_esc(hub_state_note)} · Zero-spawn snapshot · {_esc(gen_str)}</div>
  </div>
  {failed_sources_banner}

  <section class="panel active" id="panel-overview" data-panel="overview" role="tabpanel">
    <div class="kpi-row">
      <div class="kpi">
        <div class="kpi-label">Waiting on Human</div>
        <div class="kpi-val {"v-bad" if tot_waiting_all else "v-ok"}">{tot_waiting_all}</div>
        <div class="kpi-sub">{tot_human} bd human · {tot_waiting_t3} T3 paused</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Active PRs</div>
        <div class="kpi-val">{tot_prs}</div>
        <div class="kpi-sub">{_esc(forge_kpi_sub)}</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Ready Beads</div>
        <div class="kpi-val v-ok">{tot_ready}</div>
        <div class="kpi-sub">of {tot_open} open ({len(proj_keys)} repos)</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Beads Anomalies</div>
        <div class="kpi-val v-warn">{tot_anomalies}</div>
        <div class="kpi-sub">due-snooze · stored-blk · leases</div>
      </div>
    </div>

    <div class="card">
      <h3>Portfolio Work Breakdown <span class="sub">(source Dolt stores untouched)</span></h3>
      {svg_chart}
    </div>

    <div class="proj-grid">
      {"".join(overview_cards)}
    </div>

    <div class="card">
      <h3>Human Queue &amp; Attention Inbox <span class="sub">(T3 waiting + bd human + stored-blocked + stale leases + due-snooze)</span></h3>
      {waiting_html}
    </div>

    <div class="notice">
      Read-only zero-spawn view generated from verified local Beads Hub (<code>{_esc(hub_dir_label)}</code>) and metadata-only Forge Cache (<code>{_esc(forge_dir_label)}</code>). {_esc(digest.untrusted_data_notice)}
    </div>
  </section>

  {"".join(project_panels)}
</div>
<script>
(function () {{
  document.documentElement.classList.add('js-ready');
  var tabs = document.querySelectorAll('.tab');
  var panels = document.querySelectorAll('.panel');
  function activate(name) {{
    tabs.forEach(function (t) {{
      var on = t.getAttribute('data-tab') === name;
      t.classList.toggle('active', on);
      t.setAttribute('aria-selected', on ? 'true' : 'false');
    }});
    panels.forEach(function (p) {{
      p.classList.toggle('active', p.getAttribute('data-panel') === name);
    }});
  }}
  tabs.forEach(function (t) {{
    t.addEventListener('click', function () {{ activate(t.getAttribute('data-tab')); }});
  }});
  document.querySelectorAll('[data-jump]').forEach(function (b) {{
    b.addEventListener('click', function () {{ activate(b.getAttribute('data-jump')); }});
  }});
}})();
</script>
</body>
</html>
"""


def build_dashboard_from_cos_home(
    cos_home: Path,
    *,
    hub_dir: Path | None = None,
    forge_cache_dir: Path | None = None,
    hold_store_path: Path | None = None,
    enrollments_path: Path | None = None,
    now: datetime | None = None,
) -> str:
    """Load local COS home materialized views and render the read-only HTML dashboard."""
    resolved_home = cos_home.resolve()
    resolved_hub = hub_dir or (resolved_home / "hub.local" / "cos-v1")
    resolved_forge = forge_cache_dir or (resolved_home / "forge-cache")
    resolved_holds = hold_store_path or (resolved_home / "holds.json")
    resolved_enroll = enrollments_path or (resolved_home / "enrollments.local.json")

    enrollments: list[EnrollmentV1] = []
    if resolved_enroll.is_file():
        doc = json.loads(resolved_enroll.read_text(encoding="utf-8"))
        raw_list = doc.get("enrollments", []) if isinstance(doc, dict) else []
        enrollments = [EnrollmentV1.model_validate(item) for item in raw_list]

    project_to_repo = {
        e.logical_key: (e.forge.node_id, f"{e.forge.account}/{e.logical_key}")
        for e in enrollments
    }
    hub_max = min((e.freshness_budget.hub_max_age_seconds for e in enrollments), default=900)
    forge_max = min((e.freshness_budget.forge_max_age_seconds for e in enrollments), default=900)
    ts = now or datetime.now(UTC)

    digest = build_portfolio_digest(
        hub_dir=resolved_hub,
        forge_cache_dir=resolved_forge,
        hold_store_path=resolved_holds,
        project_to_repo=project_to_repo,
        now=ts,
        hub_max_age_seconds=hub_max,
        forge_max_age_seconds=forge_max,
    )

    hub_rows: dict[str, Mapping[str, Any]] = {}
    if digest.hub_available:
        try:
            snap, _health = load_verified_hub_snapshot(resolved_hub)
            raw_rows = snap.get("rows")
            if isinstance(raw_rows, dict):
                hub_rows = {str(k): v for k, v in raw_rows.items() if isinstance(v, Mapping)}
        except HubQueryError:
            hub_rows = {}

    return render_dashboard_html(digest, enrollments=enrollments, hub_rows=hub_rows)


def _atomic_write_text(dest: Path, content: str) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{dest.name}.", suffix=".tmp", dir=str(dest.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
        os.replace(tmp_name, dest)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Render a read-only single-file HTML COS portfolio dashboard from local views."
    )
    parser.add_argument("--cos-home", type=Path, default=Path("."), help="Path to <cos-home> directory")
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("cos-dashboard.local.html"),
        help="Output HTML path (relative to --cos-home if not absolute)",
    )
    args = parser.parse_args(argv)
    cos_home: Path = args.cos_home.resolve()
    out_path: Path = args.out if args.out.is_absolute() else (cos_home / args.out)
    rendered = build_dashboard_from_cos_home(cos_home)
    _atomic_write_text(out_path, rendered)
    print(f"OK wrote {out_path} ({len(rendered.encode('utf-8'))} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
