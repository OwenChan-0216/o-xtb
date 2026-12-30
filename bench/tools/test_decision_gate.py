"""End-to-end policy checks with fabricated timings, never speed assertions."""
import json
import unittest
from unittest.mock import patch

from benchmark import ROOT
from decision_gate import decide, select


class Gate(unittest.TestCase):
    def setUp(self):
        self.plan = json.loads((ROOT/'bench/gate-control.json').read_text())
        self.cases = select(self.plan)
        self.rows = []
        for case in self.cases:
            for role in ('baseline','candidate'):
                for i in range(8):
                    self.rows.append(dict(id=case['id'], role=role,
                        phase='measure' if i else 'warmup', round=i or 1,
                        elapsed_ms=100 if role=='baseline' else 80, status='ok', returncode=0,
                        argv=[role,'input.xyz','--gfn','2','--sp','--norestart','--ljson'],
                        resources=dict(peak_rss_kib=30000, launcher_peak_kib=12000, peak_processes=1),
                        observations=dict(n_atoms=case['n_atoms'], method_code=4, task_code=1,
                                          energy=-10, gnorm=0.1, charge=0, spin=0, geometry_fingerprint=1)))

    def test_positive_is_only_review(self):
        self.assertEqual(decide(self.plan,self.cases,self.rows,False)['verdict'],'review')
        self.assertEqual(decide(self.plan,self.cases,self.rows,True)['verdict'],'retain')

    def test_one_bad_target_blocks_all_timing(self):
        self.rows[0]['observations']['energy'] += 1e-4
        with patch('decision_gate.assess', side_effect=AssertionError):
            decision = decide(self.plan,self.cases,self.rows,False)
        self.assertEqual(decision['verdict'],'blocked')
        self.assertFalse(decision['performance'])

    def test_memory_and_floor(self):
        for row in self.rows:
            if row['role']=='candidate' and row['id']==self.cases[0]['id']:
                row['resources']['peak_rss_kib'] = 33000
        self.assertEqual(decide(self.plan,self.cases,self.rows,False)['verdict'],'retain')
        self.rows[-1]['resources']['peak_rss_kib'] = 12000
        self.assertEqual(decide(self.plan,self.cases,self.rows,False)['verdict'],'incomplete')

    def test_paired_memory_growth_hidden_by_flat_medians(self):
        from gate_performance import assess
        pairs = [(100, 80, base, cand) for base, cand in
                 [(100,110),(110,121),(200,220),(250,200),(300,200)]]
        result = assess(pairs, 'complex', 10, 5)
        self.assertEqual(result['summary']['memory_median_shift_pct'], 0)
        self.assertEqual(result['summary']['memory_increase_pct'], 10)
        self.assertEqual(result['verdict'], 'retain')

    def test_changed_precision_on_both_sides(self):
        for row in self.rows:
            row['argv'] += ['--acc','10']
        self.assertEqual(decide(self.plan,self.cases,self.rows,False)['verdict'],'blocked')

    def test_reject_invalid_plans(self):
        for field, value in [('targets',[]),('runs',4),('minimum_pct',9),('warmup',0),
                             ('targets',['quartz-gfn2-pbc-rejected']),('memory_limit_pct',float('nan'))]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                select({**self.plan,field:value})


if __name__ == '__main__':
    unittest.main()
