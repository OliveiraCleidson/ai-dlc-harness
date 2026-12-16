import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


# Load the CLI without creating tracked workspace artifacts such as __pycache__.
sys.dont_write_bytecode = True
CHECK = Path(__file__).with_name("check.py")
spec = importlib.util.spec_from_file_location("aidlc_check", CHECK)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class TestSelection(unittest.TestCase):
    def test_documentation_does_not_trigger_product_checks(self):
        self.assertEqual(check.plan_for(["README.md", "docs/orca-chat-composer.md", "AGENTS.md"]), {})

    def test_embedded_markdown_selects_go_and_workflow_contracts(self):
        asset = "internal/workflow/assets/skills/working-backwards/SKILL.md"
        selection = check.plan_for([asset])
        self.assertEqual(selection["go", "packages"], [asset])
        self.assertIn(("cli", "lifecycle"), selection)
        self.assertIn(("gui", "workflow-fixture"), selection)

    def test_composer_policy_and_editor_have_distinct_layers(self):
        policy = "apps/macos/AIDLC/Conversations/ComposerPolicy.swift"
        ui = "apps/macos/AIDLC/Conversations/ChatComposer.swift"
        pure = check.plan_for([policy])
        self.assertIn(("swift", "policies"), pure)
        self.assertFalse(check.selected_names(pure, "gui"))
        editor = check.plan_for([ui])
        self.assertIn(("gui", "workspace-shell"), editor)
        self.assertNotIn(("gui", "import-project"), editor)
        self.assertFalse(check.selected_names(editor, "go"))

    def test_shared_transport_and_fixtures_select_consumers(self):
        transport = check.plan_for(["internal/agents/acp.go"])
        self.assertIn(("cli", "lifecycle"), transport)
        self.assertIn(("gui", "workspace-restore"), transport)
        self.assertNotIn(("gui", "codex-fixture"), transport)
        fixture = check.plan_for(["apps/macos/tests/codex-app-server-fixture.py"])
        self.assertIn(("gui", "codex-fixture"), fixture)
        self.assertIn(("cli", "import"), fixture)
        self.assertNotIn(("gui", "onboarding"), fixture)

    def test_presentation_layers_follow_source_and_fixture_boundaries(self):
        shared = check.plan_for(["apps/macos/AIDLC/Conversations/Presentation/ChatMarkdownView.swift"])
        self.assertIn(("build", "macos"), shared)
        self.assertIn(("presentation-gui", "rendering"), shared)
        fixture = check.plan_for(["apps/macos/tests/Presentation/PresentationScenarios.swift"])
        self.assertIn(("swift", "presentation-core"), fixture)
        self.assertNotIn(("build", "macos"), fixture)
        baseline = check.plan_for(["apps/macos/tests/Presentation/References/sample.png"])
        self.assertEqual(set(baseline), {("presentation-gui", "visual")})
        xcode = check.plan_for(["apps/macos/AIDLC.xcodeproj/project.pbxproj"])
        self.assertIn(("presentation", "replay"), xcode)
        go = check.plan_for(["internal/agents/acp.go"])
        self.assertFalse(check.selected_names(go, "presentation"))

    def test_deleted_or_unrecognized_path_fails_toward_coverage(self):
        self.assertEqual(set(check.plan_for(["some/unclassified.file"])), set(check.ALL))

    def test_question_cards_run_question_checks_and_the_codex_fixture(self):
        source = "apps/macos/AIDLC/Conversations/Presentation/ChatQuestionCard.swift"
        plan = check.plan_for([source])
        self.assertEqual(check.selected_names(plan, "presentation-gui"),
                         ["rendering:question", "interaction:question", "visual:question"])
        self.assertEqual(check.selected_names(plan, "gui"), ["codex-fixture"])
        with patch.object(check, "run") as runner, patch.object(check, "visual_profiles", return_value=[
            ("question.multiple", "--width", "340", "--theme", "dark"),
        ]) as visual:
            check.run_plan(plan, [])
        visual.assert_called_once_with("question", [source], include_reviewed=False)
        self.assertEqual([call.args for call in runner.call_args_list], [
            (sys.executable, "scripts/verify_architecture.py", "--suite", "swift"),
            ("scripts/aidlc-ui", "test", "--suite", "rendering", "question"),
            ("scripts/aidlc-ui", "test", "--suite", "interaction", "question"),
            ("scripts/aidlc-ui", "test", "--suite", "visual", "question.multiple", "--width", "340", "--theme", "dark"),
            ("apps/macos/tests/verify-onboarding.sh", "--codex-fixture"),
        ])

    def test_visual_selection_keeps_the_exact_profile_for_a_removed_reference(self):
        path = "apps/macos/tests/Presentation/References/question.multiple-680-dark.png"
        self.assertEqual(check.visual_profiles("", [path]),
                         [("question.multiple", "--width", "680", "--theme", "dark")])
        self.assertEqual(check.visual_profiles("markdown", [path]), [])

    def test_question_contract_selects_go_and_swift(self):
        contract = "apps/macos/tests/Presentation/Contracts/codex-question-v1.json"
        plan = check.plan_for([contract])
        self.assertEqual(check.selected_names(plan, "go"), ["packages"])
        self.assertEqual(check.selected_names(plan, "contracts"), ["chat"])
        self.assertEqual(check.selected_names(plan, "swift"), ["conversation"])
        self.assertEqual(check.selected_names(plan, "gui"), ["codex-fixture"])

    def test_fitness_follows_both_sides_of_the_contract(self):
        self.assertEqual(check.selected_names(check.plan_for(["internal/agents/acp_questions.go"]), "contracts"), ["chat"])
        self.assertIn(("swift", "conversation"), check.plan_for(["internal/agents/acp_questions.go"]))
        swift_source = "apps/macos/AIDLC/Conversations/ConversationTransport.swift"
        self.assertEqual(check.selected_names(check.plan_for([swift_source]), "contracts"), ["chat"])
        self.assertEqual(check.selected_names(check.plan_for(["internal/voice/contract_test.go"]), "contracts"), ["media"])
        shared = ["contracts/aidlc-cli/manifest.json", "contracts/aidlc-cli/history/v1/chat.question.json"]
        self.assertEqual(check.selected_names(check.plan_for(shared), "contracts"), list(check.SUITES["contracts"]))
        self.assertIn(("architecture", "swift"), check.plan_for(["contracts/architecture/swift-exceptions.json"]))

    def test_ci_rejects_a_missing_required_macos_job(self):
        workflow = (check.ROOT / ".github/workflows/checks.yml").read_text()
        step = workflow.split("- name: Check the selected jobs completed\n", 1)[1].split("run: |\n", 1)[1]
        script = "\n".join(line.removeprefix("          ") for line in step.splitlines())
        for required, result, expected in [
            ("true", "skipped", 1), ("true", "failure", 1), ("true", "success", 0),
            ("false", "skipped", 0), ("", "skipped", 1),
        ]:
            with self.subTest(required=required, result=result):
                env = {**os.environ, "MACOS_REQUIRED": required, "MACOS_RESULT": result, "SELECTION_RESULT": "success"}
                status = subprocess.run(["sh", "-ec", script], env=env, capture_output=True).returncode
                self.assertEqual(status, expected)

    def test_full_plan_contains_all_fixture_suites(self):
        self.assertEqual(set(check.plan_for([], all_suites=True)), set(check.ALL))
        self.assertNotIn("workflow-real", check.GUI)
        self.assertNotIn("codex-real", check.GUI)

    def test_go_reverse_dependencies_and_test_only_changes(self):
        owners = {"internal/workflow": "workflow", "internal/harness": "harness",
                  "internal/agents": "agents", "internal/voice": "voice", "cmd/aidlc": "cli"}
        imports = {"workflow": {"harness", "agents"}, "harness": {"agents"}, "agents": {"cli"}, "voice": {"cli"}}
        self.assertEqual(check.affected_packages(["internal/workflow/assets/skills/sample.md"], owners, imports),
                         ["agents", "cli", "harness", "workflow"])
        self.assertEqual(check.affected_packages(["internal/voice/elevenlabs.go"], owners, imports), ["cli", "voice"])
        self.assertEqual(check.affected_packages(["internal/workflow/workflow_test.go"], owners, imports), ["workflow"])
        self.assertEqual(check.affected_packages(["internal/deleted/foo.go"], owners, imports), ["./..."])
        self.assertEqual(check.affected_packages(["go.mod"], owners, imports), ["./..."])

    def test_diff_keeps_both_paths_of_renames_and_filenames_with_spaces(self):
        old = b"apps/macos/AIDLC/Conversations/ChatComposer.swift"
        new = b"docs/old composer.md"
        with patch.object(check, "output", return_value=old + b"\0" + new + b"\0") as git:
            paths = check.paths_from_git(None, True)
        git.assert_called_once_with("git", "diff", "--no-renames", "--name-only", "-z", "--cached", "--")
        self.assertEqual(paths, [old.decode(), new.decode()])
        self.assertIn(("gui", "workspace-shell"), check.plan_for(paths))

    def test_docs_only_cli_has_no_selected_layers(self):
        result = subprocess.check_output([sys.executable, str(CHECK), "--paths", "docs/README.md", "--json"])
        self.assertFalse(any(json.loads(result)["layers"].values()))

    def test_committed_base_and_staged_diff_report_both_rename_paths(self):
        # Git exports repository-specific variables to hooks. Keep fixture
        # commits and index mutations confined to this temporary repository.
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, env, clear=True):
            root = Path(directory)

            def git(*args):
                subprocess.run(
                    ["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
                     "-c", "core.hooksPath=/dev/null", *args], cwd=root, check=True,
                )

            git("init", "-q")
            old, new = "old path.go", "new path.go"
            (root / old).write_text("package sample\n")
            git("add", old)
            git("commit", "-qm", "Baseline")
            git("tag", "baseline")
            git("mv", old, new)
            with patch.object(check, "ROOT", root):
                self.assertEqual(check.paths_from_git("baseline", False), [])
                self.assertCountEqual(check.paths_from_git(None, True), [old, new])
                git("commit", "-qm", "Rename")
                self.assertCountEqual(check.paths_from_git("baseline", False), [old, new])

    def test_grouped_execution_reuses_builds_and_preserves_scenario_selection(self):
        suites = dict.fromkeys([("cli", "lifecycle"), ("cli", "import"), ("build", "macos"),
                                ("gui", "workspace-shell"), ("gui", "workspace-restore")], ["fixture change"])
        with patch.object(check, "run") as runner, patch.dict(os.environ, {"GIT_INDEX_FILE": "/fixture/other-index"}):
            check.run_plan(suites, [])
        build, lifecycle, imports, gui = runner.call_args_list
        helper = build.args[3]
        self.assertEqual(build.args, ("go", "build", "-o", helper, "./cmd/aidlc"))
        self.assertEqual(lifecycle.kwargs["env"]["AIDLC_TEST_HELPER"], helper)
        self.assertEqual(imports.kwargs["env"]["AIDLC_TEST_HELPER"], helper)
        self.assertNotIn("GIT_INDEX_FILE", lifecycle.kwargs["env"])
        self.assertEqual(gui.args, ("apps/macos/tests/verify-onboarding.sh", "--workspace-shell", "--workspace-restore"))

    def test_gui_runner_builds_once_and_keeps_running_after_a_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            tools = Path(directory)
            trace = tools / "trace"
            commands = {
                "xcodebuild": '#!/bin/sh\nprintf "build\\n" >> "$AIDLC_TEST_TRACE"\n',
                "swiftc": """#!/bin/sh
printf "compile\\n" >> "$AIDLC_TEST_TRACE"
for destination do :; done
cat > "$destination" <<'STUB'
#!/bin/sh
printf "scenario:%s\\n" "$3" >> "$AIDLC_TEST_TRACE"
[ "$3" != "workspace-shell" ]
STUB
chmod +x "$destination"
""",
            }
            for name, source in commands.items():
                executable = tools / name
                executable.write_text(source)
                executable.chmod(0o700)
            env = {**os.environ, "PATH": f"{tools}{os.pathsep}{os.environ['PATH']}",
                   "AIDLC_TEST_TRACE": str(trace)}
            runner = check.ROOT / "apps/macos/tests/verify-onboarding.sh"
            result = subprocess.run([str(runner), "--workspace-shell", "--workspace-restore"],
                                    capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("Failed GUI scenarios: workspace-shell", result.stderr)
            self.assertEqual(trace.read_text().splitlines(),
                             ["build", "compile", "scenario:workspace-shell", "scenario:workspace-restore"])
            trace.write_text("")
            subprocess.run([str(runner), "--build-only"], check=True, env=env)
            self.assertEqual(trace.read_text().splitlines(), ["build"])


if __name__ == "__main__":
    unittest.main()
