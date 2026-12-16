"""Exercise the development MCP service through its stdio boundary."""

import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[4]


def main():
    records = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list"},
        {"id": 3, "method": "tools/call", "params": {"name": "inspect_scenario", "arguments": {"scenario": "markdown.code-long"}}},
        {"id": 4, "method": "tools/call", "params": {"name": "replay_scenario", "arguments": {"step": 3}}},
        {"id": 5, "method": "tools/call", "params": {"name": "capture_scenario", "arguments": {"scenario": "../../outside", "width": 340, "theme": "dark"}}},
        {"id": 6, "method": "tools/call", "params": {"name": "update_baseline", "arguments": {}}},
        {"id": 7, "method": "tools/call", "params": {"name": "replay_scenario", "arguments": {"step": 500}}},
        {"id": 8, "method": "tools/call", "params": {"name": "list_scenarios", "arguments": {"command": "arbitrary"}}},
    ]
    lines = "".join(json.dumps({"jsonrpc": "2.0", **record}) + "\n" for record in records)
    result = subprocess.run([ROOT / "scripts/aidlc-ui", "mcp"], input=lines, cwd=ROOT, check=True,
                            capture_output=True, text=True, timeout=180)
    replies = {reply["id"]: reply for reply in map(json.loads, result.stdout.splitlines())}
    assert replies[1]["result"]["protocolVersion"] == "2025-11-25"
    assert len(replies[2]["result"]["tools"]) == 5
    for request_id, command in ((3, ["list", "markdown.code-long"]), (4, ["replay", "--step", "3"])):
        payload = json.loads(replies[request_id]["result"]["content"][0]["text"])
        cli = subprocess.check_output([ROOT / "scripts/aidlc-ui", *command, "--json"], cwd=ROOT, timeout=120)
        expected = json.loads(cli)
        assert payload == (expected[0] if request_id == 3 else expected)
    for request_id in (5, 6, 7, 8):
        assert replies[request_id]["error"]["code"] == -32602
    print("Presentation Lab MCP passed")


if __name__ == "__main__":
    main()
