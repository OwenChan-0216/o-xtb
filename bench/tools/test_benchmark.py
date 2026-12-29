"""C-A driver checks. Run with python3 bench/tools/test_benchmark.py (no oxtb needed)."""
import contextlib
import io
import json
import os
from pathlib import Path
import statistics
import sys
import tempfile
import unittest
from unittest.mock import patch

import benchmark
from bench_observe import compare_observations, observe
from bench_report import write_reports


class BenchmarkTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.case = next(c for c in benchmark.load_cases('quick') if c['id'] == 'water-gfn2-sp')
        self.doc = dict(format=2, task='sp', status=0, status_name='ok', converged=True,
                        energy=-500., n_atoms=3, counters={}, values={'gnorm': .02},
                        geometry={'unit': 'bohr', 'symbols': ['O','H','H'],
                                  'coordinates': [[0,0,0], [0,1,1], [0,-1,1]]},
                        provenance={'method': 'GFN2-xTB', 'spin': 0, 'charge': 0})

    def test_manifest(self):
        cases = benchmark.load_cases('extended')
        self.assertEqual({c['method'] for c in cases if c['task']=='sp'}, set(benchmark.METHODS))
        for c in cases:
            path = benchmark.ROOT/c['input']
            if path.suffix == '.xyz':
                lines = path.read_text().rstrip().splitlines()
                self.assertEqual(int(lines[0]), len(lines)-2, c['id'])
        folder = self.root/'bench'/'manifests'
        folder.mkdir(parents=True)
        bad = dict(id='a', method='gfn2', input='bench/manifests/quick.json', task='sp', args=['--sp'])
        (folder/'quick.json').write_text(json.dumps([bad,bad]))
        with self.assertRaisesRegex(ValueError, 'duplicate'):
            benchmark.load_cases('quick', self.root)

    def test_observations(self):
        result = self.root/'landscape_sp.json'
        with self.assertRaises(ValueError):
            observe(self.root, self.case)
        for override in [dict(task='opt'), dict(energy=float('nan')), dict(status=1),
                         dict(converged=False), dict(provenance={'method':'GFN-FF'}), dict(values={})]:
            result.write_text(json.dumps(dict(self.doc, **override)))
            with self.assertRaises(ValueError, msg=override):
                observe(self.root, self.case)
        result.write_text(json.dumps(self.doc))
        obs = observe(self.root, self.case)
        self.assertTrue(compare_observations(obs, dict(obs, energy=-500.0000001)))
        self.assertTrue(compare_observations(obs, dict(obs, spin=2)))

    def test_execution(self):
        def invoke(script, timeout=5):
            return benchmark.execute([sys.executable, '-c', script], self.root, os.environ, timeout)
        self.assertIsNone(invoke('import time; time.sleep(10)', .1)[0])
        self.assertEqual(invoke('raise SystemExit(9)')[0], 9)

    def test_dual_driver(self):
        out = self.root/'results'
        cmd = ['--baseline', sys.executable, '--candidate', sys.executable, '--only', self.case['id'],
               '--runs','2','--warmup','1','--output',str(out)]
        elapsed = iter([1000, 1000, 8, 4, 6, 12])

        def fake(cmd, work, env, timeout):
            self.assertFalse((work/'landscape_sp.json').exists())
            self.assertEqual(env['HOME'], str(work))
            self.assertEqual(env['OPENBLAS_NUM_THREADS'], '1')
            self.assertIn('--norestart', cmd)
            (work/'landscape_sp.json').write_text(json.dumps(self.doc))
            return 0, next(elapsed), work/'console.log'

        with patch.object(benchmark, 'execute', fake), patch.object(benchmark, 'environment', return_value={}), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(benchmark.main(cmd), 0)
            with self.assertRaises(FileExistsError):
                benchmark.main(cmd)
        samples = list(map(json.loads,(out/'samples.jsonl').read_text().splitlines()))
        self.assertEqual([s['role'] for s in samples], ['baseline','candidate']*2+['candidate','baseline'])
        roles = ['baseline','candidate']

        def ratio():
            data = json.loads((out/'comparison.json').read_text())
            return data['cases'][0]['comparison']['speedup']

        self.assertEqual(ratio(), statistics.median([8,12])/statistics.median([4,6]))
        for change in [dict(status='failed'), dict(status='timeout'), dict(round=42),
                       dict(observations=dict(samples[1]['observations'], energy=-501.))]:
            with patch.dict(samples[1],change):
                self.assertFalse(write_reports(out,[self.case],roles,samples,2,1))
                self.assertIsNone(ratio())
        for sample in samples:
            if sample['role']=='candidate':
                sample['observations']['energy'] = -501.
        self.assertFalse(write_reports(out,[self.case],roles,samples,2,1))
        self.assertIsNone(ratio())

    def test_rejections(self):
        case = dict(self.case, reject='expected refusal')
        for code, text, expected in [(1,'[ERROR] expected refusal','rejected'),
                                     (0,'[ERROR] expected refusal','failed'),
                                     (-11,'[ERROR] expected refusal','failed'),
                                     (1,'[ERROR] unrelated','failed')]:
            def fake(cmd, work, env, timeout):
                log = work/'console.log'
                log.write_text(text)
                return code, 1., log
            with patch.object(benchmark,'execute',fake):
                record = benchmark.sample(self.root, case, 'candidate', sys.executable, {}, 'measure', 1, 5)
            self.assertEqual(record['status'], expected)


if __name__ == '__main__':
    unittest.main()
