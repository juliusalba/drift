"""ledger: the job history and Drift's own activity log (issues #18, #19).

- ~/.local/state/agent-jobs-history.jsonl: one line per finished job. `job done` writes
  it; DriftBar adds jobs whose process died; cleanup adds jobs it forgets; `backfill()`
  imports status files that predate the ledger. Lines can repeat; readers keep the last
  line per (id, started).
- ~/.cache/drift/assistant/activity.jsonl: what Drift itself did (rankings, sessions it
  started, cleanups), one JSON object per line with `at` and `kind`.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any, Iterable

from common import HOME, JOBS_DIR, STATE_DIR, now

HISTORY = HOME / ".local" / "state" / "agent-jobs-history.jsonl"
ACTIVITY = STATE_DIR / "activity.jsonl"
BACKFILL_MARK = STATE_DIR / ".history-backfilled"


def _append(path: Path, obj: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as f:
        f.write(json.dumps(obj, default=str) + "\n")


def record_job(job: dict, source: str) -> None:
    """job: a dict from snapshot.jobs() (id, status, title, detail, started, updated)."""
    started = int(job.get("started") or 0)
    ended = int(job.get("updated") or 0) or now()
    _append(HISTORY, {
        "id": job["id"], "status": job["status"], "title": job.get("title", job["id"]),
        "detail": job.get("detail", ""), "started": started, "ended": ended,
        "seconds": ended - started if started else None, "cwd": job.get("cwd", ""),
        "host": os.uname().nodename, "source": source,
    })


def activity(kind: str, **fields: Any) -> None:
    _append(ACTIVITY, {"at": now(), "kind": kind, **fields})


def _read(path: Path) -> Iterable[dict]:
    try:
        with path.open() as f:
            for line in f:
                line = line.strip()
                if line:
                    try:
                        yield json.loads(line)
                    except ValueError:
                        continue
    except OSError:
        return


def jobs() -> list[dict]:
    """Finished jobs, one per (id, started), the last line winning."""
    by_key: dict[tuple, dict] = {}
    for r in _read(HISTORY):
        by_key[(r.get("id"), r.get("started"))] = r
    return sorted(by_key.values(), key=lambda r: r.get("ended") or 0)


def activities() -> list[dict]:
    return sorted(_read(ACTIVITY), key=lambda r: r.get("at") or 0)


def backfill() -> int:
    """Import every finished job status file once, so history starts with what exists."""
    if BACKFILL_MARK.exists():
        return 0
    import snapshot
    n = 0
    have = {(r.get("id"), r.get("started")) for r in _read(HISTORY)}
    for j in snapshot.jobs():
        if j["status"] == "running" or (j["id"], j["started"]) in have:
            continue
        cwd = ""
        try:
            for line in (JOBS_DIR / j["id"]).read_text().splitlines():
                if line.startswith("cwd="):
                    cwd = line[4:]
        except OSError:
            pass
        record_job({**j, "cwd": cwd}, "backfill")
        n += 1
    BACKFILL_MARK.parent.mkdir(parents=True, exist_ok=True)
    BACKFILL_MARK.write_text(str(now()))
    return n
