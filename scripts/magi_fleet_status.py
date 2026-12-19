#!/usr/bin/env python3
"""Read-only MAGI fleet & loaded-model telemetry for Barista / SketchyBar."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.request
from typing import Any


def fetch_fleet_from_router(endpoint: str, token: str = "", timeout: float = 1.5) -> dict[str, Any] | None:
    url = endpoint.rstrip("/") + "/v1/fleet/status"
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with opener.open(req, timeout=timeout) as resp:
            if resp.status == 200:
                return json.loads(resp.read(2 * 1024 * 1024))
    except (urllib.error.URLError, TimeoutError, OSError, ValueError):
        return None
    return None


def summarize_fleet(payload: dict[str, Any] | None) -> dict[str, Any]:
    if not payload or not isinstance(payload.get("nodes"), dict):
        return {
            "online": False,
            "healthy_nodes": 0,
            "total_nodes": 0,
            "loaded_models": [],
            "bar": "MAGI off",
            "summary": "MAGI router unreachable",
            "nodes": {},
        }
    nodes = payload["nodes"]
    enabled = {k: v for k, v in nodes.items() if v.get("enabled", True)}
    healthy = [k for k, v in enabled.items() if v.get("healthy")]
    loaded = [
        f"{v.get('display_name', k)}:{v['loaded_model']}"
        for k, v in enabled.items()
        if v.get("healthy") and v.get("loaded_model")
    ]
    bar = f"MAGI {len(healthy)}/{len(enabled)}"
    if loaded:
        summary = " · ".join(loaded[:2])
    elif healthy:
        summary = f"{len(healthy)} node(s) ready · idle"
    else:
        summary = "All MAGI workers offline"
    return {
        "online": True,
        "healthy_nodes": len(healthy),
        "total_nodes": len(enabled),
        "loaded_models": loaded,
        "bar": bar,
        "summary": summary,
        "nodes": enabled,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--endpoint",
        default=os.environ.get("BARISTA_MAGI_ENDPOINT", "http://127.0.0.1:18776"),
    )
    parser.add_argument(
        "--token-env",
        default=os.environ.get("BARISTA_MAGI_TOKEN_ENV", "MAGI_TOKEN_JUSTIN"),
    )
    parser.add_argument("--barista-fields", action="store_true")
    parser.add_argument("--timeout", type=float, default=7.0)
    args = parser.parse_args(argv)

    token = os.environ.get(args.token_env, "").strip()
    raw = fetch_fleet_from_router(args.endpoint, token=token, timeout=args.timeout)
    summary = summarize_fleet(raw)

    if args.barista_fields:
        print(f"bar\t{summary['bar']}")
        print(f"summary\t{summary['summary']}")
        print(f"online\t{'1' if summary['online'] else '0'}")
        for nid, info in summary["nodes"].items():
            state = "UP" if info.get("healthy") else "DOWN"
            model = info.get("loaded_model") or "idle"
            print(f"node.{nid}\t{info.get('display_name', nid)} [{state}] · {model}")
    else:
        print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
