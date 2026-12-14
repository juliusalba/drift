#!/usr/bin/env python3
"""Local control panel for human-style walkthrough sessions."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import mimetypes
import shutil
import pathlib
import re
import subprocess
import tempfile
import threading
import uuid
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse


DEFAULT_DIR = pathlib.Path.home() / ".codex" / "walkthrough-sessions"


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def slugify(value: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-")
    return slug[:48] or "app"


def session_id(app: str) -> str:
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    return f"{stamp}-{slugify(app)}-{uuid.uuid4().hex[:6]}"


def md_escape(value: object) -> str:
    text = "" if value is None else str(value)
    return text.replace("|", "\\|").replace("\n", "<br>")


def event_diagnostics(event: dict) -> str:
    parts = []
    for label, key in (
        ("Summary", "diagnostics"),
        ("Console", "console"),
        ("Network", "network"),
        ("Logs", "logs"),
    ):
        value = str(event.get(key) or "").strip()
        if value:
            parts.append(f"{label}: {value}")
    return "\n".join(parts)


def render_markdown(session: dict) -> str:
    lines = [
        f"# {session.get('app', 'App')} Walkthrough Session",
        "",
        f"- Session: `{session.get('id', '')}`",
        f"- Target: `{session.get('target', '')}`",
        f"- Status: `{session.get('status', '')}`",
        f"- Started: {session.get('started_at', '')}",
        f"- Updated: {session.get('updated_at', '')}",
        f"- Scope: {session.get('scope', '')}",
        "",
        "## Timeline",
        "",
        "| Time | Type | Screen | Route | Action | Status | Expected | Actual | Diagnostics | Evidence |",
        "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |",
    ]
    for event in session.get("events", []):
        lines.append(
            "| {time} | `{type}` | {screen} | {route} | {action} | `{status}` | {expected} | {actual} | {diagnostics} | {evidence} |".format(
                time=md_escape(event.get("time", "")),
                type=md_escape(event.get("type", "")),
                screen=md_escape(event.get("screen", "")),
                route=md_escape(event.get("route", "")),
                action=md_escape(event.get("action", "")),
                status=md_escape(event.get("status", "")),
                expected=md_escape(event.get("expected", "")),
                actual=md_escape(event.get("actual", "")),
                diagnostics=md_escape(event_diagnostics(event)),
                evidence=md_escape(event.get("evidence", "")),
            )
        )
    lines.extend(["", "## Findings", ""])
    findings = [event for event in session.get("events", []) if event.get("type") in {"finding", "design-review"}]
    if findings:
        lines.extend(
            [
                "| Severity | Screen | Route | Component | Issue | Repro | Recommendation | Diagnostics | Evidence |",
                "| --- | --- | --- | --- | --- | --- | --- | --- | --- |",
            ]
        )
        for event in findings:
            lines.append(
                "| {severity} | {screen} | {route} | {component} | {actual} | {action} | {recommendation} | {diagnostics} | {evidence} |".format(
                    severity=md_escape(event.get("severity", "")),
                    screen=md_escape(event.get("screen", "")),
                    route=md_escape(event.get("route", "")),
                    component=md_escape(event.get("component", "")),
                    actual=md_escape(event.get("actual", "")),
                    action=md_escape(event.get("action", "")),
                    recommendation=md_escape(event.get("recommendation", "")),
                    diagnostics=md_escape(event_diagnostics(event)),
                    evidence=md_escape(event.get("evidence", "")),
                )
            )
    else:
        lines.append("No findings recorded yet.")
    lines.append("")
    return "\n".join(lines)


def run_command(cmd: list[str], timeout: int = 20) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, text=True, capture_output=True, timeout=timeout)


def simulator_window_bounds() -> tuple[int, int, int, int]:
    script = """
tell application "Simulator" to activate
delay 0.15
tell application "System Events"
  tell process "Simulator"
    set frontmost to true
    set win to window 1
    set p to position of win
    set s to size of win
    return (item 1 of p as text) & "," & (item 2 of p as text) & "," & (item 1 of s as text) & "," & (item 2 of s as text)
  end tell
end tell
"""
    result = run_command(["osascript", "-e", script], timeout=8)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or "Unable to read Simulator window bounds.")
    parts = [int(float(part.strip())) for part in result.stdout.strip().split(",")]
    if len(parts) != 4:
        raise RuntimeError(f"Unexpected Simulator bounds: {result.stdout.strip()}")
    return parts[0], parts[1], parts[2], parts[3]


def click_screen(x: int, y: int) -> None:
    script = f"""
tell application "System Events"
  click at {{{x}, {y}}}
end tell
"""
    result = run_command(["osascript", "-e", script], timeout=8)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or "Unable to click Simulator.")


def capture_simulator_screenshot(out_dir: pathlib.Path, label: str) -> pathlib.Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{dt.datetime.now().strftime('%Y%m%d-%H%M%S')}-{slugify(label)}.png"
    result = run_command(["xcrun", "simctl", "io", "booted", "screenshot", str(path)], timeout=30)
    if result.returncode != 0 or not path.exists():
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or "Unable to capture simulator screenshot.")
    return path


class Store:
    def __init__(self, root: pathlib.Path):
        self.root = root
        self.lock = threading.RLock()
        self.root.mkdir(parents=True, exist_ok=True)

    def json_path(self, sid: str) -> pathlib.Path:
        return self.root / f"{sid}.json"

    def md_path(self, sid: str) -> pathlib.Path:
        return self.root / f"{sid}.md"

    def problems_path(self, sid: str) -> pathlib.Path:
        return self.root / f"{sid}.problems.json"

    def artifacts_dir(self, sid: str) -> pathlib.Path:
        return self.root / f"{sid}-artifacts"

    def list_sessions(self) -> list[dict]:
        sessions = []
        for path in sorted(self.root.glob("*.json"), reverse=True):
            if path.name.endswith(".problems.json"):
                continue
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
            except json.JSONDecodeError:
                continue
            if not isinstance(data, dict) or not data.get("id"):
                continue
            sessions.append(
                {
                    "id": data.get("id"),
                    "app": data.get("app"),
                    "target": data.get("target"),
                    "status": data.get("status"),
                    "started_at": data.get("started_at"),
                    "updated_at": data.get("updated_at"),
                    "event_count": len(data.get("events", [])),
                    "markdown": str(self.md_path(data.get("id", ""))),
                    "problems": str(self.problems_path(data.get("id", ""))),
                    "markdown_url": f"/api/sessions/{data.get('id')}/report.md",
                    "problems_url": f"/api/sessions/{data.get('id')}/problems.json",
                    "artifacts": str(self.artifacts_dir(data.get("id", ""))),
                }
            )
        return sessions

    def enrich(self, session: dict) -> dict:
        sid = session["id"]
        for artifact in session.get("artifacts", []):
            path = pathlib.Path(str(artifact.get("path") or ""))
            if path.name and not artifact.get("url"):
                artifact["url"] = f"/api/sessions/{sid}/artifacts/{path.name}"
            if path.name and not artifact.get("mime"):
                artifact["mime"] = mimetypes.guess_type(path.name)[0] or ""
        session["markdown"] = str(self.md_path(sid))
        session["problems"] = str(self.problems_path(sid))
        session["markdown_url"] = f"/api/sessions/{sid}/report.md"
        session["problems_url"] = f"/api/sessions/{sid}/problems.json"
        session["artifacts_dir"] = str(self.artifacts_dir(sid))
        session["latest_event"] = session.get("events", [])[-1] if session.get("events") else None
        session["current_event"] = next(
            (event for event in reversed(session.get("events", [])) if event.get("type") != "summary"),
            session["latest_event"],
        )
        artifacts = session.get("artifacts", [])
        session["latest_artifact"] = artifacts[-1] if artifacts else None
        session["latest_visual_artifact"] = next(
            (
                artifact
                for artifact in reversed(artifacts)
                if str(artifact.get("mime") or "").startswith(("image/", "video/"))
            ),
            session["latest_artifact"],
        )
        return session

    def read(self, sid: str) -> dict:
        with self.lock:
            path = self.json_path(sid)
            if not path.exists():
                raise FileNotFoundError(sid)
            return self.enrich(json.loads(path.read_text(encoding="utf-8")))

    def write(self, session: dict) -> dict:
        with self.lock:
            session["updated_at"] = now_iso()
            sid = session["id"]
            self.json_path(sid).write_text(json.dumps(session, indent=2), encoding="utf-8")
            self.md_path(sid).write_text(render_markdown(session), encoding="utf-8")
            self.problems_path(sid).write_text(json.dumps(self.problems(session), indent=2), encoding="utf-8")
            return session

    def problems(self, session: dict) -> list[dict]:
        problems = []
        for index, event in enumerate(session.get("events", []), start=1):
            if event.get("type") not in {"finding", "design-review"}:
                continue
            severity = str(event.get("severity") or "P3")
            problems.append(
                {
                    "id": f"{session.get('id')}-{index}",
                    "source": "human-app-walkthrough",
                    "severity": severity,
                    "type": event.get("type"),
                    "app": session.get("app"),
                    "target": session.get("target"),
                    "screen": event.get("screen"),
                    "route": event.get("route"),
                    "component": event.get("component"),
                    "file": event.get("file"),
                    "line": int(event["line"]) if str(event.get("line") or "").isdigit() else None,
                    "title": event.get("actual") or event.get("action") or "Walkthrough finding",
                    "repro": event.get("action"),
                    "expected": event.get("expected"),
                    "actual": event.get("actual"),
                    "recommendation": event.get("recommendation"),
                    "variant": event.get("variant"),
                    "diagnostics": event_diagnostics(event),
                    "evidence": event.get("evidence"),
                    "time": event.get("time"),
                }
            )
        return problems

    def create(self, payload: dict) -> dict:
        with self.lock:
            app = str(payload.get("app") or "App")
            session = {
                "id": session_id(app),
                "app": app,
                "target": str(payload.get("target") or ""),
                "scope": str(payload.get("scope") or ""),
                "status": "active",
                "started_at": now_iso(),
                "updated_at": now_iso(),
                "events": [],
            }
            return self.write(session)

    def append_event(self, sid: str, payload: dict) -> dict:
        with self.lock:
            session = self.read(sid)
            event = {
                "time": now_iso(),
                "type": str(payload.get("type") or "action"),
                "screen": str(payload.get("screen") or ""),
                "route": str(payload.get("route") or ""),
                "component": str(payload.get("component") or ""),
                "file": str(payload.get("file") or ""),
                "line": str(payload.get("line") or ""),
                "action": str(payload.get("action") or ""),
                "expected": str(payload.get("expected") or ""),
                "actual": str(payload.get("actual") or ""),
                "status": str(payload.get("status") or "needs-review"),
                "evidence": str(payload.get("evidence") or ""),
                "diagnostics": str(payload.get("diagnostics") or ""),
                "console": str(payload.get("console") or ""),
                "network": str(payload.get("network") or ""),
                "logs": str(payload.get("logs") or ""),
                "severity": str(payload.get("severity") or ""),
                "recommendation": str(payload.get("recommendation") or ""),
                "variant": str(payload.get("variant") or ""),
                "x": str(payload.get("x") or ""),
                "y": str(payload.get("y") or ""),
                "element_label": str(payload.get("element_label") or ""),
                "selector": str(payload.get("selector") or ""),
                "confidence": str(payload.get("confidence") or ""),
                "screenshot_label": str(payload.get("screenshot_label") or ""),
            }
            session.setdefault("events", []).append(event)
            return self.write(session)

    def add_artifact(self, sid: str, payload: dict) -> dict:
        with self.lock:
            session = self.read(sid)
            source = pathlib.Path(str(payload.get("path") or "")).expanduser()
            if not source.exists() or not source.is_file():
                raise FileNotFoundError(str(source))
            dest_dir = self.artifacts_dir(sid)
            dest_dir.mkdir(parents=True, exist_ok=True)
            label = slugify(str(payload.get("label") or source.stem))
            dest = dest_dir / f"{len(list(dest_dir.iterdir())) + 1:03d}-{label}{source.suffix}"
            shutil.copy2(source, dest)
            public_path = f"/api/sessions/{sid}/artifacts/{dest.name}"
            session.setdefault("artifacts", []).append(
                {
                    "time": now_iso(),
                    "path": str(dest),
                    "url": public_path,
                    "source": str(source),
                    "label": str(payload.get("label") or source.name),
                    "kind": str(payload.get("kind") or ""),
                    "mime": mimetypes.guess_type(dest.name)[0] or "",
                }
            )
            return self.write(session)

    def finish(self, sid: str, payload: dict) -> dict:
        with self.lock:
            session = self.read(sid)
            session["status"] = str(payload.get("status") or "completed")
            if payload.get("summary"):
                session.setdefault("events", []).append(
                    {
                        "time": now_iso(),
                        "type": "summary",
                        "screen": "",
                        "route": "",
                        "component": "",
                        "file": "",
                        "line": "",
                        "action": "Finish session",
                        "expected": "",
                        "actual": str(payload.get("summary")),
                        "status": session["status"],
                        "evidence": "",
                        "diagnostics": "",
                        "console": "",
                        "network": "",
                        "logs": "",
                        "severity": "",
                        "recommendation": "",
                        "variant": "",
                        "x": "",
                        "y": "",
                        "element_label": "",
                        "selector": "",
                        "confidence": "",
                        "screenshot_label": "",
                    }
                )
            return self.write(session)

    def simulator_tap(self, sid: str, payload: dict) -> dict:
        x_pct = max(0.0, min(100.0, float(payload.get("x_pct") or 0)))
        y_pct = max(0.0, min(100.0, float(payload.get("y_pct") or 0)))
        label = str(payload.get("label") or "Manual tap")
        try:
            win_x, win_y, win_w, win_h = simulator_window_bounds()
            content_top = 28
            screen_x = round(win_x + (win_w * x_pct / 100))
            screen_y = round(win_y + content_top + ((win_h - content_top) * y_pct / 100))
            self.append_event(
                sid,
                {
                    "type": "manual_tap",
                    "screen": "Simulator",
                    "route": "Simulator.app",
                    "component": "Manual Control",
                    "action": f"Manual tap at {x_pct:.1f}%, {y_pct:.1f}%",
                    "expected": "The booted simulator receives a tap from the operator console.",
                    "actual": f"Clicked macOS screen coordinate {screen_x}, {screen_y}.",
                    "status": "running",
                    "x": f"{x_pct:.2f}",
                    "y": f"{y_pct:.2f}",
                    "element_label": label,
                    "selector": "manual-control",
                    "confidence": "operator",
                },
            )
            click_screen(screen_x, screen_y)
            shot = capture_simulator_screenshot(self.artifacts_dir(sid), "manual-tap")
            self.add_artifact(sid, {"path": str(shot), "label": "manual-tap", "kind": "screenshot"})
            return self.append_event(
                sid,
                {
                    "type": "step_finished",
                    "screen": "Simulator",
                    "route": "Simulator.app",
                    "component": "Manual Control",
                    "action": "Manual tap screenshot refreshed",
                    "expected": "A fresh screenshot is attached after the tap.",
                    "actual": str(shot),
                    "status": "passed",
                    "x": f"{x_pct:.2f}",
                    "y": f"{y_pct:.2f}",
                    "element_label": label,
                    "selector": "manual-control",
                    "confidence": "operator",
                    "screenshot_label": "manual-tap",
                    "evidence": str(shot),
                },
            )
        except Exception as exc:
            return self.append_event(
                sid,
                {
                    "type": "error_detected",
                    "screen": "Simulator",
                    "route": "Simulator.app",
                    "component": "Manual Control",
                    "action": f"Manual tap at {x_pct:.1f}%, {y_pct:.1f}%",
                    "expected": "Simulator receives the tap and screenshot refreshes.",
                    "actual": str(exc),
                    "status": "blocked",
                    "severity": "P2",
                    "x": f"{x_pct:.2f}",
                    "y": f"{y_pct:.2f}",
                    "element_label": label,
                    "selector": "manual-control",
                    "confidence": "operator",
                    "recommendation": "Keep Simulator visible and grant Accessibility permission for the terminal/Python process if macOS blocks clicks.",
                },
            )


HTML = r"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Walkthrough Sessions</title>
  <style>
    :root {
      color-scheme: dark;
      --bg: #11120f;
      --ink: #f3f1e8;
      --muted: #a7a397;
      --line: #34372f;
      --panel: #191b17;
      --panel-2: #20231e;
      --field: #121410;
      --accent: #a8ff2f;
      --accent-ink: #132000;
      --paper: #f6f5f1;
      --paper-ink: #191a16;
      --paper-muted: #71736b;
      --paper-line: #deddd7;
      --cyan: #37c8ff;
      --pink: #ff4d83;
      --warn: #f2c94c;
      --danger: #ff6b55;
      --ok: #4ee28a;
    }
    * { box-sizing: border-box; }
    html { height: 100%; overflow: hidden; }
    body {
      margin: 0;
      height: 100%;
      overflow: hidden;
      font-family: Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      background: #0b0c0a;
      color: var(--ink);
      letter-spacing: 0;
    }
    header {
      display: grid;
      grid-template-columns: minmax(220px, 1fr) minmax(260px, 420px) auto;
      align-items: center;
      gap: 14px;
      height: 46px;
      padding: 6px 12px;
      border-bottom: 1px solid var(--line);
      background: rgba(11,12,10,.94);
      backdrop-filter: blur(16px);
      position: sticky;
      top: 0;
      z-index: 2;
    }
    h1 { margin: 0; font-size: 13px; font-weight: 820; letter-spacing: .04em; }
    .command-context {
      min-width: 0;
      display: flex;
      align-items: center;
      gap: 10px;
    }
    .app-mark {
      width: 24px;
      height: 24px;
      display: grid;
      place-items: center;
      border-radius: 8px;
      background: var(--accent);
      color: var(--accent-ink);
      font-size: 12px;
      font-weight: 900;
    }
    .command-title {
      min-width: 0;
    }
    .command-title h1 {
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }
    .command-subtitle {
      margin-top: 1px;
      color: var(--muted);
      font-size: 11px;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }
    .command-progress {
      min-width: 0;
      display: grid;
      gap: 4px;
    }
    .progress-meta {
      display: flex;
      justify-content: space-between;
      gap: 10px;
      color: var(--muted);
      font-size: 11px;
    }
    .progress-track {
      height: 5px;
      border-radius: 999px;
      overflow: hidden;
      background: #282b25;
      display: flex;
    }
    .progress-segment { height: 100%; min-width: 0; }
    .progress-passed { background: var(--ok); }
    .progress-running { background: var(--cyan); }
    .progress-failed { background: var(--danger); }
    .progress-review { background: var(--warn); }
    .progress-empty { background: transparent; flex: 1; }
    .command-actions {
      display: flex;
      align-items: center;
      justify-content: flex-end;
      gap: 8px;
    }
    main {
      display: grid;
      grid-template-columns: 390px minmax(560px, 1fr);
      height: calc(100vh - 46px);
      min-height: 0;
      overflow: hidden;
    }
    section { min-height: 0; }
    .left-rail {
      display: grid;
      grid-template-rows: 112px minmax(132px, .45fr) minmax(280px, 1.55fr);
      gap: 8px;
      padding: 8px;
      border-right: 1px solid var(--paper-line);
      background: var(--paper);
      color: var(--paper-ink);
      min-height: 0;
      overflow: hidden;
    }
    .left-top {
      display: grid;
      grid-template-columns: 1fr;
      min-height: 0;
    }
    .session-panel, .new-run-panel, .run-control {
      display: grid;
      grid-template-rows: auto minmax(0, 1fr);
      min-height: 0;
      margin: 0;
    }
    .run-control {
      gap: 8px;
      overflow: hidden;
    }
    .run-head {
      display: flex;
      align-items: flex-start;
      justify-content: space-between;
      gap: 10px;
    }
    .run-title {
      display: block;
      font-size: 15px;
      line-height: 1.15;
      margin-top: 2px;
    }
    .run-drawer {
      min-height: 0;
      overflow: auto;
      border-top: 1px solid var(--paper-line);
      padding-top: 8px;
    }
    .run-drawer summary {
      cursor: pointer;
      color: var(--paper-muted);
      font-size: 11px;
      font-weight: 760;
      text-transform: uppercase;
      letter-spacing: .08em;
    }
    #sessions {
      min-height: 0;
      overflow: auto;
      padding-right: 2px;
    }
    .analysis-panel {
      min-height: 0;
      overflow: auto;
      padding-right: 2px;
    }
    .stage {
      display: grid;
      grid-template-rows: minmax(0, 1fr);
      padding: 8px;
      min-height: 0;
      overflow: hidden;
      background: #0b0c0a;
    }
    label { display: block; font-size: 10px; font-weight: 780; color: var(--muted); margin: 8px 0 5px; text-transform: uppercase; letter-spacing: .08em; }
    input, textarea, select {
      width: 100%;
      border: 1px solid var(--line);
      background: var(--field);
      color: var(--ink);
      border-radius: 9px;
      padding: 8px 9px;
      font: inherit;
      font-size: 13px;
    }
    textarea { min-height: 64px; resize: vertical; }
    button {
      border: 0;
      border-radius: 9px;
      padding: 8px 11px;
      font: inherit;
      font-size: 13px;
      font-weight: 720;
      background: var(--panel-2);
      color: var(--ink);
      cursor: pointer;
    }
    button.primary { width: 100%; margin-top: 8px; background: var(--accent); color: var(--accent-ink); }
    button.primary:hover { filter: brightness(.95); }
    button.secondary { background: #262922; color: var(--ink); border: 1px solid var(--line); }
    button.danger { background: var(--danger); }
    .row { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .session {
      width: 100%;
      text-align: left;
      background: var(--panel);
      color: var(--ink);
      border: 1px solid var(--line);
      margin-top: 8px;
      display: block;
      transition: border-color .16s ease, transform .16s ease, background .16s ease;
    }
    .session:hover { transform: translateY(-1px); border-color: #505548; }
    .session.active { border-color: var(--accent); background: #202719; }
    .meta { color: var(--muted); font-size: 11px; margin-top: 2px; }
    .left-rail .meta { color: var(--paper-muted); }
    .left-rail input, .left-rail textarea, .left-rail select {
      background: #fff;
      color: var(--paper-ink);
      border-color: var(--paper-line);
    }
    .left-rail .session {
      background: #fff;
      color: var(--paper-ink);
      border-color: var(--paper-line);
    }
    .left-rail .session.active {
      background: #f5fee8;
      border-color: #9de936;
    }
    .panel {
      background: var(--panel);
      border: 1px solid var(--line);
      border-radius: 10px;
      padding: 11px;
      margin-bottom: 10px;
    }
    .left-rail .panel, .left-rail .event, .left-rail .problem {
      background: #fff;
      color: var(--paper-ink);
      border-color: var(--paper-line);
      box-shadow: none;
    }
    .hero-panel {
      background: var(--paper);
      color: var(--paper-ink);
      border: 1px solid rgba(255,255,255,.08);
      border-radius: 12px;
      height: 100%;
      min-height: 0;
      overflow: hidden;
      display: grid;
      grid-template-rows: 44px 1fr 42px;
    }
    .hero-bar {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      min-height: 44px;
      padding: 8px 14px;
      border-bottom: 1px solid var(--paper-line);
      background: #fbfaf6;
      color: var(--paper-ink);
    }
    .hero-bar .meta { color: var(--paper-muted); }
    .preview {
      min-height: 0;
      height: 100%;
      display: grid;
      place-items: center;
      padding: 18px 28px 20px;
      background: #f6f5f1;
      position: relative;
    }
    .device-frame {
      width: min(100%, 360px);
      height: min(100%, 724px);
      aspect-ratio: 9 / 19.5;
      padding: 8px;
      border-radius: 52px;
      background:
        linear-gradient(135deg, #f0eee6 0%, #8b8d87 6%, #2a2b28 14%, #11120f 52%, #3c3d39 86%, #f7f5ec 100%);
      box-shadow:
        inset 0 0 0 1px rgba(255,255,255,.34),
        inset 0 0 0 6px rgba(0,0,0,.86),
        0 18px 48px rgba(0,0,0,.20),
        0 3px 8px rgba(0,0,0,.18);
      position: relative;
      isolation: isolate;
    }
    .device-frame:after {
      content: "";
      position: absolute;
      inset: 8px;
      border-radius: 44px;
      pointer-events: none;
      box-shadow:
        inset 0 0 0 2px #050505,
        inset 0 0 24px rgba(0,0,0,.22);
      z-index: 4;
    }
    .device-frame:before {
      content: "";
      position: absolute;
      top: 18px;
      left: 50%;
      width: 116px;
      height: 34px;
      transform: translateX(-50%);
      border-radius: 999px;
      background: #050505;
      box-shadow:
        inset 0 1px 0 rgba(255,255,255,.09),
        0 1px 3px rgba(0,0,0,.32);
      z-index: 5;
    }
    .device-side {
      position: absolute;
      width: 3px;
      border-radius: 999px;
      background: linear-gradient(180deg, #757772, #1f201e);
      opacity: .86;
      z-index: 1;
    }
    .device-side.silent { left: -3px; top: 104px; height: 30px; }
    .device-side.volume-up { left: -3px; top: 154px; height: 58px; }
    .device-side.volume-down { left: -3px; top: 226px; height: 58px; }
    .device-side.power { right: -3px; top: 176px; height: 86px; }
    .device-screen {
      width: 100%;
      height: 100%;
      display: grid;
      place-items: center;
      overflow: hidden;
      border-radius: 44px;
      background: #050505;
      position: relative;
      z-index: 2;
    }
    .tap-marker {
      position: absolute;
      left: var(--tap-x, 50%);
      top: var(--tap-y, 50%);
      transform: translate(-50%, -50%);
      z-index: 6;
      pointer-events: none;
      display: grid;
      place-items: center;
    }
    .tap-marker:before,
    .tap-marker:after {
      content: "";
      grid-area: 1 / 1;
      width: 44px;
      height: 44px;
      border-radius: 999px;
      border: 2px solid rgba(168,255,47,.96);
      background: rgba(168,255,47,.16);
      animation: tapPulse 1.35s ease-out infinite;
      box-shadow: 0 0 0 1px rgba(0,0,0,.24), 0 8px 24px rgba(0,0,0,.26);
    }
    .tap-marker:after {
      width: 12px;
      height: 12px;
      background: var(--accent);
      border: 2px solid #0d0f0b;
      animation: none;
    }
    .tap-label {
      position: absolute;
      left: calc(var(--tap-x, 50%) + 18px);
      top: calc(var(--tap-y, 50%) + 18px);
      z-index: 6;
      max-width: 168px;
      padding: 6px 8px;
      border-radius: 10px;
      background: rgba(8,9,7,.86);
      color: #f7f5ed;
      font-size: 11px;
      font-weight: 720;
      line-height: 1.2;
      pointer-events: none;
      box-shadow: 0 8px 24px rgba(0,0,0,.22);
    }
    .manual-control .device-screen {
      cursor: crosshair;
    }
    .manual-control .device-screen:before {
      content: "Manual control";
      position: absolute;
      right: 16px;
      bottom: 18px;
      z-index: 6;
      padding: 5px 8px;
      border-radius: 999px;
      background: rgba(168,255,47,.92);
      color: #142000;
      font-size: 11px;
      font-weight: 800;
      pointer-events: none;
    }
    @keyframes tapPulse {
      0% { opacity: .95; transform: scale(.62); }
      72% { opacity: .16; transform: scale(1.35); }
      100% { opacity: 0; transform: scale(1.6); }
    }
    .preview iframe {
      width: 100%;
      height: 100%;
      min-height: 0;
      border: 0;
      background: white;
    }
    .device-screen img {
      max-width: 100%;
      max-height: 100%;
      height: 100%;
      object-fit: cover;
      display: block;
      border-radius: 38px;
    }
    .device-screen video {
      width: 100%;
      height: 100%;
      max-height: 100%;
      display: block;
      background: #050505;
      border-radius: 38px;
      object-fit: cover;
    }
    .preview-empty {
      color: #a8a297;
      text-align: center;
      max-width: 420px;
      line-height: 1.45;
      padding: 24px;
    }
    .status-grid {
      display: none;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 8px;
    }
    .metric {
      background: var(--panel);
      border: 1px solid var(--line);
      border-radius: 10px;
      padding: 9px 10px;
      min-height: 58px;
    }
    .metric strong { display: block; font-size: 22px; line-height: 1; margin-top: 5px; }
    .timeline {
      display: grid;
      gap: 8px;
      align-content: start;
      min-height: 0;
      overflow: auto;
      padding-right: 2px;
    }
    .event {
      background: var(--panel);
      border: 1px solid var(--line);
      border-radius: 10px;
      padding: 10px;
      content-visibility: auto;
      contain-intrinsic-size: 180px;
    }
    .step {
      background: #fff;
      color: var(--paper-ink);
      border: 1px solid var(--paper-line);
      border-radius: 12px;
      padding: 10px;
    }
    .step.running {
      border-color: rgba(25,119,168,.32);
      background: #f5fbff;
    }
    .step.failed {
      border-color: rgba(199,86,67,.35);
      background: #fff7f5;
    }
    .step-head {
      display: grid;
      grid-template-columns: 24px minmax(0, 1fr) auto;
      gap: 9px;
      align-items: start;
    }
    .step-index {
      width: 24px;
      height: 24px;
      display: grid;
      place-items: center;
      border-radius: 999px;
      background: #eef0ea;
      color: #55584f;
      font-size: 12px;
      font-weight: 780;
    }
    .step.running .step-index {
      background: #dff2ff;
      color: #1977a8;
      box-shadow: 0 0 0 4px rgba(55,200,255,.12);
    }
    .step.failed .step-index {
      background: #ffe8e1;
      color: #c75643;
    }
    .subevents {
      display: grid;
      gap: 7px;
      margin: 9px 0 0 33px;
      padding-left: 10px;
      border-left: 1px solid var(--paper-line);
    }
    .subevent {
      display: grid;
      grid-template-columns: 18px minmax(0, 1fr);
      gap: 8px;
      align-items: start;
      color: var(--paper-muted);
      font-size: 12px;
      line-height: 1.35;
    }
    .subevent-icon {
      width: 18px;
      height: 18px;
      display: grid;
      place-items: center;
      border-radius: 999px;
      background: #eef0ea;
      color: #585b53;
      font-size: 11px;
      line-height: 1;
    }
    .subevent.passed .subevent-icon { background: #e7f7ed; color: #278a52; }
    .subevent.failed .subevent-icon, .subevent.error-detected .subevent-icon { background: #ffe8e1; color: #c75643; }
    .subevent.running .subevent-icon {
      background: #e4f3ff;
      color: #1977a8;
      box-shadow: 0 0 0 4px rgba(55,168,220,.12);
    }
    .event.finding, .event.design-review { border-color: rgba(255,107,85,.38); background: #211b18; }
    .left-rail .event.finding, .left-rail .event.design-review {
      border-color: rgba(218,82,61,.35);
      background: #fff7f5;
    }
    .diagnostics {
      margin-top: 8px;
      padding: 8px;
      border-radius: 9px;
      background: #080907;
      color: #ece8dc;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 11px;
      line-height: 1.45;
      white-space: pre-wrap;
      overflow-wrap: anywhere;
      max-height: 180px;
      overflow: auto;
    }
    .badge {
      display: inline-flex;
      align-items: center;
      border-radius: 999px;
      padding: 2px 7px;
      background: #272a24;
      color: #d7d2c4;
      font-size: 11px;
      font-weight: 700;
    }
    .left-rail .badge {
      background: #eef0ea;
      color: #4d5048;
    }
    .left-rail .badge.passed, .left-rail .badge.completed {
      background: #e7f7ed;
      color: #278a52;
    }
    .left-rail .badge.failed, .left-rail .badge.needs-review {
      background: #ffe8e1;
      color: #c75643;
    }
    .left-rail .badge.active {
      background: #e4f3ff;
      color: #1977a8;
    }
    .logbox {
      min-height: 88px;
      max-height: 150px;
      overflow: auto;
      margin-top: 8px;
      padding: 9px;
      border-radius: 9px;
      background: #080907;
      color: #ece8dc;
      font: 11px/1.45 ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      white-space: pre-wrap;
    }
    .artifact-list {
      display: grid;
      gap: 7px;
      margin-top: 7px;
    }
    .artifact {
      display: block;
      padding: 8px;
      border: 1px solid var(--line);
      border-radius: 9px;
      background: var(--panel-2);
      color: var(--ink);
      text-decoration: none;
      font-size: 12px;
    }
    .badge.passed, .badge.completed { background: rgba(78,226,138,.14); color: var(--ok); }
    .badge.failed, .badge.needs-review { background: rgba(255,107,85,.14); color: var(--danger); }
    .badge.blocked { background: rgba(242,201,76,.16); color: var(--warn); }
    .badge.active { background: rgba(55,200,255,.13); color: var(--cyan); }
    .section-title {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      margin-bottom: 8px;
    }
    .section-title strong { font-size: 11px; letter-spacing: .12em; text-transform: uppercase; color: var(--muted); }
    .left-rail .section-title strong { color: var(--paper-muted); }
    .empty {
      min-height: 220px;
      display: grid;
      place-items: center;
      color: var(--muted);
      border: 1px dashed var(--line);
      border-radius: 10px;
      background: rgba(255,255,255,.03);
    }
    .compact-form {
      display: grid;
      gap: 8px;
    }
    .manual-entry {
      margin-top: 10px;
      border-top: 1px solid var(--paper-line);
      padding-top: 10px;
    }
    .manual-entry summary {
      cursor: pointer;
      color: var(--paper-muted);
      font-size: 11px;
      font-weight: 760;
      text-transform: uppercase;
      letter-spacing: .08em;
    }
    .compact-form label { margin-top: 2px; }
    .problem {
      padding: 9px;
      border: 1px solid var(--line);
      border-radius: 10px;
      background: #11130f;
      margin-top: 8px;
    }
    .live-note {
      border-color: rgba(55,126,255,.26);
      background: #f4f9ff;
    }
    .runner-footer {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      padding: 8px 14px;
      border-top: 1px solid var(--paper-line);
      background: #fbfaf6;
      color: var(--paper-muted);
      font-size: 12px;
    }
    .stop-button {
      border: 1px solid var(--paper-line);
      background: #fff;
      color: var(--paper-ink);
      border-radius: 8px;
      padding: 6px 10px;
      font-size: 12px;
    }
    .control-button {
      border: 1px solid var(--paper-line);
      background: #fff;
      color: var(--paper-ink);
      border-radius: 8px;
      padding: 6px 10px;
      font-size: 12px;
    }
    .control-button.active {
      background: var(--accent);
      border-color: #8edc26;
      color: var(--accent-ink);
    }
    .report-backdrop {
      position: fixed;
      inset: 46px 0 0;
      z-index: 20;
      display: none;
      background: rgba(0,0,0,.34);
    }
    .report-backdrop.open { display: block; }
    .report-drawer {
      position: absolute;
      top: 8px;
      right: 8px;
      bottom: 8px;
      width: min(520px, calc(100vw - 16px));
      display: grid;
      grid-template-rows: auto minmax(0, 1fr);
      border: 1px solid var(--paper-line);
      border-radius: 14px;
      background: #fbfaf6;
      color: var(--paper-ink);
      box-shadow: 0 24px 80px rgba(0,0,0,.28);
      overflow: hidden;
    }
    .report-head {
      display: flex;
      align-items: flex-start;
      justify-content: space-between;
      gap: 12px;
      padding: 14px;
      border-bottom: 1px solid var(--paper-line);
    }
    .report-body {
      min-height: 0;
      overflow: auto;
      padding: 12px 14px 16px;
    }
    .report-grid {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 8px;
      margin-bottom: 12px;
    }
    .report-stat {
      border: 1px solid var(--paper-line);
      border-radius: 10px;
      padding: 9px;
      background: #fff;
    }
    .report-stat strong {
      display: block;
      margin-top: 4px;
      font-size: 20px;
      line-height: 1;
    }
    .report-section {
      margin-top: 12px;
    }
    .report-item {
      display: block;
      padding: 10px;
      margin-top: 8px;
      border: 1px solid var(--paper-line);
      border-radius: 10px;
      background: #fff;
      color: var(--paper-ink);
      text-decoration: none;
    }
    .report-item.failed {
      border-color: rgba(199,86,67,.35);
      background: #fff7f5;
    }
    .report-links {
      display: grid;
      gap: 8px;
      margin-top: 8px;
    }
    .report-link {
      display: block;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
      padding: 8px;
      border: 1px solid var(--paper-line);
      border-radius: 9px;
      background: #fff;
      color: #2c5f87;
      text-decoration: none;
      font-size: 12px;
    }
    @media (max-width: 820px) {
      html, body { overflow: auto; }
      header {
        grid-template-columns: 1fr auto;
        height: auto;
        min-height: 52px;
      }
      .command-progress {
        grid-column: 1 / -1;
        order: 3;
      }
      main {
        grid-template-columns: 1fr;
        height: auto;
        min-height: calc(100vh - 58px);
        overflow: visible;
      }
      .left-rail {
        grid-template-rows: auto auto minmax(280px, 40vh);
        border-right: 0;
        border-bottom: 1px solid var(--line);
        overflow: visible;
      }
      .left-top { grid-template-columns: 1fr; }
      .stage { min-height: 70vh; }
      .status-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .report-backdrop { inset: 82px 0 0; }
      .report-drawer { left: 8px; width: auto; }
    }
  </style>
</head>
<body>
  <header>
    <div class="command-context">
      <div class="app-mark" id="appMark">QA</div>
      <div class="command-title">
        <h1 id="commandTitle">No run selected</h1>
        <div class="command-subtitle" id="commandSubtitle">Select a session or start a new run.</div>
      </div>
    </div>
    <div class="command-progress">
      <div class="progress-meta">
        <span id="progressLabel">0 steps</span>
        <span id="simulatorLabel">Simulator idle</span>
      </div>
      <div class="progress-track" id="progressTrack"><span class="progress-empty"></span></div>
    </div>
    <div class="command-actions">
      <span class="badge" id="status">Ready</span>
      <button class="secondary" onclick="toggleManualControl()">Manual</button>
      <button class="secondary" onclick="toggleReport()">Report</button>
      <button class="secondary" onclick="refresh()">Refresh</button>
    </div>
  </header>
  <main>
    <section class="left-rail">
      <div class="left-top">
        <div class="panel run-control">
          <div class="run-head">
            <div>
              <div class="section-title" style="margin:0"><strong>Current Run</strong></div>
              <strong class="run-title" id="runTitle">No session selected</strong>
              <div class="meta" id="runMeta">Start or select a run.</div>
            </div>
            <span class="badge" id="sessionCount">0</span>
          </div>
          <details class="run-drawer">
            <summary>New run and sessions</summary>
            <label for="app">App</label>
            <input id="app" placeholder="App name">
            <label for="target">Target</label>
            <input id="target" placeholder="Simulator, localhost, or URL">
            <button class="primary" onclick="startSession()">Start session</button>
            <textarea id="scope" style="display:none">End-to-end visible workflow coverage</textarea>
            <div id="sessions"></div>
          </details>
        </div>
      </div>
      <div id="detail" class="analysis-panel empty">Start or select a session.</div>
      <div id="timeline" class="timeline"></div>
    </section>
    <section class="stage">
      <div id="summary" class="status-grid"></div>
      <div id="preview" class="hero-panel">
        <div class="hero-bar">
          <strong>Live View</strong>
          <span class="badge">No session</span>
        </div>
        <div class="preview"><div class="preview-empty">Start or select a session to see the app preview, latest screenshot, current step, and recording state.</div></div>
        <div class="runner-footer">
          <span>Testing your app...</span>
          <button class="stop-button" onclick="finishSession()">Stop Test</button>
        </div>
      </div>
    </section>
  </main>
  <div id="reportBackdrop" class="report-backdrop" onclick="closeReport(event)">
    <aside class="report-drawer" onclick="event.stopPropagation()">
      <div class="report-head">
        <div>
          <div class="section-title" style="margin:0"><strong>Run Report</strong></div>
          <h2 id="reportTitle" style="margin:3px 0 0;font-size:18px">No run selected</h2>
          <div class="meta" id="reportSubtitle">Select a run to review results.</div>
        </div>
        <button class="control-button" onclick="toggleReport(false)">Close</button>
      </div>
      <div id="reportBody" class="report-body"></div>
    </aside>
  </div>
  <script>
    let activeId = null;
    let manualControl = false;
    let reportOpen = false;
    let activeSession = null;

    async function api(path, options = {}) {
      const response = await fetch(path, {
        ...options,
        headers: { "content-type": "application/json", ...(options.headers || {}) },
      });
      if (!response.ok) throw new Error(await response.text());
      return response.json();
    }

    function setStatus(text) {
      document.getElementById("status").textContent = text;
    }

    function escapeHtml(value) {
      return String(value ?? "")
        .replaceAll("&", "&amp;")
        .replaceAll("<", "&lt;")
        .replaceAll(">", "&gt;")
        .replaceAll('"', "&quot;")
        .replaceAll("'", "&#039;");
    }

    function badgeClass(value) {
      return `badge ${String(value || "").replace(/[^a-z0-9-]/gi, "-").toLowerCase()}`;
    }

    function toggleManualControl() {
      manualControl = !manualControl;
      const button = document.getElementById("manualControlButton");
      if (button) {
        button.className = "control-button" + (manualControl ? " active" : "");
        button.textContent = manualControl ? "Manual Control On" : "Manual Control";
      }
      document.querySelectorAll(".device-frame").forEach(frame => frame.classList.toggle("manual-control", manualControl));
    }

    function toggleReport(force) {
      reportOpen = typeof force === "boolean" ? force : !reportOpen;
      document.getElementById("reportBackdrop").classList.toggle("open", reportOpen);
      if (reportOpen && activeSession) renderReport(activeSession);
    }

    function closeReport(event) {
      if (event.target.id === "reportBackdrop") toggleReport(false);
    }

    function reportEvents(session) {
      const events = session.events || [];
      return {
        failed: events.filter(event => event.status === "failed" || event.type === "error_detected"),
        blocked: events.filter(event => event.status === "blocked"),
        review: events.filter(event => event.status === "needs-review" || event.type === "design-review" || event.type === "finding"),
        passed: events.filter(event => event.status === "passed" || event.status === "completed"),
      };
    }

    function renderReport(session) {
      const grouped = groupSteps(session.events || []);
      const counts = reportEvents(session);
      const topIssues = [...counts.failed, ...counts.blocked, ...counts.review].slice(0, 8);
      const artifactItems = (session.artifacts || []).slice(-8).reverse().map(artifact => `
        <a class="report-item" href="${escapeHtml(artifact.url)}" target="_blank">
          <strong>${escapeHtml(artifact.label || "Artifact")}</strong>
          <div class="meta">${escapeHtml(artifact.kind || artifact.mime || "artifact")} · ${escapeHtml(artifact.time || "")}</div>
        </a>
      `).join("");
      const issueItems = topIssues.map(event => `
        <div class="report-item ${event.status === "failed" || event.type === "error_detected" ? "failed" : ""}">
          <div class="row"><span class="${badgeClass(event.status)}">${escapeHtml(event.status)}</span><span class="badge">${escapeHtml(event.type)}</span></div>
          <strong>${escapeHtml(event.screen || "Run")}</strong>
          <div class="meta">${escapeHtml(event.action || event.actual || "")}</div>
          ${event.recommendation ? `<div class="meta">Recommendation: ${escapeHtml(event.recommendation)}</div>` : ""}
          ${event.evidence ? `<div class="meta">Evidence: ${escapeHtml(event.evidence)}</div>` : ""}
        </div>
      `).join("");
      document.getElementById("reportTitle").textContent = session.app || "Run";
      document.getElementById("reportSubtitle").textContent = `${session.status || "active"} · ${grouped.length} steps · ${session.updated_at || ""}`;
      document.getElementById("reportBody").innerHTML = `
        <div class="report-grid">
          <div class="report-stat"><span class="meta">Steps</span><strong>${grouped.length}</strong></div>
          <div class="report-stat"><span class="meta">Passed</span><strong style="color:#278a52">${counts.passed.length}</strong></div>
          <div class="report-stat"><span class="meta">Failed</span><strong style="color:#c75643">${counts.failed.length}</strong></div>
          <div class="report-stat"><span class="meta">Review</span><strong style="color:#9c781a">${counts.blocked.length + counts.review.length}</strong></div>
        </div>
        <div class="report-section">
          <div class="section-title"><strong>Top Issues</strong><span class="badge">${topIssues.length}</span></div>
          ${issueItems || "<div class='meta'>No failures or review items recorded.</div>"}
        </div>
        <div class="report-section">
          <div class="section-title"><strong>Recent Artifacts</strong><span class="badge">${(session.artifacts || []).length}</span></div>
          ${artifactItems || "<div class='meta'>No artifacts captured.</div>"}
        </div>
        <div class="report-section">
          <div class="section-title"><strong>Exports</strong></div>
          <div class="report-links">
            <a class="report-link" href="${escapeHtml(session.markdown_url || "#")}" target="_blank">${escapeHtml(session.markdown || "Markdown report unavailable")}</a>
            <a class="report-link" href="${escapeHtml(session.problems_url || "#")}" target="_blank">${escapeHtml(session.problems || "Problems JSON unavailable")}</a>
            <span class="report-link">${escapeHtml(session.artifacts_dir || "Artifacts directory unavailable")}</span>
          </div>
        </div>
      `;
    }

    async function manualTap(event) {
      if (!manualControl || !activeId) return;
      event.preventDefault();
      event.stopPropagation();
      const rect = event.currentTarget.getBoundingClientRect();
      const x = ((event.clientX - rect.left) / rect.width) * 100;
      const y = ((event.clientY - rect.top) / rect.height) * 100;
      setStatus("Tapping");
      await api(`/api/sessions/${activeId}/simulator-tap`, {
        method: "POST",
        body: JSON.stringify({
          x_pct: x,
          y_pct: y,
          label: "Manual tap",
        }),
      });
      setStatus("Live");
      await showSession(activeId);
    }

    async function startSession() {
      const payload = {
        app: document.getElementById("app").value || "App",
        target: document.getElementById("target").value || "",
        scope: document.getElementById("scope").value || "",
      };
      const session = await api("/api/sessions", { method: "POST", body: JSON.stringify(payload) });
      activeId = session.id;
      setStatus("Recording");
      await refresh();
      await showSession(activeId);
    }

    async function finishSession() {
      if (!activeId) return;
      const summary = window.prompt("Session summary", "Walkthrough complete.");
      if (summary === null) return;
      await api(`/api/sessions/${activeId}/finish`, { method: "POST", body: JSON.stringify({ summary }) });
      setStatus("Saved");
      await refresh();
      await showSession(activeId);
    }

    async function addEvent(type) {
      if (!activeId) return;
      const payload = {
        type,
        screen: document.getElementById("screen").value,
        route: document.getElementById("route").value,
        component: document.getElementById("component").value,
        file: document.getElementById("file").value,
        line: document.getElementById("line").value,
        action: document.getElementById("action").value,
        expected: document.getElementById("expected").value,
        actual: document.getElementById("actual").value,
        status: document.getElementById("eventStatus").value,
        evidence: document.getElementById("evidence").value,
        diagnostics: document.getElementById("diagnostics").value,
        console: document.getElementById("console").value,
        network: document.getElementById("network").value,
        logs: document.getElementById("logs").value,
        severity: document.getElementById("severity").value,
        recommendation: document.getElementById("recommendation").value,
        variant: document.getElementById("variant").value,
      };
      await api(`/api/sessions/${activeId}/events`, { method: "POST", body: JSON.stringify(payload) });
      ["action", "expected", "actual", "evidence", "diagnostics", "console", "network", "logs", "recommendation", "variant"].forEach(id => document.getElementById(id).value = "");
      await showSession(activeId);
    }

    async function refresh() {
      const sessions = await api("/api/sessions");
      const list = document.getElementById("sessions");
      document.getElementById("sessionCount").textContent = sessions.length;
      list.innerHTML = sessions.length ? "" : "<div class='meta'>No sessions yet.</div>";
      for (const item of sessions) {
        const button = document.createElement("button");
        button.className = "session" + (item.id === activeId ? " active" : "");
        button.onclick = () => showSession(item.id);
        button.innerHTML = `
          <div class="row" style="justify-content:space-between">
            <strong>${escapeHtml(item.app || "App")}</strong>
            <span class="${badgeClass(item.status)}">${escapeHtml(item.status || "")}</span>
          </div>
          <div class="meta">${item.event_count || 0} events · ${escapeHtml(item.updated_at || "")}</div>
          <div class="meta">${escapeHtml(item.target || "")}</div>
        `;
        list.appendChild(button);
      }
      if (!activeId && sessions[0]) {
        await showSession(sessions[0].id);
      }
    }

    function eventCounts(session) {
      const counts = { passed: 0, failed: 0, blocked: 0, review: 0 };
      for (const event of session.events || []) {
        if (event.status === "passed") counts.passed += 1;
        else if (event.status === "failed") counts.failed += 1;
        else if (event.status === "blocked") counts.blocked += 1;
        else counts.review += 1;
      }
      return counts;
    }

    function renderSummary(session) {
      const counts = eventCounts(session);
      document.getElementById("summary").innerHTML = `
        <div class="metric"><span class="meta">Events</span><strong>${(session.events || []).length}</strong></div>
        <div class="metric"><span class="meta">Passed</span><strong style="color:var(--ok)">${counts.passed}</strong></div>
        <div class="metric"><span class="meta">Failed</span><strong style="color:var(--danger)">${counts.failed}</strong></div>
        <div class="metric"><span class="meta">Blocked / Review</span><strong style="color:var(--warn)">${counts.blocked + counts.review}</strong></div>
      `;
    }

    function runMode(session) {
      const scope = String(session.scope || "").toLowerCase();
      if (scope.includes("deep")) return "Deep run";
      if (scope.includes("smoke")) return "Smoke run";
      if (scope.includes("plan")) return "Plan run";
      return "Visual run";
    }

    function renderCommandBar(session) {
      const groups = groupSteps(session.events || []);
      const statuses = groups.map(group => stepStatus(group.events));
      const total = Math.max(1, statuses.length);
      const counts = {
        passed: statuses.filter(status => status === "passed").length,
        running: statuses.filter(status => status === "running").length,
        failed: statuses.filter(status => status === "failed").length,
        review: statuses.filter(status => status === "needs-review" || status === "queued").length,
      };
      const segment = (className, value) => value > 0 ? `<span class="progress-segment ${className}" style="flex:${value}"></span>` : "";
      document.getElementById("appMark").textContent = (session.app || "QA").split(/\\s+/).map(part => part[0]).join("").slice(0, 2).toUpperCase();
      document.getElementById("commandTitle").textContent = session.app || "App";
      document.getElementById("commandSubtitle").textContent = `${runMode(session)} · ${session.status || "active"} · ${session.updated_at || ""}`;
      document.getElementById("progressLabel").textContent = `${counts.passed}/${statuses.length} passed · ${counts.failed} failed`;
      document.getElementById("simulatorLabel").textContent = session.target ? "Simulator linked" : "Simulator idle";
      document.getElementById("progressTrack").innerHTML = [
        segment("progress-passed", counts.passed),
        segment("progress-running", counts.running),
        segment("progress-failed", counts.failed),
        segment("progress-review", counts.review),
        counts.passed + counts.running + counts.failed + counts.review === 0 ? '<span class="progress-empty"></span>' : "",
      ].join("");
    }

    function isImageArtifact(artifact) {
      return artifact && ((artifact.mime || "").startsWith("image/") || /\.(png|jpe?g|webp|gif)$/i.test(artifact.path || ""));
    }

    function isVideoArtifact(artifact) {
      return artifact && ((artifact.mime || "").startsWith("video/") || /\.(mp4|mov|webm)$/i.test(artifact.path || ""));
    }

    function eventIcon(event) {
      const type = String(event.type || "").replaceAll("_", "-");
      if (type.includes("analyzing")) return "eye";
      if (type.includes("clicking") || type.includes("tap")) return "tap";
      if (type.includes("typing") || type.includes("keyboard")) return "key";
      if (type.includes("screenshot") || type.includes("screen-stream")) return "cam";
      if (type.includes("waiting")) return "wait";
      if (type.includes("error") || event.status === "failed") return "!";
      if (event.status === "passed" || event.status === "completed") return "ok";
      return "ai";
    }

    function markerForEvent(event) {
      if (!event) return "";
      const hasCoords = event.x !== "" && event.y !== "" && !Number.isNaN(Number(event.x)) && !Number.isNaN(Number(event.y));
      const label = event.element_label || event.selector || (String(event.type || "").includes("clicking") ? event.action : "");
      if (!hasCoords && !label) return "";
      const x = hasCoords ? Math.max(0, Math.min(100, Number(event.x))) : 50;
      const y = hasCoords ? Math.max(0, Math.min(100, Number(event.y))) : 50;
      return `
        <div class="tap-marker" style="--tap-x:${x}%;--tap-y:${y}%"></div>
        ${label ? `<div class="tap-label" style="--tap-x:${x}%;--tap-y:${y}%">${escapeHtml(label)}</div>` : ""}
      `;
    }

    function renderPreview(session) {
      const latest = session.current_event || session.latest_event || {};
      const artifact = session.latest_visual_artifact || session.latest_artifact;
      const target = session.target || "";
      const canFrame = /^https?:\/\//.test(target);
      const marker = markerForEvent(latest);
      let body = "";
      if (isImageArtifact(artifact)) {
        body = `
          <div class="device-frame${manualControl ? " manual-control" : ""}">
            <span class="device-side silent"></span>
            <span class="device-side volume-up"></span>
            <span class="device-side volume-down"></span>
            <span class="device-side power"></span>
            <div class="device-screen" onclick="manualTap(event)"><img src="${escapeHtml(artifact.url)}" alt="${escapeHtml(artifact.label || "Latest artifact")}">${marker}</div>
          </div>
        `;
      } else if (isVideoArtifact(artifact)) {
        body = `
          <div class="device-frame${manualControl ? " manual-control" : ""}">
            <span class="device-side silent"></span>
            <span class="device-side volume-up"></span>
            <span class="device-side volume-down"></span>
            <span class="device-side power"></span>
            <div class="device-screen" onclick="manualTap(event)"><video src="${escapeHtml(artifact.url)}" controls playsinline></video>${marker}</div>
          </div>
        `;
      } else if (canFrame) {
        body = `<iframe src="${escapeHtml(target)}" title="${escapeHtml(session.app || "App")} preview"></iframe>`;
      } else {
        body = `<div class="preview-empty">No visual artifact yet. Record a screenshot artifact or use an HTTP target to show a live preview.</div>`;
      }
      document.getElementById("preview").innerHTML = `
        <div class="hero-bar">
          <div>
            <strong>${escapeHtml(session.app || "App")}</strong>
            <div class="meta">${escapeHtml(target || "No target")}</div>
          </div>
          <span class="${badgeClass(session.status || "active")}">${escapeHtml(session.status || "active")}</span>
        </div>
        <div class="preview">${body}</div>
        <div class="runner-footer">
          <span>${escapeHtml(latest.action || "Testing your app...")}</span>
          <div class="row">
            <button id="manualControlButton" class="control-button${manualControl ? " active" : ""}" onclick="toggleManualControl()">${manualControl ? "Manual Control On" : "Manual Control"}</button>
            <button class="stop-button" onclick="finishSession()">Stop Test</button>
          </div>
        </div>
      `;
    }

    function stepStatus(events) {
      if (events.some(event => event.status === "failed" || event.type === "error_detected")) return "failed";
      if (events.some(event => event.status === "running")) return "running";
      if (events.some(event => event.status === "blocked" || event.status === "needs-review")) return "needs-review";
      if (events.some(event => event.status === "passed" || event.status === "completed")) return "passed";
      return "queued";
    }

    function startsStep(event) {
      return event.type === "queued_step" || event.type === "summary" || (event.type === "observation" && event.action === "Coverage target");
    }

    function eventLabel(event) {
      return event.action || event.actual || event.expected || event.type || "Event";
    }

    function groupSteps(events) {
      const groups = [];
      let current = null;
      for (const event of events || []) {
        if (startsStep(event) || !current) {
          current = {
            title: event.screen || event.action || "Run",
            route: event.route || event.component || "",
            events: [event],
          };
          groups.push(current);
        } else {
          current.events.push(event);
          if (!current.title && event.screen) current.title = event.screen;
          if (!current.route && (event.route || event.component)) current.route = event.route || event.component;
        }
      }
      return groups;
    }

    function renderTimeline(session) {
      const artifacts = (session.artifacts || []).slice().reverse().map(artifact => `
        <a class="artifact" href="${escapeHtml(artifact.url)}" target="_blank">
          <strong>${escapeHtml(artifact.label || "Artifact")}</strong>
          <div class="meta">${escapeHtml(artifact.kind || artifact.mime || "artifact")} · ${escapeHtml(artifact.time || "")}</div>
        </a>
      `).join("");
      const groups = groupSteps(session.events || []);
      const stepsHtml = groups.map((group, index) => {
        const status = stepStatus(group.events);
        const last = group.events[group.events.length - 1] || {};
        const subevents = group.events.slice(-6).map(event => `
          <div class="subevent ${escapeHtml(event.status || "")} ${escapeHtml(event.type || "")}">
            <span class="subevent-icon">${escapeHtml(eventIcon(event))}</span>
            <div>
              <div>${escapeHtml(eventLabel(event))}</div>
              ${(event.element_label || event.selector || event.confidence) ? `<div class="meta">${escapeHtml([event.element_label && "Target: " + event.element_label, event.selector && "Selector: " + event.selector, event.confidence && "Confidence: " + event.confidence].filter(Boolean).join(" · "))}</div>` : ""}
              ${(event.diagnostics || event.console || event.network || event.logs) ? `<div class="diagnostics">${escapeHtml([event.diagnostics, event.console && "Console: " + event.console, event.network && "Network: " + event.network, event.logs && "Logs: " + event.logs].filter(Boolean).join("\\n"))}</div>` : ""}
            </div>
          </div>
        `).join("");
        return `
          <div class="step ${escapeHtml(status)}">
            <div class="step-head">
              <span class="step-index">${index + 1}</span>
              <div>
                <strong>${escapeHtml(group.title || "Step")}</strong>
                <div class="meta">${escapeHtml(group.route || last.component || "")}</div>
              </div>
              <span class="${badgeClass(status)}">${escapeHtml(status)}</span>
            </div>
            <div class="subevents">${subevents}</div>
          </div>
        `;
      }).join("");
      document.getElementById("timeline").innerHTML = `
        <div class="panel">
          <div class="section-title">
            <strong>Test Steps</strong>
            <span class="badge">${groups.length} steps</span>
          </div>
        </div>
        ${stepsHtml || "<div class='empty'>No events recorded yet.</div>"}
        <details class="panel">
          <summary style="cursor:pointer"><strong>Artifacts</strong> <span class="badge">${(session.artifacts || []).length}</span></summary>
          <div class="artifact-list">${artifacts || "<div class='meta'>No artifacts captured yet.</div>"}</div>
        </details>
      `;
    }

    async function showSession(id) {
      activeId = id;
      const session = await api(`/api/sessions/${id}`);
      activeSession = session;
      renderSummary(session);
      renderCommandBar(session);
      renderPreview(session);
      document.getElementById("runTitle").textContent = session.app || "App";
      document.getElementById("runMeta").textContent = `${session.status || "active"} · ${(session.events || []).length} events · ${session.updated_at || ""}`;
      renderTimeline(session);
      if (reportOpen) renderReport(session);
      const current = session.current_event || session.latest_event || {};
      const problemEvents = (session.events || [])
        .filter(event => event.status === "failed" || event.type === "finding" || event.type === "design-review")
        .slice(-5)
        .reverse();
      const problemHtml = problemEvents.map(event => `
        <div class="problem">
          <div class="row"><span class="${badgeClass(event.status)}">${escapeHtml(event.status)}</span><span class="badge">${escapeHtml(event.type)}</span></div>
          <strong>${escapeHtml(event.screen || "Screen")}</strong>
          <div class="meta">${escapeHtml(event.action || event.actual || "")}</div>
          ${event.recommendation ? `<div class="meta">Recommendation: ${escapeHtml(event.recommendation)}</div>` : ""}
        </div>
      `).join("");
      document.getElementById("detail").className = "analysis-panel";
      document.getElementById("detail").innerHTML = `
        <div class="panel">
          <div class="row">
            <h2 style="margin:0;font-size:18px">${escapeHtml(session.app)}</h2>
            <span class="${badgeClass(session.status)}">${escapeHtml(session.status)}</span>
            <button class="danger" onclick="finishSession()">Finish session</button>
          </div>
          <div class="meta">${escapeHtml(session.target || "")}</div>
          <div class="meta">Markdown: ${escapeHtml(session.markdown || "")}</div>
          <div class="meta">Problems: ${escapeHtml(session.problems || "")}</div>
          <div class="meta">Artifacts: ${escapeHtml(session.artifacts_dir || "")}</div>
        </div>
        <div class="panel live-note">
          <div class="section-title"><strong>AI Analysis</strong><span class="badge active">live</span></div>
          <div class="row"><span class="badge">${escapeHtml(current.type || "waiting")}</span><span class="${badgeClass(current.status || "idle")}">${escapeHtml(current.status || "idle")}</span></div>
          <div style="margin-top:8px"><strong>${escapeHtml(current.screen || "No current screen")}</strong></div>
          <div class="meta">${escapeHtml(current.action || "Waiting for the next action, screenshot, or log event.")}</div>
          <div class="logbox">${escapeHtml([current.diagnostics, current.console && "Console: " + current.console, current.network && "Network: " + current.network, current.logs && "Logs: " + current.logs].filter(Boolean).join("\\n") || "No runtime diagnostics attached to the current step.")}</div>
          ${problemHtml ? `<div style="margin-top:10px">${problemHtml}</div>` : "<div class='meta'>No failed findings or design-review notes recorded yet.</div>"}
        </div>
        <details class="panel manual-entry">
          <summary>Manual event</summary>
          <div class="compact-form">
            <div class="row">
              <div style="flex:1;min-width:180px"><label>Screen / State</label><input id="screen"></div>
              <div style="flex:1;min-width:180px"><label>Route</label><input id="route" placeholder="/dashboard?tab=activity"></div>
              <div style="width:150px"><label>Status</label><select id="eventStatus"><option>passed</option><option>failed</option><option>blocked</option><option>needs-review</option></select></div>
              <div style="width:150px"><label>Severity</label><select id="severity"><option></option><option>P0</option><option>P1</option><option>P2</option><option>P3</option></select></div>
            </div>
            <div class="row">
              <div style="flex:1;min-width:180px"><label>Component</label><input id="component" placeholder="DashboardFilters"></div>
              <div style="flex:1;min-width:180px"><label>File</label><input id="file" placeholder="apps/web/app/dashboard/page.tsx"></div>
              <div style="width:100px"><label>Line</label><input id="line" placeholder="42"></div>
            </div>
            <label>Action</label><input id="action" placeholder="Clicked Save">
            <label>Expected</label><input id="expected" placeholder="Profile saves and toast appears">
            <label>Actual</label><input id="actual" placeholder="Toast appeared">
            <label>Evidence</label><input id="evidence" placeholder="screenshot path, trace, or note">
            <label>Recommendation</label><textarea id="recommendation" placeholder="Design/code/product recommendation tied to this finding"></textarea>
            <label>Variant</label><textarea id="variant" placeholder="Alternative design or interaction variation to try"></textarea>
            <label>Diagnostics Summary</label><textarea id="diagnostics" placeholder="Runtime error, failed request, stack trace, or relevant app log summary"></textarea>
            <div class="row">
              <div style="flex:1;min-width:180px"><label>Console</label><textarea id="console" placeholder="Browser console errors or warnings"></textarea></div>
              <div style="flex:1;min-width:180px"><label>Network</label><textarea id="network" placeholder="Failed requests, status codes, API route, response snippet"></textarea></div>
            </div>
            <label>App / Server Logs</label><textarea id="logs" placeholder="Dev server, worker, simulator, or backend log lines tied to this action"></textarea>
            <div class="row" style="margin-top:12px">
              <button onclick="addEvent('observation')">Record observation</button>
              <button onclick="addEvent('action')">Record action</button>
              <button onclick="addEvent('finding')">Record finding</button>
              <button onclick="addEvent('design-review')">Record design review</button>
            </div>
          </div>
        </details>
      `;
      await refresh();
    }

    let liveRefreshBusy = false;
    async function pollLive() {
      if (liveRefreshBusy) return;
      const tag = document.activeElement && document.activeElement.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      liveRefreshBusy = true;
      try {
        if (activeId) {
          await showSession(activeId);
          setStatus("Live");
        } else {
          await refresh();
          setStatus("Ready");
        }
      } catch (error) {
        setStatus(error.message);
      } finally {
        liveRefreshBusy = false;
      }
    }

    refresh()
      .then(() => window.setInterval(pollLive, 2500))
      .catch(error => setStatus(error.message));
  </script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    store: Store

    def log_message(self, fmt: str, *args: object) -> None:
        return

    def read_json(self) -> dict:
        size = int(self.headers.get("content-length", "0"))
        if size <= 0:
            return {}
        return json.loads(self.rfile.read(size).decode("utf-8"))

    def send_json(self, payload: object, status: HTTPStatus = HTTPStatus.OK) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_html(self, include_body: bool = True) -> None:
        body = HTML.encode("utf-8")
        self.send_response(HTTPStatus.OK)
        self.send_header("content-type", "text/html; charset=utf-8")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        if include_body:
            self.wfile.write(body)

    def send_file(self, path: pathlib.Path, include_body: bool = True) -> None:
        body = path.read_bytes()
        self.send_response(HTTPStatus.OK)
        self.send_header("content-type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        if include_body:
            self.wfile.write(body)

    def do_GET(self) -> None:
        path = urlparse(self.path).path.strip("/").split("/")
        try:
            if path == [""]:
                self.send_html()
            elif path == ["favicon.ico"]:
                self.send_response(HTTPStatus.NO_CONTENT)
                self.end_headers()
            elif path == ["api", "sessions"]:
                self.send_json(self.store.list_sessions())
            elif len(path) == 3 and path[:2] == ["api", "sessions"]:
                session = self.store.read(path[2])
                self.send_json(session)
            elif len(path) == 5 and path[:2] == ["api", "sessions"] and path[3] == "artifacts":
                artifact = self.store.artifacts_dir(path[2]) / path[4]
                if not artifact.exists() or not artifact.is_file():
                    raise FileNotFoundError(path[4])
                self.send_file(artifact)
            elif len(path) == 4 and path[:2] == ["api", "sessions"] and path[3] in {"report.md", "problems.json"}:
                file_path = self.store.md_path(path[2]) if path[3] == "report.md" else self.store.problems_path(path[2])
                if not file_path.exists() or not file_path.is_file():
                    raise FileNotFoundError(path[3])
                self.send_file(file_path)
            else:
                self.send_json({"error": "not found"}, HTTPStatus.NOT_FOUND)
        except FileNotFoundError:
            self.send_json({"error": "session not found"}, HTTPStatus.NOT_FOUND)

    def do_HEAD(self) -> None:
        path = urlparse(self.path).path.strip("/").split("/")
        try:
            if path == [""]:
                self.send_html(include_body=False)
            elif path == ["favicon.ico"]:
                self.send_response(HTTPStatus.NO_CONTENT)
                self.end_headers()
            elif len(path) == 5 and path[:2] == ["api", "sessions"] and path[3] == "artifacts":
                artifact = self.store.artifacts_dir(path[2]) / path[4]
                if not artifact.exists() or not artifact.is_file():
                    raise FileNotFoundError(path[4])
                self.send_file(artifact, include_body=False)
            else:
                self.send_response(HTTPStatus.NOT_FOUND)
                self.end_headers()
        except FileNotFoundError:
            self.send_response(HTTPStatus.NOT_FOUND)
            self.end_headers()

    def do_POST(self) -> None:
        path = urlparse(self.path).path.strip("/").split("/")
        try:
            payload = self.read_json()
            if path == ["api", "sessions"]:
                self.send_json(self.store.create(payload), HTTPStatus.CREATED)
            elif len(path) == 4 and path[:2] == ["api", "sessions"] and path[3] == "events":
                self.send_json(self.store.append_event(path[2], payload), HTTPStatus.CREATED)
            elif len(path) == 4 and path[:2] == ["api", "sessions"] and path[3] == "artifacts":
                self.send_json(self.store.add_artifact(path[2], payload), HTTPStatus.CREATED)
            elif len(path) == 4 and path[:2] == ["api", "sessions"] and path[3] == "simulator-tap":
                self.send_json(self.store.simulator_tap(path[2], payload), HTTPStatus.CREATED)
            elif len(path) == 4 and path[:2] == ["api", "sessions"] and path[3] == "finish":
                self.send_json(self.store.finish(path[2], payload))
            else:
                self.send_json({"error": "not found"}, HTTPStatus.NOT_FOUND)
        except FileNotFoundError:
            self.send_json({"error": "session not found"}, HTTPStatus.NOT_FOUND)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--data-dir", default=str(DEFAULT_DIR))
    args = parser.parse_args()

    store = Store(pathlib.Path(args.data_dir).expanduser())
    Handler.store = store
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(f"Walkthrough UI: http://{args.host}:{args.port}")
    print(f"Recording sessions in: {store.root}")
    server.serve_forever()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
