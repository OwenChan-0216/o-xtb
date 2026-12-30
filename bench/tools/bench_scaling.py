#!/usr/bin/env python3
"""Small deterministic scaling fixtures and log-log timing analysis."""

import math
import random
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WATER_SIZES = (1, 2, 4, 8, 16, 32)
GRID_SPACING_ANGSTROM = 4.0


def water_cluster(copies: int) -> str:
    """Return ``copies`` translated water molecules as deterministic XYZ.

    Molecules occupy a compact, x-fastest grid.  Since the grid traversal is
    fixed, each requested size is a prefix of the 32-water structure.
    """
    if copies not in WATER_SIZES:
        raise ValueError("copies must be one of %s" % (WATER_SIZES,))

    lines = (ROOT / "bench" / "inputs" / "water.xyz").read_text().splitlines()
    atom_count = int(lines[0])
    atoms = []
    for line in lines[2:2 + atom_count]:
        symbol, x, y, z = line.split()[:4]
        atoms.append((symbol, float(x), float(y), float(z)))

    # Use the full family grid for every size so each cluster is a true prefix.
    nx = 4
    ny = 3
    result = [str(atom_count * copies),
              "Water cluster; 4 Angstrom compact grid; prefix ordered."]
    for index in range(copies):
        ix = index % nx
        iy = (index // nx) % ny
        iz = index // (nx * ny)
        shift = (GRID_SPACING_ANGSTROM * ix,
                 GRID_SPACING_ANGSTROM * iy,
                 GRID_SPACING_ANGSTROM * iz)
        for symbol, x, y, z in atoms:
            result.append("%-2s % .6f % .6f % .6f" %
                          (symbol, x + shift[0], y + shift[1], z + shift[2]))
    return "\n".join(result) + "\n"


def _linear_fit(xs, ys):
    xbar = statistics.mean(xs)
    ybar = statistics.mean(ys)
    sxx = sum((x - xbar) ** 2 for x in xs)
    slope = sum((x - xbar) * (y - ybar) for x, y in zip(xs, ys)) / sxx
    intercept = ybar - slope * xbar
    residual = sum((y - (intercept + slope * x)) ** 2
                   for x, y in zip(xs, ys))
    total = sum((y - ybar) ** 2 for y in ys)
    r_squared = 1.0 if total == 0.0 and residual == 0.0 else (
        0.0 if total == 0.0 else 1.0 - residual / total)
    return slope, r_squared


def fit_scaling(points: dict[int, list[float]]):
    """Fit runtime ~ atom_count**slope; omit sizes with no usable repeats.

    ``bootstrap_95`` is only reported when every included size has at least two
    measurements.  It is a deterministic percentile interval over resampled
    within-size measurements, not a guarantee about machine-to-machine error.
    """
    samples = {}
    for atoms, values in points.items():
        if not isinstance(atoms, int) or atoms <= 0 or not values:
            continue
        valid = [float(value) for value in values
                 if value is not None and math.isfinite(float(value)) and float(value) > 0.0]
        if valid:
            samples[atoms] = valid
    sizes = sorted(samples)
    if len(sizes) < 3:
        return None

    xs = [math.log(atoms) for atoms in sizes]
    ys = [math.log(statistics.median(samples[atoms])) for atoms in sizes]
    slope, r_squared = _linear_fit(xs, ys)
    local_slopes = [
        (math.log(statistics.median(samples[right])) -
         math.log(statistics.median(samples[left]))) /
        (math.log(right) - math.log(left))
        for left, right in zip(sizes, sizes[1:])
    ]
    result = {
        "slope": slope,
        "r_squared": r_squared,
        "atom_count_range": [sizes[0], sizes[-1]],
        "sizes_fit": len(sizes),
        "adjacent_local_slopes": local_slopes,
        "bootstrap_95": None,
    }

    if all(len(samples[atoms]) >= 2 for atoms in sizes):
        rng = random.Random(0)
        slopes = []
        for _ in range(2000):
            sampled_y = [
                math.log(statistics.median(
                    rng.choices(samples[atoms], k=len(samples[atoms]))))
                for atoms in sizes
            ]
            slopes.append(_linear_fit(xs, sampled_y)[0])
        slopes.sort()
        result["bootstrap_95"] = [slopes[49], slopes[1949]]
    return result
