"""Integration checks: python3 bench/tools/test_resource_study.py BUILD."""
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import resource_study as study


class Study(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.out = Path(work.name)/'study'

    def invoke(self, args, expected=0):
        affinity = os.sched_getaffinity(0)
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            status = study.main(['--build', BUILD, '--output', str(self.out),
                                 '--warmup', '0', '--runs', '1', *args])
        self.assertEqual(affinity, os.sched_getaffinity(0))
        self.assertEqual(expected, status)
        return json.loads((self.out/'summary.json').read_text())

    def test_scale_and_mutations(self):
        result = self.invoke(['--axis','scale','--method','gxtb','--copies','1','2','4','--runs','2'])
        self.assertTrue(result['success'])
        self.assertIsInstance(result['fits']['root_ms']['slope'], float)
        c = result['summary'][0]['counters']
        for key in ('atoms','electrons','nao','nshell','coeff_bytes','spin_channels',
                    'gradient_calls','gradient_bytes','density_bytes','fock_bytes'):
            with self.subTest(key=key), self.assertRaises(ValueError):
                study.check_dimensions({**c,key:0},3,'gxtb','gradient')

    def test_worker(self):
        if len(study.available_cpus()) < 2:
            self.skipTest('needs two allowed CPUs')
        result = self.invoke(['--axis','workers','--budget','2'])
        self.assertNotIn('relative_to_first', result['summary'][1])
        self.assertEqual(result['summary'][1]['readback']['workers_readback'],2)

    def test_readback_mismatch(self):
        with patch.object(study,'readback',return_value={'omp_readback':9}):
            result = self.invoke(['--axis','omp','--budget','1','--input',
                                  str(study.ROOT/'bench/inputs/water.xyz')],1)
        self.assertFalse(result['success'])
        self.assertEqual(result['summary'][0]['median'],{})

    def test_failed_warmup_blocks_ranking(self):
        result = self.invoke(['--axis','omp','--budget','1','--timeout','0.000001',
                              '--warmup','1','--runs','2'],1)
        self.assertNotIn('relative_to_first', result['summary'][0])
        self.assertEqual(len(list(self.out.glob('failure-*.log'))),3)

    def test_repeated_drift(self):
        real = study.observe
        count = 0

        def altered(*args):
            nonlocal count
            count += 1
            obs = real(*args)
            if count == 2:
                obs['energy'] += 1e-4
            return obs

        with patch.object(study,'observe',side_effect=altered):
            report = self.invoke(['--axis','omp','--budget','1','--runs','2',
                                  '--input',str(study.ROOT/'bench/inputs/water.xyz')],1)
        self.assertEqual(count,2)
        self.assertNotIn('relative_to_first',report['summary'][0])


if __name__=='__main__':
    BUILD = sys.argv.pop(1)
    unittest.main()
