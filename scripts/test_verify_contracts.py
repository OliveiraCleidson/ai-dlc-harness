import json
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True
from verify_contracts import compare, execute, ContractFailure, HISTORY, ROOT, load_catalog


class ContractChecks(unittest.TestCase):
    def test_catalog_has_both_question_flows(self):
        self.assertTrue({"chat.question.v1", "chat.codex-question.v1"}.issubset(
            entry["id"] for entry in load_catalog()))

    def test_different_valid_value_is_detected(self):
        expected = {"answers": {"format": {"answers": ["Curto"]}}}
        actual = {"answers": {"format": {"answers": ["Completo"]}}}
        self.assertEqual(compare(expected, actual), "$.answers.format.answers[0]: expected 'Curto', got 'Completo'")

    def test_coordinated_rename_is_detected_against_independent_reference(self):
        records = json.loads((ROOT / HISTORY).read_text())["records"]
        reference = records["command.jsonl"]
        candidate = [{"answer": reference[0]["questionResponse"]}]
        self.assertIsNone(compare(candidate, candidate))
        self.assertEqual(compare(reference, candidate), "$[0].questionResponse: missing")

    def test_order_types_and_missing_values_are_observable(self):
        self.assertIsNone(compare({"a": False, "b": None}, {"b": None, "a": False}))
        self.assertIsNotNone(compare({"a": False}, {"a": 0}))
        self.assertEqual(compare({"b": None}, {}), "$.b: missing")
        self.assertIsNotNone(compare([1, 2], [2, 1]))
        self.assertIsNone(compare({"a": []}, {"a": [], "new": True}, extensions=True))

    def test_deadline_and_diagnostic_limits(self):
        with self.assertRaisesRegex(ContractFailure, "exceeded"):
            execute([sys.executable, "-c", "import time; time.sleep(3)"], timeout=0.1)
        with self.assertRaisesRegex(ContractFailure, "diagnostic output limit"):
            execute([sys.executable, "-c", "print('x' * 300000)"])


if __name__ == "__main__":
    unittest.main()
