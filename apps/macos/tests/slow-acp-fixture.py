#!/usr/bin/python3
import json
import os
from pathlib import Path
import sys
import time

if sys.argv[1:] == ["--version"]:
    print("1.5.0")
    sys.exit(0)

request = json.loads(sys.stdin.readline())
probe = Path(os.environ["AIDLC_TEST_DISCOVERY_DIR"])
(probe / "slow-agent-started").touch()
while not (probe / "release-slow-agent").exists():
    time.sleep(0.025)

print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {"protocolVersion": 1}}), flush=True)
