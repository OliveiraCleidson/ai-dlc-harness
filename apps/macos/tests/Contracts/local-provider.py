"""Offline commands for the app bundle used by the local route contracts."""
import json
import os
from pathlib import Path
import runpy
import sys

program, tests = sys.argv[1:3]
del sys.argv[1:3]
probe = Path(os.environ["AIDLC_TEST_DISCOVERY_DIR"])
if program == "codex":
    if "--output-last-message" in sys.argv:
        prompt = sys.stdin.read()
        assert "Resuma o roteiro sintético" in prompt and "--output-schema" in sys.argv
        output = Path(sys.argv[sys.argv.index("--output-last-message") + 1])
        output.write_text(json.dumps({"title": "Roteiro sintético", "suggestions": ["Confira o roteiro", "Aprovo"]}))
    else:
        runpy.run_path(str(Path(tests) / "codex-app-server-fixture.py"), run_name="__main__")
elif program in ("kiro-cli", "excalidraw"):
    script = "kiro" if program == "kiro-cli" else program
    runpy.run_path(str(Path(tests) / f"{script}-fixture.py"), run_name="__main__")
elif program == "npm":
    assert sys.argv[1:3] == ["install", "--prefix"]
    assert Path(sys.argv[3]).resolve().is_relative_to(probe.resolve())
    assert sys.argv[-1].startswith("@agentclientprotocol/codex-acp@")
    (probe / "npm-arguments.json").write_text(json.dumps(sys.argv[1:]))
elif program == "node":
    assert sys.argv[1:] == ["--version"]
    print("v22.0.0")
else:
    # Prevent fallback to a locally installed provider or adapter.
    sys.exit(1)
