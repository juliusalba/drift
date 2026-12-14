#!/usr/bin/env python3
"""Generic iOS adapter for the human app walkthrough console."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from walkthrough_ui import DEFAULT_DIR, Store  # noqa: E402


DEFAULT_DERIVED_DATA = pathlib.Path(tempfile.gettempdir()) / "drift-ios-walkthrough-derived-data"


def now_slug() -> str:
    return dt.datetime.now().strftime("%Y%m%d-%H%M%S")


def slugify(value: str) -> str:
    return re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-") or "app"


def run(
    cmd: list[str],
    cwd: pathlib.Path | None = None,
    timeout: int = 120,
    check: bool = False,
) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, timeout=timeout)
    if check and result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or f"Command failed: {' '.join(cmd)}"
        raise RuntimeError(detail)
    return result


def is_ignored_path(path: pathlib.Path, excludes: set[str]) -> bool:
    if any(part in excludes for part in path.parts):
        return True
    return any(re.search(r"(backup|bak|archive|old)", part, re.I) for part in path.parts)


def sort_project_candidates(paths: list[pathlib.Path], root: pathlib.Path) -> list[pathlib.Path]:
    return sorted(paths, key=lambda p: (len(p.relative_to(root).parts), p.name.lower()))


def find_first(root: pathlib.Path, pattern: str, excludes: set[str]) -> pathlib.Path | None:
    candidates: list[pathlib.Path] = []
    for path in root.rglob(pattern):
        if is_ignored_path(path, excludes):
            continue
        candidates.append(path)
    ordered = sort_project_candidates(candidates, root)
    return ordered[0] if ordered else None


def find_workspace(root: pathlib.Path, excludes: set[str]) -> pathlib.Path | None:
    candidates: list[pathlib.Path] = []
    for path in root.rglob("*.xcworkspace"):
        if is_ignored_path(path, excludes):
            continue
        if any(".xcodeproj" in parent.name for parent in path.parents):
            continue
        candidates.append(path)
    ordered = sort_project_candidates(candidates, root)
    return ordered[0] if ordered else None


def infer_project(repo: pathlib.Path, explicit: str | None) -> tuple[str, pathlib.Path]:
    if explicit:
        path = (repo / explicit).resolve() if not pathlib.Path(explicit).is_absolute() else pathlib.Path(explicit)
        if path.suffix == ".xcworkspace":
            return "-workspace", path
        if path.suffix == ".xcodeproj":
            return "-project", path
        raise RuntimeError(f"Expected .xcworkspace or .xcodeproj, got: {path}")

    excludes = {"Pods", "Carthage", ".build", "DerivedData", "node_modules", ".git"}
    workspace = find_workspace(repo, excludes)
    if workspace:
        return "-workspace", workspace
    project = find_first(repo, "*.xcodeproj", excludes)
    if project:
        return "-project", project
    raise RuntimeError(f"No Xcode project or workspace found under {repo}")


def xcode_list(repo: pathlib.Path, project_flag: str, project_path: pathlib.Path) -> dict:
    result = run(["xcodebuild", project_flag, str(project_path), "-list", "-json"], cwd=repo, timeout=60)
    if result.returncode != 0:
        return {}
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return {}


def infer_scheme(repo: pathlib.Path, project_flag: str, project_path: pathlib.Path, explicit: str | None) -> str:
    if explicit:
        return explicit
    listing = xcode_list(repo, project_flag, project_path)
    container = listing.get("workspace") or listing.get("project") or {}
    schemes = [str(s) for s in container.get("schemes", [])]
    if not schemes:
        stem = project_path.stem
        return stem
    appish = [
        s for s in schemes
        if not re.search(r"(test|uitest|watch|widget|extension|mac|tv)", s, re.I)
    ]
    if appish:
        return appish[0]
    return schemes[0]


def available_devices() -> list[dict]:
    result = run(["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=30, check=True)
    data = json.loads(result.stdout)
    devices: list[dict] = []
    for runtime, runtime_devices in data.get("devices", {}).items():
        if "iOS" not in runtime:
            continue
        for device in runtime_devices:
            if device.get("isAvailable", True):
                devices.append({**device, "runtime": runtime})
    return devices


def booted_device() -> dict | None:
    result = run(["xcrun", "simctl", "list", "devices", "booted", "-j"], timeout=30)
    if result.returncode != 0:
        return None
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        return None
    for runtime, runtime_devices in data.get("devices", {}).items():
        for device in runtime_devices:
            if device.get("state") == "Booted":
                return {**device, "runtime": runtime}
    return None


def choose_device(preferred: str | None) -> dict:
    current = booted_device()
    if current and (not preferred or preferred.lower() in current.get("name", "").lower()):
        return current

    devices = available_devices()
    if preferred:
        for device in devices:
            if preferred.lower() in device.get("name", "").lower():
                run(["xcrun", "simctl", "boot", device["udid"]], timeout=45)
                time.sleep(3)
                return {**device, "state": "Booted"}

    priority = ["iPhone 17 Pro", "iPhone 16 Pro", "iPhone 15 Pro", "iPhone 14 Pro"]
    for name in priority:
        for device in devices:
            if name.lower() in device.get("name", "").lower():
                run(["xcrun", "simctl", "boot", device["udid"]], timeout=45)
                time.sleep(3)
                return {**device, "state": "Booted"}
    if not devices:
        raise RuntimeError("No available iOS simulators found.")
    device = devices[0]
    run(["xcrun", "simctl", "boot", device["udid"]], timeout=45)
    time.sleep(3)
    return {**device, "state": "Booted"}


def build_app(
    repo: pathlib.Path,
    project_flag: str,
    project_path: pathlib.Path,
    scheme: str,
    device_udid: str,
    derived_data: pathlib.Path,
) -> pathlib.Path:
    derived_data.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcodebuild",
        project_flag,
        str(project_path),
        "-scheme",
        scheme,
        "-destination",
        f"id={device_udid}",
        "-derivedDataPath",
        str(derived_data),
        "-sdk",
        "iphonesimulator",
        "build",
    ]
    result = run(cmd, cwd=repo, timeout=900)
    if result.returncode != 0:
        raise RuntimeError((result.stderr or result.stdout)[-4000:])

    products = derived_data / "Build" / "Products"
    apps = sorted(products.rglob("*.app"), key=lambda p: p.stat().st_mtime, reverse=True)
    appish = [p for p in apps if "Tests" not in p.name and "UITests" not in p.name]
    if not appish:
        raise RuntimeError(f"Build succeeded but no .app was found under {products}")
    return appish[0]


def bundle_id_for_app(app_path: pathlib.Path, explicit: str | None) -> str:
    if explicit:
        return explicit
    plist_path = app_path / "Info.plist"
    if not plist_path.exists():
        raise RuntimeError(f"Cannot infer bundle id, missing {plist_path}")
    with plist_path.open("rb") as handle:
        info = plistlib.load(handle)
    bundle_id = str(info.get("CFBundleIdentifier") or "").strip()
    if not bundle_id:
        raise RuntimeError(f"Cannot infer CFBundleIdentifier from {plist_path}")
    return bundle_id


def capture(device_udid: str, out_dir: pathlib.Path, label: str) -> pathlib.Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{now_slug()}-{slugify(label)}.png"
    run(["xcrun", "simctl", "io", device_udid, "screenshot", str(path)], timeout=45, check=True)
    return path


def collect_logs(device_udid: str, bundle_id: str, out_dir: pathlib.Path, label: str, last: str = "3m") -> pathlib.Path | None:
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{now_slug()}-{slugify(label)}.log"
    predicate = f'processImagePath CONTAINS "{bundle_id}" OR subsystem CONTAINS "{bundle_id}" OR eventMessage CONTAINS "{bundle_id}"'
    result = run(
        ["xcrun", "simctl", "spawn", device_udid, "log", "show", "--last", last, "--style", "compact", "--predicate", predicate],
        timeout=60,
    )
    text = (result.stdout or result.stderr or "").strip()
    if not text:
        text = "No matching simulator log lines found."
    path.write_text(text, encoding="utf-8", errors="replace")
    return path


def launch_app(device_udid: str, bundle_id: str, launch_args: list[str]) -> subprocess.CompletedProcess[str]:
    run(["xcrun", "simctl", "terminate", device_udid, bundle_id], timeout=20)
    return run(["xcrun", "simctl", "launch", device_udid, bundle_id, *launch_args], timeout=60)


def start_video(device_udid: str, out_dir: pathlib.Path) -> tuple[subprocess.Popen, pathlib.Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{now_slug()}-recording.mp4"
    proc = subprocess.Popen(
        ["xcrun", "simctl", "io", device_udid, "recordVideo", str(path)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    time.sleep(1)
    return proc, path


def stop_video(proc: subprocess.Popen, path: pathlib.Path) -> pathlib.Path | None:
    if proc.poll() is None:
        proc.send_signal(signal.SIGINT)
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.terminate()
    return path if path.exists() and path.stat().st_size > 0 else None


def session_event(
    store: Store,
    session_id: str,
    *,
    event_type: str,
    action: str,
    expected: str = "",
    actual: str = "",
    status: str = "passed",
    screen: str = "iOS Simulator",
    route: str = "",
    component: str = "",
    evidence: str = "",
    logs: str = "",
    diagnostics: str = "",
    severity: str = "",
    recommendation: str = "",
) -> None:
    store.append_event(
        session_id,
        {
            "type": event_type,
            "screen": screen,
            "route": route,
            "component": component,
            "action": action,
            "expected": expected,
            "actual": actual,
            "status": status,
            "evidence": evidence,
            "logs": logs,
            "diagnostics": diagnostics,
            "severity": severity,
            "recommendation": recommendation,
        },
    )


def run_walkthrough(args: argparse.Namespace) -> dict:
    repo = pathlib.Path(args.repo).expanduser().resolve()
    if not repo.exists():
        raise RuntimeError(f"Repo not found: {repo}")

    data_dir = pathlib.Path(args.data_dir).expanduser()
    store = Store(data_dir)
    app_name = args.app or repo.name
    project_flag, project_path = infer_project(repo, args.project)
    scheme = infer_scheme(repo, project_flag, project_path, args.scheme)
    target_desc = f"{project_path.name} / {scheme}"
    build_mode = "build/install/launch/capture/logs" if args.build_install else "launch/capture/logs from installed app"
    session = store.create(
        {
            "app": app_name,
            "target": target_desc,
            "scope": f"Generic iOS walkthrough: {build_mode} for {scheme}",
        }
    )
    sid = session["id"]
    artifact_root = store.artifacts_dir(sid)
    scratch = pathlib.Path(tempfile.mkdtemp(prefix="drift-ios-walkthrough-"))

    video_proc: subprocess.Popen | None = None
    video_path: pathlib.Path | None = None
    build_path: pathlib.Path | None = None
    bundle_id = args.bundle_id or ""

    try:
        session_event(
            store,
            sid,
            event_type="observation",
            action="Resolved iOS project",
            actual=f"{project_flag} {project_path}; scheme={scheme}",
            route=str(repo),
            component="Project discovery",
        )

        device = choose_device(args.simulator)
        session_event(
            store,
            sid,
            event_type="observation",
            action="Prepared simulator",
            actual=f"{device.get('name')} ({device.get('udid')})",
            component="Simulator",
        )

        if args.mode == "plan":
            summary = "Plan mode complete. Project, scheme, and simulator were resolved without build/install."
            store.finish(sid, {"status": "completed", "summary": summary})
            return store.read(sid)

        if args.build_install:
            build_path = build_app(
                repo,
                project_flag,
                project_path,
                scheme,
                device["udid"],
                pathlib.Path(args.derived_data).expanduser(),
            )
            bundle_id = bundle_id_for_app(build_path, args.bundle_id)
            run(["xcrun", "simctl", "install", device["udid"], str(build_path)], timeout=120, check=True)
            session_event(
                store,
                sid,
                event_type="action",
                action="Built and installed app",
                expected="A simulator build is installed on the selected device.",
                actual=f"{build_path.name}; bundle={bundle_id}",
                component="Build",
            )
        elif not bundle_id:
            raise RuntimeError("--bundle-id is required when --build-install is not set.")

        if args.record_video:
            video_proc, video_path = start_video(device["udid"], scratch)
            session_event(
                store,
                sid,
                event_type="action",
                action="Started simulator recording",
                expected="The walkthrough has video evidence.",
                actual=str(video_path),
                component="Recording",
                status="running",
            )

        launch_args = list(args.launch_arg or [])
        result = launch_app(device["udid"], bundle_id, launch_args)
        launch_status = "passed" if result.returncode == 0 else "failed"
        session_event(
            store,
            sid,
            event_type="action",
            action="Launched app",
            expected="The app opens in the simulator.",
            actual=(result.stdout or result.stderr or "").strip()[-1000:],
            component="Launch",
            status=launch_status,
        )
        time.sleep(args.settle)

        root = capture(device["udid"], scratch, "root")
        store.add_artifact(sid, {"path": str(root), "label": "root-screen", "kind": "screenshot"})
        session_event(
            store,
            sid,
            event_type="observation",
            action="Captured root screen",
            expected="A screenshot proves the launched state.",
            actual="Root screenshot captured.",
            component="Screenshot",
            evidence=root.name,
        )

        for surface in args.surface or []:
            surface_args = [*launch_args, "-uiTestSurface", surface]
            result = launch_app(device["udid"], bundle_id, surface_args)
            time.sleep(args.settle)
            shot = capture(device["udid"], scratch, surface)
            store.add_artifact(sid, {"path": str(shot), "label": f"surface-{surface}", "kind": "screenshot"})
            session_event(
                store,
                sid,
                event_type="action",
                screen=surface,
                route=f"-uiTestSurface {surface}",
                component="Surface launch",
                action=f"Launched requested surface: {surface}",
                expected="If the app supports this UI test surface, it opens the target screen.",
                actual=(result.stdout or result.stderr or "Screenshot captured.").strip()[-1000:],
                status="passed" if result.returncode == 0 else "needs-review",
                evidence=shot.name,
            )

        logs = collect_logs(device["udid"], bundle_id, scratch, "simulator")
        if logs:
            store.add_artifact(sid, {"path": str(logs), "label": "simulator-logs", "kind": "logs"})
            session_event(
                store,
                sid,
                event_type="observation",
                action="Collected simulator logs",
                expected="Runtime diagnostics are attached to the walkthrough.",
                actual=logs.read_text(encoding="utf-8", errors="replace")[-1500:],
                component="Diagnostics",
                logs=logs.name,
            )

        if video_proc and video_path:
            final_video = stop_video(video_proc, video_path)
            video_proc = None
            if final_video:
                store.add_artifact(sid, {"path": str(final_video), "label": "screen-recording", "kind": "video"})
                session_event(
                    store,
                    sid,
                    event_type="observation",
                    action="Attached simulator recording",
                    expected="Video evidence is available.",
                    actual=final_video.name,
                    component="Recording",
                    evidence=final_video.name,
                )

        if args.build_install:
            summary = "Generic iOS walkthrough completed with build/install/launch, screenshots, logs, and optional recording."
        else:
            summary = "Generic iOS walkthrough completed against an installed app with launch, screenshots, logs, and optional recording."
        store.finish(sid, {"status": "completed", "summary": summary})
        return store.read(sid)
    except Exception as exc:
        if video_proc and video_path:
            final_video = stop_video(video_proc, video_path)
            if final_video:
                try:
                    store.add_artifact(sid, {"path": str(final_video), "label": "screen-recording", "kind": "video"})
                except Exception:
                    pass
        session_event(
            store,
            sid,
            event_type="finding",
            action="Generic iOS walkthrough failed",
            expected="Walkthrough completes or reports a specific blocker.",
            actual=str(exc),
            status="failed",
            severity="P1",
            component="ios_walkthrough.py",
        )
        store.finish(sid, {"status": "failed", "summary": f"Generic iOS walkthrough failed: {exc}"})
        raise
    finally:
        if args.keep_scratch:
            try:
                shutil.copytree(scratch, artifact_root / "scratch", dirs_exist_ok=True)
            except Exception:
                pass


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run a generic iOS app through the Drift walkthrough recorder.")
    parser.add_argument("--repo", default=os.getcwd(), help="iOS repo root")
    parser.add_argument("--app", default="", help="App name for the walkthrough session")
    parser.add_argument("--project", help="Relative or absolute .xcodeproj/.xcworkspace path")
    parser.add_argument("--scheme", help="Xcode scheme")
    parser.add_argument("--bundle-id", help="Bundle id. Optional when --build-install is used.")
    parser.add_argument("--simulator", default="", help="Preferred simulator name, for example iPhone 17 Pro")
    parser.add_argument("--mode", choices=["plan", "smoke", "deep"], default="smoke")
    parser.add_argument("--build-install", action="store_true", help="Build, install, and infer app path/bundle id")
    parser.add_argument("--record-video", action="store_true", help="Record simulator video during the walkthrough")
    parser.add_argument("--surface", action="append", help="Optional app-specific UI test surface to launch and capture")
    parser.add_argument("--launch-arg", action="append", default=[], help="Additional argument passed to simctl launch")
    parser.add_argument("--settle", type=float, default=2.0, help="Seconds to wait after launch before screenshot")
    parser.add_argument("--data-dir", default=str(DEFAULT_DIR), help="Walkthrough session storage directory")
    parser.add_argument("--derived-data", default=str(DEFAULT_DERIVED_DATA), help="DerivedData output path")
    parser.add_argument("--keep-scratch", action="store_true", help="Copy scratch files into session artifacts")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        session = run_walkthrough(args)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(json.dumps({
        "id": session["id"],
        "status": session["status"],
        "markdown": session.get("markdown"),
        "problems": session.get("problems"),
        "artifacts": session.get("artifacts_dir"),
    }, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
