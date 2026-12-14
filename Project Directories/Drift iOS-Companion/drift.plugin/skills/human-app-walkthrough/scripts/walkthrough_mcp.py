#!/usr/bin/env python3
"""Minimal stdio MCP server for walkthrough sessions."""

from __future__ import annotations

import json
import pathlib
import sys
import traceback
from typing import Any

from walkthrough_ui import DEFAULT_DIR, Store


store = Store(DEFAULT_DIR)


def text_result(payload: object) -> dict:
    return {"content": [{"type": "text", "text": json.dumps(payload, indent=2)}]}


def tool_schema(name: str, description: str, properties: dict, required: list[str] | None = None) -> dict:
    return {
        "name": name,
        "description": description,
        "inputSchema": {
            "type": "object",
            "properties": properties,
            "required": required or [],
        },
    }


TOOLS = [
    tool_schema(
        "start_walkthrough_session",
        "Start a persistent walkthrough session recording.",
        {
            "app": {"type": "string"},
            "target": {"type": "string"},
            "scope": {"type": "string"},
        },
        ["app", "target"],
    ),
    tool_schema(
        "record_walkthrough_event",
        "Record an observation, action, finding, console error, network error, or app log entry.",
        {
            "session": {"type": "string"},
            "type": {"type": "string", "enum": ["observation", "action", "finding", "design-review", "summary"]},
            "screen": {"type": "string"},
            "route": {"type": "string"},
            "component": {"type": "string"},
            "file": {"type": "string"},
            "line": {"type": "string"},
            "action": {"type": "string"},
            "expected": {"type": "string"},
            "actual": {"type": "string"},
            "status": {"type": "string"},
            "severity": {"type": "string"},
            "evidence": {"type": "string"},
            "diagnostics": {"type": "string"},
            "console": {"type": "string"},
            "network": {"type": "string"},
            "logs": {"type": "string"},
            "recommendation": {"type": "string"},
            "variant": {"type": "string"},
        },
        ["session"],
    ),
    tool_schema(
        "record_walkthrough_artifact",
        "Copy an artifact such as a screenshot, trace, HAR, or log file into a session evidence folder.",
        {
            "session": {"type": "string"},
            "path": {"type": "string"},
            "label": {"type": "string"},
            "kind": {"type": "string"},
        },
        ["session", "path"],
    ),
    tool_schema(
        "export_walkthrough_problems",
        "Return IDE/CI-friendly problem JSON for findings and design-review events.",
        {"session": {"type": "string"}},
        ["session"],
    ),
    tool_schema(
        "finish_walkthrough_session",
        "Finish a walkthrough session and optionally add a summary.",
        {
            "session": {"type": "string"},
            "status": {"type": "string"},
            "summary": {"type": "string"},
        },
        ["session"],
    ),
    tool_schema("list_walkthrough_sessions", "List walkthrough sessions.", {}),
    tool_schema(
        "get_walkthrough_session",
        "Read a walkthrough session including its markdown report path.",
        {"session": {"type": "string"}},
        ["session"],
    ),
]


def call_tool(name: str, args: dict[str, Any]) -> dict:
    if name == "start_walkthrough_session":
        return text_result(store.create(args))
    if name == "record_walkthrough_event":
        session_id = str(args.pop("session"))
        return text_result(store.append_event(session_id, args))
    if name == "record_walkthrough_artifact":
        session_id = str(args.pop("session"))
        return text_result(store.add_artifact(session_id, args))
    if name == "export_walkthrough_problems":
        session_id = str(args["session"])
        return text_result(store.problems(store.read(session_id)))
    if name == "finish_walkthrough_session":
        session_id = str(args.get("session"))
        return text_result(store.finish(session_id, args))
    if name == "list_walkthrough_sessions":
        return text_result(store.list_sessions())
    if name == "get_walkthrough_session":
        session_id = str(args["session"])
        session = store.read(session_id)
        session["markdown"] = str(store.md_path(session_id))
        return text_result(session)
    raise ValueError(f"Unknown tool: {name}")


def handle(request: dict[str, Any]) -> dict | None:
    method = request.get("method")
    rid = request.get("id")
    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": rid,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "human-app-walkthrough", "version": "0.1.0"},
            },
        }
    if method == "notifications/initialized":
        return None
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": rid, "result": {"tools": TOOLS}}
    if method == "tools/call":
        params = request.get("params") or {}
        result = call_tool(str(params.get("name")), dict(params.get("arguments") or {}))
        return {"jsonrpc": "2.0", "id": rid, "result": result}
    return {
        "jsonrpc": "2.0",
        "id": rid,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def main() -> int:
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            response = handle(json.loads(line))
        except Exception as exc:  # noqa: BLE001 - MCP error boundary
            response = {
                "jsonrpc": "2.0",
                "id": None,
                "error": {
                    "code": -32000,
                    "message": str(exc),
                    "data": traceback.format_exc(),
                },
            }
        if response is not None:
            print(json.dumps(response), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
