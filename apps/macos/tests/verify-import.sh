#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
test_root="$(mktemp -d "${TMPDIR:-/tmp}/aidlc-import-regression.XXXXXX")"
trap 'rm -rf "$test_root"' EXIT
mkdir "$test_root/bin" "$test_root/probe"
cp apps/macos/tests/codex-app-server-fixture.py "$test_root/bin/codex"
chmod u+x "$test_root/bin/codex"
if [ -z "${AIDLC_TEST_HELPER:-}" ]; then
    go build -o "$test_root/aidlc" ./cmd/aidlc
fi
python3 - "$test_root" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys

base = Path(sys.argv[1])
helper = Path(os.environ.get("AIDLC_TEST_HELPER", base / "aidlc")).resolve()
env = {**os.environ, "PATH": str(base / "bin") + ":/usr/bin:/bin",
       "AIDLC_TEST_DISCOVERY_DIR": str(base / "probe")}

def run(root, operation, *options, payload=None):
    command = [str(helper), "project", operation, str(root), *options]
    result = subprocess.run(command, input=None if payload is None else json.dumps(payload),
                            text=True, capture_output=True, env=env, timeout=40)
    assert result.returncode == 0, (command, result.stdout, result.stderr)
    return json.loads(result.stdout)

def git(root, *arguments):
    return subprocess.check_output(["git", "-C", str(root), *arguments], text=True).strip()

def fixture(name, alternate=False):
    root = base / name
    (root / "aidlc-docs").mkdir(parents=True)
    (root / "code").mkdir()
    (root / "vision.md").write_text("# Visão\n")
    (root / "tech-env.md").write_text("# Ambiente\n")
    (root / "aidlc-docs" / "audit.md").write_text("# Auditoria\n\nDecisão original.\n")
    (root / "code" / "original.txt").write_text("Preservar.\n")
    source = root / ("aidlc-state.md" if alternate else "aidlc-docs/aidlc-state.md")
    source.write_text("# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n"
                      "- **Current Stage**: Build and Test\n- **Status**: Ready to proceed\n")
    return root, source

project, source = fixture("git")
git(project, "init", "-q", "-b", "principal")
git(project, "add", ".")
git(project, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "Seed")
head = git(project, "rev-parse", "HEAD")
audit = (project / "aidlc-docs/audit.md").read_bytes()
original = source.read_bytes()
plan = run(project, "inspect-import")
assert plan["kind"] == "adopt" and plan["state"]["phase"] == "construction", plan
assert not (project / ".aidlc-interface").exists()
assert git(project, "branch", "--show-current") == "principal"
request = {"id": "git-import", "fingerprint": plan["fingerprint"], "strategy": "branch",
           "branch": plan["git"]["suggested"]}
done = run(project, "apply-import", payload=request)
assert done["complete"] and len(done["applied"]) == len(plan["changes"]), done
assert run(project, "apply-import", payload=request)["complete"]
assert git(project, "branch", "--show-current") == request["branch"]
assert git(project, "rev-parse", "HEAD") == head
assert (project / "aidlc-docs/audit.md").read_bytes() == audit and source.read_bytes() == original
assert (project / "code/original.txt").read_text() == "Preservar.\n"
status = run(project, "status")
assert status["phase"] == "construction" and status["boundary"]["mode"] == "ready", status

alternate, source = fixture("alternate", alternate=True)
initial = run(alternate, "inspect-import")
assert initial["kind"] == "ambiguous", initial
analysis = run(alternate, "analyze-import", initial["fingerprint"])
assert analysis["stateSource"] == "aidlc-state.md" and analysis["plan"]["kind"] == "adopt", analysis
assert not (alternate / "aidlc-docs/aidlc-state.md").exists()
adapted = run(alternate, "apply-import", payload={"id": "assisted-import", "fingerprint": analysis["plan"]["fingerprint"],
                                               "mapping": analysis["stateSource"], "strategy": "local"})
assert adapted["complete"], adapted
assert (alternate / "aidlc-docs/aidlc-state.md").read_bytes() == source.read_bytes()
print("Importação: prévia sem escrita, branch local, replay, Construction preservada e proposta assistida confirmada.")
PY
