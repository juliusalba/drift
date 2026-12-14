#!/usr/bin/env python3
"""Validate the Drift plugin bundle before distribution."""

from __future__ import annotations

import json
import pathlib
import py_compile
import re
import sys
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCAL_PATH_PATTERNS = [
    re.compile(r"/Users/juliusalba"),
    re.compile(r"~/.codex/skills"),
]
GENERATED_DIRS = {
    "node_modules",
    ".next",
    "__pycache__",
}


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def load_manifest() -> dict:
    path = ROOT / ".claude-plugin" / "plugin.json"
    if not path.exists():
        fail("missing .claude-plugin/plugin.json (Claude Code only reads the manifest there)")
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        fail(f"invalid .claude-plugin/plugin.json: {exc}")
    if (ROOT / "plugin.json").exists():
        fail("stale plugin.json at the plugin root; the manifest lives in .claude-plugin/")
    # Claude Code discovers skills/ and commands/ by folder; mirror that here.
    manifest["skills"] = sorted(f"skills/{d.name}" for d in (ROOT / "skills").iterdir() if d.is_dir())
    manifest["commands"] = sorted(f"commands/{f.name}" for f in (ROOT / "commands").glob("*.md"))
    return manifest


def validate_manifest(manifest: dict) -> None:
    if manifest.get("name") != "drift":
        fail("plugin name must be drift")
    if not manifest.get("version"):
        fail("missing version")
    allowed = {"name", "version", "description", "author", "homepage", "repository", "license", "keywords",
               "skills", "commands", "agents", "hooks", "mcpServers", "lspServers", "outputStyles", "userConfig"}
    unknown = sorted(set(manifest) - allowed)
    if unknown:
        fail(f"unknown manifest keys would be stripped by Claude Code: {unknown}")
    if not manifest["skills"]:
        fail("no skills found")
    if not manifest["commands"]:
        fail("no commands found")
    for skill in manifest["skills"]:
        if not (ROOT / skill / "SKILL.md").exists():
            fail(f"skill folder missing SKILL.md: {skill}")
    for command in manifest["commands"]:
        text = (ROOT / command).read_text(encoding="utf-8", errors="ignore")
        if "drift.plugin/" in text:
            fail(f"{command} hardcodes drift.plugin/; use ${{CLAUDE_PLUGIN_ROOT}}/")


def parse_frontmatter(text: str) -> dict | None:
    """Parse a minimal YAML frontmatter block; return top-level scalar keys."""
    if not text.startswith("---"):
        return None
    lines = text.splitlines()
    fields: dict[str, str] = {}
    for line in lines[1:]:
        if line.strip() == "---":
            return fields
        match = re.match(r"^(\w[\w-]*):\s*(.*)$", line)
        if match:
            fields[match.group(1)] = match.group(2).strip()
    return None


def validate_skill_frontmatter(manifest: dict) -> None:
    for skill in manifest["skills"]:
        skill_md = ROOT / skill / "SKILL.md"
        text = skill_md.read_text(encoding="utf-8", errors="ignore")
        fields = parse_frontmatter(text)
        if fields is None:
            fail(f"SKILL.md missing YAML frontmatter: {skill}")
        if not fields.get("name"):
            fail(f"SKILL.md frontmatter missing name: {skill}")
        if not fields.get("description"):
            fail(f"SKILL.md frontmatter missing description: {skill}")


SCRIPT_REF = re.compile(r"[\w][\w./-]*\.(?:py|mjs|sh)\b")


def validate_script_references(manifest: dict) -> None:
    md_files = [ROOT / c for c in manifest["commands"]]
    md_files += [ROOT / s / "SKILL.md" for s in manifest["skills"]]
    basenames = {p.name for p in ROOT.rglob("*") if p.is_file()}
    offenders: list[str] = []
    for md in md_files:
        if not md.exists():
            continue
        text = md.read_text(encoding="utf-8", errors="ignore")
        for ref in sorted(set(SCRIPT_REF.findall(text))):
            ref = ref.lstrip("./")
            if ref.startswith(("http", "~")) or ".com/" in ref:
                continue
            rel = ref.removeprefix("drift.plugin/")
            candidates = [ROOT / rel, md.parent / rel, md.parent / "scripts" / rel]
            if any(c.exists() for c in candidates):
                continue
            if pathlib.PurePath(rel).name in basenames:
                continue
            offenders.append(f"{md.relative_to(ROOT)} -> {ref}")
    if offenders:
        fail("markdown references missing scripts:\n" + "\n".join(offenders))


def validate_sample_report() -> None:
    """tests/fixtures/data.json is a real run on a test site; the dashboard reads these fields."""
    sample = ROOT / "tests" / "fixtures" / "data.json"
    if not sample.exists():
        fail("missing tests/fixtures/data.json")
    try:
        data = json.loads(sample.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        fail(f"invalid fixture data.json: {exc}")
    for key in ("id", "project_name", "timestamp", "platform", "status", "score", "summary", "screens", "problems", "failure"):
        if key not in data:
            fail(f"fixture data.json missing key: {key}")
    for key in ("total_screens", "passing_screens", "console_errors", "network_errors"):
        if key not in data["summary"]:
            fail(f"fixture data.json missing summary.{key}")
    for screen in data["screens"]:
        for key in ("name", "route", "status", "screenshot_path", "console", "network", "problems"):
            if key not in screen:
                fail(f"fixture screen missing key: {key}")


def validate_python() -> int:
    count = 0
    with tempfile.TemporaryDirectory(prefix="drift-plugin-pycompile-") as tmp:
        tmp_dir = pathlib.Path(tmp)
        for path in ROOT.rglob("*.py"):
            if any(part in {"node_modules", ".next"} for part in path.parts):
                continue
            cfile = tmp_dir / f"{count}-{path.stem}.pyc"
            py_compile.compile(str(path), cfile=str(cfile), doraise=True)
            count += 1
    return count


def validate_no_generated_dirs() -> None:
    offenders: list[str] = []
    for path in ROOT.rglob("*"):
        if not path.is_dir() or path.name not in GENERATED_DIRS:
            continue
        # drift-dashboard manages its own dev artifacts via its .gitignore.
        if "drift-dashboard" in path.parts:
            continue
        offenders.append(str(path.relative_to(ROOT)))
    if offenders:
        fail("generated/cache directories found in plugin bundle:\n" + "\n".join(offenders))


def validate_no_local_paths() -> None:
    allowed = {ROOT / "scripts" / "validate_plugin.py"}
    checked_suffixes = {".md", ".json", ".py", ".ts", ".tsx", ".js", ".mjs"}
    offenders: list[str] = []
    for path in ROOT.rglob("*"):
        if not path.is_file() or path in allowed or path.suffix not in checked_suffixes:
            continue
        if any(part in {"node_modules", ".next"} for part in path.parts):
            continue
        text = path.read_text(encoding="utf-8", errors="ignore")
        for pattern in LOCAL_PATH_PATTERNS:
            if pattern.search(text):
                offenders.append(str(path.relative_to(ROOT)))
                break
    if offenders:
        fail("local-machine paths found:\n" + "\n".join(offenders))


def main() -> int:
    manifest = load_manifest()
    validate_manifest(manifest)
    validate_skill_frontmatter(manifest)
    validate_script_references(manifest)
    validate_sample_report()
    py_count = validate_python()
    validate_no_generated_dirs()
    validate_no_local_paths()
    print(
        json.dumps(
            {
                "status": "passed",
                "plugin": manifest["name"],
                "version": manifest["version"],
                "skills": len(manifest["skills"]),
                "commands": len(manifest["commands"]),
                "python_files": py_count,
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
