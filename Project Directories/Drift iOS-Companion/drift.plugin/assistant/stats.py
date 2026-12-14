#!/usr/bin/env python3
"""stats: numbers for DriftBar's activity dashboard (issue #19).

  stats.py [--days 7] [--out FILE] [--print]

Reads the job history and Drift's activity log (ledger.py) and writes
~/.cache/drift/assistant/stats-<days>d.json: totals, a per-day series, per-project rows,
the slowest jobs, the latest failures and Drift's own actions. No model is called.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import STATE_DIR, config, expand, now, write_json  # noqa: E402
import ledger  # noqa: E402

PASS, FAIL = "ok", "fail"
NOT_PASSED = ("fail", "stopped", "stale")


def projects_index() -> list[str]:
    root = expand(config()["projects_root"])
    try:
        return sorted((p.name for p in root.iterdir() if p.is_dir() and not p.name.startswith(".")),
                      key=len, reverse=True)
    except OSError:
        return []


def project_of(job: dict, names: list[str]) -> str:
    """The project a job belongs to: from the folder it ran in, else from its title."""
    root = str(expand(config()["projects_root"]))
    cwd = job.get("cwd") or ""
    if cwd.startswith(root + "/"):
        rel = cwd[len(root) + 1:].split("/")
        if rel[0] == ".worktrees" and len(rel) > 1:
            return rel[1]
        return rel[0]
    title = (job.get("title") or "").lower()
    jid = (job.get("id") or "").lower()
    for prefix, proj in config().get("project_aliases", {}).items():
        if jid.startswith(prefix) or title.startswith(prefix):
            return proj
    words = re.findall(r"[a-z0-9][a-z0-9.-]*", title)
    # Shortest folder first, so "laya" picks laya-finance over laya-finance-ph-biller-catalog.
    for n in sorted(names, key=len):
        nl = n.lower()
        head = re.split(r"[-_ ]", nl)[0]
        if nl in title or (words and len(head) >= 4 and words[0].startswith(head)):
            return n
    if title.startswith("drift"):
        return "Drift iOS-Companion"
    return "Other"  # no folder and no known name: never invent a project from a title word


def median(xs: list[float]) -> float | None:
    return round(statistics.median(xs), 1) if xs else None


def build(days: int) -> dict:
    t = now()
    since = t - days * 86400
    names = projects_index()
    all_jobs = ledger.jobs()
    jobs = [j for j in all_jobs if (j.get("ended") or 0) >= since]
    prev = [j for j in all_jobs if since - days * 86400 <= (j.get("ended") or 0) < since]
    for j in jobs:
        j["project"] = project_of(j, names)

    def totals(js: list[dict]) -> dict:
        done = [j for j in js if j["status"] in (PASS, FAIL)]
        # Time counts only for jobs that ended with a result; a stale or stopped job's
        # start-to-last-update span is not how long the work took.
        secs = [j["seconds"] for j in done if j.get("seconds") and j["seconds"] > 0]
        passed = sum(1 for j in js if j["status"] == PASS)
        return {
            "finished": len(js), "passed": passed,
            "failed": sum(1 for j in js if j["status"] == FAIL),
            "stopped": sum(1 for j in js if j["status"] in ("stopped", "stale")),
            "pass_rate": round(passed / len(done), 3) if done else None,
            "median_minutes": median([s / 60 for s in secs]),
            "agent_hours": round(sum(secs) / 3600, 1),
        }

    # Per day, in local time, oldest first, every day present even when empty.
    today = dt.date.today()
    series = []
    for i in range(days - 1, -1, -1):
        d = today - dt.timedelta(days=i)
        day_jobs = [j for j in jobs if dt.date.fromtimestamp(j["ended"]) == d]
        secs = [j["seconds"] for j in day_jobs if j["status"] in (PASS, FAIL) and j.get("seconds") and j["seconds"] > 0]
        series.append({
            "date": d.isoformat(),
            "passed": sum(1 for j in day_jobs if j["status"] == PASS),
            "failed": sum(1 for j in day_jobs if j["status"] == FAIL),
            "stopped": sum(1 for j in day_jobs if j["status"] in ("stopped", "stale")),
            "agent_hours": round(sum(secs) / 3600, 2),
        })

    by_project = defaultdict(list)
    for j in jobs:
        by_project[j["project"]].append(j)
    projects = []
    for name, js in by_project.items():
        tot = totals(js)
        projects.append({"project": name, **tot})
    projects.sort(key=lambda p: (-p["finished"], p["project"]))

    # Why things failed: the summary `job run` / `job done --log` wrote beside each log (#20).
    def failure_of(j: dict) -> dict:
        f = j.get("failure")
        if f:
            try:
                return json.loads(Path(f).read_text())
            except (OSError, ValueError):
                pass
        return {}
    kinds: dict[str, int] = defaultdict(int)
    test_counts: dict[str, int] = defaultdict(int)
    with_logs = 0
    for j in jobs:
        if j["status"] not in NOT_PASSED:
            continue
        fl = failure_of(j)
        kinds[fl.get("kind") or ("stopped" if j["status"] != FAIL else "no log")] += 1
        for t in fl.get("failing_tests", []):
            test_counts[t] += 1
        with_logs += 1 if j.get("log") else 0

    slowest = sorted((j for j in jobs if j.get("seconds") and j["status"] in (PASS, FAIL)),
                     key=lambda j: -j["seconds"])[:6]
    failures = [j for j in reversed(jobs) if j["status"] in NOT_PASSED][:10]

    acts = [a for a in ledger.activities() if (a.get("at") or 0) >= since]
    ranks = [a for a in acts if a["kind"] == "rank" and a.get("ok", True)]
    sessions = [a for a in acts if a["kind"] == "session"]
    cleanups = [a for a in acts if a["kind"] == "cleanup"]
    drift = {
        "rankings": len(ranks),
        "ranking_tokens": sum(int(a.get("tokens") or 0) for a in ranks),
        "sessions": len(sessions),
        "sessions_ok": sum(1 for a in sessions if a.get("ok")),
        "session_tokens": sum(int(a.get("tokens") or 0) for a in sessions),
        "session_hours": round(sum(a.get("seconds") or 0 for a in sessions) / 3600, 1),
        "cleaned_jobs": sum(a.get("count") or 0 for a in cleanups if a.get("what") == "jobs"),
        "cleaned_worktrees": sum(a.get("count") or 0 for a in cleanups if a.get("what") == "worktrees"),
        "stopped_servers": sum(a.get("count") or 0 for a in cleanups if a.get("what") == "server"),
    }

    def slim(j: dict) -> dict:
        return {k: j.get(k) for k in ("id", "title", "status", "detail", "ended", "seconds", "project")}

    def failure_row(j: dict) -> dict:
        fl = failure_of(j)
        return {**slim(j), "cwd": j.get("cwd") or "", "log": j.get("log") or None,
                "failure": j.get("failure") or None, "cmd": j.get("cmd") or None,
                "reason": fl.get("reason") or j.get("detail") or "", "kind": fl.get("kind"),
                "failing_tests": fl.get("failing_tests", [])[:12], "errors": fl.get("errors", [])[:5],
                "rerun": fl.get("rerun"), "artifacts": fl.get("artifacts", [])}

    return {
        "generated_at": t, "days": days,
        "totals": totals(jobs), "previous": totals(prev),
        "series": series, "projects": projects[:12],
        "slowest": [slim(j) for j in slowest], "failures": [failure_row(j) for j in failures],
        "why": {
            "kinds": sorted(({"kind": k, "count": v} for k, v in kinds.items()), key=lambda r: -r["count"]),
            "repeat_failing_tests": sorted(({"test": k, "count": v} for k, v in test_counts.items() if v > 1),
                                           key=lambda r: -r["count"])[:8],
            "failures_with_logs": with_logs,
        },
        "drift": drift, "activity": list(reversed(acts))[:40],
        "history_since": min((j.get("ended") or t for j in all_jobs), default=t),
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--days", type=int, default=7)
    ap.add_argument("--out", type=Path)
    ap.add_argument("--print", action="store_true")
    a = ap.parse_args()
    ledger.backfill()
    data = build(max(1, a.days))
    out = a.out or STATE_DIR / f"stats-{a.days}d.json"
    write_json(out, data)
    if a.print:
        print(json.dumps(data, indent=2, default=str))
    else:
        tt = data["totals"]
        rate = f"{round(tt['pass_rate'] * 100)}%" if tt["pass_rate"] is not None else "n/a"
        print(f"stats {a.days}d: {tt['finished']} jobs, {rate} passed, median {tt['median_minutes']} min, "
              f"{tt['agent_hours']} agent hours -> {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
