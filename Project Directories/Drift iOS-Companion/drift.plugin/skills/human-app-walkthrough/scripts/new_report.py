#!/usr/bin/env python3
"""Create a markdown skeleton for a human-style app walkthrough."""

from __future__ import annotations

import argparse
import datetime as dt
import pathlib
import re


def slugify(value: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-")
    return slug or "app"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="App or product name")
    parser.add_argument("--target", required=True, help="URL, bundle id, or app target")
    parser.add_argument("--out", default="output/walkthrough", help="Output directory")
    args = parser.parse_args()

    now = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
    date_slug = dt.datetime.now().strftime("%Y%m%d-%H%M")
    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{date_slug}-{slugify(args.app)}-walkthrough.md"
    path.write_text(
        f"""# {args.app} Human Walkthrough

- Target: `{args.target}`
- Started: {now}
- Tooling:
- Scope:

## Coverage Map

| Status | Screen / State | Action | Expected | Evidence |
| --- | --- | --- | --- | --- |
| `Pending` |  |  |  |  |

## Findings

| Severity | Screen / State | Issue | Repro Steps | Evidence |
| --- | --- | --- | --- | --- |

## Blocked Or Untested

| Area | Reason | Next Step |
| --- | --- | --- |

## Notes

""",
        encoding="utf-8",
    )
    print(path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
