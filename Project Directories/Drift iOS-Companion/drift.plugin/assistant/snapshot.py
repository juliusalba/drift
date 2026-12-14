#!/usr/bin/env python3
"""snapshot: collect everything that is happening on this Mac into one JSON file (issue #11).

No model is called. Output: ~/.cache/drift/assistant/snapshot.json (or --out).

  snapshot.py [--out FILE] [--no-gh] [--print]

Sources: agent jobs, running Claude Code sessions, listening dev servers, git repos under
the projects root, open pull requests (every gh account), the agent-doctor "needs you"
list, and the newest Drift check per repo.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import (HOME, JOBS_DIR, STATE_DIR, config, expand, now, read_json,  # noqa: E402
                    run, write_json)

DEV_COMMANDS = re.compile(r"^(node|bun|deno|python[\d.]*|ruby|php|java|next-serv|vite|uvicorn|gunicorn|rails|puma|hugo|go|air)", re.I)


# ---------------------------------------------------------------- jobs
def jobs() -> list[dict]:
    out = []
    t = now()
    for f in sorted(JOBS_DIR.glob("*")) if JOBS_DIR.is_dir() else []:
        if f.name.startswith("."):
            continue
        fields = {}
        try:
            for line in f.read_text().splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    fields[k] = v
        except OSError:
            continue
        status = fields.get("status", "running")
        pid = fields.get("pid", "")
        if status == "running" and pid.isdigit():
            try:
                os.kill(int(pid), 0)
            except ProcessLookupError:
                status = "stopped"
            except PermissionError:
                pass
        updated = int(fields.get("updated") or 0)
        started = int(fields.get("started") or 0)
        # A running job with no process id that has said nothing for six hours was
        # abandoned without `job done`; it is not really running.
        if status == "running" and not pid.isdigit() and updated and t - updated > 6 * 3600:
            status = "stale"
        out.append({
            "id": f.name, "status": status, "title": fields.get("title", f.name),
            "detail": fields.get("detail", ""), "started": started, "updated": updated,
            "age_hours": round((t - updated) / 3600, 1) if updated else None,
            "runtime_min": round(((updated if status != "running" else t) - started) / 60, 1) if started else None,
        })
    out.sort(key=lambda j: (j["status"] != "running", -(j["updated"] or 0)))
    return out


# ---------------------------------------------------------------- processes
def _etime_seconds(s: str) -> int:
    # [[dd-]hh:]mm:ss
    days = 0
    if "-" in s:
        d, s = s.split("-", 1)
        days = int(d)
    parts = [int(x) for x in s.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    h, m, sec = parts
    return days * 86400 + h * 3600 + m * 60 + sec


def _cwds(pids: list[int]) -> dict[int, str]:
    if not pids:
        return {}
    code, out = run(["lsof", "-a", "-d", "cwd", "-p", ",".join(map(str, pids)), "-Fpn"], timeout=15)
    res, cur = {}, None
    for line in out.splitlines():
        if line.startswith("p"):
            cur = int(line[1:])
        elif line.startswith("n") and cur is not None:
            res[cur] = line[1:]
    return res


def processes() -> dict[str, list[dict]]:
    code, out = run(["ps", "-axo", "pid=,ppid=,etime=,command="], timeout=10)
    procs = {}
    for line in out.splitlines():
        m = re.match(r"\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)", line)
        if m:
            procs[int(m.group(1))] = {"ppid": int(m.group(2)), "etime": m.group(3), "cmd": m.group(4)}

    # Claude Code sessions: the CLI binary itself, not helpers or the desktop app.
    claude_pids = []
    for pid, p in procs.items():
        exe = p["cmd"].split(" ")[0]
        base = os.path.basename(exe)
        if base == "claude" and "claude.app/Contents/MacOS" not in exe or re.search(r"node .*/claude(\s|$)", p["cmd"]):
            claude_pids.append(pid)

    # Listening TCP sockets.
    code, out = run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"], timeout=15)
    listen: dict[int, dict] = {}
    cur = None
    for line in out.splitlines():
        if line.startswith("p"):
            cur = int(line[1:])
            listen.setdefault(cur, {"command": "", "ports": set()})
        elif line.startswith("c") and cur is not None:
            listen[cur]["command"] = line[1:]
        elif line.startswith("n") and cur is not None:
            port = line.rsplit(":", 1)[-1]
            if port.isdigit():
                listen[cur]["ports"].add(int(port))

    dev_pids = [pid for pid, v in listen.items() if DEV_COMMANDS.match(v["command"])]
    cwds = _cwds(claude_pids + dev_pids)
    claude_pid_set = set(claude_pids)

    def parent_claude(pid: int) -> int | None:
        seen = 0
        while pid in procs and seen < 30:
            pid = procs[pid]["ppid"]
            if pid in claude_pid_set:
                return pid
            seen += 1
        return None

    sessions = []
    for pid in claude_pids:
        cwd = cwds.get(pid, "")
        cmd = procs[pid]["cmd"]
        sessions.append({
            "pid": pid, "cwd": cwd, "folder": _short(cwd),
            "running_min": round(_etime_seconds(procs[pid]["etime"]) / 60),
            "headless": " -p " in f" {cmd} " or "--print" in cmd,
            "drift_started": "CLAUDE_CODE_ACTION" in cmd,
        })

    servers = []
    for pid in dev_pids:
        cwd = cwds.get(pid, "")
        if not cwd.startswith(str(HOME)) or cwd == str(HOME):
            continue  # system services and things not tied to a project
        root = str(expand(config()["projects_root"]))
        servers.append({
            # project: a dev server for code under the projects root; service: a long-lived
            # tool in a hidden home folder (local LLM stack, gradle daemon), never cleanup.
            "kind": "project" if cwd.startswith(root + "/") or "/worktrees/" in cwd else "service",
            "pid": pid, "command": listen[pid]["command"], "ports": sorted(listen[pid]["ports"]),
            "cwd": cwd, "folder": _short(cwd),
            "running_hours": round(_etime_seconds(procs.get(pid, {}).get("etime", "0:0")) / 3600, 1),
            "started_by_claude": parent_claude(pid) is not None,
        })
    return {"sessions": sessions, "dev_servers": servers}


def _short(path: str) -> str:
    root = str(expand(config()["projects_root"]))
    if path.startswith(root + "/"):
        return path[len(root) + 1:]
    if path.startswith(str(HOME)):
        return "~" + path[len(str(HOME)):]
    return path


# ---------------------------------------------------------------- repos
def find_repos(root: Path) -> list[Path]:
    repos = []
    if not root.is_dir():
        return repos
    for d in sorted(root.iterdir()):
        if not d.is_dir() or d.name.startswith("."):
            continue
        if (d / ".git").exists():
            repos.append(d)
            continue
        for sub in sorted(d.iterdir()) if os.access(d, os.R_OK) else []:
            if sub.is_dir() and not sub.name.startswith(".") and (sub / ".git").exists():
                repos.append(sub)
    return repos


def repo_state(path: Path) -> dict | None:
    code, out = run(["git", "status", "--porcelain=v1", "-b"], cwd=path, timeout=20)
    if code != 0:
        return None
    lines = out.splitlines()
    head = lines[0] if lines else ""
    branch = re.sub(r"^## ", "", head).split("...")[0]
    ahead = int(m.group(1)) if (m := re.search(r"ahead (\d+)", head)) else 0
    behind = int(m.group(1)) if (m := re.search(r"behind (\d+)", head)) else 0
    dirty_files = [l[3:].strip('"') for l in lines[1:] if l.strip()]
    newest_change = 0
    for rel in dirty_files[:200]:
        try:
            newest_change = max(newest_change, int((path / rel.split(" -> ")[-1]).stat().st_mtime))
        except OSError:
            pass
    code, last = run(["git", "log", "-1", "--format=%ct"], cwd=path, timeout=10)
    last_commit = int(last.strip()) if last.strip().isdigit() else 0
    code, remote = run(["git", "remote", "get-url", "origin"], cwd=path, timeout=5)
    slug = None
    if m := re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", remote.strip()):
        slug = m.group(1)
    code, wt = run(["git", "worktree", "list", "--porcelain"], cwd=path, timeout=10)
    worktrees = [l[9:] for l in wt.splitlines() if l.startswith("worktree ")][1:]
    t = now()
    last_activity = max(last_commit, newest_change)
    return {
        "path": str(path), "folder": _short(str(path)), "github": slug, "branch": branch,
        "ahead": ahead, "behind": behind, "dirty": len(dirty_files),
        "dirty_sample": dirty_files[:8],
        "dirty_idle_days": round((t - newest_change) / 86400, 1) if newest_change else None,
        "last_commit_days": round((t - last_commit) / 86400, 1) if last_commit else None,
        "idle_days": round((t - last_activity) / 86400, 1) if last_activity else None,
        "worktrees": [_short(w) for w in worktrees],
        "has_tracker": None,
    }


def latest_drift_run(path: Path) -> dict | None:
    idx = read_json(path / "drift-reports" / "index.json")
    if not isinstance(idx, list) or not idx:
        return None
    r = max(idx, key=lambda x: str(x.get("timestamp", "")))
    return {k: r.get(k) for k in ("id", "timestamp", "status", "score", "problems",
                                  "console_errors", "network_errors", "platform")}


# ---------------------------------------------------------------- github
def gh_accounts() -> list[str]:
    code, out = run(["gh", "auth", "status"], timeout=15)
    return re.findall(r"Logged in to github\.com account (\S+)", out)


def gh_for(account: str) -> dict:
    code, token = run(["gh", "auth", "token", "--user", account], timeout=10)
    token = token.strip()
    if code != 0 or not token:
        return {"account": account, "error": "no token"}
    env = dict(os.environ, GH_TOKEN=token)
    fields = "repository,number,title,url,updatedAt,isDraft"

    def search(*q: str) -> list[dict]:
        c, o = run(["gh", "search", "prs", *q, "--state", "open", "--json", fields, "--limit", "30"],
                   timeout=30, env=env)
        try:
            return json.loads(o) if c == 0 else []
        except ValueError:
            return []

    mine = search("--author", "@me")
    review = search("--review-requested", "@me")

    def detail(pr: dict) -> dict:
        repo = pr["repository"]["nameWithOwner"]
        c, o = run(["gh", "pr", "view", str(pr["number"]), "-R", repo, "--json",
                    "statusCheckRollup,reviewDecision,mergeable,headRefName"], timeout=30, env=env)
        d = {}
        try:
            d = json.loads(o) if c == 0 else {}
        except ValueError:
            pass
        checks = d.get("statusCheckRollup") or []
        states = [(x.get("conclusion") or x.get("state") or x.get("status") or "").upper() for x in checks]
        failing = [x.get("name") or x.get("context") for x, s in zip(checks, states)
                   if s in ("FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED")]
        pending = sum(1 for s in states if s in ("PENDING", "IN_PROGRESS", "QUEUED", "EXPECTED"))
        return {
            "repo": repo, "number": pr["number"], "title": pr["title"], "url": pr["url"],
            "draft": pr.get("isDraft", False), "updated": pr.get("updatedAt"),
            "branch": d.get("headRefName"), "review": d.get("reviewDecision"),
            "mergeable": d.get("mergeable"), "checks_failing": failing,
            "checks_pending": pending, "checks_total": len(checks),
        }

    with ThreadPoolExecutor(8) as ex:
        mine_d = list(ex.map(detail, mine[:20]))
    return {
        "account": account, "my_prs": mine_d,
        "review_requested": [{"repo": p["repository"]["nameWithOwner"], "number": p["number"],
                              "title": p["title"], "url": p["url"], "updated": p.get("updatedAt")}
                             for p in review],
    }


def issues_for(slug: str, account_env: dict | None = None) -> dict:
    c, o = run(["gh", "issue", "list", "-R", slug, "--state", "open", "--limit", "15",
                "--json", "number,title,labels,updatedAt"], timeout=30, env=account_env)
    try:
        items = json.loads(o) if c == 0 else []
    except ValueError:
        items = []
    return {"repo": slug, "open": [{"number": i["number"], "title": i["title"],
                                    "labels": [l["name"] for l in i.get("labels", [])],
                                    "updated": i.get("updatedAt")} for i in items]}


def tracked_repos() -> set[str]:
    code, out = run([str(HOME / ".agents/bin/tracker"), "list"], timeout=10)
    return set(re.findall(r"\b([\w.-]+/[\w.-]+)\b", out)) if code == 0 else set()


# ---------------------------------------------------------------- main
def collect(use_gh: bool = True) -> dict:
    cfg = config()
    root = expand(cfg["projects_root"])
    with ThreadPoolExecutor(6) as ex:
        f_proc = ex.submit(processes)
        f_jobs = ex.submit(jobs)
        repo_paths = find_repos(root)
        drift_home = HOME / "Project Directories" / "Drift iOS-Companion"
        if drift_home.is_dir() and drift_home not in repo_paths:
            repo_paths.append(drift_home)
        f_gh = ex.submit(lambda: [gh_for(a) for a in gh_accounts()] if use_gh else [])
        f_tracked = ex.submit(tracked_repos)
        with ThreadPoolExecutor(8) as ex2:
            repos = [r for r in ex2.map(repo_state, repo_paths) if r]
        for r in repos:
            r["drift"] = latest_drift_run(Path(r["path"]))
        doctor = read_json(HOME / ".claude/state/doctor/latest.json", {}) or {}
        proc = f_proc.result()
        gh = f_gh.result()
        tracked = f_tracked.result()
    for r in repos:
        if r["github"]:
            r["has_tracker"] = r["github"] in tracked

    # Active repos: touched in the last 14 days, or with a running session/server.
    busy = {s["cwd"] for s in proc["sessions"]} | {s["cwd"] for s in proc["dev_servers"]}
    active = [r for r in repos if (r["idle_days"] is not None and r["idle_days"] <= 14)
              or any(b.startswith(r["path"]) for b in busy)]
    issues = []
    if use_gh:
        with ThreadPoolExecutor(6) as ex:
            issues = list(ex.map(issues_for, [r["github"] for r in active if r["github"]][:12]))

    # Sessions and servers know which repo they belong to.
    for item in proc["sessions"] + proc["dev_servers"]:
        owner = max((r for r in repos if item["cwd"].startswith(r["path"])),
                    key=lambda r: len(r["path"]), default=None)
        item["repo"] = owner["folder"] if owner else None

    jl = f_jobs.result()
    snap = {
        "taken_at": now(),
        "host": os.uname().nodename,
        "jobs": {
            "running": [j for j in jl if j["status"] == "running"],
            "stale": [j for j in jl if j["status"] == "stale"],
            "failed": [j for j in jl if j["status"] in ("fail", "stopped") and (j["age_hours"] or 0) <= 72],
            "finished_count": sum(1 for j in jl if j["status"] != "running"),
            "finished_older_than_day": sum(1 for j in jl if j["status"] != "running" and (j["age_hours"] or 0) > 24),
        },
        "sessions": proc["sessions"],
        "dev_servers": proc["dev_servers"],
        "repos": {
            "active": active,
            "dirty_stale": [r for r in repos if r["dirty"] and (r["dirty_idle_days"] or 0) > 7
                            and r not in active],
            "count": len(repos),
        },
        "github": gh,
        "issues": issues,
        "doctor": {"ran": doctor.get("ran"), "needs": doctor.get("needs", []),
                   "notes": doctor.get("notes", [])},
    }
    snap["fingerprint"] = fingerprint(snap)
    return snap


def fingerprint(snap: dict) -> str:
    """Hash of the parts that matter for ranking, ignoring clocks that always move."""
    def strip(o):
        if isinstance(o, dict):
            return {k: strip(v) for k, v in o.items()
                    if k not in ("taken_at", "age_hours", "running_min", "running_hours", "runtime_min",
                                 "idle_days", "dirty_idle_days", "last_commit_days", "updated",
                                 "fingerprint", "pid")}
        if isinstance(o, list):
            return [strip(v) for v in o]
        return o
    return hashlib.sha256(json.dumps(strip(snap), sort_keys=True, default=str).encode()).hexdigest()[:16]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=STATE_DIR / "snapshot.json")
    ap.add_argument("--no-gh", action="store_true", help="skip GitHub (offline or fast)")
    ap.add_argument("--print", action="store_true", help="print the JSON too")
    a = ap.parse_args()
    snap = collect(use_gh=not a.no_gh)
    write_json(a.out, snap)
    if a.print:
        print(json.dumps(snap, indent=2, default=str))
    else:
        j = snap["jobs"]
        print(f"snapshot {snap['fingerprint']}: {len(j['running'])} jobs running, {len(j['failed'])} failed, "
              f"{len(j['stale'])} stale, {len(snap['sessions'])} Claude sessions, "
              f"{sum(1 for d in snap['dev_servers'] if d['kind'] == 'project')} dev servers, "
              f"{len(snap['repos']['active'])} active repos, "
              f"{sum(len(g.get('my_prs', [])) for g in snap['github'])} open PRs -> {a.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
