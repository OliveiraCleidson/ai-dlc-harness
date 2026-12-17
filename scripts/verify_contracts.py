#!/usr/bin/env python3
"""Run synthetic contracts against the production codecs and helper."""
import argparse
import base64
import json
import os
import plistlib
from contextlib import ExitStack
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
DIRECTIONS = ("Go → Swift", "Swift → Go")


class ContractFailure(Exception):
    pass


def execute(command, *, env=None, timeout=90, output_limit=MAX_OUTPUT, input_data=None):
    with ExitStack() as resources:
        stdin = subprocess.DEVNULL
        if input_data is not None:
            stdin = resources.enter_context(tempfile.TemporaryFile())
            stdin.write(input_data)
            stdin.seek(0)
        child = resources.enter_context(subprocess.Popen(command, cwd=ROOT, env=env, start_new_session=True, stdin=stdin,
                                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT))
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
        for key in ("family", "producer", "consumer", "transport", "precondition", "expectation", "directions", "functions"):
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


def go_contract(package, pattern, required, *, env=None):
    output = execute(["go", "test", "-json", "-count=1", package, "-run", pattern], env=env)
    passed = {event.get("Test") for event in map(json.loads, output.splitlines()) if event.get("Action") == "pass"}
    if missing := set(required) - passed:
        raise ContractFailure(f"FA34 Go consumer or producer did not execute: {', '.join(sorted(missing))}")


def swift_case(binary, case, root, *, env=None):
    output = execute([str(binary), case, str(root)], env=env)
    for line in output.decode(errors="replace").splitlines():
        if line.startswith("OBSERVATION "):
            observe(root, line.removeprefix("OBSERVATION "))


def observe(root, finding):
    with (root / "observations.txt").open("a", encoding="utf-8") as file:
        print(finding, file=file)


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


def isolated(entry, root, base, binaries):
    env = {**os.environ, "AIDLC_CONTRACT_DIR": str(root)}
    go_contract("./internal/agents", "^TestChatContractExchange$/^produce$", ["TestChatContractExchange/produce"], env=env)
    swift_case(binaries["chat"], "isolated", root)
    go_contract("./internal/agents", "^TestChatContractExchange$/^consume$", ["TestChatContractExchange/consume"], env=env)
    swift_case(binaries["chat"], "receipt", root)
    go_contract("./internal/agents", "^TestQuestionValidationContract$", ["TestQuestionValidationContract"], env=env)
    swift_case(binaries["chat"], "question-limits", root)
    reference, comparison = history_reference(base)
    for name, expected in reference["records"].items():
        assert_record(expected, json_lines(root / name), f"FA36 {name} ({reference['revision']} via {comparison})",
                      extensions=name == "events.jsonl")
    return DIRECTIONS


def codex(entry, root, _base, binaries):
    fixture = ROOT / entry["fixture"]
    shutil.copyfile(fixture, root / "codex-fixture.json")
    (root / "bin").mkdir()
    launcher = root / "bin/codex"
    launcher.write_text(f"#!{shutil.which('python3')}\nimport runpy\nrunpy.run_path({str(ROOT / 'apps/macos/tests/codex-app-server-fixture.py')!r}, run_name='__main__')\n")
    launcher.chmod(0o700)
    shutil.copyfile(binaries["helper"], root / "aidlc")
    (root / "aidlc").chmod(0o700)
    swift_case(binaries["chat"], "codex", root)
    swift_case(binaries["chat"], "codex-disabled", root)
    enabled = root / "codex"
    expected = [{"id": "native-question", "result": {
        "answers": {"format": {"answers": ["Resumo em tópicos"]}, "notes": {"answers": ["Inclua o resumo"]}},
    }}]
    assert_record(expected, json_lines(enabled / "native-question-rpcs.jsonl"), "FA34 Swift → Go → Codex RPC")
    for directory in (enabled, root / "codex-disabled"):
        assert_record("Exercite uma pergunta nativa\n", (directory / "native-question-prompts").read_text(), "FA19 prompt count")
    if (root / "codex-disabled/native-question-rpcs.jsonl").exists():
        raise ContractFailure("FA34 disabled capability wrote a native RPC")
    return DIRECTIONS


def content(entry, root, _base, binaries):
    env = {**os.environ, "AIDLC_CONTRACT_DIR": str(root)}
    go_contract("./internal/agents", "^TestChatContentExchange$/^produce$", ["TestChatContentExchange/produce"], env=env)
    swift_case(binaries["chat"], "content", root)
    go_contract("./internal/agents", "^TestChatContentExchange$/^consume$", ["TestChatContentExchange/consume"], env=env)
    return DIRECTIONS


def framing(entry, root, _base, binaries):
    go_contract("./internal/agents", "^TestChatCommandWireLimits$", ["TestChatCommandWireLimits"])
    swift_case(binaries["chat"], "framing", root)
    return DIRECTIONS


def acp_form(entry, root, base, binaries):
    env = {**os.environ, "AIDLC_CONTRACT_DIR": str(root)}
    go_contract("./internal/agents", "^TestACPContractExchange$/./^produce$",
                [f"TestACPContractExchange/{action}/produce" for action in ("accept", "decline", "cancel", "disabled")], env=env)
    swift_case(binaries["chat"], "forms", root)
    go_contract("./internal/agents", "^TestACPContractExchange$/./^consume$",
                [f"TestACPContractExchange/{action}/consume" for action in ("accept", "decline", "cancel")], env=env)
    swift_case(binaries["chat"], "form-receipts", root)
    reference, comparison = history_reference(base, CATALOG / "history/v1/chat.acp-form.json")
    for name, expected in reference["records"].items():
        assert_record(expected, json_lines(root / name), f"FA36 {name} ({reference['revision']} via {comparison})")
    return DIRECTIONS


HELPER_TRACE = """\
import os
from pathlib import Path
import sys

arguments = sys.argv[1:]
if not arguments:
    route = "greeting"
elif arguments[:3] == ["agents", "discover", "--stream"]:
    route = "agents discover --stream"
else:
    route = " ".join(arguments[:2])
trace = Path(os.environ["AIDLC_TEST_DISCOVERY_DIR"]) / "helper-routes"
with trace.open("ab", buffering=0) as log:
    log.write((route + "\\n").encode())
if os.environ.get("AIDLC_TEST_JSON_WARNING") == route:
    print("synthetic stderr warning " * 6000, file=sys.stderr, flush=True)
helper = str(Path(sys.argv[0]).with_name("aidlc-real"))
os.execv(helper, [helper, *arguments])
"""


def local_bundle(root):
    bundle = root / "ContractTests.app/Contents"
    tools = bundle / "MacOS"
    tools.mkdir(parents=True)
    with (bundle / "Info.plist").open("wb") as handle:
        plistlib.dump({"CFBundleExecutable": "ContractTests", "CFBundleIdentifier": "local.aidlc.contracts",
                       "CFBundlePackageType": "APPL"}, handle)
    build_helper(tools / "aidlc-real")
    python = Path(shutil.which("python3")).resolve()
    launcher = tools / "aidlc-cli"
    launcher.write_text(f"#!{python}\n" + HELPER_TRACE)
    launcher.chmod(0o700)
    product = ROOT / "apps/macos/AIDLC"
    regression = ROOT / "apps/macos/tests/Contracts/LocalRoutesRegression.swift"
    sdk = execute(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).decode().strip()
    execute(["xcrun", "swiftc", "-sdk", sdk, "-swift-version", "6", "-D", "AIDLC_CONTRACT_TESTS",
             "-module-name", "AIDLCRouteContracts", "-whole-module-optimization", "-parse-as-library",
             *map(str, sorted(product.rglob("*.swift"))), str(regression),
             str(ROOT / "apps/macos/tests/Presentation/TransportFixture.swift"), "-o", str(tools / "ContractTests")])
    return tools / "ContractTests"


def build_helper(path):
    execute(["go", "build", "-o", str(path), "./cmd/aidlc"])


def local_environment(root):
    bin_dir = root / "bin"
    bin_dir.mkdir()
    python = Path(shutil.which("python3")).resolve()
    tests = ROOT / "apps/macos/tests"
    for program in ("codex", "kiro-cli", "claude", "claude-agent-acp", "codex-acp", "agy", "excalidraw", "npm", "node"):
        launcher = bin_dir / program
        launcher.write_text(f"#!{python}\nimport runpy, sys\nsys.argv[1:1] = [{program!r}, {str(tests)!r}]\n"
                            f"runpy.run_path({str(tests / 'Contracts/local-provider.py')!r}, run_name='__main__')\n")
        launcher.chmod(0o700)
    return {"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": str(root), "TMPDIR": str(root),
            "AIDLC_TEST_DISCOVERY_DIR": str(root), "AIDLC_TEST_VISUAL_REVIEW": "1",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"}


def local_route(entry, root, base, binaries):
    bundle = binaries["routes"]
    env = local_environment(root)
    family = entry["family"]
    if family == "media":
        image = root / "fixture image.png"
        # A fixed, tiny PNG used by the diagram CLI fixture.
        image.write_bytes(base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAJklEQVR4nO3NMQ0AAAwDoEqv9KrYsQQMkB6LQCAQCAQCgUAg+BIMLd4AW+JNPdoAAAAASUVORK5CYII="))
        (root / "recording.m4a").write_bytes(b"synthetic-recording")
        execute([str(bundle), "voice-input", str(root)], env=env)
        go_contract("./internal/voice", "^TestVoiceContractExchange$",
                    ["TestVoiceContractExchange/speak", "TestVoiceContractExchange/transcribe"],
                    env={**os.environ, "AIDLC_CONTRACT_DIR": str(root)})
    swift_case(bundle, family, root, env=env)
    if family == "files":
        swift_case(bundle, "stderr-warning", root,
                   env={**env, "AIDLC_TEST_JSON_WARNING": "project preview"})
    if family == "project":
        one_shot_inputs(bundle.with_name("aidlc-real"), root, env)
    actual = set((root / "helper-routes").read_text().splitlines())
    routes = json.loads((ROOT / CATALOG / "routes.json").read_bytes())["app"]
    expected = {route for route, (owner, _, _) in routes.items() if owner == family}
    if family == "project":
        expected.update({"project workflow", "project coordinate", "project consult"})
    if failure := expected - actual:
        raise ContractFailure(f"FA34 app routes not exercised: {', '.join(sorted(failure))}")
    if missing := actual - routes.keys():
        raise ContractFailure(f"FA34 unclassified app route(s): {', '.join(sorted(missing))}")

    reference, comparison = history_reference(base, CATALOG / "history/v1/cli.samples.json")
    expected_record = reference["records"][family]
    historical = root / "historical.json"
    historical.write_text(json.dumps(expected_record, ensure_ascii=False) + "\n")
    execute([str(bundle), f"historical-{family}", str(root)], env=env)
    assert_record(expected_record, local_sample(family, bundle, root, env),
                  f"FA36 {family} Go → Swift ({reference['revision']} via {comparison})", extensions=True)
    if family == "project":
        stages, comparison = history_reference(base, CATALOG / "history/v1/project.stages.json")
        actual = json.loads(execute([str(bundle.with_name("aidlc-real")), "project", "status",
                                     str(root / "Projeto anterior à jornada durável")], env=env))
        historical.write_text(json.dumps(stages["records"]["project"], ensure_ascii=False) + "\n")
        execute([str(bundle), "historical-project-stages", str(root)], env=env)
        assert_record(stages["records"]["project"], actual,
                      f"FA36 project stages Go → Swift ({stages['revision']} via {comparison})", extensions=True)
    return DIRECTIONS


def one_shot_inputs(helper, root, env):
    workspace = root / "missing-workspace"

    def rejection(command, payload):
        try:
            execute([str(helper), "project", command, str(workspace)], env=env, input_data=payload)
        except ContractFailure as error:
            if "exited 1" in str(error):
                return str(error)
            raise
        raise ContractFailure(f"FA34 {command}: expected nonzero exit for probe")

    for command, limit in (("decide", 64 << 10), ("answers", 256 << 10), ("apply-construction-plan", 384 << 10)):
        baseline = rejection(command, b"{}")
        oversized = f"excede o limite de {limit} bytes"
        for size in (limit - 1, limit, limit + 1):
            payload = b"{" + b" " * (size - 2) + b"}"
            actual = rejection(command, payload)
            if (size <= limit and actual != baseline) or (size > limit and oversized not in actual):
                raise ContractFailure(f"FA34 {command} stdin: unexpected result for {size} bytes")
        if "unknown field" not in rejection(command, b'{"futureField": true}'):
            raise ContractFailure(f"FA36 {command} stdin: unknown field should be refused")
        if rejection(command, b"{} \t\r\n") != baseline:
            raise ContractFailure(f"FA34 {command} stdin: trailing JSON whitespace should be accepted")
        for suffix in (b" {}", b" broken"):
            if "um único valor JSON" not in rejection(command, b"{}" + suffix):
                raise ContractFailure(f"FA34 {command} stdin: trailing data reached the handler")
        if oversized not in rejection(command, b"{}" + b" " * (limit - 1)):
            raise ContractFailure(f"FA34 {command} stdin: trailing whitespace exceeded the byte limit")
    if workspace.exists():
        raise ContractFailure("FA34 stdin probes unexpectedly created the workspace")


def local_sample(family, bundle, root, env):
    helper = str(bundle.with_name("aidlc-real"))
    workspace = str(root / "Projeto com espaços")
    if family == "project":
        return json.loads(execute([helper, "project", "status", workspace], env=env))
    if family == "files":
        return json.loads(execute([helper, "project", "preview", workspace, "docs/visão.md"], env=env))
    if family == "media":
        payload = json.dumps("Resuma o roteiro sintético", ensure_ascii=False).encode()
        return json.loads(execute([helper, "agents", "metadata"], env=env, input_data=payload))
    stream = execute([helper, "agents", "discover", "--stream"], env=env)
    records = [record for record in map(json.loads, stream.splitlines()) if record.get("id") == "codex"]
    if len(records) != 1:
        raise ContractFailure("FA36 discovery Go → Swift: expected a single Codex record")
    return records[0]


RUNNERS = {"chat.question.v1": isolated, "chat.codex-question.v1": codex, "chat.acp-form.v1": acp_form, "chat.framing.v1": framing, "chat.content.v1": content}
LOCAL_FAMILIES = ("discovery", "files", "media", "project")
RUNNERS.update({f"cli.{family}.v1": local_route for family in LOCAL_FAMILIES})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--case", choices=RUNNERS)
    target.add_argument("--family", action="append", choices=("chat", *LOCAL_FAMILIES))
    parser.add_argument("--base", help="trusted PR base for historical references")
    args = parser.parse_args()
    try:
        all_cases = load_catalog()
        if {entry["id"] for entry in all_cases} != set(RUNNERS):
            raise ContractFailure("FA34: case without an executor or executor without a case")
        cases = [entry for entry in all_cases if (not args.case or entry["id"] == args.case)
                 and (not args.family or entry["family"] in args.family)]
        if not cases:
            raise ContractFailure("FA34: selected family has no executable cases")
        artifacts = ROOT / ".build/fitness"
        artifacts.mkdir(parents=True, exist_ok=True)
        report = Path(tempfile.mkdtemp(prefix="contracts-", dir=artifacts)) / "report.json"
        results = []
        with tempfile.TemporaryDirectory(prefix="aidlc-contract-bundle-") as bundle_dir:
            build_root = Path(bundle_dir).resolve()
            binaries = {}
            blocked = {}
            needs_routes = any(entry["family"] in LOCAL_FAMILIES for entry in cases)
            if needs_routes:
                try:
                    binaries["routes"] = local_bundle(build_root)
                except (ContractFailure, OSError, subprocess.TimeoutExpired) as error:
                    blocked["routes"] = error
            if any(entry["family"] == "chat" for entry in cases):
                try:
                    binaries["chat"] = build_root / "chat-regression"
                    execute(["apps/macos/tests/verify-headless.sh", "conversation"],
                            env={**os.environ, "AIDLC_CONTRACT_EXECUTABLE": str(binaries["chat"])})
                    if any(entry["id"] == "chat.codex-question.v1" for entry in cases):
                        binaries["helper"] = build_root / "aidlc"
                        build_helper(binaries["helper"])
                except (ContractFailure, OSError, subprocess.TimeoutExpired) as error:
                    blocked["chat"] = error
            for entry in cases:
                started = time.monotonic()
                result = {"case": entry["id"], "functions": entry["functions"], "producer": entry["producer"],
                          "consumer": entry["consumer"],
                          "revision": execute(["git", "rev-parse", "HEAD"]).decode().strip(),
                          "reproduce": f"python3 scripts/verify_contracts.py --case {entry['id']}"}
                try:
                    with tempfile.TemporaryDirectory(prefix="aidlc-contract-") as directory:
                        family = "routes" if entry["family"] in LOCAL_FAMILIES else "chat"
                        if family in blocked:
                            raise ContractFailure(f"Swift consumer or Go producer unavailable: {blocked[family]}")
                        root = Path(directory).resolve()
                        directions = RUNNERS[entry["id"]](entry, root, args.base, binaries)
                        notes = root / "observations.txt"
                        if notes.is_file():
                            result["observations"] = notes.read_text(encoding="utf-8").splitlines()
                        if set(directions) != set(DIRECTIONS) or set(directions) != set(entry["directions"]):
                            raise ContractFailure("FA34: mandatory direction unobserved")
                    result.update(status="passed", directions=directions)
                except (ContractFailure, OSError, ValueError, subprocess.TimeoutExpired) as error:
                    result.update(status="failed", blockedDirections=entry["directions"], divergence=str(error))
                result["seconds"] = round(time.monotonic() - started, 2)
                results.append(result)
                print(f"{result['status']} {entry['id']} ({result['seconds']}s)", flush=True)
                if "divergence" in result:
                    print(result["divergence"], flush=True)
                for note in result.get("observations", []):
                    print(f"observation: {note}", flush=True)
        report.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
        print(report.relative_to(ROOT))
        return int(any(result["status"] != "passed" for result in results))
    except (ContractFailure, OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
