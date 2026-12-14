#!/usr/bin/env python3
"""run: start ranked work as a headless Claude session tracked as a job (issue #14).

  run.py --item ID                      start the action of a ranked item (priorities.json)
  run.py --cwd DIR --title T --prompt P start any brief
  run.py --fix-job JOB-ID               fix a failed job with a focused brief built from its log
  run.py --rerun-job JOB-ID             rerun only what failed (no Claude call), as a new job
  run.py ... --foreground               stay attached (default: detach and return the job id)

The session runs `claude -p` in the repo on the account from ~/.config/drift/config.json,
with the repo's own CLAUDE.md, hooks and skills. Its progress goes through `job start`,
`job step` and `job done`, so it shows in DriftBar next to every other long task.
Log: ~/.cache/drift/assistant/runs/<job-id>/events.jsonl and result.md.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import JOB_BIN, STATE_DIR, claude_env, config, expand, find_claude, now, read_json, write_json  # noqa: E402
import ledger  # noqa: E402

RUNS = STATE_DIR / "runs"
PRIORITIES = STATE_DIR / "priorities.json"

GUARDRAILS = """

Ground rules for this unattended session, started by Drift:
- Follow this repo's CLAUDE.md / AGENTS.md. Work on a branch (or a worktree under
  .worktrees/), never directly on main.
- Do not merge pull requests, do not push to main, and do not deploy to production.
- Prove the fix with the repo's own checks and report the exit codes.
- End with a short plain summary: what you changed, the checks you ran and their result,
  and anything left for Julius to decide."""


FIX_BRIEF = """Fix this failed job. Work from the evidence below; do not rerun the whole suite to rediscover it.

Job: {title}
Folder: {cwd}
Command that failed: {cmd}
Why it failed (read from the log, no model): {reason}
{tests}{errors}
Narrowed rerun that proves a fix: {rerun}

Last relevant lines of the log:
```
{excerpt}
```

How to work, to keep this fast and cheap:
1. Read only the files named in the errors and the failing tests, and what they import. Don't explore the rest of the repo.
2. Reproduce with the narrowed rerun above (through `build-slot`), not the full command.
3. Fix the cause. If the failure is in the test itself or the environment (simulator, network, a flaky timeout), say so and fix that instead.
4. Prove it with the narrowed rerun, then run the original command once at the end through `build-slot`, using `job run` so its log is kept.
Full log, if you need more: {log}"""


def history_record(job_id: str) -> dict | None:
    for r in reversed(ledger.jobs()):
        if r.get("id") == job_id:
            return r
    return None


def failure_of(rec: dict) -> dict:
    try:
        return json.loads(Path(rec["failure"]).read_text()) if rec.get("failure") else {}
    except (OSError, ValueError):
        return {}


def fix_brief(rec: dict) -> str:
    fl = failure_of(rec)
    tests = fl.get("failing_tests") or []
    errors = fl.get("errors") or []
    return FIX_BRIEF.format(
        title=rec.get("title"), cwd=rec.get("cwd") or "(not recorded)",
        cmd=rec.get("cmd") or "(not recorded)", reason=fl.get("reason") or rec.get("detail") or "unknown",
        tests=("Failing tests: " + ", ".join(tests[:20]) + "\n") if tests else "",
        errors=("Errors:\n" + "\n".join(f"- {e['file']}:{e['line']}: {e['message']}" for e in errors[:8]) + "\n") if errors else "",
        rerun=fl.get("rerun") or "(none: rerun the original command once)",
        excerpt=(fl.get("excerpt") or "(no log was kept for this job)")[-6000:],
        log=rec.get("log") or "(none)")


def job(*args: str) -> None:
    subprocess.run([str(JOB_BIN), *args], capture_output=True, timeout=10)


def describe(tool: str, inp: dict) -> str:
    if tool in ("Edit", "Write", "Read", "NotebookEdit"):
        return f"{tool} {Path(inp.get('file_path', '')).name}"
    if tool == "Bash":
        return (inp.get("description") or inp.get("command", ""))[:70]
    if tool in ("Grep", "Glob"):
        return f"{tool} {inp.get('pattern', '')[:50]}"
    if tool in ("Agent", "Task"):
        return f"agent: {inp.get('description', '')[:60]}"
    return tool


def supervise(job_id: str, title: str, cwd: Path, prompt: str) -> int:
    run_dir = RUNS / job_id
    run_dir.mkdir(parents=True, exist_ok=True)
    job("start", job_id, title, "Starting Claude", "--pid", str(os.getpid()))
    env = claude_env(cwd=cwd)  # the repo's own login, like the claude wrapper (#32)
    env["CLAUDE_CODE_ACTION"] = "drift-run"
    claude = find_claude(env)
    if not claude:
        job("done", job_id, "fail", "claude CLI not found")
        return 127
    write_json(run_dir / "meta.json", {"job": job_id, "title": title, "cwd": str(cwd), "prompt": prompt,
                                       "started": now(), "claude": claude,
                                       "account": env.get("CLAUDE_CONFIG_DIR", "~/.claude")})
    args = [claude, "-p", "--model", config()["model"], "--output-format", "stream-json", "--verbose",
            "--dangerously-skip-permissions"]
    cap = int(config().get("session_token_cap", 500_000))
    steps = 0
    result_text, is_error, capped = "", False, False
    fresh = cache_read = 0
    seen_msgs: set[str] = set()
    with (run_dir / "events.jsonl").open("w") as log:
        p = subprocess.Popen(args, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True)
        assert p.stdin and p.stdout
        p.stdin.write(prompt + GUARDRAILS)
        p.stdin.close()
        last_step = 0.0
        for line in p.stdout:
            log.write(line)
            log.flush()
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if ev.get("type") == "assistant":
                msg = ev.get("message") or {}
                # One API message can arrive as several events; count its usage once.
                if msg.get("id") not in seen_msgs:
                    seen_msgs.add(msg.get("id"))
                    u = msg.get("usage") or {}
                    fresh += sum(int(u.get(k) or 0) for k in
                                 ("input_tokens", "cache_creation_input_tokens", "output_tokens"))
                    cache_read += int(u.get("cache_read_input_tokens") or 0)
                    if fresh > cap and not capped:
                        capped = True
                        job("step", job_id, f"Stopped at the token cap ({fresh:,} tokens)")
                        p.terminate()
                for block in (ev.get("message") or {}).get("content", []):
                    if block.get("type") == "tool_use":
                        steps += 1
                        # job writes a file per call; keep it to one update every 2 s.
                        if time.time() - last_step > 2:
                            job("step", job_id, f"{steps} steps · {describe(block['name'], block.get('input') or {})}")
                            last_step = time.time()
            elif ev.get("type") == "result":
                result_text = ev.get("result") or ""
                is_error = bool(ev.get("is_error"))
                u = ev.get("usage") or {}
                if u:
                    fresh = sum(int(u.get(k) or 0) for k in
                                ("input_tokens", "cache_creation_input_tokens", "output_tokens"))
                    cache_read = int(u.get("cache_read_input_tokens") or 0)
        code = p.wait()
    (run_dir / "result.md").write_text(result_text or "(no summary)\n")
    write_json(run_dir / "meta.json", {**(read_json(run_dir / "meta.json", {}) or {}),
                                       "ended": now(), "exit": code, "steps": steps, "tokens": fresh,
                                       "cache_read": cache_read, "capped": capped})
    first = next((l.strip() for l in result_text.splitlines() if l.strip()), "")
    first = re.sub(r"[#*`]", "", first)[:120]
    if capped:
        first = (f"Stopped at the token cap of {cap:,}. " + first).strip()
    ok = code == 0 and not is_error and not capped
    meta = read_json(run_dir / "meta.json", {}) or {}
    ledger.activity("session", job=job_id, title=title, cwd=str(cwd), ok=ok, steps=steps,
                    seconds=now() - int(meta.get("started") or now()), tokens=fresh, cache_read=cache_read,
                    summary=first or f"exit {code}")
    job("done", job_id, "ok" if ok else "fail",
        f"{steps} steps · {first}" if first else f"exit {code} after {steps} steps")
    return 0 if ok else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--item")
    ap.add_argument("--cwd")
    ap.add_argument("--title")
    ap.add_argument("--prompt")
    ap.add_argument("--job-id")
    ap.add_argument("--foreground", action="store_true")
    ap.add_argument("--fix-job")
    ap.add_argument("--rerun-job")
    a = ap.parse_args()

    if a.rerun_job:
        rec = history_record(a.rerun_job)
        fl = failure_of(rec) if rec else {}
        if not rec or not fl.get("rerun") or not rec.get("cwd"):
            print(f"run: no narrowed rerun recorded for {a.rerun_job}", file=sys.stderr)
            return 2
        new_id = f"{a.rerun_job}-rerun-{now() % 100000}"
        p = subprocess.Popen([str(JOB_BIN), "run", new_id, f"{rec['title']} (failing only)", "--",
                              "/bin/zsh", "-lc", fl["rerun"]],
                             cwd=rec["cwd"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             stdin=subprocess.DEVNULL, start_new_session=True)
        ledger.activity("rerun", job=new_id, title=rec["title"], summary=f"Reran only what failed in {a.rerun_job}")
        print(json.dumps({"job": new_id, "pid": p.pid, "command": fl["rerun"]}))
        return 0

    if a.fix_job:
        rec = history_record(a.fix_job)
        if not rec:
            print(f"run: no job {a.fix_job} in the history", file=sys.stderr)
            return 2
        a.title = f"Fix: {rec['title']}"
        a.prompt = fix_brief(rec)
        a.cwd = rec.get("cwd") or a.cwd
        if not a.cwd:
            print(f"run: {a.fix_job} has no folder recorded; pass --cwd", file=sys.stderr)
            return 2

    if a.item:
        pr = read_json(PRIORITIES, {}) or {}
        item = next((i for i in pr.get("items", []) if i["id"] == a.item), None)
        if not item:
            print(f"run: no ranked item {a.item}", file=sys.stderr)
            return 2
        act = item.get("action") or {}
        if act.get("type") != "session" or not act.get("prompt"):
            print(f"run: item {a.item} is not a session action ({act.get('type')})", file=sys.stderr)
            return 2
        title, prompt, cwd = item["title"], act["prompt"], act.get("cwd") or ""
    else:
        if not (a.cwd and a.title and a.prompt):
            ap.error("give --item, or --cwd, --title and --prompt")
        title, prompt, cwd = a.title, a.prompt, a.cwd
    cwd_path = expand(cwd) if cwd else None
    if not cwd_path or not cwd_path.is_dir():
        print(f"run: folder not found: {cwd}", file=sys.stderr)
        return 2
    job_id = a.job_id or "drift-" + re.sub(r"[^a-z0-9]+", "-", (a.item or title).lower()).strip("-")[:40] + f"-{now() % 100000}"

    if a.foreground:
        return supervise(job_id, title, cwd_path, prompt)

    # Detach: a new session so closing DriftBar or the terminal does not stop the work.
    RUNS.mkdir(parents=True, exist_ok=True)
    child = subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), "--cwd", str(cwd_path), "--title", title,
         "--prompt", prompt, "--job-id", job_id, "--foreground"],
        stdout=open(RUNS / f"{job_id}.supervisor.log", "w"), stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL, start_new_session=True)
    if a.item:
        pr = read_json(PRIORITIES, {}) or {}
        pr.setdefault("started", {})[a.item] = {"job": job_id, "at": now(), "pid": child.pid}
        write_json(PRIORITIES, pr)
    print(json.dumps({"job": job_id, "pid": child.pid, "log": str(RUNS / job_id)}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
