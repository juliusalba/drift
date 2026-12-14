#!/usr/bin/env python3
"""Owned iOS companion development harness."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import subprocess
import sys
from typing import Any


DEFAULT_ROOT = pathlib.Path.home() / ".codex" / "ios-companion"


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def slugify(value: str) -> str:
    import re

    slug = re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-")
    return slug[:64] or "feature"


def run(command: list[str], cwd: pathlib.Path) -> tuple[int, str]:
    try:
        proc = subprocess.run(command, cwd=cwd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=12)
        return proc.returncode, proc.stdout
    except Exception as exc:  # noqa: BLE001 - environment probe
        return 1, str(exc)


def git_root(cwd: pathlib.Path) -> pathlib.Path:
    code, output = run(["git", "rev-parse", "--show-toplevel"], cwd)
    if code == 0:
        return pathlib.Path(output.strip())
    return cwd


def inspect_workspace(cwd: pathlib.Path) -> dict[str, Any]:
    root = git_root(cwd)
    files = [p.name for p in root.iterdir()] if root.exists() else []
    xcode = find_named(root, ".xcodeproj")
    workspaces = find_named(root, ".xcworkspace")
    package_json = root / "package.json"
    package = {}
    if package_json.exists():
        try:
            package = json.loads(package_json.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            package = {}
    code, status = run(["git", "status", "--short", "--branch"], root)
    return {
        "cwd": str(cwd),
        "root": str(root),
        "git_status": status.strip() if code == 0 else "",
        "xcode_projects": xcode,
        "xcode_workspaces": workspaces,
        "has_package_json": package_json.exists(),
        "package_scripts": sorted((package.get("scripts") or {}).keys()),
        "swift_packages": find_files(root, "Package.swift"),
        "likely_adapters": likely_adapters(xcode, workspaces, package),
        "files": files[:40],
    }


def should_skip(path: pathlib.Path) -> bool:
    skip_names = {
        ".git",
        ".codex",
        ".claude",
        ".agents",
        "node_modules",
        "DerivedData",
        "build",
        ".build",
        ".next",
        ".expo",
        "Pods",
        "vendor",
        "Library",
        "Applications",
    }
    return any(part in skip_names for part in path.parts)


def walk_limited(root: pathlib.Path, max_dirs: int = 400) -> list[pathlib.Path]:
    results = []
    queue = [root]
    seen = 0
    while queue and seen < max_dirs:
        current = queue.pop(0)
        seen += 1
        try:
            entries = list(current.iterdir())
        except OSError:
            continue
        for entry in entries:
            if entry.is_dir() and not should_skip(entry):
                results.append(entry)
                queue.append(entry)
    return results


def find_named(root: pathlib.Path, suffix: str) -> list[str]:
    found = []
    for path in walk_limited(root):
        if path.name.endswith(suffix):
            found.append(str(path.relative_to(root)))
            if len(found) >= 12:
                break
    return sorted(found)


def find_files(root: pathlib.Path, name: str) -> list[str]:
    found = []
    for path in walk_limited(root):
        candidate = path / name
        if candidate.exists():
            found.append(str(candidate.relative_to(root)))
            if len(found) >= 12:
                break
    return sorted(found)


def likely_adapters(xcode: list[str], workspaces: list[str], package: dict[str, Any]) -> list[str]:
    adapters = []
    if xcode or workspaces:
        adapters.extend(["xcodebuildmcp", "xcodebuild", "xcrun-simctl"])
    deps = {**(package.get("dependencies") or {}), **(package.get("devDependencies") or {})}
    scripts = package.get("scripts") or {}
    if "expo" in deps or any("expo" in str(v) for v in scripts.values()):
        adapters.extend(["expo", "react-native-ios"])
    if "detox" in deps:
        adapters.append("detox")
    return adapters or ["manual-inspection"]


def ensure_dir(path: pathlib.Path) -> pathlib.Path:
    path.mkdir(parents=True, exist_ok=True)
    return path


def save_contract(args: argparse.Namespace) -> dict[str, Any]:
    root = ensure_dir(pathlib.Path(args.root).expanduser() / "contracts")
    contract = {
        "id": f"{dt.datetime.now().strftime('%Y%m%d-%H%M%S')}-{slugify(args.name)}",
        "created_at": now_iso(),
        "name": args.name,
        "target": args.target,
        "user_job": args.user_job,
        "primary_screens": args.primary_screens,
        "success_criteria": args.success_criteria,
        "backend_dependency": args.backend_dependency,
        "ai_dependency": args.ai_dependency,
        "design_goal": args.design_goal,
        "safety_constraints": args.safety_constraints,
    }
    path = root / f"{contract['id']}.json"
    path.write_text(json.dumps(contract, indent=2), encoding="utf-8")
    contract["path"] = str(path)
    return contract


def create_plan(contract: dict[str, Any], root: pathlib.Path) -> dict[str, Any]:
    plan = {
        "contract_id": contract["id"],
        "created_at": now_iso(),
        "steps": [
            "Inspect active app surface, branch, scheme, simulator, and project instructions.",
            "Confirm backend/API boundary and avoid client-side private vendor secrets.",
            "Implement the smallest user-visible feature slice.",
            "Run build/test adapter: xcodebuildmcp when available, otherwise project scripts/raw xcodebuild.",
            "Launch simulator and verify the primary workflow.",
            "Start human-app-walkthrough session and record actions, diagnostics, screenshots, AI behavior, and design-review findings.",
            "Repair code/design/backend issues and rerun targeted verification.",
            "Create handoff with files, commands, simulator, walkthrough session, and residual risks.",
        ],
        "verification": {
            "build": "required",
            "simulator_launch": "required",
            "walkthrough_session": "required",
            "diagnostics": "console/network/simulator/server logs",
            "design_review": "required for UI changes",
            "ai_feature_matrix": "required when AI dependency is present",
        },
    }
    out_dir = ensure_dir(root / "plans")
    path = out_dir / f"{contract['id']}-plan.json"
    path.write_text(json.dumps(plan, indent=2), encoding="utf-8")
    plan["path"] = str(path)
    return plan


def load_json(path: str) -> dict[str, Any]:
    return json.loads(pathlib.Path(path).expanduser().read_text(encoding="utf-8"))


def create_handoff(contract: dict[str, Any], root: pathlib.Path, args: argparse.Namespace) -> dict[str, Any]:
    out_dir = ensure_dir(root / "handoffs")
    path = out_dir / f"{contract['id']}-handoff.md"
    body = f"""# {contract['name']} Handoff

- Contract: `{contract['id']}`
- Target: {contract.get('target', '')}
- User job: {contract.get('user_job', '')}
- Walkthrough session: {args.walkthrough_session or ''}
- Simulator/device: {args.simulator or ''}
- Build/test evidence: {args.verification or ''}

## Changed Files

{args.changed_files or ''}

## Results

{args.results or ''}

## Risks

{args.risks or ''}

## Next Slice

{args.next_slice or ''}
"""
    path.write_text(body, encoding="utf-8")
    return {"path": str(path), "contract_id": contract["id"]}


def main() -> int:
    parser = argparse.ArgumentParser(prog="ios-companion")
    parser.add_argument("--root", default=str(DEFAULT_ROOT), help="Harness storage root")
    parser.add_argument("--pretty", action="store_true")
    sub = parser.add_subparsers(dest="command", required=True)

    inspect = sub.add_parser("inspect")
    inspect.add_argument("--cwd", default=".")

    contract = sub.add_parser("contract")
    contract.add_argument("--name", required=True)
    contract.add_argument("--target", default="iOS")
    contract.add_argument("--user-job", required=True)
    contract.add_argument("--primary-screens", default="")
    contract.add_argument("--success-criteria", default="")
    contract.add_argument("--backend-dependency", default="")
    contract.add_argument("--ai-dependency", default="")
    contract.add_argument("--design-goal", default="")
    contract.add_argument("--safety-constraints", default="")

    plan = sub.add_parser("plan")
    plan.add_argument("--contract", required=True)

    handoff = sub.add_parser("handoff")
    handoff.add_argument("--contract", required=True)
    handoff.add_argument("--walkthrough-session", default="")
    handoff.add_argument("--simulator", default="")
    handoff.add_argument("--verification", default="")
    handoff.add_argument("--changed-files", default="")
    handoff.add_argument("--results", default="")
    handoff.add_argument("--risks", default="")
    handoff.add_argument("--next-slice", default="")

    args = parser.parse_args()
    root = pathlib.Path(args.root).expanduser()
    if args.command == "inspect":
        result = inspect_workspace(pathlib.Path(args.cwd).expanduser().resolve())
    elif args.command == "contract":
        result = save_contract(args)
    elif args.command == "plan":
        result = create_plan(load_json(args.contract), root)
    elif args.command == "handoff":
        result = create_handoff(load_json(args.contract), root, args)
    else:
        raise AssertionError(args.command)
    print(json.dumps(result, indent=2 if args.pretty else None))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
