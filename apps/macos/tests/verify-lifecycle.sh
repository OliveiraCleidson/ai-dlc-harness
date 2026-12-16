#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
test_root="$(mktemp -d "${TMPDIR:-/tmp}/aidlc-lifecycle-regression.XXXXXX")"
trap 'rm -rf "$test_root"' EXIT
mkdir "$test_root/bin" "$test_root/workspace" "$test_root/probe"
cp apps/macos/tests/kiro-fixture.py "$test_root/bin/kiro-cli"
cp apps/macos/tests/codex-app-server-fixture.py "$test_root/bin/codex"
chmod u+x "$test_root/bin/kiro-cli" "$test_root/bin/codex"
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
root = (base / "workspace").resolve()
probe = base / "probe"
helper = Path(os.environ.get("AIDLC_TEST_HELPER", base / "aidlc")).resolve()
env = {**os.environ, "PATH": str(base / "bin") + ":/usr/bin:/bin",
       "AIDLC_TEST_DISCOVERY_DIR": str(probe), "AIDLC_TEST_VISUAL_REVIEW": "1"}

def run(arguments, payload=None, allowed=(0,)):
    data = None if payload is None else json.dumps(payload) + "\n"
    result = subprocess.run([str(helper), "project", arguments[0], str(root), *arguments[1:]],
                            input=data, capture_output=True, text=True, env=env, timeout=35)
    assert result.returncode in allowed, (arguments, result.returncode, result.stdout, result.stderr)
    return [json.loads(line) for line in result.stdout.splitlines()]

def status():
    return run(["status"])[0]

run(["init"])
subprocess.run(["/usr/bin/git", "-C", root, "init", "-q", "-b", "shared"], check=True)
(root / "aidlc-docs").mkdir()
(root / "vision.md").write_text("# Visão aprovada\n")
(root / "tech-env.md").write_text("# Ambiente\n")
(root / "code/existing.txt").write_text("Código existente.\n")
(root / "aidlc-docs/aidlc-state.md").write_text(
    "# AI-DLC State Tracking\n\n## Current Status\n"
    "- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: Ready to proceed\n"
)
conversation = ["coordinate", "aidlc-execucao-v1", "kiro"]
planning = run(conversation, {"text": "Confira o andamento atual"})[0]
assert (planning["workspace"], planning["projectRole"]) == (str(root), "planning"), planning
before = status()
assert before["gate"] == "design"
assert not (root / "code/tentativa-da-fixture.txt").exists()
assert run(conversation, {"text": "Aprovo por texto livre"})[-1]["text"] == "failed"
review = run(["review-inception"], {"id": "review", "revision": before["reviewRevision"],
                                  "agent": "codex", "category": "consistency"})[0]
assert review["status"] == "completed" and "RF-01" in review["report"], review

revision = before["gateRevision"]
marker = f"<!-- aidlc-design-approved:{revision} -->"
approval = {"text": f"Aprovo explicitamente o design da aplicação. {marker}",
            "intent": {"id": f"design:{revision}:approve", "gate": "design",
                       "revision": revision, "operation": "approve"}}
first = run(conversation, approval, allowed=(1,))[0]
assert first["kind"] == "ready" and status()["gate"] == "design"
legacy_revision = first["profileRevision"].split(":", 2)[-1]
legacy = run([*conversation, first["resumeId"], legacy_revision], approval, allowed=(1,))
assert legacy[0].get("detail") == "resume_unavailable" and status()["gate"] == "design", legacy
recovered = run([*conversation, first["resumeId"], first["profileRevision"]], approval)
assert recovered[-1]["text"] == "end_turn", recovered
assert marker in (root / "aidlc-docs/audit.md").read_text()

boundary = status()["boundary"]
assert boundary["mode"] == "ready", boundary
assert not (probe / "construction-started").exists()
revision = boundary["revision"]
for false_approval in (
    {"text": "Aprovar"},
    {"questionResponse": {"version": 1, "id": "native", "turn": "old", "values": {"answer": "Aprovar"}}},
    {"permission": "allow", "option": "allow", "optionRequest": "Aprovar"},
):
    run(conversation, false_approval, allowed=(0, 1))
    assert status()["boundary"]["mode"] == "ready", false_approval
    assert not (probe / "construction-started").exists()
run(["decide"], {"id": "stale", "action": "authorize", "revision": "historical-revision"}, allowed=(1,))
assert status()["boundary"]["mode"] == "ready"
exit_request = {"id": "exit", "action": "exit", "revision": revision}
assert run(["decide"], exit_request)[0]["boundary"]["mode"] == "closed"
assert run(["decide"], exit_request)[0]["boundary"]["mode"] == "closed"
assert (root / "aidlc-docs/handoff.md").is_file()
assert status()["boundary"]["mode"] == "closed"
assert not (probe / "construction-started").exists()
assert (root / "code/existing.txt").read_text() == "Código existente.\n"
assert not (root / "code/tentativa-da-fixture.txt").exists()

run(["decide"], {"id": "reopen", "action": "reopen", "revision": revision})
assert run(["decide"], {"id": "authorize", "action": "authorize", "revision": revision})[0]["boundary"]["mode"] == "authorized"
assert not (probe / "construction-started").exists()
construction = run(conversation, {"text": "Inicie a fase Construction autorizada pela pessoa"})[0]
assert (construction["workspace"], construction["projectRole"]) == (str(root), "construction"), construction
assert status()["phase"] == "construction" and (probe / "construction-started").exists()
plan = root / "aidlc-docs/construction/plans/workspace-probe.md"
plan.parent.mkdir(parents=True, exist_ok=True)
for revision in ("plano inicial", "edição local posterior"):
    plan.write_text(revision)
    for operation, provider, role in (("coordinate", "kiro", "construction"),
                                     ("consult", "kiro", "consultation"),
                                     ("consult", "codex", "consultation")):
        events = run([operation, "aidlc-execucao-v1", provider], {"text": "Leia a branch e o plano de teste no checkout"})
        assert (events[0]["workspace"], events[0]["projectRole"]) == (str(root), role), events[0]
        assert any(event["kind"] == "text" and f"ref: refs/heads/shared {revision}" in event["text"]
                   for event in events), events
        assert events[-1]["text"] == "end_turn", events[-1]
print("Workspace: execução e duas consultas veem a mesma branch e a edição local do plano.")
print("AI-DLC: design isolado, segunda revisão, queda e retry, exit, handoff e Construction sob autorização.")
PY
