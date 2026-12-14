#!/usr/bin/env python3
"""storage: what is using the disk, sorted by size, and whether it is safe to delete (#28).

  storage.py scan              measure everything and write ~/.cache/drift/assistant/storage.json
  storage.py delete ITEM-ID    delete one item, after checking it again; prints what was freed
  storage.py show              print the last scan

Each item has a safety level:
  safe    comes back by itself (build output, caches, half-deleted simulators, merged worktrees)
  check   can be recreated, but something is lost (a task simulator's app data)
  yours   personal files, synced Drive folders and unmerged work: never deleted here, only shown

Delete re-checks the item when it runs: a folder with any file written in the last 2 days is
skipped, so a running build is never touched. The same rules run unattended in storage-guard.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import JOB_BIN, STATE_DIR, config, expand, now, read_json, write_json  # noqa: E402
import ledger  # noqa: E402

HOME = Path.home()
OUT = STATE_DIR / "storage.json"
DATA = "/System/Volumes/Data"
DEVICES = HOME / "Library/Developer/CoreSimulator/Devices"
DERIVED = HOME / "Library/Developer/Xcode/DerivedData"
BUILD_NAMES = re.compile(r"^(\.build|\.build-.+|build|DerivedData|dd-.+)$")
GENERATED = ("Build", "Intermediates.noindex", "checkouts", "debug", "release", "arm64-apple-macosx")
IDLE_DAYS = 2
SIM_IDLE_DAYS = 7
KEEP_SIMS = re.compile(r"Juls QA|Reviewer|^(iPhone|iPad|Apple Watch|Apple TV|Apple Vision)[^_]*$")
SKIP_WALK = {"node_modules", ".git", "Pods", ".swiftpm"}

# Package caches: (id, title, path, command that clears it, or None to empty the folder)
CACHES = [
    ("npm", "npm download cache", "~/.npm/_cacache", ["npm", "cache", "clean", "--force"]),
    ("pnpm", "pnpm package store", "~/Library/pnpm/store", ["pnpm", "store", "prune"]),
    ("brew", "Homebrew downloads", "~/Library/Caches/Homebrew", ["brew", "cleanup", "--prune=all", "-q"]),
    ("cocoapods", "CocoaPods cache", "~/Library/Caches/CocoaPods", None),
    ("pip", "pip cache", "~/Library/Caches/pip", None),
    # `uv cache prune` only drops unused entries and freed nothing on 14 Dec; the row promises
    # the whole cache, and every entry downloads again on the next `uv` run.
    ("uv", "uv cache", "~/.cache/uv", ["uv", "cache", "clean"]),
    ("yarn", "Yarn cache", "~/Library/Caches/Yarn", None),
    ("bun", "Bun cache", "~/.bun/install/cache", None),
    ("gradle", "Gradle caches", "~/.gradle/caches", None),
    ("spm", "Swift package cache", "~/Library/Caches/org.swift.swiftpm", None),
]


# ---------- measuring ----------

def du(path: Path, timeout: int = 600) -> int:
    """Bytes used under path (allocated, like Finder), 0 when missing or too slow."""
    try:
        p = subprocess.run(["du", "-sk", "-x", str(path)], capture_output=True, text=True, timeout=timeout)
        return int(p.stdout.split()[0]) * 1024 if p.stdout else 0
    except (subprocess.TimeoutExpired, ValueError, IndexError, OSError):
        return 0


def disk() -> dict:
    st = os.statvfs(DATA)
    total, free = st.f_blocks * st.f_frsize, st.f_bavail * st.f_frsize
    return {"total": total, "free": free, "used": total - free}


def written_recently(path: Path, days: int = IDLE_DAYS) -> bool:
    """True when any file under path changed in the last `days` days (a build may be using it)."""
    try:
        p = subprocess.run(["find", str(path), "-type", "f", "-mtime", f"-{days}", "-print", "-quit"],
                           capture_output=True, text=True, timeout=180)
        return bool(p.stdout.strip())
    except subprocess.TimeoutExpired:
        return True  # unsure: treat as in use


def looks_generated(path: Path) -> bool:
    """A folder named `build` can hold sources. Only count it when it holds build products."""
    if path.name != "build":
        return True
    try:
        names = {c.name for c in path.iterdir()}
    except OSError:
        return False
    return bool(names & set(GENERATED)) or any(n.endswith((".app", ".xcarchive", ".o")) for n in names)


def project_build_dirs(root: Path) -> list[Path]:
    found: list[Path] = []
    for dirpath, dirnames, _ in os.walk(root):
        depth = Path(dirpath).relative_to(root).parts
        keep = []
        for d in dirnames:
            if d in SKIP_WALK:
                continue
            if BUILD_NAMES.match(d):
                p = Path(dirpath) / d
                if looks_generated(p):
                    found.append(p)
                continue  # never descend into build output
            keep.append(d)
        dirnames[:] = keep if len(depth) < 6 else []
    return found


def sim_name(udid: str) -> str:
    try:
        p = subprocess.run(["plutil", "-extract", "name", "raw", str(DEVICES / udid / "device.plist")],
                           capture_output=True, text=True, timeout=5)
        return p.stdout.strip()
    except (subprocess.TimeoutExpired, OSError):
        return ""


def booted_sims() -> set[str]:
    try:
        p = subprocess.run(["xcrun", "simctl", "list", "devices", "booted", "-j"],
                           capture_output=True, text=True, timeout=30)
        return {d["udid"] for ds in json.loads(p.stdout)["devices"].values() for d in ds}
    except (subprocess.TimeoutExpired, ValueError, KeyError, OSError):
        return set()


def idle_task_sims() -> list[tuple[str, str]]:
    up = booted_sims()
    out = []
    for d in DEVICES.glob("*-*-*-*-*"):
        name = sim_name(d.name)
        if d.name in up or KEEP_SIMS.search(name or "x"):
            continue
        data = d / "data"
        if data.exists() and written_recently(data, SIM_IDLE_DAYS):
            continue
        out.append((d.name, name or d.name[:8]))
    return out


def user_temp() -> Path:
    try:
        out = subprocess.run(["getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True, text=True, timeout=5)
        return Path(out.stdout.strip())
    except (subprocess.TimeoutExpired, OSError):
        return Path("/nonexistent")


def sim_leftovers(min_age: int = 3600) -> list[Path]:
    """Simulators `simctl delete` moved to the temp folder and never finished removing."""
    cutoff = time.time() - min_age
    return [p for p in user_temp().glob("Deleting-*") if p.is_dir() and p.stat().st_mtime < cutoff]


def merged_worktrees(root: Path) -> list[str]:
    tool = shutil.which("wt-sweep") or str(HOME / ".local/bin/wt-sweep")
    try:
        p = subprocess.run([tool, "--root", str(root)], capture_output=True, text=True, timeout=900)
    except (subprocess.TimeoutExpired, OSError):
        return []
    paths, section = [], None
    for line in p.stdout.splitlines():
        m = re.match(r"^(REMOVE|PRUNE|KEEP) \(\d+\)", line)
        if m:
            section = m.group(1)
            continue
        if section == "REMOVE" and line.startswith("  "):
            paths.append(line.strip().split("  ")[0].replace("~", str(HOME), 1))
    return paths


# ---------- the list ----------

def item(id_, title, size, safety, detail, paths, count=None, action=None):
    return {"id": id_, "title": title, "bytes": size, "safety": safety, "detail": detail,
            "paths": [str(p) for p in paths][:40], "count": count, "action": action}


def step(msg: str) -> None:
    subprocess.run([str(JOB_BIN), "step", "drift-storage", msg], capture_output=True, timeout=10)


def scan() -> dict:
    cfg = config()
    root = expand(cfg.get("projects_root", "~/Project Directories"))
    items: list[dict] = []

    step("Build output in projects")
    by_repo: dict[str, list[Path]] = {}
    for d in project_build_dirs(root):
        if written_recently(d):
            continue
        repo = d.relative_to(root).parts[0]
        by_repo.setdefault(repo, []).append(d)
    for repo, dirs in by_repo.items():
        size = sum(du(d) for d in dirs)
        if size > 200 * 1024**2:
            items.append(item(f"builds:{repo}", f"Build output in {repo}", size, "safe",
                              f"{len(dirs)} build folder{'s' if len(dirs) != 1 else ''} untouched for {IDLE_DAYS}+ days. "
                              "Rebuilt on the next build.", dirs, len(dirs)))

    step("Xcode DerivedData")
    dd = [p for p in DERIVED.glob("*") if p.is_dir() and not written_recently(p, 3)] if DERIVED.exists() else []
    if dd:
        items.append(item("derived", "Xcode DerivedData", sum(du(p) for p in dd), "safe",
                          f"{len(dd)} project build caches untouched for 3+ days. Xcode rebuilds them.", dd, len(dd)))

    step("Simulators")
    left = sim_leftovers()
    if left:
        items.append(item("sim-leftovers", "Half-deleted simulators", sum(du(p) for p in left), "safe",
                          "Simulators already deleted that macOS never finished removing.", left, len(left)))
    sims = idle_task_sims()
    if sims:
        size = sum(du(DEVICES / u) for u, _ in sims)
        names = ", ".join(n for _, n in sims[:4]) + (f" and {len(sims) - 4} more" if len(sims) > 4 else "")
        items.append(item("task-sims", f"Simulators unused for {SIM_IDLE_DAYS}+ days", size, "check",
                          f"{names}. Any test data inside them is lost. Xcode's default simulators are kept.",
                          [DEVICES / u for u, _ in sims], len(sims)))

    step("Merged worktrees")
    wts = merged_worktrees(root)
    if wts:
        items.append(item("merged-worktrees", "Merged worktrees", sum(du(Path(p)) for p in wts), "safe",
                          "Work that has landed, with nothing uncommitted. Branches are kept.", wts, len(wts)))

    step("Package caches")
    for cid, title, path, _ in CACHES:
        p = expand(path)
        if p.exists():
            size = du(p)
            if size > 500 * 1024**2:
                items.append(item(f"cache:{cid}", title, size, "safe",
                                  "Downloaded again when a project needs it.", [p]))

    ds = HOME / "Library/Developer/Xcode/iOS DeviceSupport"
    if ds.exists():
        entries = sorted((p for p in ds.iterdir() if p.is_dir()), key=lambda p: p.stat().st_mtime, reverse=True)
        old = entries[2:]
        if old:
            items.append(item("device-support", "Old iPhone debug symbols", sum(du(p) for p in old), "safe",
                              "Symbols for iOS versions you no longer debug. Xcode copies them again when that "
                              "iPhone is plugged in.", old, len(old)))

    step("Your files")
    cloud = HOME / "Library/CloudStorage"
    if cloud.exists():
        for acct in cloud.iterdir():
            size = du(acct, 1200)
            if size > 5 * 1024**3:
                items.append(item(f"cloud:{acct.name}", acct.name.replace("GoogleDrive-", "Google Drive: "), size,
                                  "yours", "Synced files kept on this Mac. In Finder, right-click a folder and "
                                  "choose Remove Download to keep it online only.", [acct], action="finder"))
    for name, title, note in [
        ("Downloads", "Downloads", "Your files."),
        ("Library/Developer/Xcode/Archives", "Xcode archives", "Needed to read crash reports from shipped builds."),
    ]:
        p = HOME / name
        size = du(p, 1200) if p.exists() else 0
        if size > 5 * 1024**3:
            items.append(item(f"yours:{name}", title, size, "yours", note, [p], action="finder"))
    # Worktrees still holding work: <repo>/.worktrees/*, <repo>/.claude/worktrees/*, and the
    # older sibling layout .worktrees/<repo>/*. Grouped by repo name.
    open_wt: dict[str, list[Path]] = {}
    for wt in list(root.glob("*/.worktrees/*")) + list(root.glob("*/.claude/worktrees/*")) + list(root.glob(".worktrees/*/*")):
        if wt.is_dir() and str(wt) not in wts:
            parts = wt.relative_to(root).parts
            repo = parts[1] if parts[0] == ".worktrees" else parts[0]
            open_wt.setdefault(repo, []).append(wt)
    for repo, wts_ in open_wt.items():
        size = sum(du(w) for w in wts_)
        if size > 3 * 1024**3:
            items.append(item(f"worktrees:{repo}", f"Open worktrees in {repo}", size, "yours",
                              f"{len(wts_)} worktrees with work that isn't merged. Finish or close them in the repo.",
                              wts_, len(wts_), action="finder"))

    # Rows under 100 MB aren't worth a decision (an already-clean DerivedData reads 0 B).
    items = [i for i in items if i["bytes"] >= 100 * 1024**2]
    items.sort(key=lambda i: -i["bytes"])
    data = {"scanned_at": now(), "disk": disk(), "items": items,
            "safe_bytes": sum(i["bytes"] for i in items if i["safety"] == "safe")}
    write_json(OUT, data)
    return data


# ---------- deleting ----------

def rm(p: Path) -> None:
    if p.is_dir() and not p.is_symlink():
        shutil.rmtree(p, ignore_errors=True)
    elif p.exists():
        p.unlink()


def delete(item_id: str) -> tuple[bool, str]:
    data = read_json(OUT, {}) or {}
    it = next((i for i in data.get("items", []) if i["id"] == item_id), None)
    if not it:
        return False, "That item is gone from the list. Scan again."
    if it["safety"] == "yours":
        return False, "Drift never deletes your own files. Use Show in Finder."
    root = expand(config().get("projects_root", "~/Project Directories"))
    paths = [Path(p) for p in it["paths"]]
    skipped = 0
    kind = item_id.split(":")[0]

    if kind in ("builds", "derived", "device-support", "sim-leftovers"):
        for p in paths:
            days = 3 if kind == "derived" else IDLE_DAYS
            if kind != "device-support" and written_recently(p, days if kind != "sim-leftovers" else 0):
                skipped += 1
                continue
            rm(p)
    elif kind == "task-sims":
        up = booted_sims()
        for p in paths:
            if p.name in up or KEEP_SIMS.search(sim_name(p.name) or "x"):
                skipped += 1
                continue
            subprocess.run(["xcrun", "simctl", "delete", p.name], capture_output=True, timeout=300)
        # simctl moves them aside and removes them later; finish that now
        for p in sim_leftovers(min_age=0):
            rm(p)
    elif kind == "merged-worktrees":
        tool = shutil.which("wt-sweep") or str(HOME / ".local/bin/wt-sweep")
        subprocess.run([tool, "--apply", "--root", str(root)], capture_output=True, timeout=1800)
    elif kind == "cache":
        cid = item_id.split(":", 1)[1]
        _, _, path, cmd = next(c for c in CACHES if c[0] == cid)
        if cmd and shutil.which(cmd[0]):
            subprocess.run(cmd, capture_output=True, timeout=1800)
        else:
            base = expand(path)
            for child in base.iterdir() if base.exists() else []:
                rm(child)
    else:
        return False, f"don't know how to delete {item_id}"

    it["deleted_at"] = now()
    data["items"] = [i for i in data["items"] if i["id"] != item_id]
    data["disk"] = disk()
    write_json(OUT, data)
    note = f" ({skipped} in use and kept)" if skipped else ""
    return True, f"Deleted {it['title']}{note}"


def human(n: float) -> str:
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if abs(n) < 1000 or unit == "TB":
            return f"{n:.0f} {unit}" if unit in ("B", "KB", "MB") else f"{n:.1f} {unit}"
        n /= 1000
    return f"{n:.1f} TB"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("scan")
    d = sub.add_parser("delete")
    d.add_argument("item")
    sub.add_parser("show")
    a = ap.parse_args()

    if a.cmd == "scan":
        subprocess.run([str(JOB_BIN), "start", "drift-storage", "Drift: storage scan", "Measuring",
                        "--pid", str(os.getpid())], capture_output=True, timeout=10)
        try:
            data = scan()
        except Exception as e:  # noqa: BLE001 - report any failure on the job
            subprocess.run([str(JOB_BIN), "done", "drift-storage", "fail", f"Scan failed: {e}"[:200]],
                           capture_output=True, timeout=10)
            raise
        msg = f"{human(data['disk']['free'])} free, {human(data['safe_bytes'])} safe to delete"
        subprocess.run([str(JOB_BIN), "done", "drift-storage", "ok", msg], capture_output=True, timeout=10)
        print(msg)
        return 0

    if a.cmd == "delete":
        job_id = "drift-storage-delete"
        subprocess.run([str(JOB_BIN), "start", job_id, f"Drift: deleting {a.item}", "Deleting",
                        "--pid", str(os.getpid())], capture_output=True, timeout=10)
        before = disk()["free"]
        ok, msg = delete(a.item)
        freed = max(0, disk()["free"] - before)
        if ok:
            msg += f". {human(freed)} freed."
            ledger.activity("cleanup", what="storage", item=a.item, freed=freed, summary=msg, count=0)
        subprocess.run([str(JOB_BIN), "done", job_id, "ok" if ok else "fail", msg], capture_output=True, timeout=10)
        print(msg)
        return 0 if ok else 1

    data = read_json(OUT, {}) or {}
    dk = data.get("disk") or disk()
    print(f"{human(dk['free'])} free of {human(dk['total'])}")
    for i in data.get("items", []):
        print(f"{human(i['bytes']):>9}  {i['safety']:<5}  {i['title']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
