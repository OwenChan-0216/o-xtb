"""Tests for the positive C-E scientific release gate."""

import unittest

from gate_science import check_science


class GateScienceTests(unittest.TestCase):
    def setUp(self):
        self.case = {"id": "water", "method": "gfn2", "task": "sp", "input": "water.xyz", "n_atoms": 3,
                     "args": ["--chrg", "0", "--sp", "--lopt-level", "tight"]}
        self.rows = []
        for role, exe in (("baseline", "/tmp/a/oxtb"), ("candidate", "/tmp/b/oxtb")):
            self.rows.append({
                "id": "water", "role": role, "phase": "measure", "round": 1,
                "elapsed_ms": 10.0, "returncode": 0, "status": "ok",
                "argv": [exe, "input.xyz", "--gfn", "2", "--chrg", "0", "--sp", "--lopt-level", "tight", "--norestart", "--ljson"],
                "observations": {"energy": -5.0, "task_code": 1.0, "method_code": 4.0,
                                 "n_atoms": 3.0, "charge": 0.0, "spin": 0.0,
                                 "gnorm": 1e-5, "geometry_fingerprint": 123},
            })

    def test_complete_comparable_case_passes(self):
        self.assertEqual(check_science(self.case, self.rows, 1, 0), [])

    def test_requires_all_rounds_including_warmup(self):
        self.assertTrue(any("missing rounds" in error
                            for error in check_science(self.case, self.rows, 2, 1)))

    def test_rejects_nonzero_exit_and_invalid_time(self):
        self.rows[0]["returncode"] = 1
        self.rows[1]["elapsed_ms"] = float("nan")
        errors = check_science(self.case, self.rows, 1, 0)
        self.assertTrue(any("successful exit" in error for error in errors))
        self.assertTrue(any("timing" in error for error in errors))

    def test_rejects_invocation_mismatch(self):
        self.rows[1]["argv"].append("--uhf")
        self.rows[1]["argv"].append("2")
        self.assertTrue(any("invocation differs" in error
                            for error in check_science(self.case, self.rows, 1, 0)))

    def test_rejects_observable_drift_within_or_between_sides(self):
        self.rows[1]["observations"]["energy"] += 1e-5
        self.assertTrue(any("scientific drift" in error
                            for error in check_science(self.case, self.rows, 1, 0)))

    def test_rejects_missing_task_observable(self):
        del self.rows[0]["observations"]["gnorm"]
        self.assertTrue(any("missing sp observables" in error
                            for error in check_science(self.case, self.rows, 1, 0)))

    def test_rejects_manifest_reject_cases(self):
        self.case["reject"] = "unsupported"
        self.assertTrue(check_science(self.case, self.rows, 1, 0))


if __name__ == "__main__":
    unittest.main()
