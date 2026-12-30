"""Tests for the thread benchmark matrix and runtime readback."""

import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bench_threads import available_cpus, matrix, readback, thread_env


class ThreadMatrixTests(unittest.TestCase):
    def test_each_axis_sweeps_one_setting_within_budget(self):
        counts = [1, 2, 4, 8]
        for axis in ("omp", "blas", "limit", "workers"):
            rows = matrix(axis, counts, 4)
            self.assertEqual([row["level"] for row in rows], [1, 2, 4])
            for row in rows:
                self.assertEqual(row["axis"], axis)
                self.assertLessEqual(max(row["omp"], row["blas"], row["workers"],
                                         row["limit"] or 1), 4)
                if axis == "workers":
                    self.assertEqual((row["omp"], row["blas"]), (1, 1))
                if axis == "limit":
                    self.assertEqual(row["blas"], 4)
                    self.assertEqual(row["limit"], row["level"])

    def test_wait_uses_fixed_omp_max_and_two_policies(self):
        rows = matrix("wait", [1, 2, 4], 8)
        self.assertEqual([(row["level"], row["wait"], row["omp"])
                          for row in rows], [(1, "ACTIVE", 8), (2, "PASSIVE", 8)])

    def test_rejects_bad_axis_or_budget(self):
        with self.assertRaises(ValueError):
            matrix("unknown", [1], 1)
        with self.assertRaises(ValueError):
            matrix("omp", [1], 0)

    def test_environment_overrides_are_requested_controls_only(self):
        row = {"omp": 4, "blas": 1, "workers": 1, "wait": "PASSIVE",
               "limit": None}
        self.assertEqual(thread_env(row), {
            "OMP_NUM_THREADS": "4", "OPENBLAS_NUM_THREADS": "1",
            "OMP_WAIT_POLICY": "PASSIVE",
        })
        limited = {"omp": 1, "blas": 4, "workers": 1, "wait": None,
                   "limit": 1}
        self.assertEqual(thread_env(limited)["OPENBLAS_NUM_THREADS"], "4")

    def test_readback_requires_explicit_runtime_evidence(self):
        row = {"omp": 8, "blas": 8, "workers": 8}
        evidence = "omp threads : 1\nblas threads: 8 (OpenBLAS, read back 4)\n  3 worker processes)\n"
        self.assertEqual(readback(evidence, row), {
            "omp_readback": 1, "blas_readback": 4, "workers_readback": 3,
        })
        self.assertEqual(readback("", row), {
            "omp_readback": None, "blas_readback": None,
            "workers_readback": None,
        })

    def test_available_cpus_respects_affinity(self):
        if not hasattr(os, "sched_getaffinity"):
            self.skipTest("sched_getaffinity unavailable")
        with patch("bench_threads.os.sched_getaffinity", return_value={2, 7}):
            self.assertEqual(available_cpus(), [2, 7])


if __name__ == "__main__":
    unittest.main()
