#!/usr/bin/env python3
"""Discover likely React/web screens and routes."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
from typing import Any


EXCLUDE_DIRS = {
    ".git", "node_modules", ".next", "dist", "build", "coverage", ".turbo",
    ".vercel", "out", ".cache", "storybook-static",
}

SCREEN_SUFFIXES = (
    "Page", "Screen", "View", "Route", "Layout", "Dashboard", "Settings",
    "Profile", "Onboarding", "Login", "Signup", "Checkout", "Editor",
)

COMPONENT_SUFFIXES = (
    "Button", "Card", "Row", "Item", "Cell", "Icon", "Badge", "Chip",
    "Pill", "Modal", "Dialog", "Popover", "Tooltip", "Menu", "Nav",
    "Header", "Footer", "Sidebar", "Provider", "Context",
)


def read_json(path: pathlib.Path) -> dict[str, Any]:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}


def package_info(repo: pathlib.Path) -> dict[str, Any]:
    pkg = read_json(repo / "package.json")
    deps = {**pkg.get("dependencies", {}), **pkg.get("devDependencies", {})}
    framework = "react"
    if "next" in deps or (repo / "next.config.js").exists() or (repo / "next.config.mjs").exists():
        framework = "next"
    elif "vite" in deps:
        framework = "vite"
    elif "react-scripts" in deps:
        framework = "cra"
    return {
        "package": pkg.get("name") or repo.name,
        "framework": framework,
        "scripts": pkg.get("scripts", {}),
    }


def route_from_next_app_file(path: pathlib.Path, repo: pathlib.Path) -> str | None:
    rel = path.relative_to(repo)
    parts = rel.parts
    if "app" not in parts or path.name not in {"page.tsx", "page.jsx", "page.ts", "page.js"}:
        return None
    app_index = parts.index("app")
    route_parts = list(parts[app_index + 1:-1])
    route_parts = [p for p in route_parts if not (p.startswith("(") and p.endswith(")"))]
    return "/" + "/".join(route_parts)


def route_from_next_pages_file(path: pathlib.Path, repo: pathlib.Path) -> str | None:
    rel = path.relative_to(repo)
    parts = rel.parts
    if "pages" not in parts:
        return None
    pages_index = parts.index("pages")
    if path.name.startswith("_"):
        return None
    route_parts = list(parts[pages_index + 1:])
    route_parts[-1] = path.stem
    if route_parts[-1] == "index":
        route_parts = route_parts[:-1]
    return "/" + "/".join(route_parts)


def route_from_react_router(content: str) -> list[str]:
    routes = set(re.findall(r'<Route\b[^>]*\bpath=["\']([^"\']+)["\']', content))
    routes.update(re.findall(r'\bpath\s*:\s*["\']([^"\']+)["\']', content))
    # `path: '...'` also matches file paths in ordinary objects; keep only URL-shaped values.
    return sorted(r for r in routes if is_url_route(r))


def is_url_route(route: str) -> bool:
    if not route.startswith("/") or route.startswith("//"):
        return False
    last = route.rstrip("/").rsplit("/", 1)[-1]
    if re.search(r"\.(tsx?|jsx?|mjs|cjs|json|md|css)$", last):
        return False
    return not route.startswith("/api/")


def exported_components(content: str) -> list[str]:
    names = set()
    patterns = [
        r'export\s+default\s+function\s+(\w+)',
        r'export\s+function\s+(\w+)',
        r'function\s+(\w+)\s*\([^)]*\)\s*\{',
        r'const\s+(\w+)\s*=\s*(?:\([^)]*\)\s*=>|function)',
    ]
    for pattern in patterns:
        names.update(re.findall(pattern, content))
    return sorted(names)


def score_file(path: pathlib.Path, repo: pathlib.Path, content: str, framework: str) -> tuple[float, list[str], list[str]]:
    rel = path.relative_to(repo)
    reasons: list[str] = []
    routes: list[str] = []
    score = 0.0
    rel_text = str(rel).lower()

    next_app_route = route_from_next_app_file(path, repo)
    next_pages_route = route_from_next_pages_file(path, repo)
    if next_app_route is not None:
        score += 0.85
        routes.append(next_app_route or "/")
        reasons.append("next app route")
    if next_pages_route is not None:
        score += 0.80
        routes.append(next_pages_route or "/")
        reasons.append("next pages route")

    router_routes = route_from_react_router(content)
    if router_routes:
        score += 0.55
        routes.extend(router_routes)
        reasons.append("react router")

    names = exported_components(content)
    if any(name.endswith(SCREEN_SUFFIXES) for name in names):
        score += 0.30
        reasons.append("screen-like export")
    if any(name.endswith(COMPONENT_SUFFIXES) for name in names):
        score -= 0.25
        reasons.append("component-like export")

    if any(part in rel.parts for part in {"app", "pages", "routes", "screens", "views"}):
        score += 0.25
        reasons.append("screen path")
    if any(part in rel.parts for part in {"components", "ui", "icons", "lib", "utils", "hooks"}):
        score -= 0.30
        reasons.append("shared/component path")
    if re.search(r"(test|spec|stories|story)\.", path.name):
        score -= 0.50
        reasons.append("test/story file")
    if re.search(r"(example|sample|demo|fixture)", rel_text):
        score -= 0.35
        reasons.append("example path")

    if "use client" in content[:200].lower() and any(part in rel.parts for part in {"app", "pages"}):
        score += 0.05
        reasons.append("client route")

    return max(0.0, min(1.0, score)), reasons, sorted(set(routes))


def discover(repo: pathlib.Path, include_all: bool = False, threshold: float = 0.5) -> dict[str, Any]:
    info = package_info(repo)
    files: list[dict[str, Any]] = []
    raw = 0
    for root, dirs, names in os.walk(repo):
        dirs[:] = [d for d in dirs if d not in EXCLUDE_DIRS]
        for name in names:
            if not name.endswith((".tsx", ".jsx", ".ts", ".js")):
                continue
            path = pathlib.Path(root) / name
            try:
                content = path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            if "react" not in content.lower() and "<" not in content:
                continue
            raw += 1
            score, reasons, routes = score_file(path, repo, content, info["framework"])
            if include_all or score >= threshold:
                files.append({
                    "name": path.stem,
                    "file_path": str(path),
                    "routes": routes,
                    "confidence": round(score, 2),
                    "reasons": reasons,
                    "kind": "react-screen",
                })

    files.sort(key=lambda item: (-item["confidence"], item["file_path"]))
    return {
        "project_dir": str(repo),
        "framework": info["framework"],
        "package": info["package"],
        "scripts": info["scripts"],
        "total_views": raw,
        "total_screens": len(files),
        "filtered_out": raw - len(files),
        "screens": files,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Discover likely React/web screens.")
    parser.add_argument("project_directory")
    parser.add_argument("--include-all", action="store_true")
    parser.add_argument("--threshold", type=float, default=0.5)
    args = parser.parse_args()

    repo = pathlib.Path(args.project_directory).expanduser().resolve()
    if not repo.exists():
        raise SystemExit(f"Repo not found: {repo}")
    print(json.dumps(discover(repo, include_all=args.include_all, threshold=args.threshold), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
