import sys
import unittest

sys.dont_write_bytecode = True
from verify_architecture import forbidden_routes, state_matrix, swift_effects, write_crossings


class ArchitectureChecks(unittest.TestCase):
    def test_import_paths_exclude_test_imports_and_report_transitive_edges(self):
        prefix = "aidlc/internal/"
        packages = [{"ImportPath": prefix + name, "Imports": []}
                    for name in ("workflow", "harness", "projectimport", "agents", "core", "projectupgrade")]
        workflow, harness, _, _, core, _ = packages
        workflow["TestImports"] = [prefix + "agents"]
        harness["Imports"] = [prefix + "workflow"]
        self.assertEqual(list(forbidden_routes(packages)), [])
        workflow["Imports"] = [prefix + "core"]
        core["Imports"] = [prefix + "agents"]
        self.assertIn("FA01 production dependency: " + " → ".join(prefix + name for name in
                      ("workflow", "core", "agents")), forbidden_routes(packages))

    def test_swift_effects_report_resolved_symbols_only(self):
        sample = '''
        (member_ref_expr location=Policy.swift:5:10 decl="Foundation.(file).Date.now"
        (declref_expr location=Policy.swift:6:10 decl="Foundation.(file).URL.init(fileURLWithPath:)"
        (string_literal_expr location=Policy.swift:7:10 value="UUID()"
        (declref_expr location=Policy.swift:8:10 decl="Foundation.(file).UUID.init()"
        (declref_expr location=Policy.swift:9:10 decl="Foundation.(file).Process.init()"
        (declref_expr location=Policy.swift:10:10 decl="Foundation.(file).Data extension.init(contentsOf:options:)"
        (member_ref_expr location=Policy.swift:11:10 decl="Local.(file).Date.now"
        '''
        findings = swift_effects(sample)
        self.assertEqual(len(findings), 4)
        self.assertTrue(any("Date.now" in finding for finding in findings))

    def test_fa13_identifies_direct_writes_and_ignores_dispatch(self):
        sample = '''
    (func_decl range=[Example.swift:5:1 - line:7:1] "change()" interface_type="(Example) -> () -> ()"
      (assign_expr
        (member_ref_expr type="@lvalue String" location=Example.swift:5:8 decl="Test.(file).Example.queue@Example.swift:1:1"
        (load_expr
          (member_ref_expr type="@lvalue String" location=Example.swift:5:15 decl="Test.(file).Example.label@Example.swift:2:1"
      (assign_expr
        (member_ref_expr type="@lvalue String" location=Example.swift:6:8 decl="Test.(file).Example.label@Example.swift:2:1"
    (func_decl range=[Example.swift:8:1 - line:8:20] "forward()" interface_type="(Example) -> () -> ()"
      (declref_expr decl="Test.(file).Example.change"
        '''
        reports = {"Example": state_matrix(sample, "Example", {"composer": "queue", "metadata": "label"})}
        methods = reports["Example"]["methods"]
        self.assertEqual(set(methods), {"change()"})
        self.assertEqual(methods["change()"]["reads"], ["label"])
        self.assertEqual(write_crossings(reports, {}), [{"model": "Example", "method": "change()",
                         "groups": ["composer", "metadata"], "properties": ["label", "queue"]}])
        self.assertEqual(write_crossings(reports, reports), [])


if __name__ == "__main__":
    unittest.main()
