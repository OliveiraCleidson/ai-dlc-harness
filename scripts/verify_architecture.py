#!/usr/bin/env python3
"""Check architectural boundaries using production imports and resolved Swift symbols."""
import argparse
from collections import deque
import io
import json
from pathlib import Path
import platform
import re
import shlex
import sys
import tarfile
import tempfile
import time

sys.dont_write_bytecode = True
from verify_contracts import ContractFailure, ROOT, execute

APP = Path("apps/macos/AIDLC")
CONVERSATIONS = APP / "Conversations"
POLICIES = [CONVERSATIONS / f"{name}.swift" for name in ("ConversationRecovery", "ComposerPolicy", "ChatQuestions")] + [
    APP / "Workflow/WorkflowGateCatalog.swift", APP / "Process/ProcessOverview.swift", APP / "Process/ProcessMode.swift",
    APP / "Process/PreparationOutline.swift", APP / "Process/ProcessMap.swift",
    APP / "Process/ProcessTimeline.swift", APP / "Process/ProcessReviewLens.swift",
    APP / "Process/ProcessDependencies.swift", APP / "Process/ProcessBoard.swift",
    APP / "Process/ReviewComments.swift"]
QUESTION = [CONVERSATIONS / "Presentation/ChatQuestionCard.swift", CONVERSATIONS / "ChatQuestions.swift",
            APP / "App/AppTypography.swift", APP / "Workspace/WorkspaceButtonStyle.swift"]
MARKDOWN = [CONVERSATIONS / "Presentation/ChatMarkdownView.swift", CONVERSATIONS / "Presentation/MermaidDiagram.swift",
            CONVERSATIONS / "ChatMarkdown.swift",
            APP / "Artifacts/ProjectDocumentLink.swift", APP / "App/AppTypography.swift"]
MODELS = {
    "Conversations/ConversationViewModel.swift": {
        "composition": "draft draftDetails composerFeedback queue heldQueue queueInFlight sendAfterStop submittedDraft steering",
        "transcript": "transcript completedTurn",
        "question": "question permissions questionReceipts questionError questionExpiresAt questionDeadline "
                    "pendingQuestionID unsavedQuestionReceipts closedQuestionIDs",
        "metadata": "titleOverride suggestions metadataTask metadataToken titleRequested suggestionsRequestedFor workflow",
        "session": "connection target remoteTurn recovery recoveryTask expectedResumeID capabilities contextUsage "
                   "projectConnectionAllowed optionsForNextTurn pendingOption diagnostics detail stopping",
        "history": "history historyError persistedConversationID persistedTranscriptRevision checkpoint conversationID drafts",
    },
    "Workspace/ProjectWorkspaceModel.swift": {
        "navigation": "state.selection tabs hydratedChatProject restoringChatFocus chatContextConfirmed",
        "catalog": "state.projects state.registeringProject state.creatingProject state.movingProjectFolder "
                   "state.registrationError state.projectCreationError state.projectManagementError loadingProjects",
        "workflow": "state.progress state.errors state.loading profiles decisions reviewTasks refreshAgain",
        "import": "importFlow importTask",
        "conversation": "projectAgent availability conversationHistoryError",
    },
}

EXCEPTIONS = Path("contracts/architecture/swift-exceptions.json")
BOUNDARY_SYMBOL = re.compile(
    r'(?:bind|decl)="[^"\n]*?\.\(file\)\.'
    r'(ConversationViewModel|ChatHistoryStore|ChatTranscript|ProcessACPTransport|ConversationTarget|ChatToolAppHost)\b'
)
AST_LIMIT = 48 * 1024 * 1024
REPRODUCE = "python3 scripts/verify_architecture.py"
FILE_POSITION = re.compile(r'location=(\S+\.swift:\d+:\d+)')
DECLARATION = re.compile(r'\bdecl="([^"@\[]+)')
METHOD = re.compile(r'\(func_decl .*?\] "([^"]+)" interface_type=')
SWIFT_EFFECT = re.compile(
    r'^(?:Foundation(?:Essentials)?|_Concurrency|Swift|Darwin|SQLite3)\.\(file\)\.'
    r'(?:Date\.(?:now|init\(\))|UUID\.init\(\)|'
    r'(?:ContinuousClock|SuspendingClock)(?: extension)?\.now|'
    r'(?:FileManager|FileHandle|Process|URLSession|UserDefaults|DistributedNotificationCenter)\.|'
    r'Data(?: extension)?\.(?:init\(contentsOf:|write\(to:)|'
    r'URL(?: extension)?\.(?:resourceValues|resolvingSymlinksInPath|checkResourceIsReachable)|'
    r'(?:Double|Float|Int|UInt|Bool)(?: extension)?\.random|'
    r'(?:sqlite3_|fopen|open\(|read\(|write\(|getenv))'
)


def json_stream(data):
    decoder = json.JSONDecoder()
    stream = data.decode()
    position = 0
    while position < len(stream):
        while position < len(stream) and stream[position].isspace():
            position += 1
        if position == len(stream):
            break
        package, position = decoder.raw_decode(stream, position)
        yield package


def forbidden_routes(packages):
    prefix = "aidlc/internal/"
    paths = {prefix + key: {prefix + target for target in value} for key, value in {
        "workflow": {"agents", "harness", "projectimport", "projectupgrade"},
        "harness": {"projectimport", "projectupgrade", "agents"},
        "projectimport": {"harness", "agents", "projectupgrade"},
        "projectupgrade": {"agents"},
    }.items()}
    graph = {package["ImportPath"]: package.get("Imports", []) for package in packages}
    for origin, forbidden in paths.items():
        if origin not in graph:
            raise ContractFailure(f"FA01 incomplete: missing production package {origin}")
        seen = {origin}
        routes = deque([[origin]])
        while routes:
            path = routes.popleft()
            for target in sorted(graph[path[-1]]):
                if target in seen or target not in graph:
                    continue
                next_path = [*path, target]
                if target in forbidden:
                    yield "FA01 production dependency: " + " → ".join(next_path)
                seen.add(target)
                routes.append(next_path)


def swift_effects(ast):
    matches = set()
    for line in ast.splitlines():
        position = FILE_POSITION.search(line)
        ref = DECLARATION.search(line)
        if position and ref and SWIFT_EFFECT.match(ref[1]):
            matches.add(f"FA15 {position[1]}: direct effect {ref[1].strip()}")
    return sorted(matches)


def swift_command():
    sdk = execute(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).decode().strip()
    return ["xcrun", "swiftc", "-swift-version", "6", "-sdk", sdk,
            "-target", f"{platform.machine()}-apple-macosx13.0"]


def check_go():
    packages = json_stream(execute(["go", "list", "-json", "./..."], output_limit=4 * 1024 * 1024))
    findings = list(forbidden_routes(packages))
    try:
        execute(["go", "test", "-count=1", "./scripts/architecture"])
    except ContractFailure as error:
        findings.append(str(error))
    return findings


def primary_ast(compiler, primary, source_root, *, plugins=()):
    paths = sorted(source_root.rglob("*.swift"))
    return execute([*compiler[:2], "-frontend", "-dump-ast", *compiler[2:], *plugins,
                    "-primary-file", str(primary), *map(str, (path for path in paths if path != primary))],
                   output_limit=AST_LIMIT).decode()


def swift_plugin_flags(compiler, source):
    # The frontend does not discover Apple's bundled macro plugins on its own.
    invocation = shlex.split(execute([*compiler, "-###", "-typecheck", str(source)]).decode())
    return [argument for index, flag in enumerate(invocation[:-1])
            if flag in ("-plugin-path", "-external-plugin-path") for argument in (flag, invocation[index + 1])]


def boundary_edges(ast, source):
    return {(source, symbol) for symbol in BOUNDARY_SYMBOL.findall(ast)}


def swift_boundaries(compiler):
    config = json.loads((ROOT / EXCEPTIONS).read_bytes())
    if not config.get("revision") or not config.get("owner"):
        raise ContractFailure("FA05 Swift exceptions require an owner and originating revision")
    existing = set()
    for entry in config["exceptions"]:
        if not entry["reason"] or not entry["removeWhen"]:
            raise ContractFailure("FA05 Swift exceptions require a reason and removal condition")
        for symbol in entry["symbols"]:
            edge = entry["origin"], symbol
            if edge in existing:
                raise ContractFailure(f"FA05 duplicate exception {edge}")
            existing.add(edge)
    sources = [path for area in ("Workflow", "Artifacts", "Process") for path in sorted((ROOT / APP / area).glob("*.swift"))]
    plugins = swift_plugin_flags(compiler, sources[0])
    observed = set()
    for path in sources:
        ast = primary_ast(compiler, path, ROOT / APP, plugins=plugins)
        observed.update(boundary_edges(ast, str(path.relative_to(ROOT / APP))))
    findings = [f"FA05 forbidden dependency: {source} → {symbol}" for source, symbol in sorted(observed - existing)]
    known = [f"FA05 existing dependency: {source} → {symbol}" for source, symbol in sorted(observed & existing)]
    known.extend(f"FA05 removal candidate: {source} → {symbol}" for source, symbol in sorted(existing - observed))
    return findings, known


def check_swift():
    compiler = swift_command()
    findings = []
    known = []
    for name, sources, component, dependency in [
        ("question", QUESTION, "ChatQuestionCard", "ConversationViewModel"),
        ("markdown", MARKDOWN, "ChatMarkdownView", "ChatHistoryStore"),
    ]:
        try:
            execute([*compiler, "-typecheck", *map(str, sources)])
            with tempfile.TemporaryDirectory(prefix="aidlc-boundary-") as directory:
                sample = Path(directory) / "Forbidden.swift"
                sample.write_text(f"extension {component} {{ var forbiddenProbe: {dependency}? {{ nil }} }}\n")
                try:
                    execute([*compiler, "-typecheck", *map(str, sources), str(sample)])
                except ContractFailure as error:
                    if f"cannot find type '{dependency}' in scope" not in str(error):
                        findings.append(f"FA05 {name}: unrelated failure in dependency control: {error}")
                else:
                    findings.append(f"FA05 {name}: minimal build accepted {dependency}")
        except ContractFailure as error:
            findings.append(f"FA05 {name} minimal component build: {error}")

    try:
        ast = execute([*compiler, "-dump-ast", *map(str, POLICIES)], output_limit=AST_LIMIT).decode()
        if not all(path.name in ast for path in POLICIES):
            raise ContractFailure("expected resolved AST for all declared Swift policy sources")
        findings.extend(swift_effects(ast))
    except ContractFailure as error:
        findings.append(f"FA01 / FA15 Swift policy scope incomplete: {error}")
    try:
        violations, existing = swift_boundaries(compiler)
        findings.extend(violations)
        known.extend(existing)
    except ContractFailure as error:
        findings.append(f"FA05 Swift boundaries incomplete: {error}")
    return findings, known


def state_matrix(ast, model, groups):
    properties = {name: group for group, names in groups.items() for name in names.split()}
    methods = {}
    stack = []
    active = None
    skipped = 0
    for line in ast.splitlines():
        if not line.lstrip().startswith("("):
            continue
        indent = len(line) - len(line.lstrip())
        while stack and stack[-1][0] >= indent:
            stack.pop()
        if active and indent <= active[0]:
            active = None
        method = METHOD.search(line)
        if method and indent == 4 and (f'({model}) ->' in line or f'(inout {model}) ->' in line):
            active = indent, method[1]
            methods[method[1]] = {"reads": set(), "writes": set()}
        if active and "(member_ref_expr" in line and FILE_POSITION.search(line):
            ref = DECLARATION.search(line)
            if ref is None:
                skipped += 1
            else:
                member = ref[1].partition(f".(file).{model}.")[2].strip()
                if member.startswith("State."):
                    member = "state." + member.removeprefix("State.")
                if member in properties:
                    mutating = 'type="@lvalue ' in line and not any(tag == "load_expr" for _, tag in stack)
                    methods[active[1]]["writes" if mutating else "reads"].add(member)
        node = line.lstrip()[1:].split(maxsplit=1)[0].rstrip(")")
        stack.append((indent, node))
    accesses = {}
    for method, modes in sorted(methods.items()):
        if not any(modes.values()):
            continue
        accesses[method] = {mode: sorted(members) for mode, members in modes.items()}
        accesses[method]["writeGroups"] = sorted({properties[member] for member in modes["writes"]})
    return {"methods": accesses, "unresolvedMemberReferences": skipped}


def model_asts(source_root):
    compiler = swift_command()
    for relative, groups in MODELS.items():
        primary = source_root / relative
        ast = primary_ast(compiler, primary, source_root)
        model = primary.stem
        matrix = state_matrix(ast, model, groups)
        if not matrix["methods"]:
            raise ContractFailure(f"FA13 unresolved state references for {model}")
        yield model, matrix


def write_crossings(current, before):
    crossings = []
    for model, scope in current.items():
        for method, record in scope["methods"].items():
            groups = record["writeGroups"]
            original = before.get(model, {}).get("methods", {}).get(method, {})
            if len(groups) >= 2 and (groups != original.get("writeGroups") or record["writes"] != original.get("writes")):
                crossings.append({"model": model, "method": method, "groups": groups, "properties": record["writes"]})
    return crossings


def check_cohesion(base):
    current = dict(model_asts(ROOT / APP))
    revision = None
    previous = {}
    if base:
        revision = execute(["git", "merge-base", "HEAD", base]).decode().strip()
        archive = execute(["git", "archive", revision, str(APP)], output_limit=4 * 1024 * 1024)
        with tempfile.TemporaryDirectory(prefix="aidlc-architecture-") as directory:
            target = Path(directory)
            with tarfile.open(fileobj=io.BytesIO(archive)) as source:
                for entry in source:
                    path = (target / entry.name).resolve()
                    if entry.isfile() and path.is_relative_to(target.resolve()) and path.suffix == ".swift":
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_bytes(source.extractfile(entry).read())
            previous = dict(model_asts(target / APP))
    return {"comparison": revision, "models": current, "crossings": write_crossings(current, previous),
            "scope": "Direct resolved accesses to the listed state properties. Calls, initializers and unlisted state are outside this metric."}


SUITES = {"go": ("FA01", "FA15"), "swift": ("FA01", "FA05", "FA15"), "cohesion": ("FA13",)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=SUITES, action="append")
    parser.add_argument("--base")
    args = parser.parse_args()
    results = []
    revision = execute(["git", "rev-parse", "HEAD"]).decode().strip()
    for suite in args.suite or SUITES:
        started = time.monotonic()
        result = {"suite": suite, "functions": SUITES[suite], "revision": revision,
                  "reproduce": f"{REPRODUCE} --suite {suite}"}
        try:
            if suite == "cohesion":
                result.update(status="advisory", **check_cohesion(args.base))
            else:
                findings, known = (check_go(), []) if suite == "go" else check_swift()
                result.update(status="failed" if findings else "passed", findings=findings, existing=known)
        except (ContractFailure, OSError, ValueError) as error:
            result.update(status="incomplete", findings=[str(error)])
        result["seconds"] = round(time.monotonic() - started, 2)
        results.append(result)
        print(f"{result['status']} architecture/{suite} ({result['seconds']}s)", flush=True)
        for finding in [*result.get("findings", ()), *result.get("existing", ())]:
            print(finding, flush=True)
    artifacts = ROOT / ".build/fitness"
    artifacts.mkdir(parents=True, exist_ok=True)
    report = Path(tempfile.mkdtemp(prefix="architecture-", dir=artifacts)) / "report.json"
    report.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    print(report.relative_to(ROOT))
    return int(any(result["status"] in ("failed", "incomplete") and result["suite"] != "cohesion" for result in results))


if __name__ == "__main__":
    raise SystemExit(main())
