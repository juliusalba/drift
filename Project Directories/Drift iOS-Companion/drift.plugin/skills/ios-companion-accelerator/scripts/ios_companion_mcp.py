#!/usr/bin/env python3
"""Minimal MCP server for the iOS companion harness."""

from __future__ import annotations

import argparse
import json
import pathlib
import sys
import traceback
from typing import Any

from ios_companion import DEFAULT_ROOT, create_handoff, create_plan, inspect_workspace, load_json, save_contract


ROOT = DEFAULT_ROOT


def text_result(payload: object) -> dict:
    return {"content": [{"type": "text", "text": json.dumps(payload, indent=2)}]}


def schema(name: str, description: str, properties: dict, required: list[str] | None = None) -> dict:
    return {
        "name": name,
        "description": description,
        "inputSchema": {"type": "object", "properties": properties, "required": required or []},
    }


TOOLS = [
    schema("inspect_ios_workspace", "Inspect an iOS/Companion workspace and likely build adapters.", {"cwd": {"type": "string"}}),
    schema(
        "create_ios_feature_contract",
        "Create a durable feature contract for an iOS development slice.",
        {
            "name": {"type": "string"},
            "target": {"type": "string"},
            "user_job": {"type": "string"},
            "primary_screens": {"type": "string"},
            "success_criteria": {"type": "string"},
            "backend_dependency": {"type": "string"},
            "ai_dependency": {"type": "string"},
            "design_goal": {"type": "string"},
            "safety_constraints": {"type": "string"},
        },
        ["name", "user_job"],
    ),
    schema("create_ios_verification_plan", "Create a verification plan from a feature contract path.", {"contract": {"type": "string"}}, ["contract"]),
    schema(
        "create_ios_handoff",
        "Create a handoff document for an iOS slice.",
        {
            "contract": {"type": "string"},
            "walkthrough_session": {"type": "string"},
            "simulator": {"type": "string"},
            "verification": {"type": "string"},
            "changed_files": {"type": "string"},
            "results": {"type": "string"},
            "risks": {"type": "string"},
            "next_slice": {"type": "string"},
        },
        ["contract"],
    ),
]


class Namespace:
    def __init__(self, **kwargs: Any):
        self.__dict__.update(kwargs)


def call_tool(name: str, args: dict[str, Any]) -> dict:
    if name == "inspect_ios_workspace":
        return text_result(inspect_workspace(pathlib.Path(args.get("cwd") or ".").expanduser().resolve()))
    if name == "create_ios_feature_contract":
        ns = Namespace(root=str(ROOT), **{k.replace("-", "_"): v for k, v in args.items()})
        for key in ["target", "primary_screens", "success_criteria", "backend_dependency", "ai_dependency", "design_goal", "safety_constraints"]:
            if not hasattr(ns, key):
                setattr(ns, key, "")
        return text_result(save_contract(ns))
    if name == "create_ios_verification_plan":
        return text_result(create_plan(load_json(str(args["contract"])), ROOT))
    if name == "create_ios_handoff":
        ns = Namespace(**args)
        for key in ["walkthrough_session", "simulator", "verification", "changed_files", "results", "risks", "next_slice"]:
            if not hasattr(ns, key):
                setattr(ns, key, "")
        return text_result(create_handoff(load_json(str(args["contract"])), ROOT, ns))
    raise ValueError(f"Unknown tool: {name}")


def handle(request: dict[str, Any]) -> dict | None:
    rid = request.get("id")
    method = request.get("method")
    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": rid,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "ios-companion", "version": "0.1.0"},
            },
        }
    if method == "notifications/initialized":
        return None
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": rid, "result": {"tools": TOOLS}}
    if method == "tools/call":
        params = request.get("params") or {}
        return {"jsonrpc": "2.0", "id": rid, "result": call_tool(str(params.get("name")), dict(params.get("arguments") or {}))}
    return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(DEFAULT_ROOT))
    args, _ = parser.parse_known_args()
    global ROOT
    ROOT = pathlib.Path(args.root).expanduser()
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            response = handle(json.loads(line))
        except Exception as exc:  # noqa: BLE001
            response = {"jsonrpc": "2.0", "id": None, "error": {"code": -32000, "message": str(exc), "data": traceback.format_exc()}}
        if response is not None:
            print(json.dumps(response), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
