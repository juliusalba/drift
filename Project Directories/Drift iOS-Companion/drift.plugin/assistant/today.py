#!/usr/bin/env python3
"""today: the Drift assistant's one entry point for DriftBar and agents.

  today.py refresh [--force] [--auto] [--no-gh]   snapshot, then rank (reported as job drift-today)
  today.py cleanup-plan [--no-gh]                 build the cleanup plan (job drift-cleanup)
  today.py show                                   print the current ranked list as text

`refresh` always takes a fresh snapshot (no tokens). Ranking calls Claude only when the
snapshot changed; with --auto also only when the last ranking is older than
`auto_rank_minutes` (config). --force ranks regardless.
"""
from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from common import JOB_BIN, STATE_DIR, ensure_config, read_json  # noqa: E402


def job(*args: str) -> None:
    subprocess.run([str(JOB_BIN), *args], capture_output=True, timeout=10)


def step(cmd: list[str]) -> tuple[int, str]:
    p = subprocess.run([sys.executable, *cmd], capture_output=True, text=True, cwd=HERE,
                       env={**__import__("os").environ, "PYTHONDONTWRITEBYTECODE": "1"})
    return p.returncode, (p.stdout + p.stderr).strip()


def refresh(force: bool, auto: bool, no_gh: bool) -> int:
    import os
    job("start", "drift-today", "Drift: what to do next", "Reading jobs, repos and pull requests", "--pid", str(os.getpid()))
    code, out = step(["snapshot.py"] + (["--no-gh"] if no_gh else []))
    if code != 0:
        job("done", "drift-today", "fail", f"snapshot failed: {out[-120:]}")
        print(out)
        return code
    job("step", "drift-today", "Ranking with Claude")
    args = ["prioritize.py"] + (["--force"] if force else []) + (["--auto"] if auto else [])
    code, out2 = step(args)
    print(out)
    print(out2)
    last = out2.splitlines()[-1] if out2 else ""
    if code == 0:
        job("done", "drift-today", "ok", last.replace("prioritize: ", "")[:140] or "Up to date")
    else:
        job("done", "drift-today", "fail", last[:140] or f"exit {code}")
    return code


def cleanup_plan(no_gh: bool) -> int:
    import os
    job("start", "drift-cleanup", "Drift: cleanup plan", "Checking jobs, worktrees and dev servers", "--pid", str(os.getpid()))
    code, out = step(["cleanup.py", "plan"] + (["--no-gh"] if no_gh else []))
    print(out)
    lines = [l[2:] for l in out.splitlines() if l.startswith("- ")]
    job("done", "drift-cleanup", "ok" if code == 0 else "fail", "; ".join(lines)[:160] or f"exit {code}")
    return code


def show() -> int:
    pr = read_json(STATE_DIR / "priorities.json", {}) or {}
    if not pr.get("items"):
        print("No ranking yet. Run: today.py refresh")
        return 1
    print(pr.get("summary", ""))
    for n, i in enumerate(pr["items"], 1):
        a = i.get("action") or {}
        print(f"\n{n}. [{i['urgency']}] {i['title']}" + (f"  ({i['repo']})" if i.get("repo") else ""))
        print(f"   {i['why']}")
        print(f"   ~{i['effort_min']} min · {a.get('type')}" + (f": {a.get('url') or a.get('command') or ''}" if a.get("type") in ("open", "command") else ""))
    return 0


def main() -> int:
    ensure_config()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("refresh")
    r.add_argument("--force", action="store_true")
    r.add_argument("--auto", action="store_true")
    r.add_argument("--no-gh", action="store_true")
    c = sub.add_parser("cleanup-plan")
    c.add_argument("--no-gh", action="store_true")
    sub.add_parser("show")
    a = ap.parse_args()
    if a.cmd == "refresh":
        return refresh(a.force, a.auto, a.no_gh)
    if a.cmd == "cleanup-plan":
        return cleanup_plan(a.no_gh)
    return show()


if __name__ == "__main__":
    raise SystemExit(main())
