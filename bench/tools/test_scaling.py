import unittest

from bench_scaling import WATER_SIZES, fit_scaling, water_cluster


class WaterClusterTests(unittest.TestCase):
    def test_supported_sizes_are_deterministic_and_well_formed(self):
        self.assertEqual(WATER_SIZES, (1, 2, 4, 8, 16, 32))
        for copies in WATER_SIZES:
            xyz = water_cluster(copies)
            self.assertEqual(xyz, water_cluster(copies))
            self.assertEqual(int(xyz.splitlines()[0]), 3 * copies)

    def test_larger_cluster_preserves_smaller_prefix(self):
        large = water_cluster(32).splitlines()[2:]
        for copies in WATER_SIZES[:-1]:
            small = water_cluster(copies).splitlines()[2:]
            self.assertEqual(small, large[:3 * copies])


class FitScalingTests(unittest.TestCase):
    def test_synthetic_power_law(self):
        points = {n: [2.0 * n ** 1.5] * 3 for n in (10, 20, 40, 80)}
        result = fit_scaling(points)
        self.assertAlmostEqual(result["slope"], 1.5)
        self.assertAlmostEqual(result["r_squared"], 1.0)
        self.assertEqual(result["atom_count_range"], [10, 80])
        self.assertEqual(result["sizes_fit"], 4)
        self.assertEqual(len(result["adjacent_local_slopes"]), 3)
        self.assertIsNotNone(result["bootstrap_95"])
        self.assertAlmostEqual(result["bootstrap_95"][0], 1.5)
        self.assertAlmostEqual(result["bootstrap_95"][1], 1.5)

    def test_missing_sizes_are_omitted(self):
        result = fit_scaling({10: [1.0], 20: [], 40: [4.0], 80: [8.0]})
        self.assertEqual(result["atom_count_range"], [10, 80])
        self.assertEqual(result["sizes_fit"], 3)
        self.assertIsNone(result["bootstrap_95"])

    def test_fewer_than_three_sizes_returns_none(self):
        self.assertIsNone(fit_scaling({10: [1.0], 20: [2.0]}))
        self.assertIsNone(fit_scaling({10: [1.0], 20: [], 30: [0.0]}))


if __name__ == "__main__":
    unittest.main()
