#!/usr/bin/env python3
"""Check agent frontmatter MCP namespaces using only the Python standard library.

Run with: python3 scripts/tests/test_agent_mcp_servers.py
"""

import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[2]


def main():
    servers = set()
    for name in ("mcp-servers.json", "mcp-servers.optional.json"):
        servers.update(json.loads((ROOT / name).read_text(encoding="utf-8"))["servers"])

    agents = sorted((ROOT / "agents").rglob("*.md"))
    errors = []
    checked = 0
    if not agents:
        errors.append("No agent Markdown files found")
    for path in agents:
        header = re.match(
            r"\A---\r?\n(.*?)\r?\n---(?:\r?\n|\Z)",
            path.read_text(encoding="utf-8"),
            re.DOTALL,
        )
        if header is None:
            errors.append(f"{path.relative_to(ROOT)}: missing frontmatter")
            continue
        for tool in re.findall(r"\bmcp__[A-Za-z0-9_*-]+", header.group(1)):
            checked += 1
            parts = tool.split("__", 2)
            if len(parts) != 3 or not parts[2] or parts[1] not in servers:
                errors.append(f"{path.relative_to(ROOT)}: {tool}: unknown MCP server")

    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"OK: {checked} MCP tools across {len(agents)} agents use configured servers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
