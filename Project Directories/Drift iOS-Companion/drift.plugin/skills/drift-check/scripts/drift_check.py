#!/usr/bin/env python3
"""Drift check orchestrator for app evidence capture and reporting."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
from typing import Any


SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
PLUGIN_ROOT = SCRIPT_DIR.parents[2]
IOS_WALKTHROUGH = PLUGIN_ROOT / "skills" / "human-app-walkthrough" / "scripts" / "ios_walkthrough.py"
WEB_WALKTHROUGH = PLUGIN_ROOT / "skills" / "human-app-walkthrough" / "scripts" / "web_walkthrough.py"
SCREEN_DISCOVERY = SCRIPT_DIR / "screen_discovery.py"
REACT_DISCOVERY = SCRIPT_DIR / "react_discovery.py"


def now_slug() -> str:
    return dt.datetime.now().strftime("%Y%m%d-%H%M%S")


def run(cmd: list[str], cwd: pathlib.Path, timeout: int = 1200) -> subprocess.CompletedProcess[str]:
    try:
        # Child scripts must not leave __pycache__ inside the installed plugin.
        env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run(cmd, cwd=cwd, env=env, text=True, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(
            cmd, returncode=124, stdout="", stderr=f"Command timed out after {timeout}s: {' '.join(cmd)}"
        )


def progress(message: str) -> None:
    """One-line phase updates on stderr; the dashboard shows the latest one."""
    print(f"drift: {message}", file=sys.stderr, flush=True)


def load_json(path: pathlib.Path, default: Any) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return default


def latest_session_json(data_dir: pathlib.Path, session_id: str | None) -> pathlib.Path | None:
    # Without a session id from the walkthrough result, do not guess from the
    # shared sessions dir — the newest file may belong to another run.
    if not session_id:
        return None
    path = data_dir / f"{session_id}.json"
    return path if path.exists() else None


def parse_walkthrough_result(result: subprocess.CompletedProcess[str]) -> dict[str, Any]:
    text = (result.stdout or "").strip()
    if not text:
        return {}
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        return {}


def load_package(repo: pathlib.Path) -> dict[str, Any]:
    package_path = repo / "package.json"
    if not package_path.exists():
        return {}
    data = load_json(package_path, {})
    return data if isinstance(data, dict) else {}


def has_react_package(repo: pathlib.Path) -> bool:
    package = load_package(repo)
    deps = {
        **(package.get("dependencies") if isinstance(package.get("dependencies"), dict) else {}),
        **(package.get("devDependencies") if isinstance(package.get("devDependencies"), dict) else {}),
    }
    scripts = package.get("scripts") if isinstance(package.get("scripts"), dict) else {}
    names = " ".join([str(k) for k in deps.keys()] + [str(v) for v in scripts.values()])
    return bool(re.search(r"\b(react|next|vite|react-scripts)\b", names, re.I))


def detect_platform(repo: pathlib.Path, explicit: str) -> str:
    if explicit != "auto":
        return explicit
    if has_react_package(repo):
        return "react"
    if any(repo.rglob("*.xcodeproj")) or any(repo.rglob("*.xcworkspace")):
        return "ios"
    if list((repo / "src").glob("**/*.tsx")) or (repo / "app").exists() or (repo / "pages").exists():
        return "react"
    return "ios"


def run_screen_discovery(repo: pathlib.Path, out_dir: pathlib.Path, platform: str) -> dict[str, Any]:
    script = REACT_DISCOVERY if platform == "react" else SCREEN_DISCOVERY
    result = run(["python3", str(script), str(repo)], cwd=repo, timeout=120)
    if result.returncode != 0:
        return {
            "error": (result.stderr or result.stdout or "screen discovery failed").strip(),
            "screens": [],
            "total_screens": 0,
        }
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        return {
            "error": f"screen discovery returned invalid JSON: {exc}",
            "screens": [],
            "total_screens": 0,
        }
    (out_dir / "screen-discovery.json").write_text(json.dumps(data, indent=2), encoding="utf-8")
    return data


def build_walkthrough_cmd(args: argparse.Namespace, *, build_install: bool) -> list[str]:
    cmd = [
        "python3",
        str(IOS_WALKTHROUGH),
        "--repo",
        str(args.repo),
        "--data-dir",
        str(args.walkthrough_data_dir),
        "--mode",
        args.mode,
        "--settle",
        str(args.settle),
    ]
    if args.app:
        cmd.extend(["--app", args.app])
    if args.project:
        cmd.extend(["--project", args.project])
    if args.scheme:
        cmd.extend(["--scheme", args.scheme])
    if args.bundle_id:
        cmd.extend(["--bundle-id", args.bundle_id])
    if args.simulator:
        cmd.extend(["--simulator", args.simulator])
    if build_install:
        cmd.append("--build-install")
    if args.record_video:
        cmd.append("--record-video")
    for surface in args.surface or []:
        cmd.extend(["--surface", surface])
    for launch_arg in args.launch_arg or []:
        cmd.append(f"--launch-arg={launch_arg}")
    return cmd


def run_walkthrough(args: argparse.Namespace, out_dir: pathlib.Path) -> tuple[dict[str, Any], str, str]:
    primary_build = not args.no_build
    attempts: list[tuple[str, subprocess.CompletedProcess[str]]] = []

    first = run(build_walkthrough_cmd(args, build_install=primary_build), cwd=args.repo, timeout=args.timeout)
    attempts.append(("build-install" if primary_build else "installed-app", first))
    parsed = parse_walkthrough_result(first)
    if first.returncode == 0:
        return parsed, "visual-walkthrough" if primary_build else "installed-app-walkthrough", ""

    if primary_build and args.bundle_id:
        fallback = run(build_walkthrough_cmd(args, build_install=False), cwd=args.repo, timeout=args.timeout)
        attempts.append(("installed-app-fallback", fallback))
        parsed = parse_walkthrough_result(fallback)
        if fallback.returncode == 0:
            return parsed, "installed-app-fallback", (first.stderr or first.stdout or "").strip()

    failure_log = []
    for label, result in attempts:
        failure_log.append(f"## {label}")
        failure_log.append((result.stderr or result.stdout or "").strip() or "No output.")
    (out_dir / "walkthrough-failure.log").write_text("\n\n".join(failure_log), encoding="utf-8")
    return parsed, "failed", "\n\n".join(failure_log)


def port_in_use(port: int) -> bool:
    import socket
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


def free_port(start: int) -> int:
    for port in range(start, start + 200):
        if not port_in_use(port):
            return port
    return start


def resolve_web_target(args: argparse.Namespace) -> None:
    """Pick the URL (and dev command) Drift should use, so it never captures some other program's port."""
    if args.url:
        return
    package = load_package(args.repo)
    scripts = package.get("scripts") if isinstance(package.get("scripts"), dict) else {}
    dev = str(scripts.get("dev") or scripts.get("start") or "")
    deps = {**(package.get("dependencies") or {}), **(package.get("devDependencies") or {})}
    framework = "next" if "next" in deps else "vite" if "vite" in deps else ""
    match = re.search(r"(?:-p|--port)[ =](\d+)", dev)
    port = int(match.group(1)) if match else (5173 if framework == "vite" else 3000)
    if args.no_dev_server:
        args.url = f"http://127.0.0.1:{port}"
        return
    if port_in_use(port):
        # Something else holds the app's usual port. Start the app on a free one with an explicit command.
        new_port = free_port(port + 1)
        if not args.dev_command and framework == "next":
            args.dev_command = f"npx next dev -p {new_port}"
        elif not args.dev_command and framework == "vite":
            args.dev_command = f"npx vite --port {new_port} --strictPort"
        if args.dev_command:
            progress(f"Port {port} is taken, starting the app on {new_port}")
            port = new_port
    args.url = f"http://127.0.0.1:{port}"


def safe_routes(discovery: dict[str, Any], explicit_routes: list[str] | None) -> list[str]:
    if explicit_routes:
        return explicit_routes
    routes: list[str] = []
    for screen in discovery.get("screens", []):
        for route in screen.get("routes", []) or []:
            route_text = str(route)
            if not route_text or "[" in route_text or "]" in route_text or ":" in route_text:
                continue
            # Only URL paths a browser can open: no source files, no API endpoints.
            if not route_text.startswith("/") or route_text.startswith("/api/") or re.search(r"\.(tsx?|jsx?|mjs|cjs|json|md)$", route_text):
                continue
            if route_text not in routes:
                routes.append(route_text)
    return routes[:12] or ["/"]


def build_web_walkthrough_cmd(args: argparse.Namespace, routes: list[str]) -> list[str]:
    cmd = [
        "python3",
        str(WEB_WALKTHROUGH),
        "--repo",
        str(args.repo),
        "--data-dir",
        str(args.walkthrough_data_dir),
        "--url",
        args.url,
        "--settle",
        str(args.settle),
        "--timeout",
        str(min(args.timeout, 120)),
    ]
    if args.app:
        cmd.extend(["--app", args.app])
    if args.dev_command:
        cmd.extend(["--dev-command", args.dev_command])
    if args.no_dev_server:
        cmd.append("--no-dev-server")
    for route in routes:
        cmd.extend(["--route", route])
    return cmd


def run_web_walkthrough(args: argparse.Namespace, out_dir: pathlib.Path, discovery: dict[str, Any]) -> tuple[dict[str, Any], str, str]:
    routes = safe_routes(discovery, args.route)
    result = run(build_web_walkthrough_cmd(args, routes), cwd=args.repo, timeout=args.timeout * max(1, len(routes)) + 120)
    parsed = parse_walkthrough_result(result)
    if result.returncode == 0:
        return parsed, "web-walkthrough", ""
    failure = (result.stderr or result.stdout or "web walkthrough failed").strip()
    (out_dir / "walkthrough-failure.log").write_text(failure, encoding="utf-8")
    return parsed, "failed", failure


def summarize_session(session: dict[str, Any]) -> dict[str, int]:
    events = session.get("events", []) if isinstance(session, dict) else []
    artifacts = session.get("artifacts", []) if isinstance(session, dict) else []
    findings = [e for e in events if e.get("type") in {"finding", "design-review"}]
    failed = [e for e in events if e.get("status") == "failed"]
    needs_review = [e for e in events if e.get("status") in {"needs-review", "blocked"}]
    screenshots = [
        a for a in artifacts
        if str(a.get("mime") or "").startswith("image/") or str(a.get("kind") or "") == "screenshot"
    ]
    logs = [a for a in artifacts if str(a.get("kind") or "") == "logs"]
    return {
        "events": len(events),
        "artifacts": len(artifacts),
        "screenshots": len(screenshots),
        "logs": len(logs),
        "findings": len(findings),
        "failed": len(failed),
        "needs_review": len(needs_review),
    }


IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".webp"}
PROBLEM_TYPES = {"finding", "design-review", "error_detected", "dead-button", "bug"}


def _slug(value: str) -> str:
    return re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-")[:60] or "home"


def _json_list(value: Any) -> list[Any]:
    if isinstance(value, list):
        return value
    if isinstance(value, str) and value.strip().startswith("["):
        try:
            parsed = json.loads(value)
            return parsed if isinstance(parsed, list) else []
        except json.JSONDecodeError:
            return []
    return []


def _problem(event: dict[str, Any]) -> dict[str, Any]:
    severity = str(event.get("severity") or "").upper()
    if event.get("status") == "failed" and not severity:
        severity = "P1"
    return {
        "severity": severity or "P2",
        "title": str(event.get("actual") or event.get("action") or "Problem")[:300],
        "expected": str(event.get("expected") or "")[:300],
        "recommendation": str(event.get("recommendation") or "")[:500],
        "file": str(event.get("file") or ""),
        "line": str(event.get("line") or ""),
        "screen": str(event.get("screen") or ""),
    }


def collect_screens(session: dict[str, Any], out_dir: pathlib.Path) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Build the screen list from what was actually captured and copy captures into the run folder."""
    events = session.get("events", []) if isinstance(session, dict) else []
    artifacts = session.get("artifacts", []) if isinstance(session, dict) else []
    screens_dir = out_dir / "screens"
    screens: list[dict[str, Any]] = []
    used_sources: set[str] = set()

    def copy_capture(source: str, name: str) -> str:
        src = pathlib.Path(source).expanduser()
        if not source or src.suffix.lower() not in IMAGE_SUFFIXES or not src.is_file():
            return ""
        screens_dir.mkdir(parents=True, exist_ok=True)
        target = screens_dir / f"{len(screens) + 1:02d}-{_slug(name)}{src.suffix.lower()}"
        shutil.copy2(src, target)
        used_sources.add(str(src.resolve()))
        # Relative to the reports dir, which is what the dashboard serves.
        return f"{out_dir.name}/screens/{target.name}"

    for event in events:
        evidence = str(event.get("evidence") or "")
        if pathlib.Path(evidence).suffix.lower() not in IMAGE_SUFFIXES:
            continue
        name = str(event.get("screen") or event.get("route") or f"Screen {len(screens) + 1}")
        shot = copy_capture(evidence, name)
        if not shot:
            continue
        console = _json_list(event.get("console"))
        network = _json_list(event.get("network"))
        errors = [c for c in console if c.get("type") == "pageerror" or c.get("level") == "error"]
        status = "fail" if event.get("status") == "failed" else ("review" if event.get("status") in {"needs-review", "blocked"} or errors or network else "pass")
        screens.append({
            "name": name,
            "route": str(event.get("route") or ""),
            "status": status,
            "screenshot_path": shot,
            "console": console,
            "network": network,
            "problems": [],
            "discrepancies": [],
        })

    # Screenshots attached as artifacts but not referenced by a capture event (e.g. iOS walkthroughs).
    for artifact in artifacts:
        if artifact.get("kind") != "screenshot" and not str(artifact.get("mime") or "").startswith("image/"):
            continue
        path = str(artifact.get("path") or "")
        source = str(artifact.get("source") or "")
        if any(str(pathlib.Path(p).expanduser().resolve()) in used_sources for p in (path, source) if p):
            continue
        name = re.sub(r"\.(png|jpe?g|webp)$", "", str(artifact.get("label") or pathlib.Path(path).stem), flags=re.I)
        shot = copy_capture(path, name)
        if shot:
            screens.append({"name": name, "route": "", "status": "pass", "screenshot_path": shot,
                            "console": [], "network": [], "problems": [], "discrepancies": []})

    problems = [_problem(e) for e in events if e.get("type") in PROBLEM_TYPES or e.get("status") == "failed"]
    by_name = {s["name"]: s for s in screens}
    for problem in problems:
        screen = by_name.get(problem["screen"])
        if screen:
            screen["problems"].append(problem)
            screen["status"] = "fail" if problem["severity"] in {"P0", "P1"} else ("review" if screen["status"] == "pass" else screen["status"])
    return screens, problems


def write_report(
    out_dir: pathlib.Path,
    *,
    project_name: str,
    mode: str,
    discovery: dict[str, Any],
    walkthrough_result: dict[str, Any],
    walkthrough_session: dict[str, Any],
    failure: str,
    platform: str,
) -> dict[str, Any]:
    summary = summarize_session(walkthrough_session)
    session_status = str(walkthrough_session.get("status") or "")
    screens, problems = collect_screens(walkthrough_session, out_dir)
    total_discovered = int(discovery.get("total_screens") or len(discovery.get("screens", [])))
    total_screens = len(screens)
    passing_screens = sum(1 for s in screens if s["status"] == "pass")
    if mode == "failed" or session_status == "failed":
        status = "failed"
    elif total_screens == 0:
        # Nothing was captured, so there is nothing to score. Never report a number here.
        status = "no-evidence"
    elif problems or summary["failed"] or summary["needs_review"] or passing_screens < total_screens or session_status in {"needs-review", "blocked"}:
        status = "needs-review"
    else:
        status = "completed"
    all_404 = total_screens > 1 and all(any(n.get("status") == 404 and str(n.get("url", "")).rstrip("/").endswith(s["name"].rstrip("/")) for n in s["network"]) for s in screens)
    if all_404:
        failure = (failure + "\n" if failure else "") + "Every page returned 404. The dev server is answering, but not with this app: check the URL, the port and the dev command."
    score: float | None = round(passing_screens / total_screens, 2) if total_screens else None
    normalized_status = {"failed": "fail", "needs-review": "needs_review", "completed": "pass", "no-evidence": "no_evidence"}[status]
    if total_screens == 0 and not failure:
        blocked = [f"{e.get('action', '')}: {e.get('actual', '')}" for e in walkthrough_session.get("events", []) if e.get("status") in {"blocked", "failed", "needs-review"}]
        failure = "\n".join(blocked[:5]) or str(walkthrough_session.get("summary") or "The walkthrough finished without capturing any screenshots.")
    started_at = dt.datetime.now().astimezone().isoformat(timespec="seconds")

    data = {
        "id": out_dir.name.removeprefix("run-"),
        "project_name": project_name,
        "startedAt": started_at,
        "timestamp": started_at,
        "mode": mode,
        "platform": platform,
        "score": score,
        "status": status,
        "summary": {
            "total_screens_discovered": total_discovered,
            **summary,
            "screenshots": total_screens,
            "overall_score": score,
            "total_screens": total_screens,
            "passing_screens": passing_screens,
            "review_screens": summary["needs_review"],
            "critical_issues": sum(1 for p in problems if p["severity"] in {"P0", "P1"}),
            "major_issues": sum(1 for p in problems if p["severity"] not in {"P0", "P1"}),
            "console_errors": sum(1 for s in screens for c in s["console"] if c.get("type") == "pageerror" or c.get("level") == "error"),
            "network_errors": sum(len(s["network"]) for s in screens),
            "auto_fixed": 0,
            "total_iterations": 1,
            "status": normalized_status,
            "walkthrough_session": walkthrough_result.get("id", ""),
            "walkthrough_report": walkthrough_result.get("markdown", ""),
            "walkthrough_artifacts": walkthrough_result.get("artifacts", ""),
        },
        "screens": screens,
        "problems": problems,
        "discovered_screens": discovery.get("screens", []),
        "iterations": [],
        "failure": failure,
    }

    (out_dir / "data.json").write_text(json.dumps(data, indent=2), encoding="utf-8")
    screen_label = "React screens/routes" if platform == "react" else "SwiftUI screens"
    lines = [
        "# Drift Check Report",
        "",
        f"- Project: `{project_name}`",
        f"- Platform: `{platform}`",
        f"- Status: `{status}`",
        f"- Mode: `{mode}`",
        f"- Score: `{data['score'] if data['score'] is not None else 'none (nothing captured)'}`",
        f"- Captured screens: `{total_screens}` ({passing_screens} clean)",
        f"- Discovered {screen_label} in source: `{total_discovered}`",
        f"- Walkthrough session: `{walkthrough_result.get('id', '')}`",
        f"- Walkthrough report: `{walkthrough_result.get('markdown', '')}`",
        f"- Artifacts: `{walkthrough_result.get('artifacts', '')}`",
        "",
        "## Evidence",
        "",
        f"- Events: {summary['events']}",
        f"- Screenshots: {total_screens}",
        f"- Logs: {summary['logs']}",
        f"- Findings: {summary['findings']}",
        f"- Needs review: {summary['needs_review']}",
        f"- Failed events: {summary['failed']}",
        "",
    ]
    flagged = [s for s in screens if s["status"] != "pass"]
    if flagged:
        lines.extend(["## Screens that need attention", ""])
        for s in flagged:
            lines.append(f"- **{s['name']}** ({s['status']}): {len(s['console'])} console, {len(s['network'])} network, {len(s['problems'])} problems. `{s['screenshot_path']}`")
        lines.append("")
    if failure:
        lines.extend(["## Build / Walkthrough Failure", "", "```text", failure[-5000:], "```", ""])
    if discovery.get("error"):
        lines.extend(["## Screen Discovery Issue", "", "```text", str(discovery["error"]), "```", ""])
    lines.extend([
        "## Next Analysis Step",
        "",
        "Use the walkthrough screenshots and logs as the evidence source for visual QA, design review, and fix planning. Open `/drift:dashboard` to see each screen with its errors, or run `/drift:fix` after reviewing this report.",
        "",
    ])
    (out_dir / "report.md").write_text("\n".join(lines), encoding="utf-8")
    return data


def update_index(reports_dir: pathlib.Path, data: dict[str, Any]) -> None:
    index_path = reports_dir / "index.json"
    existing = load_json(index_path, {})
    # Accept both the legacy bare-array index and the {"runs": [...]} shape.
    if isinstance(existing, dict) and isinstance(existing.get("runs"), list):
        runs = existing["runs"]
    elif isinstance(existing, list):
        runs = existing
    else:
        runs = []
    summary = data.get("summary", {})
    cover = next((s.get("screenshot_path") for s in data.get("screens", []) if s.get("screenshot_path")), "")
    runs.append({
        "id": data["id"],
        "project_name": data["project_name"],
        "timestamp": data["timestamp"],
        "status": summary.get("status", data["status"]),
        "mode": data["mode"],
        "overall_score": data["score"],
        "total_screens": summary.get("total_screens", 0),
        "passing_screens": summary.get("passing_screens", 0),
        "iterations": 1,
        "platform": data.get("platform", ""),
        "problems": len(data.get("problems", [])),
        "console_errors": summary.get("console_errors", 0),
        "network_errors": summary.get("network_errors", 0),
        "cover": cover,
        "report": f"run-{data['id']}/report.md",
    })
    index_path.write_text(json.dumps({"runs": runs[-50:]}, indent=2), encoding="utf-8")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run Drift check for a SwiftUI or React app.")
    parser.add_argument("--repo", default=os.getcwd(), type=pathlib.Path)
    parser.add_argument("--platform", choices=["auto", "ios", "react"], default="auto")
    parser.add_argument("--app", default="")
    parser.add_argument("--url", default="", help="App URL. Default: the port in the dev script, or a free port if that one is taken.")
    parser.add_argument("--dev-command", default="")
    parser.add_argument("--no-dev-server", action="store_true")
    parser.add_argument("--route", action="append")
    parser.add_argument("--project")
    parser.add_argument("--scheme")
    parser.add_argument("--bundle-id")
    parser.add_argument("--simulator", default="")
    parser.add_argument("--mode", choices=["plan", "smoke", "deep"], default="smoke")
    parser.add_argument("--surface", action="append")
    parser.add_argument("--launch-arg", action="append", default=[])
    parser.add_argument("--record-video", action="store_true")
    parser.add_argument("--no-build", action="store_true", help="Launch an already-installed app by --bundle-id")
    parser.add_argument("--settle", type=float, default=2.0)
    parser.add_argument("--timeout", type=int, default=1200)
    parser.add_argument("--reports-dir", default="drift-reports", type=pathlib.Path)
    parser.add_argument("--walkthrough-data-dir", default=pathlib.Path.home() / ".codex" / "walkthrough-sessions", type=pathlib.Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    args.repo = args.repo.expanduser().resolve()
    if not args.repo.exists():
        print(f"Repo not found: {args.repo}", file=sys.stderr)
        return 1
    platform = detect_platform(args.repo, args.platform)
    if platform == "ios" and args.no_build and not args.bundle_id:
        print("--bundle-id is required with --no-build", file=sys.stderr)
        return 1

    reports_dir = args.reports_dir
    if not reports_dir.is_absolute():
        reports_dir = args.repo / reports_dir
    out_dir = reports_dir / f"run-{now_slug()}"
    out_dir.mkdir(parents=True, exist_ok=True)
    args.walkthrough_data_dir = args.walkthrough_data_dir.expanduser()

    progress(f"Finding screens in {args.repo.name} ({platform})")
    discovery = run_screen_discovery(args.repo, out_dir, platform)
    if platform == "react":
        resolve_web_target(args)
        routes = safe_routes(discovery, args.route)
        progress(f"Opening {len(routes)} route{'s' if len(routes) != 1 else ''} in a headless browser")
        walkthrough_result, mode, failure = run_web_walkthrough(args, out_dir, discovery)
    else:
        progress("Building the app and walking it in the simulator")
        walkthrough_result, mode, failure = run_walkthrough(args, out_dir)
    progress("Writing the report")
    session_path = latest_session_json(args.walkthrough_data_dir, walkthrough_result.get("id"))
    session = load_json(session_path, {}) if session_path else {}
    project_name = args.app or args.repo.name
    data = write_report(
        out_dir,
        project_name=project_name,
        mode=mode,
        discovery=discovery,
        walkthrough_result=walkthrough_result,
        walkthrough_session=session,
        failure=failure,
        platform=platform,
    )
    data["repo"] = str(args.repo)
    (out_dir / "data.json").write_text(json.dumps(data, indent=2), encoding="utf-8")
    update_index(reports_dir, data)
    progress(f"Done: {data['summary'].get('passing_screens', 0)} of {data['summary'].get('total_screens', 0)} screens clean")

    print(json.dumps({
        "status": data["status"],
        "platform": data["platform"],
        "mode": data["mode"],
        "report": str(out_dir / "report.md"),
        "data": str(out_dir / "data.json"),
        "walkthrough": data["summary"].get("walkthrough_report", ""),
        "screenshots": data["summary"].get("screenshots", 0),
        "logs": data["summary"].get("logs", 0),
    }, indent=2))
    return 0 if data["status"] not in {"failed", "no-evidence"} else 2


if __name__ == "__main__":
    raise SystemExit(main())
