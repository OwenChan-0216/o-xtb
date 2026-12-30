"""Unit tests for the C-E performance evidence gate."""

import json
import unittest

import gate_performance as gate


class GatePerformance(unittest.TestCase):
    @staticmethod
    def pairs(reduction_pct, count=7, memory_delta_pct=0.0):
        return [(100.0, 100.0 * (1.0 - reduction_pct / 100.0), 1000.0,
                 1000.0 * (1.0 + memory_delta_pct / 100.0)) for _ in range(count)]

    def test_boundary_and_human_review_only(self):
        below = gate.assess(self.pairs(2.99), 'low', 3.0, 5.0)
        at_floor = gate.assess(self.pairs(3.0), 'low', 3.0, 5.0)
        self.assertEqual(below['verdict'], 'retain')
        self.assertEqual(at_floor['verdict'], 'review')
        self.assertIn('not approval', at_floor['reasons'][0])

    def test_complex_requires_ten_percent(self):
        self.assertEqual(gate.assess(self.pairs(9.99), 'complex', 3.0, 5.0)['verdict'], 'retain')
        self.assertEqual(gate.assess(self.pairs(10.0), 'complex', 3.0, 5.0)['verdict'], 'review')

    def test_memory_budget_and_minimum_goal(self):
        over = gate.assess(self.pairs(20.0, memory_delta_pct=5.01), 'low', 3.0, 5.0)
        below_goal = gate.assess(self.pairs(5.0), 'low', 6.0, 5.0)
        self.assertEqual(over['verdict'], 'retain')
        self.assertEqual(below_goal['verdict'], 'retain')

    def test_outlier_is_reported_and_bootstrap_is_deterministic(self):
        rows = self.pairs(8.0)
        rows[-1] = (1000.0, 1000.0, 1000.0, 1000.0)
        first = gate.assess(rows, 'low', 3.0, 5.0)
        second = gate.assess(rows, 'low', 3.0, 5.0)
        self.assertEqual(first, second)
        self.assertEqual(first['verdict'], 'retain')
        summary = first['summary']
        self.assertAlmostEqual(summary['time_reduction_pct'], 8.0)
        self.assertAlmostEqual(summary['time_reduction_mad_pct'], 0.0)
        self.assertEqual(len(summary['time_reduction_ci95_pct']), 2)
        self.assertEqual(json.loads(json.dumps(first)), first)

    def test_incomplete_samples_and_missing_memory(self):
        too_few = gate.assess(self.pairs(12.0, count=4), 'low', 3.0, 5.0)
        missing = gate.assess([(100, 80, 1000, None)] * 5, 'low', 3.0, 5.0)
        self.assertEqual(too_few['verdict'], 'incomplete')
        self.assertEqual(missing['verdict'], 'incomplete')
        self.assertTrue(any('fewer than 5' in reason for reason in too_few['reasons']))
        self.assertTrue(any('missing memory' in reason for reason in missing['reasons']))


if __name__ == '__main__':
    unittest.main()
