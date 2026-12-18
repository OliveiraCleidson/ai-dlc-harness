#!/usr/bin/env python3
"""Select and run regression suites from repository-relative paths."""

import argparse
from fnmatch import fnmatchcase
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tempfile
from time import monotonic


ROOT = Path(__file__).resolve().parent.parent
MAC_TESTS = "apps/macos/tests/"
APP = "apps/macos/AIDLC/"
SWIFT = ("policies", "process", "diagrams", "transcript", "documents", "storage", "conversation", "presentation-core")
GUI = ("onboarding", "codex-fixture", "workflow-fixture", "agent-context",
       "workspace-shell", "workspace-restore", "import-project", "project-upgrade", "process-journey")
PRESENTATION_GUI = (
    "rendering", "rendering:markdown", "rendering:question", "rendering:artifact", "rendering:composer", "rendering:toolApp",
    "interaction", "interaction:composer", "interaction:question", "interaction:toolApp", "visual", "visual:question",
)
SUITES = {
    "selector": ("selection",),
    "go": ("packages",),
    "swift": SWIFT,
    "cli": ("lifecycle", "import"),
    "contracts": ("chat", "project", "discovery", "files", "media"),
    "architecture": ("go", "swift", "cohesion"),
    "build": ("macos",),
    "gui": GUI,
    "presentation": ("replay", "performance", "mcp"),
    "presentation-gui": PRESENTATION_GUI,
}


def checks(layer, *names):
    return tuple((layer, name) for name in (names or SUITES[layer]))


ALL = tuple(check for layer in SUITES for check in checks(layer))
CLI = checks("cli")
BUILD = checks("build")
GUI_ALL = checks("gui")
SWIFT_ALL = checks("swift")
SELECTOR = checks("selector")
CONTRACTS = checks("contracts")
ARCHITECTURE = checks("architecture")

DOCS = ("docs/*", ".agents/*", "README.md", "CONTRIBUTING.md", "CHANGELOG.md",
        "AGENTS.md", "CLAUDE.md", "LICENSE", ".gitignore", "apps/macos/PresentationLab/README.md")

# Every matching rule contributes suites. Shared contracts can select multiple layers.
RULES = (
    (("scripts/verify_architecture.py", "scripts/test_verify_architecture.py", "scripts/verify_contracts.py",
      "scripts/check.py", ".github/workflows/checks.yml"), ARCHITECTURE),
    (("internal/*/*.go", "go.mod", "go.sum", "scripts/architecture/*"), checks("architecture", "go")),
    ((APP + "Conversations/ConversationRecovery.swift", APP + "Conversations/ComposerPolicy.swift",
      APP + "Conversations/ChatQuestions.swift", APP + "Conversations/ChatMarkdown.swift",
      APP + "Artifacts/ProjectDocumentLink.swift", APP + "App/AppTypography.swift",
      APP + "Workspace/WorkspaceButtonStyle.swift", APP + "Conversations/Presentation/ChatQuestionCard.swift",
      APP + "Conversations/Presentation/ChatMarkdownView.swift", APP + "Conversations/Presentation/MermaidDiagram.swift",
      APP + "Workflow/*", APP + "Artifacts/*", "contracts/architecture/*",
      "apps/macos/AIDLC.xcodeproj/*"), checks("architecture", "swift")),
    ((APP + "Conversations/ConversationViewModel.swift", APP + "Workspace/ProjectWorkspaceModel.swift"),
      checks("architecture", "cohesion")),
    (("contracts/aidlc-cli/history/sqlite/*", MAC_TESTS + "Contracts/ConversationHistoryRegression.swift"),
      checks("swift", "storage", "conversation")),

    (("contracts/aidlc-cli/manifest.json", "contracts/aidlc-cli/routes.json", "contracts/aidlc-cli/history/v1/*",
      "scripts/verify_contracts.py", "scripts/test_verify_contracts.py",
      "scripts/check.py", ".github/workflows/checks.yml",
      "cmd/aidlc/main.go", "go.mod", "go.sum", APP + "App/AIDLCHelper.swift"), CONTRACTS),
    ((MAC_TESTS + "Contracts/ChatContractRegression.swift", "internal/agents/chat_contract_test.go",
      "internal/agents/acp_contract_test.go", "internal/agents/content_contract_test.go",
      "internal/agents/question_limits_contract_test.go"), checks("contracts", "chat")),
    ((MAC_TESTS + "Contracts/LocalRoutesRegression.swift", MAC_TESTS + "Contracts/local-provider.py"),
     checks("contracts", "project", "discovery", "files", "media")),
    (("internal/agents/coordinator.go", "internal/agents/project_access.go",
      "internal/agents/*review*.go", "internal/agents/project_import*.go",
      "internal/workflow/*", "internal/harness/*", "internal/projectimport/*",
      APP + "Workspace/ProjectWorkspaceModel.swift", APP + "Projects/ProjectImport.swift", APP + "Workflow/*"),
     checks("contracts", "project")),
    (("internal/agents/discovery.go", APP + "Onboarding/AgentSetupService.swift",
      APP + "App/AIDLCApp.swift"), checks("contracts", "discovery")),
    (("internal/agents/diagram.go", "internal/workflow/workspace.go",
      APP + "Artifacts/*", MAC_TESTS + "excalidraw-fixture.py"), checks("contracts", "files")),
    (("internal/voice/*", "internal/agents/conversation_metadata.go", "internal/agents/chat_input_images.go",
      APP + "Conversations/ConversationMetadata.swift", APP + "Conversations/ElevenVoiceService.swift"),
     checks("contracts", "media")),
    ((MAC_TESTS + "Presentation/Contracts/*", MAC_TESTS + "Presentation/TransportFixture.swift",
      MAC_TESTS + "verify-headless.sh", MAC_TESTS + "codex-app-server-fixture.py",
      APP + "Conversations/Conversation*.swift", APP + "Conversations/ChatQuestions.swift",
      APP + "Conversations/ChatHistoryStore.swift", APP + "Conversations/ChatTranscript.swift",
      APP + "Conversations/ComposerPolicy.swift", "internal/agents/acp*.go",
      "internal/agents/chat*.go", "internal/agents/codex*.go"), checks("contracts", "chat")),
    (("internal/agents/acp_questions.go",), checks("swift", "conversation")),
    (("internal/harness/*contract_test.go",), checks("contracts", "project")),
    (("scripts/check.py", "scripts/test_check.py", ".github/workflows/checks.yml"), SELECTOR),
    ((APP + "*", "apps/macos/AIDLC.xcodeproj/*", "apps/macos/build-go-helper.sh", "apps/macos/package-release.sh",
      "apps/macos/distribution.entitlements", ".github/workflows/release.yml"), BUILD),
    (("apps/macos/AIDLC.xcodeproj/*", "apps/macos/build-go-helper.sh"), checks("gui", "onboarding")),
    ((APP + "App/*",), checks("gui", "onboarding", "workspace-shell", "workspace-restore")),
    ((APP + "App/AIDLCHelper.swift",), checks("swift", "conversation") + GUI_ALL),
    ((APP + "Conversations/ComposerPolicy.swift", APP + "Conversations/ConversationRecovery.swift"),
     checks("swift", "policies", "conversation")),
    ((APP + "Conversations/ChatTranscript.swift",), checks("swift", "transcript", "storage", "conversation")),
    ((APP + "Conversations/ChatMarkdown.swift", APP + "Artifacts/ProjectDocumentLink.swift"),
     checks("swift", "transcript", "documents", "presentation-core") + checks("presentation-gui", "rendering:markdown")),
    ((APP + "Conversations/Presentation/ChatMarkdownView.swift", APP + "Conversations/Presentation/ChatPresentationRows.swift",
      APP + "App/AppTypography.swift", APP + "Workspace/WorkspaceButtonStyle.swift"),
     checks("presentation-gui", "rendering", "visual") + checks("gui", "workflow-fixture", "workspace-shell")),
    ((APP + "Conversations/Presentation/MermaidDiagram.swift", APP + "Resources/Mermaid/*", MAC_TESTS + "MermaidRegression.swift"),
     checks("swift", "diagrams") + checks("presentation-gui", "rendering:markdown") + checks("build", "macos")),
    ((APP + "Conversations/Presentation/ChatQuestionCard.swift",),
     checks("presentation-gui", "rendering:question", "interaction:question", "visual:question") + checks("gui", "codex-fixture")),
    ((APP + "Conversations/ChatComposer.swift",), checks("presentation-gui", "rendering:composer", "interaction:composer")),
    ((APP + "Artifacts/ChatProjectArtifact.swift",), checks("presentation-gui", "rendering:artifact") +
     checks("swift", "documents")),
    ((APP + "Conversations/ConversationViewModel.swift", APP + "Conversations/ConversationRecovery.swift",
      APP + "Conversations/ConversationTransport.swift", APP + "Conversations/ConversationDiagnostics.swift"), checks("presentation", "replay")),
    ((APP + "Conversations/ChatTranscript.swift",), checks("presentation", "performance")),
    ((MAC_TESTS + "Presentation/PresentationScenarios.swift",),
     checks("swift", "presentation-core") + checks("presentation-gui", "rendering", "interaction")),
    ((MAC_TESTS + "Presentation/PresentationCoreRegression.swift",), checks("swift", "presentation-core")),
    ((MAC_TESTS + "Presentation/TransportFixture.swift",), checks("swift", "conversation") + checks("presentation", "replay")),
    ((MAC_TESTS + "Presentation/Contracts/*",),
     checks("swift", "conversation") + checks("go", "packages") + checks("gui", "codex-fixture")),
    ((APP + "Conversations/ChatQuestions.swift",), checks("swift", "presentation-core", "conversation", "storage") +
     checks("go", "packages") + checks("presentation", "replay") +
     checks("presentation-gui", "rendering:question", "interaction:question") + checks("gui", "codex-fixture")),
    ((APP + "Conversations/Presentation/ChatToolAppHost.swift",), checks("presentation-gui", "rendering:toolApp", "interaction:toolApp")),
    ((MAC_TESTS + "Presentation/References/*",), checks("presentation-gui", "visual")),
    (("apps/macos/PresentationLab/*", "apps/macos/AIDLC.xcodeproj/project.pbxproj", "scripts/aidlc-ui"),
     checks("presentation") + checks("presentation-gui", "rendering", "interaction", "visual")),
    (("scripts/presentation_mcp.py", MAC_TESTS + "Presentation/verify_mcp.py"), checks("presentation", "mcp")),
    (("apps/macos/AIDLC.xcodeproj/xcshareddata/xcschemes/PresentationLab.xcscheme",), checks("presentation", "replay")),
    ((APP + "Conversations/ChatHistoryStore.swift",), checks("swift", "storage", "conversation") +
     checks("gui", "workspace-restore", "import-project")),
    ((APP + "Conversations/ConversationIdentity.swift", APP + "Conversations/ConversationMetadata.swift",
      APP + "Conversations/ConversationTransport.swift", APP + "Conversations/ConversationViewModel.swift",
      APP + "Conversations/ConversationDiagnostics.swift",
      APP + "Onboarding/JourneyState.swift", APP + "Onboarding/AgentSetupService.swift"),
     checks("swift", "conversation")),
    ((APP + "Conversations/ConversationIdentity.swift", APP + "Conversations/ConversationTransport.swift",
      APP + "Conversations/ConversationViewModel.swift"),
     checks("gui", "codex-fixture", "workflow-fixture", "workspace-restore")),
    ((APP + "Conversations/ConversationMetadata.swift",), checks("gui", "workflow-fixture")),
    ((APP + "Conversations/ChatComposer.swift", APP + "Conversations/ChatConversationView.swift",
      APP + "Conversations/ChatScrollObserver.swift", APP + "Conversations/ConversationOptionsControls.swift"),
     checks("gui", "onboarding", "workspace-shell", "workflow-fixture", "codex-fixture")),
    ((APP + "Conversations/ElevenVoiceService.swift", APP + "Conversations/VoiceTurn.swift",
      APP + "Onboarding/*"), checks("gui", "onboarding")),
    ((APP + "Onboarding/AgentSetupService.swift", APP + "Onboarding/JourneyState.swift"),
     checks("gui", "agent-context")),
    ((APP + "Artifacts/ProjectDocumentLink.swift",), checks("swift", "policies", "documents")),
    ((APP + "Artifacts/ProjectDocumentLinkFilesystem.swift",), checks("swift", "documents")),
    ((APP + "Artifacts/*",), checks("gui", "workspace-shell")),
    ((APP + "Workspace/*",), checks("gui", "workspace-shell", "workspace-restore")),
    ((APP + "Workspace/ProjectWorkspace*.swift",), checks("gui", "workflow-fixture", "agent-context", "import-project")),
    ((APP + "Process/*", APP + "Workspace/ProjectFollowStage.swift", APP + "Workspace/ProjectReviewStage.swift",
      APP + "Workspace/ProjectOrientStage.swift", APP + "Workspace/ProjectWorkspace*.swift"), checks("gui", "process-journey")),
    ((APP + "Projects/*",), checks("gui", "workspace-shell", "import-project")),
    ((APP + "Workflow/*",), checks("gui", "workflow-fixture", "workspace-shell", "import-project")),
    (("cmd/aidlc/*", "go.mod", "go.sum", "internal/core/*"), CLI + BUILD + GUI_ALL),
    (("internal/workflow/*", "internal/harness/*"), CLI + BUILD +
     checks("gui", "workflow-fixture", "workspace-shell", "agent-context", "import-project")),
    (("internal/projectimport/*",), checks("cli", "import") + BUILD + checks("gui", "import-project")),
    (("internal/projectupgrade/*", "internal/projectlock/*", "internal/harness/upgrade.go", "internal/workflow/project_format.go",
      "internal/agents/upgrade.go", "internal/agents/update-project/*", APP + "Projects/ProjectImport.swift",
      APP + "Workspace/ProjectWorkspace*.swift"), checks("contracts", "project") + checks("gui", "project-upgrade")),
    (("internal/voice/*",), BUILD + checks("gui", "onboarding")),
    (("internal/agents/*",), BUILD),
    (("internal/agents/discovery.go",), checks("gui", "onboarding", "agent-context")),
    (("internal/agents/acp.go", "internal/agents/chat.go", "internal/agents/chat_turn.go",
      "internal/agents/coordinator.go", "internal/agents/project_access.go"),
     CLI + checks("gui", "onboarding", "workflow-fixture", "agent-context", "workspace-restore", "import-project")),
    (("internal/agents/codex_chat.go", "internal/agents/chat_models.go", "internal/agents/chat_context.go",
      "internal/agents/chat_artifacts.go", "internal/agents/chat_input_images.go", "internal/agents/chat_composer_skills.go"),
     checks("gui", "codex-fixture", "agent-context", "workspace-restore")),
    (("internal/agents/codex_chat.go", "internal/agents/plan_review.go"), CLI + checks("gui", "import-project")),
    (("internal/agents/chat_questions.go",), checks("swift", "conversation") + checks("gui", "codex-fixture")),
    (("internal/agents/conversation_metadata.go",), checks("gui", "workflow-fixture")),
    (("internal/agents/diagram.go",), checks("gui", "workspace-shell")),
    ((MAC_TESTS + "verify-headless.sh",), SWIFT_ALL + SELECTOR),
    ((MAC_TESTS + "ArchitectureCoreRegression.swift", MAC_TESTS + "WorkflowGateRegression.swift",
      APP + "Workflow/WorkflowGateCatalog.swift"), checks("swift", "policies")),
    ((MAC_TESTS + "ProcessRegression.swift", APP + "Process/ProcessMode.swift", APP + "Process/ProcessOverview.swift",
      APP + "Process/ProcessOverviewModel.swift", APP + "Process/PreparationOutline.swift",
      APP + "Process/ProcessMap.swift", APP + "Process/ProcessTimeline.swift", APP + "Process/ProcessReviewLens.swift",
      APP + "Process/ProcessDependencies.swift", APP + "Process/ProcessBoard.swift",
      APP + "Process/ReviewComments.swift", APP + "Process/ReviewCommentsModel.swift"),
     checks("swift", "process")),
    ((MAC_TESTS + "ChatTranscriptRegression.swift",), checks("swift", "transcript", "storage", "documents")),
    ((MAC_TESTS + "ConversationRegression.swift",), checks("swift", "conversation")),
    ((MAC_TESTS + "verify-onboarding.sh", MAC_TESTS + "OnboardingRegression.swift"), BUILD + GUI_ALL),
    ((MAC_TESTS + "verify-lifecycle.sh",), checks("cli", "lifecycle")),
    ((MAC_TESTS + "verify-import.sh",), checks("cli", "import")),
    ((MAC_TESTS + "codex-app-server-fixture.py",), CLI + checks("gui", "codex-fixture", "agent-context",
      "workspace-shell", "workspace-restore", "import-project")),
    ((MAC_TESTS + "kiro-fixture.py",), checks("cli", "lifecycle") + checks("gui", "onboarding",
      "workflow-fixture", "agent-context", "workspace-shell", "workspace-restore", "import-project", "process-journey")),
    ((MAC_TESTS + "slow-acp-fixture.py",), checks("gui", "onboarding", "workflow-fixture")),
    ((MAC_TESTS + "excalidraw-fixture.py",), checks("gui", "workspace-shell", "import-project")),
)


def output(*command):
    return subprocess.check_output(command, cwd=ROOT)


def paths_from_git(base, staged):
    # Disabling rename detection exposes both the old and new paths.
    diff = ["git", "diff", "--no-renames", "--name-only", "-z"]
    if staged:
        raw = output(*diff, "--cached", "--")
    elif base:
        merge_base = output("git", "merge-base", base, "HEAD").strip().decode()
        raw = output(*diff, merge_base, "HEAD", "--")
    else:
        raw = output(*diff, "HEAD", "--") + output("git", "ls-files", "-z", "--others", "--exclude-standard")
    return [os.fsdecode(path) for path in raw.split(b"\0") if path]


def is_go_path(path):
    return path in ("go.mod", "go.sum") or path.startswith(("cmd/", "internal/"))


def plan_for(paths, all_suites=False):
    plan = {}
    if all_suites:
        return {check: ["full verification"] for check in ALL}
    for path in sorted(set(paths)):
        if any(fnmatchcase(path, pattern) for pattern in DOCS):
            continue
        selected = {check for patterns, suites in RULES
                    if any(fnmatchcase(path, pattern) for pattern in patterns) for check in suites}
        if is_go_path(path):
            # A test-only change exercises its package and does not rebuild the app.
            if path.endswith("_test.go") or "/testdata/" in path:
                selected = {check for check in selected if check[0] == "contracts"} if path.endswith(("_contract_test.go", "/contract_test.go")) else set()
            selected.update(checks("go"))
        product_checks = {check for check in selected if check[0] not in ("architecture", "contracts")}
        if product_checks == set(BUILD) and path.startswith(APP + "Conversations/"):
            selected.update(checks("swift", "conversation") + checks("gui", "workspace-shell"))
        if product_checks == set(BUILD + checks("go")) and path.startswith("internal/agents/"):
            selected.update(CLI + checks("gui", "agent-context", "workspace-restore"))
        if not selected:
            # An unclassified change must not silently bypass verification.
            selected.update(ALL)
        for check in selected:
            plan.setdefault(check, []).append(path)
    return plan


def go_graph():
    raw = output("go", "list", "-json", "./...").decode()
    decoder = json.JSONDecoder()
    owners, consumers = {}, {}
    while raw.strip():
        raw = raw.lstrip()
        pkg, end = decoder.raw_decode(raw)
        raw = raw[end:]
        name = pkg["ImportPath"]
        owners[Path(pkg["Dir"]).relative_to(ROOT).as_posix()] = name
        for kind in ("Imports", "TestImports", "XTestImports"):
            for dependency in pkg.get(kind, ()):
                consumers.setdefault(dependency, set()).add(name)
    return owners, consumers


def affected_packages(paths, owners, consumers):
    direct, pending = set(), set()
    for path in paths:
        if path in ("go.mod", "go.sum") or not is_go_path(path):
            return ["./..."]
        parents = PurePosixPath(path).parents
        owner = next((owners[parent.as_posix()] for parent in parents if parent.as_posix() in owners), None)
        if not owner:
            return ["./..."]
        if path.endswith("_test.go") or "/testdata/" in path:
            direct.add(owner)
        else:
            pending.add(owner)
    affected = set()
    while pending:
        package = pending.pop()
        if package not in affected:
            affected.add(package)
            pending.update(consumers.get(package, ()))
    return sorted(direct | affected)


def selected_names(plan, layer):
    return [name for name in SUITES[layer] if (layer, name) in plan]


def run(*command, env=None):
    print("+", *command, flush=True)
    start = monotonic()
    try:
        subprocess.run(command, cwd=ROOT, env=env, check=True)
    finally:
        print(f"{Path(command[0]).name}: {monotonic() - start:.1f}s", flush=True)


def visual_profiles(scope, paths, include_reviewed=False):
    references = ROOT / MAC_TESTS / "Presentation/References"
    changed = [PurePosixPath(path).name for path in paths if path.startswith(MAC_TESTS + "Presentation/References/")]
    # Include both sides of a removal so a missing approved image or sidecar is reported by the CLI.
    candidates = set(changed)
    if include_reviewed or not changed:
        candidates.update(path.name for path in references.glob("*.json"))
    profiles = set()
    for file in candidates:
        match = re.fullmatch(r"([a-z][a-z0-9.-]+)-([0-9]+)-(light|dark)\.(?:json|png)", file)
        if match:
            scenario, width, theme = match.groups()
            if not scope or scenario.startswith(scope + "."):
                profiles.add((scenario, "--width", width, "--theme", theme))
    return sorted(profiles)


def run_presentation(plan, env):
    graphical = selected_names(plan, "presentation-gui")
    full_visual = "visual" in graphical and any(
        not path.startswith(MAC_TESTS + "Presentation/References/") for path in plan["presentation-gui", "visual"]
    )
    selected = selected_names(plan, "presentation") + graphical
    for name in selected:
        suite, _, scope = name.partition(":")
        if suite == "mcp":
            run(sys.executable, MAC_TESTS + "Presentation/verify_mcp.py", env=env)
        elif suite == "visual":
            if scope and full_visual:
                continue
            paths = plan["presentation-gui", name]
            profiles = visual_profiles(scope, paths, include_reviewed=full_visual)
            if not profiles:
                print(f"Visual comparison for {scope or 'the selected scenarios'} is pending reviewed reference captures.", flush=True)
            for profile in profiles:
                run("scripts/aidlc-ui", "test", "--suite", suite, *profile, env=env)
        else:
            if scope and suite in graphical:
                continue  # The unfiltered check already includes this scope.
            run("scripts/aidlc-ui", "test", "--suite", suite, *([scope] if scope else []), env=env)


def run_plan(plan, packages, *, base=None):
    # Selection honors the invoking Git index. Test fixtures use their own repositories.
    local_git_vars = set(output("git", "rev-parse", "--local-env-vars").decode().splitlines())
    env = {key: value for key, value in os.environ.items() if key not in local_git_vars}
    if ("selector", "selection") in plan:
        run(sys.executable, "scripts/test_check.py", env=env)
        run(sys.executable, "scripts/test_verify_contracts.py", env=env)
        run(sys.executable, "scripts/test_verify_architecture.py", env=env)
    if packages:
        run("go", "test", "-race", *packages, env=env)
        run("go", "vet", *packages, env=env)
    swift_suites = selected_names(plan, "swift")
    if swift_suites:
        run(MAC_TESTS + "verify-headless.sh", *swift_suites, env=env)
    cli_suites = selected_names(plan, "cli")
    if cli_suites:
        with tempfile.TemporaryDirectory(prefix="aidlc-cli-check-") as directory:
            helper = str(Path(directory) / "aidlc")
            run("go", "build", "-o", helper, "./cmd/aidlc", env=env)
            for name in cli_suites:
                run(MAC_TESTS + f"verify-{name}.sh", env={**env, "AIDLC_TEST_HELPER": helper})
    families = selected_names(plan, "contracts")
    if families:
        reference = ["--base", base] if base else []
        options = [value for family in families for value in ("--family", family)]
        run(sys.executable, "scripts/verify_contracts.py", *options, *reference, env=env)
    architecture = selected_names(plan, "architecture")
    if architecture:
        reference = ["--base", base] if base else []
        options = [value for suite in architecture for value in ("--suite", suite)]
        run(sys.executable, "scripts/verify_architecture.py", *options, *reference, env=env)
    run_presentation(plan, env)
    gui_suites = selected_names(plan, "gui")
    if gui_suites:
        run(MAC_TESTS + "verify-onboarding.sh", *(f"--{name}" for name in gui_suites), env=env)
    elif ("build", "macos") in plan:
        run(MAC_TESTS + "verify-onboarding.sh", "--build-only", env=env)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--all", action="store_true", help="select every deterministic suite")
    source.add_argument("--base", metavar="REF", help="compare committed HEAD against its merge base with REF")
    source.add_argument("--staged", action="store_true", help="select paths from the Git index")
    source.add_argument("--paths", nargs="+", metavar="PATH", help="select explicit repository-relative paths")
    parser.add_argument("--layer", action="append", choices=SUITES, help="restrict execution to this layer (repeatable)")
    parser.add_argument("--explain", action="store_true", help="print selected suites and reasons without running tests")
    parser.add_argument("--json", action="store_true", help="print the plan as JSON without running tests")
    args = parser.parse_args()
    if args.paths and any(PurePosixPath(path).is_absolute() or ".." in PurePosixPath(path).parts for path in args.paths):
        parser.error("--paths requires paths relative to the repository")
    paths = [] if args.all else args.paths or paths_from_git(args.base, args.staged)
    paths = [PurePosixPath(path).as_posix() for path in paths]
    plan = {check: reasons for check, reasons in plan_for(paths, args.all).items()
            if not args.layer or check[0] in args.layer}

    layers = {layer: selected_names(plan, layer) for layer in SUITES}
    if args.json:
        print(json.dumps({"layers": layers, "reasons": {"/".join(check): plan[check] for check in ALL if check in plan}},
                         ensure_ascii=True))
        return

    go_changes = plan.get(("go", "packages"), [])
    packages = []
    if go_changes:
        package_paths = [
            "internal/agents/chat_questions_test.go"
            if path == APP + "Conversations/ChatQuestions.swift" or path.startswith(MAC_TESTS + "Presentation/Contracts/")
            else path
            for path in go_changes
        ]
        if args.all or any(path in ("go.mod", "go.sum") or not is_go_path(path) for path in package_paths):
            packages = ["./..."]
        else:
            packages = affected_packages(package_paths, *go_graph())

    if not plan:
        print("No regression suites selected.")
    for check in ALL:
        if check in plan:
            print(f"{'/'.join(check)} <- {', '.join(plan[check])}", flush=True)
    if packages:
        print("Go packages:", ", ".join(packages), flush=True)
    if not args.explain and plan:
        if sys.platform != "darwin" and any(layers[layer] for layer in ("swift", "cli", "contracts", "build", "gui", "presentation", "presentation-gui")):
            parser.error("selected suites require macOS; use --layer go or run the full selection on macOS")
        if sys.platform != "darwin" and any(suite in layers["architecture"] for suite in ("swift", "cohesion")):
            parser.error("Swift architecture checks require macOS")
        run_plan(plan, packages, base=args.base)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode if error.returncode > 0 else 1)
