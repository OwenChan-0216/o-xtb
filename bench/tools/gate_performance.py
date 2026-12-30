"""Evidence gate for paired performance experiments; never approves a change."""

import math
import random
from statistics import median


_BOOTSTRAP_SAMPLES = 10000
_BOOTSTRAP_SEED = 0x0B7B7


def _finite_positive(value, label):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f'{label} must be a finite positive number')
    value = float(value)
    if not math.isfinite(value) or value <= 0:
        raise ValueError(f'{label} must be a finite positive number')
    return value


def _percentile(values, fraction):
    ordered = sorted(values)
    position = fraction * (len(ordered) - 1)
    lower = math.floor(position)
    upper = math.ceil(position)
    if lower == upper:
        return ordered[lower]
    return ordered[lower] + (ordered[upper] - ordered[lower]) * (position - lower)


def _paired_bootstrap(values):
    """Return a deterministic percentile 95% CI for the paired median reduction."""
    rng = random.Random(_BOOTSTRAP_SEED)
    count = len(values)
    estimates = [median(values[rng.randrange(count)] for _ in range(count))
                 for _ in range(_BOOTSTRAP_SAMPLES)]
    return [_percentile(estimates, 0.025), _percentile(estimates, 0.975)]


def assess(pairs, risk, minimum_pct, memory_limit_pct):
    """Assess paired baseline/candidate measurements without making an approval decision.

    Each pair is (baseline_ms, candidate_ms, baseline_peak_kib,
    candidate_peak_kib). A qualifying result is marked ``review`` for human
    evaluation; insufficient or negative evidence is ``retain``/``incomplete``.
    """
    if risk not in ('low', 'complex'):
        raise ValueError("risk must be 'low' or 'complex'")
    minimum_pct = float(minimum_pct)
    memory_limit_pct = float(memory_limit_pct)
    if not math.isfinite(minimum_pct) or minimum_pct < 0:
        raise ValueError('minimum_pct must be finite and non-negative')
    if not math.isfinite(memory_limit_pct) or memory_limit_pct < 0:
        raise ValueError('memory_limit_pct must be finite and non-negative')

    rows = list(pairs)
    result = {
        'verdict': 'incomplete',
        'reasons': [],
        'summary': {
            'n_pairs': len(rows),
            'baseline_median_ms': None,
            'candidate_median_ms': None,
            'baseline_peak_median_kib': None,
            'candidate_peak_median_kib': None,
            'time_reduction_pct': None,
            'time_reduction_mad_pct': None,
            'memory_increase_pct': None,
            'time_reduction_ci95_pct': None,
        },
    }
    if len(rows) < 5:
        result['reasons'].append('fewer than 5 paired measurements')
    if any(not isinstance(row, (tuple, list)) or len(row) != 4
           or row[2] is None or row[3] is None for row in rows):
        result['reasons'].append('missing memory measurement or malformed pair')
    if result['reasons']:
        return result

    baseline_ms, candidate_ms, baseline_mem, candidate_mem = [], [], [], []
    for index, row in enumerate(rows, 1):
        if not isinstance(row, (tuple, list)) or len(row) != 4:
            raise ValueError(f'pair {index} must contain four measurements')
        baseline_ms.append(_finite_positive(row[0], f'pair {index} baseline_ms'))
        candidate_ms.append(_finite_positive(row[1], f'pair {index} candidate_ms'))
        baseline_mem.append(_finite_positive(row[2], f'pair {index} baseline_peak_kib'))
        candidate_mem.append(_finite_positive(row[3], f'pair {index} candidate_peak_kib'))

    reductions = [(base - candidate) / base * 100.0
                  for base, candidate in zip(baseline_ms, candidate_ms)]
    base_med = median(baseline_ms)
    candidate_med = median(candidate_ms)
    base_mem_med = median(baseline_mem)
    candidate_mem_med = median(candidate_mem)
    reduction = median(reductions)
    mad = median(abs(value - reduction) for value in reductions)
    memory_increase = median((cand - base) / base * 100.0
                             for base, cand in zip(baseline_mem, candidate_mem))
    median_shift = (candidate_mem_med - base_mem_med) / base_mem_med * 100.0
    interval = _paired_bootstrap(reductions)
    result['summary'].update({
        'baseline_median_ms': base_med,
        'candidate_median_ms': candidate_med,
        'baseline_peak_median_kib': base_mem_med,
        'candidate_peak_median_kib': candidate_mem_med,
        'time_reduction_pct': reduction,
        'time_reduction_mad_pct': mad,
        'memory_increase_pct': memory_increase,
        'memory_median_shift_pct': median_shift,
        'time_reduction_ci95_pct': interval,
    })

    if max(memory_increase, median_shift) > memory_limit_pct:
        result['verdict'] = 'retain'
        result['reasons'].append('paired or aggregate median memory regression exceeds budget')
    elif reduction < 3.0:
        result['verdict'] = 'retain'
        result['reasons'].append('time reduction is below the 3% noise floor')
    elif reduction < minimum_pct:
        result['verdict'] = 'retain'
        result['reasons'].append('time reduction is below the stated minimum goal')
    elif interval[0] <= 0:
        result['verdict'] = 'retain'
        result['reasons'].append('paired bootstrap interval does not establish a positive reduction')
    elif risk == 'complex' and reduction < 10.0:
        result['verdict'] = 'retain'
        result['reasons'].append('complex changes require at least 10% time reduction')
    elif risk == 'low' and reduction < 10.0 and not all(value > 0 for value in reductions):
        result['verdict'] = 'retain'
        result['reasons'].append('3-10% low-risk gains require positive results in every pair')
    else:
        result['verdict'] = 'review'
        result['reasons'].append('performance evidence qualifies for human review; not approval')
    return result
