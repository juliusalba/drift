#!/usr/bin/env python3
"""CLI bridge for walkthrough sessions."""

from __future__ import annotations

import argparse
import json
import pathlib
import sys

from walkthrough_ui import DEFAULT_DIR, Store


def emit(payload: object, pretty: bool) -> None:
    if pretty:
        print(json.dumps(payload, indent=2))
    else:
        print(json.dumps(payload))


def add_event_args(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--type", default="action", choices=["observation", "action", "finding", "design-review", "summary"])
    parser.add_argument("--screen", default="")
    parser.add_argument("--route", default="")
    parser.add_argument("--component", default="")
    parser.add_argument("--file", default="")
    parser.add_argument("--line", default="")
    parser.add_argument("--action", default="")
    parser.add_argument("--expected", default="")
    parser.add_argument("--actual", default="")
    parser.add_argument("--status", default="needs-review")
    parser.add_argument("--severity", default="")
    parser.add_argument("--evidence", default="")
    parser.add_argument("--diagnostics", default="")
    parser.add_argument("--console", default="")
    parser.add_argument("--network", default="")
    parser.add_argument("--logs", default="")
    parser.add_argument("--recommendation", default="")
    parser.add_argument("--variant", default="")


def main() -> int:
    parser = argparse.ArgumentParser(prog="walkthrough", description="Record human-style walkthrough sessions.")
    parser.add_argument("--data-dir", default=str(DEFAULT_DIR), help="Session storage directory")
    parser.add_argument("--pretty", action="store_true", help="Pretty-print JSON output")
    sub = parser.add_subparsers(dest="command", required=True)

    start = sub.add_parser("start", help="Start a new walkthrough session")
    start.add_argument("--app", required=True)
    start.add_argument("--target", required=True)
    start.add_argument("--scope", default="")

    event = sub.add_parser("event", help="Record an observation/action/finding event")
    event.add_argument("--session", required=True)
    add_event_args(event)

    finding = sub.add_parser("finding", help="Record a finding")
    finding.add_argument("--session", required=True)
    add_event_args(finding)
    finding.set_defaults(type="finding")

    design = sub.add_parser("design-review", help="Record a design review recommendation or variant")
    design.add_argument("--session", required=True)
    add_event_args(design)
    design.set_defaults(type="design-review")

    artifact = sub.add_parser("artifact", help="Copy an artifact into a session evidence folder")
    artifact.add_argument("--session", required=True)
    artifact.add_argument("--path", required=True)
    artifact.add_argument("--label", default="")
    artifact.add_argument("--kind", default="")

    problems = sub.add_parser("problems", help="Print IDE/CI-friendly problems JSON")
    problems.add_argument("--session", required=True)

    finish = sub.add_parser("finish", help="Finish a walkthrough session")
    finish.add_argument("--session", required=True)
    finish.add_argument("--status", default="completed")
    finish.add_argument("--summary", default="")

    sub.add_parser("list", help="List sessions")

    show = sub.add_parser("show", help="Show one session")
    show.add_argument("--session", required=True)
    show.add_argument("--markdown", action="store_true", help="Print markdown report instead of JSON")

    args = parser.parse_args()
    store = Store(pathlib.Path(args.data_dir).expanduser())

    try:
        if args.command == "start":
            emit(store.create({"app": args.app, "target": args.target, "scope": args.scope}), args.pretty)
        elif args.command in {"event", "finding", "design-review"}:
            payload = {
                "type": args.command if args.command in {"finding", "design-review"} else args.type,
                "screen": args.screen,
                "route": args.route,
                "component": args.component,
                "file": args.file,
                "line": args.line,
                "action": args.action,
                "expected": args.expected,
                "actual": args.actual,
                "status": args.status,
                "severity": args.severity,
                "evidence": args.evidence,
                "diagnostics": args.diagnostics,
                "console": args.console,
                "network": args.network,
                "logs": args.logs,
                "recommendation": args.recommendation,
                "variant": args.variant,
            }
            emit(store.append_event(args.session, payload), args.pretty)
        elif args.command == "artifact":
            emit(store.add_artifact(args.session, {"path": args.path, "label": args.label, "kind": args.kind}), args.pretty)
        elif args.command == "problems":
            emit(store.problems(store.read(args.session)), args.pretty)
        elif args.command == "finish":
            emit(store.finish(args.session, {"status": args.status, "summary": args.summary}), args.pretty)
        elif args.command == "list":
            emit(store.list_sessions(), args.pretty)
        elif args.command == "show":
            if args.markdown:
                print(store.md_path(args.session).read_text(encoding="utf-8"))
            else:
                session = store.read(args.session)
                session["markdown"] = str(store.md_path(args.session))
                emit(session, args.pretty)
    except FileNotFoundError:
        print(f"Session not found: {getattr(args, 'session', '')}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
