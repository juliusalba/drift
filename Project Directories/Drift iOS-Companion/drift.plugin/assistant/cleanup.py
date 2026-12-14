#!/usr/bin/env python3
"""cleanup: build a cleanup plan and run only the steps you approve (issue #13).

  cleanup.py plan [--no-gh]           write ~/.cache/drift/assistant/cleanup.json and print it
  cleanup.py apply jobs               forget finished/failed/stale jobs older than a day
  cleanup.py apply worktrees          run `wt-sweep --apply` (landed, unused, clean worktrees)
  cleanup.py apply server PID         stop one idle dev server (SIGTERM, then SIGKILL after 5 s)

Nothing here deletes code, branches or data. Job files are status notes written by
`job`; wt-sweep keeps every branch; a dev server is stopped only by its pid, one at a
time, and only when it is in the plan.
"""
from __future__ import annotations

import argparse
import os
import re
import signal
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import HOME, JOBS_DIR, STATE_DIR, now, read_json, run, write_json  # noqa: E402
import snapshot  # noqa: E402
import ledger  # noqa: E402

OUT = STATE_DIR / "cleanup.json"
WT_SWEEP = HOME / ".agents" / "bin" / "wt-sweep"
JOB_AGE_HOURS = 24
SERVER_IDLE_HOURS = 12


def plan(use_gh: bool) -> dict:
    jl = snapshot.jobs()
    old_jobs = [j for j in jl if j["status"] != "running" and (j["age_hours"] or 0) > JOB_AGE_HOURS]

    args = [str(WT_SWEEP)] + ([] if use_gh else ["--no-gh"])
    code, out = run(args, timeout=300)
    removable = []
    section = None
    for line in out.splitlines():
        if m := re.match(r"^(REMOVE|PRUNE|KEEP) \(\d+\)", line):
            section = m.group(1)
            continue
        if section in ("REMOVE", "PRUNE") and line.startswith("  "):
            if m := re.match(r"\s+(.+?)\s+\[(.*?)\]\s+(.*)$", line):
                removable.append({"path": m.group(1), "branch": m.group(2), "why": m.group(3)})

    proc = snapshot.processes()
    session_dirs = [s["cwd"] for s in proc["sessions"] if s["cwd"]]
    idle_servers = []
    for s in proc["dev_servers"]:
        if s["kind"] != "project" or s["running_hours"] < SERVER_IDLE_HOURS:
            continue
        if any(d == s["cwd"] or d.startswith(s["cwd"] + "/") or s["cwd"].startswith(d + "/")
               for d in session_dirs):
            continue  # a Claude session is working there
        idle_servers.append({k: s[k] for k in ("pid", "command", "ports", "folder", "running_hours")})

    logs = log_plan()

    repos = [snapshot.repo_state(p) for p in snapshot.find_repos(snapshot.expand(snapshot.config()["projects_root"]))]
    stale_dirty = sorted(
        ({k: r[k] for k in ("folder", "branch", "dirty", "dirty_idle_days")}
         for r in repos if r and r["dirty"] and (r["dirty_idle_days"] or 0) > 7),
        key=lambda r: -r["dirty"])

    steps = [
        {"id": "jobs", "title": f"Forget {len(old_jobs)} finished jobs older than a day",
         "count": len(old_jobs), "safe": True,
         "detail": "Removes their status files from the jobs list. Running jobs stay.",
         "items": [{"id": j["id"], "title": j["title"], "status": j["status"], "age_hours": j["age_hours"]}
                   for j in old_jobs]},
        {"id": "worktrees", "title": f"Remove {len(removable)} worktrees whose work has landed",
         "count": len(removable), "safe": True,
         "detail": "Runs wt-sweep --apply. Branches are kept, and worktrees that are in use, "
                   "changed or unmerged are skipped.",
         "items": removable},
        {"id": "logs", "title": f"Remove {len(logs['remove'])} old job logs ({logs['remove_mb']} MB)",
         "count": len(logs["remove"]), "safe": True,
         "detail": f"Failed jobs keep logs {logs['failed_days']} days, passed jobs {logs['passed_days']}; "
                   f"all logs stay under {logs['cap_gb']} GB. The job history keeps every reason.",
         "items": logs["remove"][:50]},
        {"id": "servers", "title": f"{len(idle_servers)} dev servers running over {SERVER_IDLE_HOURS} hours with no session",
         "count": len(idle_servers), "safe": False,
         "detail": "Stop one at a time. Nothing else is touched.", "items": idle_servers},
        {"id": "stale_work", "title": f"{len(stale_dirty)} repos with uncommitted work older than a week",
         "count": len(stale_dirty), "safe": False,
         "detail": "Listed only. Commit, stash or hand each to a session.", "items": stale_dirty},
    ]
    data = {"planned_at": now(), "steps": steps}
    write_json(OUT, data)
    return data


LOG_DIR = Path.home() / ".local" / "state" / "agent-jobs-logs"


def log_plan() -> dict:
    """Which job logs to drop: by age (failed logs live longer), then oldest first over the cap."""
    cfg = snapshot.config()
    fdays, pdays, cap = cfg["log_keep_failed_days"], cfg["log_keep_passed_days"], cfg["log_cap_gb"]
    t = now()
    logs = []
    for f in LOG_DIR.glob("*.log") if LOG_DIR.is_dir() else []:
        st = f.stat()
        failed = f.with_suffix(".failure.json").exists()
        logs.append({"path": str(f), "mtime": int(st.st_mtime), "bytes": st.st_size, "failed": failed})
    remove = [l for l in logs if (t - l["mtime"]) / 86400 > (fdays if l["failed"] else pdays)]
    keep = sorted((l for l in logs if l not in remove), key=lambda l: l["mtime"])
    total = sum(l["bytes"] for l in keep)
    while keep and total > cap * 1024 ** 3:
        l = keep.pop(0)
        remove.append(l)
        total -= l["bytes"]
    return {"remove": remove, "remove_mb": round(sum(l["bytes"] for l in remove) / 1e6, 1),
            "failed_days": fdays, "passed_days": pdays, "cap_gb": cap}


def remove_logs() -> int:
    p = log_plan()
    for l in p["remove"]:
        for f in (Path(l["path"]), Path(l["path"]).with_suffix(".failure.json")):
            try:
                f.unlink()
            except OSError:
                pass
    ledger.activity("cleanup", what="logs", count=len(p["remove"]),
                    summary=f"Removed {len(p['remove'])} old job logs ({p['remove_mb']} MB)")
    print(f"cleanup: removed {len(p['remove'])} logs")
    return 0


def forget_jobs() -> int:
    ledger.backfill()
    n = 0
    for j in snapshot.jobs():
        if j["status"] != "running" and (j["age_hours"] or 0) > JOB_AGE_HOURS:
            # Keep it in the history before the status file goes (#18).
            ledger.record_job(j, "forget")
            try:
                (JOBS_DIR / j["id"]).unlink()
                n += 1
            except OSError:
                pass
    ledger.activity("cleanup", what="jobs", count=n, summary=f"Forgot {n} finished jobs older than a day")
    run(["open", "-g", "swiftbar://refreshallplugins"], timeout=5)
    print(f"cleanup: forgot {n} jobs")
    return 0


def sweep_worktrees() -> int:
    code, out = run([str(WT_SWEEP), "--apply"], timeout=600)
    print(out.strip()[-2000:])
    removed = sum(1 for l in out.splitlines() if l.strip().lower().startswith("removed"))
    ledger.activity("cleanup", what="worktrees", count=removed, ok=code == 0,
                    summary=f"Removed {removed} worktrees whose work had landed")
    return code


def stop_server(pid: int) -> int:
    p = read_json(OUT, {}) or {}
    allowed = {s["pid"] for st in p.get("steps", []) if st["id"] == "servers" for s in st["items"]}
    if pid not in allowed:
        print(f"cleanup: pid {pid} is not in the current plan; run `cleanup.py plan` first", file=sys.stderr)
        return 2
    try:
        os.kill(pid, signal.SIGTERM)
        ledger.activity("cleanup", what="server", count=1, pid=pid, summary=f"Stopped dev server {pid}")
    except ProcessLookupError:
        print(f"cleanup: {pid} already stopped")
        return 0
    for _ in range(25):
        time.sleep(0.2)
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            print(f"cleanup: stopped {pid}")
            return 0
    os.kill(pid, signal.SIGKILL)
    print(f"cleanup: killed {pid} after 5 s")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--no-gh", action="store_true")
    a2 = sub.add_parser("apply")
    a2.add_argument("what", choices=["jobs", "worktrees", "server", "logs"])
    a2.add_argument("pid", nargs="?", type=int)
    a = ap.parse_args()
    if a.cmd == "plan":
        data = plan(use_gh=not a.no_gh)
        for s in data["steps"]:
            print(f"- {s['title']}")
        print(f"-> {OUT}")
        return 0
    if a.what == "jobs":
        return forget_jobs()
    if a.what == "worktrees":
        return sweep_worktrees()
    if a.what == "logs":
        return remove_logs()
    if a.pid is None:
        ap.error("apply server needs a PID")
    return stop_server(a.pid)


if __name__ == "__main__":
    raise SystemExit(main())
