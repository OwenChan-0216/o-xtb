"""Tests for the Linux resource-measurement runner."""

import os
from pathlib import Path
import signal
import sys
import tempfile
import unittest

from bench_resources import run_measured


class RunMeasuredTests(unittest.TestCase):
    def run_child(self, code, timeout=3, interval_ms=2):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        work = Path(tmp.name)
        result = run_measured([sys.executable, "-c", code], work, dict(os.environ),
                              timeout, interval_ms)
        return work, result

    def test_capture_and_success_metrics(self):
        work, result = self.run_child(
            "import subprocess,sys,time; print('out', flush=True); print('err', file=sys.stderr, flush=True); "
            "subprocess.Popen([sys.executable,'-c','import time; time.sleep(.04)']); time.sleep(.06)")
        self.assertEqual(result["returncode"], 0)
        self.assertFalse(result["timed_out"])
        self.assertGreaterEqual(result["elapsed_ms"], 20)
        self.assertGreater(result["samples"], 0)
        self.assertGreaterEqual(result["peak_rss_kib"], 0)
        self.assertGreaterEqual(result["tree_rss_kib"], 0)
        self.assertGreaterEqual(result["peak_threads"], 1)
        self.assertGreaterEqual(result["peak_processes"], 2)
        self.assertEqual((work / "console.log").read_bytes(), b"out\nerr\n")

    def test_nonzero_and_signal_return_codes(self):
        _, failed = self.run_child("raise SystemExit(7)")
        self.assertEqual(failed["returncode"], 7)
        _, signaled = self.run_child("import os,signal; os.kill(os.getpid(), signal.SIGTERM)")
        self.assertEqual(signaled["returncode"], -signal.SIGTERM)
        self.assertFalse(signaled["timed_out"])

    def test_timeout_kills_process_group_and_returns_unknown_code(self):
        work, result = self.run_child(
            "import subprocess,sys,time; subprocess.Popen([sys.executable,'-c','import time; time.sleep(30)']); time.sleep(30)",
            timeout=0.15, interval_ms=2)
        self.assertTrue(result["timed_out"])
        self.assertIsNone(result["returncode"])
        self.assertLess(result["elapsed_ms"], 3000)
        self.assertTrue((work / "console.log").exists())

    def test_bad_arguments_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            for argv in ([], ["python", 3], "python"):
                with self.subTest(argv=argv), self.assertRaises(ValueError):
                    run_measured(argv, Path(directory), dict(os.environ), 1)
            with self.assertRaises(ValueError):
                run_measured([sys.executable, "-c", "pass"], Path(directory),
                             dict(os.environ), 1, 0)


if __name__ == "__main__":
    unittest.main()
