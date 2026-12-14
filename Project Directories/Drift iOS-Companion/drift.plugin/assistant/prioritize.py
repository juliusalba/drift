#!/usr/bin/env python3
"""prioritize: rank what to work on next from the snapshot, with Claude (issue #12).

  prioritize.py [--snapshot FILE] [--force] [--auto] [--print]

Runs one structured `claude -p` call (no tools, no MCP servers) on the account set in
~/.config/drift/config.json (`claude_config_dir`, default ~/.claude-work). The result is
cached by the snapshot fingerprint, so the same state is never ranked twice.
--auto only ranks when the last ranking is older than `auto_rank_minutes` AND the
snapshot changed; use it from timers.
Output: ~/.cache/drift/assistant/priorities.json, and one line per run appended to
~/.cache/drift/assistant/usage.jsonl (tokens and duration; calls use the subscription).
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import STATE_DIR, claude_env, config, find_claude, now, read_json, write_json  # noqa: E402
import ledger  # noqa: E402

OUT = STATE_DIR / "priorities.json"
USAGE = STATE_DIR / "usage.jsonl"

SCHEMA = {
    "type": "object",
    "required": ["summary", "items"],
    "properties": {
        "summary": {"type": "string"},
        "items": {
            "type": "array", "maxItems": 8,
            "items": {
                "type": "object",
                "required": ["id", "title", "why", "kind", "urgency", "effort_min", "action"],
                "properties": {
                    "id": {"type": "string"},
                    "title": {"type": "string"},
                    "repo": {"type": ["string", "null"]},
                    "why": {"type": "string"},
                    "rule": {"type": "integer", "minimum": 1, "maximum": 6},
                    "kind": {"enum": ["fix", "ship", "review", "unblock", "cleanup", "decide"]},
                    "urgency": {"enum": ["now", "today", "this_week"]},
                    "effort_min": {"type": "integer"},
                    "action": {
                        "type": "object", "required": ["type"],
                        "properties": {
                            "type": {"enum": ["session", "command", "open", "none"]},
                            "label": {"type": "string"},
                            "prompt": {"type": "string"},
                            "command": {"type": "string"},
                            "url": {"type": "string"},
                            "cwd": {"type": "string"},
                        },
                    },
                    "sources": {"type": "array", "items": {"type": "string"}},
                },
            },
        },
    },
}

SYSTEM = """You are Drift, the development assistant on Julius's Mac. You read a snapshot of
everything happening across his projects and decide what he (or an agent working for him)
should do next. Julius runs many Claude Code agents in parallel; his time and attention are
the scarce thing.

Rank by this order, and put the number of the rule that placed each item in `rule`:
1. Broken things blocking shipped or about-to-ship work: failing checks on his open pull
   requests, failed release gates or builds in the last day.
2. Work that is one step from done: pull requests with passing checks waiting to be merged
   or reviewed, branches with commits not pushed.
3. Review requests from teammates (they are blocked on him).
4. Things the nightly doctor says need him, when they carry real risk (security findings,
   a stale tool shadowing a newer one).
5. Uncommitted work sitting for days in active repos (risk of loss or conflicts).
6. Cleanup that frees attention: stale jobs, merged worktrees, idle dev servers.

Rules:
- At most 8 items. Merge duplicates (one item for "fix CI on 3 LAYA PRs", not three).
- Every item names a concrete thing from the snapshot: repo, PR number, job id, path.
  Put those ids in `sources`. Never invent facts that are not in the snapshot.
- `why` is one plain sentence a busy person understands: what is wrong or waiting, and
  what it costs to leave it. Do not mention the rule in it.
- `effort_min` is agent time, not human time: a CI fix by an agent is often 15-40 minutes.
- action.type "session": a Claude Code session should do it. Write `prompt` as a complete
  brief for that session (what, where, how to verify, and: work on a branch, do not merge,
  do not push to main, commit only if the repo's rules allow it). Set `cwd` to the repo path.
- action.type "command": a shell command Julius can run as is (e.g. `wt-sweep --apply`).
- action.type "open": a URL to look at (a PR that needs his decision).
- "decide" items are choices only Julius can make (money, legal, a team repo's OK).
- `dismissed_by_julius` lists titles he dismissed. Leave those out unless the snapshot
  shows they got worse (a new failure, a new deadline).
- `summary`: one sentence on the state of things today.
- Write plainly. No hype, no "X, not Y" contrasts, no labels with colons."""


def slim(snap: dict) -> dict:
    s = json.loads(json.dumps(snap))
    # Items Julius dismissed in DriftBar: leave them out unless their state clearly changed.
    s["dismissed_by_julius"] = (read_json(STATE_DIR / "dismissed.json", []) or [])[-40:]
    for r in s.get("repos", {}).get("active", []) + s.get("repos", {}).get("dirty_stale", []):
        r["dirty_sample"] = r.get("dirty_sample", [])[:5]
    s["repos"]["dirty_stale"] = [{k: r.get(k) for k in ("folder", "branch", "dirty", "dirty_idle_days")}
                                 for r in sorted(s["repos"]["dirty_stale"], key=lambda r: -(r.get("dirty") or 0))[:8]]
    for i in s.get("issues", []):
        i["open"] = [{"number": x["number"], "title": x["title"]} for x in i.get("open", [])[:6]]
    s["jobs"]["stale"] = [{k: j[k] for k in ("id", "title", "age_hours")} for j in s["jobs"].get("stale", [])][:30]
    return s


def rank(snap: dict) -> tuple[dict, dict]:
    env = claude_env()
    claude = find_claude(env)
    if not claude:
        raise RuntimeError("claude CLI not found")
    cfg = config()
    prompt = ("Here is the snapshot as JSON. Rank what to do next.\n\n"
              + json.dumps(slim(snap), separators=(",", ":"), default=str))
    args = [claude, "-p", "--model", cfg["model"], "--effort", "medium",
            "--output-format", "json", "--json-schema", json.dumps(SCHEMA),
            "--tools", "", "--strict-mcp-config", "--no-session-persistence",
            # No user settings (so no hooks: a Stop hook once took over the reply) and no
            # skills list: 37k -> 10.7k fixed tokens per call, measured 13 Dec 2026 (#21).
            "--setting-sources", "", "--disable-slash-commands",
            "--system-prompt", SYSTEM]
    t0 = time.time()
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    p = subprocess.run(args, input=prompt, capture_output=True, text=True, timeout=600,
                       env=env, cwd=STATE_DIR)
    secs = round(time.time() - t0, 1)
    try:
        res = json.loads(p.stdout)
    except ValueError:
        raise RuntimeError(f"claude exit {p.returncode}: {(p.stderr or p.stdout)[-400:]}")
    if res.get("is_error") or p.returncode != 0:
        raise RuntimeError(f"claude error: {str(res.get('result') or p.stderr)[-400:]}")
    out = res.get("structured_output")
    if out is None:
        out = json.loads(res.get("result") or "{}")
    usage = {
        "at": now(), "seconds": secs, "model": cfg["model"],
        "account": env.get("CLAUDE_CONFIG_DIR", "~/.claude"),
        "input_tokens": (res.get("usage") or {}).get("input_tokens"),
        "cache_read": (res.get("usage") or {}).get("cache_read_input_tokens"),
        "cache_write": (res.get("usage") or {}).get("cache_creation_input_tokens"),
        "output_tokens": (res.get("usage") or {}).get("output_tokens"),
    }
    usage["tokens"] = sum(int(usage[k] or 0) for k in ("input_tokens", "cache_write", "output_tokens"))
    return out, usage


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--snapshot", type=Path, default=STATE_DIR / "snapshot.json")
    ap.add_argument("--force", action="store_true", help="rank even if the snapshot did not change")
    ap.add_argument("--auto", action="store_true", help="timer mode: respect auto_rank_minutes")
    ap.add_argument("--print", action="store_true")
    a = ap.parse_args()

    snap = read_json(a.snapshot)
    if not snap:
        print("prioritize: no snapshot; run snapshot.py first", file=sys.stderr)
        return 2
    prev = read_json(OUT, {}) or {}
    same = prev.get("fingerprint") == snap.get("fingerprint")
    if not a.force and same:
        print(f"prioritize: snapshot unchanged ({snap['fingerprint']}); keeping the last ranking")
        return 0
    if a.auto and prev.get("ranked_at") and now() - prev["ranked_at"] < config()["auto_rank_minutes"] * 60:
        print("prioritize: ranked recently; skipping (auto)")
        return 0

    try:
        ranked, usage = rank(snap)
    except (RuntimeError, subprocess.TimeoutExpired, ValueError) as e:
        write_json(OUT, {**prev, "error": str(e), "error_at": now()})
        ledger.activity("rank", ok=False, summary=f"Ranking failed: {str(e)[:160]}")
        print(f"prioritize: {e}", file=sys.stderr)
        return 1
    data = {"ranked_at": now(), "fingerprint": snap.get("fingerprint"),
            "snapshot_taken_at": snap.get("taken_at"), "usage": usage,
            "dismissed": prev.get("dismissed", []), **ranked}
    write_json(OUT, data)
    with USAGE.open("a") as f:
        f.write(json.dumps(usage) + "\n")
    ledger.activity("rank", items=len(ranked.get("items", [])), summary=ranked.get("summary", ""),
                    seconds=usage["seconds"], tokens=usage["tokens"], cache_read=usage["cache_read"],
                    output_tokens=usage["output_tokens"], top=[i["title"] for i in ranked.get("items", [])[:3]])
    if a.print:
        print(json.dumps(data, indent=2))
    else:
        print(f"prioritize: {len(ranked.get('items', []))} items in {usage['seconds']}s, "
              f"{usage['input_tokens']}+{usage['cache_read']} in / {usage['output_tokens']} out -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
