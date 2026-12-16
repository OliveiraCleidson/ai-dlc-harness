#!/usr/bin/env python3
"""Run synthetic contracts against the production codecs and helper."""
import argparse
import json
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
CATALOG = Path("contracts/aidlc-cli")
FIXTURES = Path("apps/macos/tests/Presentation/Contracts")
HISTORY = CATALOG / "history/v1/chat.question.json"
MAX_OUTPUT = 256 * 1024


class ContractFailure(Exception):
    pass


def execute(command, *, env=None, timeout=90, output_limit=MAX_OUTPUT):
    with subprocess.Popen(command, cwd=ROOT, env=env, start_new_session=True, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
        captured = bytearray()
        deadline = time.monotonic() + timeout
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(child.stdout, selectors.EVENT_READ)
                while selector.get_map():
                    ready = selector.select(max(0, deadline - time.monotonic()))
                    if not ready:
                        raise ContractFailure(f"{command[0]} exceeded {timeout}s")
                    chunk = os.read(child.stdout.fileno(), 16384)
                    if not chunk:
                        selector.unregister(child.stdout)
                    captured.extend(chunk)
                    if len(captured) > output_limit:
                        raise ContractFailure(f"{command[0]} exceeded the diagnostic output limit")
            remaining = max(0.01, deadline - time.monotonic())
            status = child.wait(timeout=remaining)
            if status:
                output = captured.decode(errors="replace").strip()[-4000:]
                raise ContractFailure(f"{command[0]} exited {status}\n{output}")
            return bytes(captured)
        except (ContractFailure, subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raise


def load_catalog():
    manifest = json.loads((ROOT / CATALOG / "manifest.json").read_bytes())
    if manifest["version"] != 1 or not manifest["cases"]:
        raise ContractFailure("FA34: empty or unsupported fixture catalog")
    ids = set()
    fixtures = set()
    for entry in manifest["cases"]:
        identity = entry["id"]
        if identity in ids:
            raise ContractFailure(f"FA34: duplicate case {identity}")
        ids.add(identity)
        for key in ("family", "producer", "consumer", "transport", "precondition", "expectation", "directions"):
            if not entry.get(key):
                raise ContractFailure(f"FA34 {identity}: missing {key}")
        if entry.get("fixture"):
            path = ROOT / entry["fixture"]
            if not path.resolve().is_relative_to(ROOT) or not path.is_file():
                raise ContractFailure(f"FA34 {identity}: invalid fixture path")
            fixtures.add(path.resolve())
    if set((ROOT / FIXTURES).glob("*.json")) - fixtures:
        raise ContractFailure("FA34: unindexed Presentation contract fixture")
    return manifest["cases"]


def compare(expected, actual, path="$", *, extensions=False):
    if type(expected) is not type(actual):
        return f"{path}: expected {type(expected).__name__}, got {type(actual).__name__}"
    if isinstance(expected, dict):
        for key in sorted(expected):
            if key not in actual:
                return f"{path}.{key}: missing"
            difference = compare(expected[key], actual[key], f"{path}.{key}", extensions=extensions)
            if difference:
                return difference
        if not extensions and expected.keys() != actual.keys():
            return f"{path}.{min(actual.keys() - expected.keys())}: unexpected field"
    elif isinstance(expected, list):
        if len(expected) != len(actual):
            return f"{path}: expected {len(expected)} items, got {len(actual)}"
        for index, (left, right) in enumerate(zip(expected, actual)):
            difference = compare(left, right, f"{path}[{index}]", extensions=extensions)
            if difference:
                return difference
    elif expected != actual:
        return f"{path}: expected {expected!r}, got {actual!r}"
    return None


def assert_record(expected, actual, label, *, extensions=False):
    difference = compare(expected, actual, extensions=extensions)
    if difference:
        raise ContractFailure(f"{label}: {difference}")


def json_lines(path):
    data = path.read_bytes()
    if len(data) > MAX_OUTPUT or not data or not data.endswith(b"\n"):
        raise ContractFailure(f"{path.name}: expected bounded LF-terminated JSON lines")
    return [json.loads(line) for line in data.splitlines()]


def swift_case(case, root):
    env = {**os.environ, "AIDLC_CONTRACT_CASE": case, "AIDLC_CONTRACT_DIR": str(root)}
    execute(["apps/macos/tests/verify-headless.sh", "conversation"], env=env)


def history_reference(base, path=HISTORY):
    if base:
        base_ref = execute(["git", "merge-base", "HEAD", base]).decode().strip()
        available = execute(["git", "ls-tree", "--name-only", base_ref, "--", str(path)]).strip()
        if available:
            return json.loads(execute(["git", "show", f"{base_ref}:{path}"])), base_ref
        # For the first rollout the originating revision predates the catalog.
        candidate = json.loads((ROOT / path).read_bytes())
        if base_ref != candidate["revision"]:
            raise ContractFailure(f"FA36: required historical reference missing in merge base {base_ref}")
        return candidate, base_ref
    candidate = json.loads((ROOT / path).read_bytes())
    return candidate, candidate["revision"]


def isolated(entry, root, base):
    env = {**os.environ, "AIDLC_CONTRACT_DIR": str(root)}
    go = ["go", "test", "-count=1", "./internal/agents", "-run"]
    execute([*go, "^TestChatContractExchange$/^produce$"], env=env)
    swift_case("isolated", root)
    execute([*go, "^TestChatContractExchange$/^consume$"], env=env)
    swift_case("receipt", root)
    reference, comparison = history_reference(base)
    for name, expected in reference["records"].items():
        assert_record(expected, json_lines(root / name), f"FA36 {name} ({reference['revision']} via {comparison})",
                      extensions=name == "events.jsonl")
    return entry["directions"]


def codex(entry, root, _base):
    fixture = ROOT / entry["fixture"]
    shutil.copyfile(fixture, root / "codex-fixture.json")
    (root / "bin").mkdir()
    launcher = root / "bin/codex"
    launcher.write_text(f"#!{shutil.which('python3')}\nimport runpy\nrunpy.run_path({str(ROOT / 'apps/macos/tests/codex-app-server-fixture.py')!r}, run_name='__main__')\n")
    launcher.chmod(0o700)
    execute(["go", "build", "-o", str(root / "aidlc"), "./cmd/aidlc"])
    swift_case("codex", root)
    swift_case("codex-disabled", root)
    enabled = root / "codex"
    expected = [{"id": "native-question", "result": {
        "answers": {"format": {"answers": ["Resumo em tópicos"]}, "notes": {"answers": ["Inclua o resumo"]}},
    }}]
    assert_record(expected, json_lines(enabled / "native-question-rpcs.jsonl"), "FA34 Swift → Go → Codex RPC")
    for directory in (enabled, root / "codex-disabled"):
        assert_record("Exercite uma pergunta nativa\n", (directory / "native-question-prompts").read_text(), "FA19 prompt count")
    if (root / "codex-disabled/native-question-rpcs.jsonl").exists():
        raise ContractFailure("FA34 disabled capability wrote a native RPC")
    return entry["directions"]


def acp_form(entry, root, base):
    env = {**os.environ, "AIDLC_CONTRACT_DIR": str(root)}
    go = ["go", "test", "-count=1", "./internal/agents", "-run"]
    execute([*go, "^TestACPContractExchange$/./^produce$"], env=env)
    swift_case("forms", root)
    execute([*go, "^TestACPContractExchange$/./^consume$"], env=env)
    swift_case("form-receipts", root)
    reference, comparison = history_reference(base, CATALOG / "history/v1/chat.acp-form.json")
    for name, expected in reference["records"].items():
        assert_record(expected, json_lines(root / name), f"FA36 {name} ({reference['revision']} via {comparison})")
    return entry["directions"]


RUNNERS = {"chat.question.v1": isolated, "chat.codex-question.v1": codex, "chat.acp-form.v1": acp_form}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--case", choices=RUNNERS)
    target.add_argument("--family", default=None)
    parser.add_argument("--base", help="trusted PR base for historical references")
    args = parser.parse_args()
    try:
        all_cases = load_catalog()
        if {entry["id"] for entry in all_cases} != set(RUNNERS):
            raise ContractFailure("FA34: case without an executor or executor without a case")
        cases = [entry for entry in all_cases if (not args.case or entry["id"] == args.case)
                 and (not args.family or entry["family"] == args.family)]
        if not cases:
            raise ContractFailure("FA34: selected family has no executable cases")
        artifacts = ROOT / ".build/fitness"
        artifacts.mkdir(parents=True, exist_ok=True)
        report = Path(tempfile.mkdtemp(prefix="contracts-", dir=artifacts)) / "report.json"
        results = []
        for entry in cases:
            started = time.monotonic()
            result = {"case": entry["id"], "producer": entry["producer"], "consumer": entry["consumer"],
                      "revision": execute(["git", "rev-parse", "HEAD"]).decode().strip(),
                      "reproduce": f"python3 scripts/verify_contracts.py --case {entry['id']}"}
            try:
                with tempfile.TemporaryDirectory(prefix="aidlc-contract-") as directory:
                    directions = RUNNERS[entry["id"]](entry, Path(directory), args.base)
                    if set(directions) != {"Go → Swift", "Swift → Go"} or set(directions) != set(entry["directions"]):
                        raise ContractFailure("FA34: mandatory direction unobserved")
                result.update(status="passed", directions=directions)
            except (ContractFailure, OSError, ValueError, subprocess.TimeoutExpired) as error:
                result.update(status="failed", blockedDirections=entry["directions"], divergence=str(error))
            result["seconds"] = round(time.monotonic() - started, 2)
            results.append(result)
            print(f"{result['status']} {entry['id']} ({result['seconds']}s)", flush=True)
            if "divergence" in result:
                print(result["divergence"], flush=True)
        report.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
        print(report.relative_to(ROOT))
        return int(any(result["status"] != "passed" for result in results))
    except (ContractFailure, OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
