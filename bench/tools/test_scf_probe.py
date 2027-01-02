#!/usr/bin/env python3
"""Exercise the offline SCF comparison and inject plausible false successes."""
import copy
import sys
import unittest
from pathlib import Path

from check_scf_probe import FIXTURES, LIMITS, compare, run, validate


class ProbeChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rows = run(EXE)

    def test_rejections(self):
        for field, bad in [('converged', False), ('iterations', 0), ('fallbacks', -1),
                           ('temperature_K', 300), ('uhf', 2), ('charge', 1),
                           ('acc', 1e-7), ('energy_Eh', float('nan')),
                           ('spin_density', []), ('gradient', []),
                           ('max_gen_residual', 1e-5), ('max_S_orthogonality_defect', 1e-5)]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                validate(dict(self.rows[0], **{field: bad}), FIXTURES[0], 1.)

    def test_spin_swap(self):
        row = copy.deepcopy(self.rows[2])
        n = row['nao']
        occ = row['occupations']
        row['occupations'] = occ[n:] + occ[:n]
        with self.assertRaisesRegex(ValueError, 'spin count'):
            validate(row, FIXTURES[1], 1.)

    def test_detect_drift(self):
        ref = self.rows[0]
        for field, limit in LIMITS.items():
            with self.subTest(field=field):
                row = copy.deepcopy(ref)
                if field == 'energy_Eh':
                    row[field] += 2*limit
                else:
                    row[field][0] -= 2*limit
                self.assertGreater(compare(ref, row)[field], limit)


if __name__ == '__main__':
    EXE = Path(sys.argv.pop(1))
    unittest.main()
