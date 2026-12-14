"""Shared helpers for the Drift assistant scripts (snapshot, prioritize, cleanup, run).

Standard library only, so DriftBar and any agent can run them with the system python3.
"""
from __future__ import annotations

import json
import os
import subprocess
import time
from pathlib import Path
from typing import Any

HOME = Path.home()
CONFIG_PATH = HOME / ".config" / "drift" / "config.json"
STATE_DIR = HOME / ".cache" / "drift" / "assistant"
JOBS_DIR = HOME / ".local" / "state" / "agent-jobs"
JOB_BIN = HOME / ".agents" / "bin" / "job"

DEFAULT_CONFIG: dict[str, Any] = {
    # Calls not tied to one repo (the Today ranking) use this login (owner's choice, 13 Dec
    # 2026, #16). Work inside a repo follows its .claude-account file instead (#32).
    "claude_config_dir": "~/.claude-work",
    "model": "claude-opus-5-5",
    "projects_root": "~/Project Directories",
    # Ranking runs on its own at most this often, and only when the snapshot changed.
    "auto_rank_minutes": 120,
    # A Drift-started session is stopped once it has used this many fresh tokens (input,
    # cache writes and output; cache reads are not counted). Calls use the subscription.
    "session_token_cap": 500_000,
    # Logs kept by `job run`: failed jobs, passed jobs (days), and a cap on all of them.
    "log_keep_failed_days": 30, "log_keep_passed_days": 3, "log_cap_gb": 2,
    # Job id or title prefixes for jobs recorded before `job` saved the folder. Each was
    # checked against branch names (e.g. Stacked has the va/* and fix-* branches).
    "project_aliases": {"va": "Stacked", "fix": "Stacked", "maccore": "Stacked",
                        "laya": "laya-finance", "a1": "laya-finance", "inlay": "Inlay-ios"},
}

API_BILLING_VARS = (
    "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
    "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
)


def config() -> dict[str, Any]:
    cfg = dict(DEFAULT_CONFIG)
    try:
        cfg.update(json.loads(CONFIG_PATH.read_text()))
    except (OSError, ValueError):
        pass
    return cfg


def ensure_config() -> None:
    """Write the default config once so the setting is visible and editable."""
    if not CONFIG_PATH.exists():
        CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
        CONFIG_PATH.write_text(json.dumps(DEFAULT_CONFIG, indent=2) + "\n")


def expand(p: str) -> Path:
    return Path(os.path.expanduser(p))


def run(args: list[str], cwd: str | Path | None = None, timeout: float = 20,
        env: dict[str, str] | None = None) -> tuple[int, str]:
    try:
        p = subprocess.run(args, cwd=cwd, capture_output=True, text=True,
                           timeout=timeout, env=env)
        return p.returncode, p.stdout if p.returncode == 0 else (p.stdout + p.stderr)
    except (subprocess.TimeoutExpired, FileNotFoundError, NotADirectoryError):
        return 1, ""


def login_path() -> str:
    """PATH from an interactive login zsh, so nvm/fnm/Homebrew tools resolve the same
    way they do in Terminal even when a menu bar app started us."""
    code, out = run(["/bin/zsh", "-lic", 'print -r -- "@@${PATH}@@"'], timeout=10)
    path = ""
    if "@@" in out:
        parts = out.split("@@")
        if len(parts) >= 3:
            path = parts[1]
    extra = [str(HOME / ".local/bin"), "/opt/homebrew/bin", "/usr/local/bin",
             "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    dirs = [d for d in path.split(":") if d]
    for d in extra:
        if d not in dirs:
            dirs.append(d)
    return ":".join(dirs)


def _version(binary: str, env: dict[str, str]) -> tuple[int, ...]:
    code, out = run([binary, "--version"], timeout=15, env=env)
    for tok in out.split():
        if tok[:1].isdigit() and "." in tok:
            try:
                return tuple(int(x) for x in tok.split("."))
            except ValueError:
                return ()
    return ()


def find_claude(env: dict[str, str]) -> str | None:
    """Newest `claude` on this Mac: every one on the login PATH plus the Claude desktop
    app's own copies. An old npm install must not shadow a newer CLI (issue #9)."""
    seen: set[str] = set()
    cands: list[str] = []

    def add(p: Path) -> None:
        if p.is_file() and os.access(p, os.X_OK):
            real = str(p.resolve())
            if real not in seen:
                seen.add(real)
                # The real path: fnm's per-shell folders vanish when that shell exits.
                cands.append(real)

    for d in env.get("PATH", "").split(":"):
        if d:
            add(Path(d) / "claude")
    desk = HOME / "Library/Application Support/Claude/claude-code"
    if desk.is_dir():
        for p in desk.glob("*/*/claude.app/Contents/MacOS/claude"):
            add(p)
    best, best_v = None, ()
    for c in cands:
        v = _version(c, env)
        if v and v > best_v:
            best, best_v = c, v
    return best or (cands[0] if cands else None)


def account_dir(cwd: Path | str | None = None) -> str | None:
    """Which Claude login a call uses (#32), the same rule as the owner's `claude` wrapper.
    Inside a repo: the nearest .claude-account above it (`default` means ~/.claude, returned
    as None); with none, ~/.claude-personal. Not tied to a repo (the Today ranking): Drift's
    own claude_config_dir setting."""
    home = Path.home()
    if cwd is not None:
        d = Path(cwd).expanduser().resolve()
        for folder in [d, *d.parents]:
            f = folder / ".claude-account"
            if f.is_file():
                value = f.read_text().strip()
                return None if value in ("", "default") else str(expand(value))
        return str(home / ".claude-personal")
    return str(expand(config().get("claude_config_dir") or "~/.claude-personal"))


def claude_env(base: dict[str, str] | None = None, cwd: Path | str | None = None) -> dict[str, str]:
    """Environment for Drift's Claude calls: login PATH, the right login for the folder
    (account_dir), never API billing."""
    env = dict(base if base is not None else os.environ)
    env["PATH"] = login_path()
    acct = account_dir(cwd)
    if acct:
        env["CLAUDE_CONFIG_DIR"] = acct
    else:
        env.pop("CLAUDE_CONFIG_DIR", None)  # `default`: ~/.claude
    for k in API_BILLING_VARS:
        env.pop(k, None)
    return env


def read_json(path: Path, default: Any = None) -> Any:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return default


def write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(data, indent=2, default=str) + "\n")
    tmp.replace(path)


def now() -> int:
    return int(time.time())
