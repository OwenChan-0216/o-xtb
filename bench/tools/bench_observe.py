"""Scientific-result extraction and comparison for C-A benchmark samples.

The returned mapping is deliberately flat and numeric so it can be stored in
JSONL and compared without depending on the complete task document layout.
"""

import hashlib
import json
import math
from pathlib import Path


_METHODS = {"gfnff": "GFN-FF", "gfn0": "GFN0-xTB", "gfn1": "GFN1-xTB",
            "gfn2": "GFN2-xTB", "gxtb": "g-xTB 2.0.1"}
_TASKS = {name: index for index, name in enumerate(
    ("sp", "opt", "scan", "ts", "irc", "vib", "grad", "hess"), 1)}


def _finite(value, label):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("%s is not numeric" % label)
    number = float(value)
    if not math.isfinite(number):
        raise ValueError("%s is not finite" % label)
    return number


def _walk_finite(value, label):
    if isinstance(value, dict):
        for key, child in value.items():
            _walk_finite(child, "%s.%s" % (label, key))
    elif isinstance(value, list):
        for index, child in enumerate(value):
            _walk_finite(child, "%s[%d]" % (label, index))
    elif isinstance(value, float) and not math.isfinite(value):
        raise ValueError("%s is not finite" % label)


def _required_number(mapping, key, label):
    if key not in mapping:
        raise ValueError("missing %s" % label)
    return _finite(mapping[key], label)


def observe(work, case):
    """Read and validate a successful landscape JSON document in *work*."""
    work = Path(work)
    task = case.get("task")
    method = case.get("method")
    if task not in _TASKS:
        raise ValueError("unsupported task %r" % task)
    if method not in _METHODS:
        raise ValueError("unsupported method %r" % method)
    path = work / ("landscape_%s.json" % task)
    try:
        with path.open(encoding="utf-8") as stream:
            doc = json.load(stream, parse_constant=lambda token: (_ for _ in ()).throw(
                ValueError("non-finite JSON constant %s" % token)))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError("cannot read %s: %s" % (path, error)) from error
    _walk_finite(doc, "document")
    if not isinstance(doc, dict):
        raise ValueError("landscape document is not an object")
    if doc.get("task") != task:
        raise ValueError("task mismatch: expected %s, got %r" % (task, doc.get("task")))
    if doc.get('format') != 2 or type(doc.get('status')) is not int or doc['status'] != 0 or doc.get('converged') is not True:
        raise ValueError("landscape task is not successful and converged")
    provenance = doc.get("provenance")
    if not isinstance(provenance, dict):
        raise ValueError("missing provenance")
    actual_method = str(provenance.get('method')).casefold()
    if actual_method != _METHODS[method].casefold():
        raise ValueError("method mismatch: expected %s, got %r" %
                         (_METHODS[method], provenance.get("method")))
    values, counters = doc.get("values"), doc.get("counters")
    if not isinstance(values, dict) or not isinstance(counters, dict):
        raise ValueError("missing task values or counters")
    energy = _required_number(doc, "energy", "energy")
    result = {"energy": energy, "task_code": float(_TASKS[task]),
              "method_code": float(list(_METHODS).index(method) + 1),
              "n_atoms": _required_number(doc, "n_atoms", "n_atoms"),
              "charge": _required_number(provenance, "charge", "provenance.charge"),
              "spin": _required_number(provenance, "spin", "provenance.spin")}
    for option, name in [('--chrg', 'charge'), ('--uhf', 'spin')]:
        args = case['args']
        expected = int(args[args.index(option)+1]) if option in args else 0
        if result[name] != expected:
            raise ValueError(f'unexpected {name}: {result[name]} instead of {expected}')
    for key in ("gnorm", "gmax", "zpe", "energy_ts", "e_min_fwd",
                "e_min_bwd", "barrier", "imag_freq", "freq_min",
                "freq_max", "hessian_norm", "hessian_asymmetry"):
        if key in values:
            result[key] = _finite(values[key], "values.%s" % key)
    for key in ("n_eval", "n_cache_miss", "n_steps", "n_points", "n_fail",
                "n_unconverged", "n_valid", "n_imag", "n_fwd", "n_bwd", "n_iter"):
        if key in counters:
            result[key] = _finite(counters[key], "counters.%s" % key)
    if task in ("sp", "opt", "grad", "hess", "vib") and "gnorm" not in result:
        raise ValueError("missing gradient norm")
    flags = doc.get('flags', {})
    if not isinstance(flags, dict):
        raise ValueError('invalid flags')
    if task == 'scan' and (result.get('n_points', 0) <= 0 or result['n_points'] != result.get('n_valid')):
        raise ValueError('incomplete scan')
    if task == 'ts' and (result.get('n_imag') != 1 or flags.get('is_saddle') is not True
                         or result.get('imag_freq', 0) >= 0):
        raise ValueError('not a verified first-order saddle')
    if task == 'irc':
        for direction in ('fwd', 'bwd'):
            if (result.get('n_'+direction, 0) <= 0 or 'e_min_'+direction not in result
                    or flags.get('reached_min_'+direction) is not True):
                raise ValueError('incomplete IRC: '+direction)
    if task == "vib" and "n_imag" not in result:
        raise ValueError("missing vibrational imaginary-mode count")
    geometry = doc.get("geometry")
    if isinstance(geometry, dict) and isinstance(geometry.get("coordinates"), list):
        n = doc['n_atoms']
        if case.get('n_atoms') is not None and n != case['n_atoms']:
            raise ValueError('atom count differs from input')
        coords = geometry['coordinates']
        if (type(n) is not int or n < 1 or len(coords) != n or geometry.get('unit') != 'bohr'
                or not isinstance(geometry.get('symbols'), list) or len(geometry['symbols']) != n):
            raise ValueError('invalid geometry dimensions or unit')
        for row in coords:
            if not isinstance(row, list) or len(row) != 3:
                raise ValueError('invalid coordinate row')
            for x in row:
                _finite(x, 'coordinate')
        encoded = json.dumps([geometry['symbols'], coords], separators=(",", ":"),
                             allow_nan=False).encode("ascii")
        result["geometry_fingerprint"] = int.from_bytes(
            hashlib.sha256(encoded).digest()[:6], "big")
    else:
        raise ValueError("missing final geometry coordinates")
    if task == 'grad':
        lines = (work/'gradient').read_text().splitlines()
        if len(lines) != 2*n+3 or lines[-1].strip() != '$end':
            raise ValueError('incomplete gradient')
        components = [float(v) for row in lines[n+2:-1] for v in row.split()]
        if len(components) != 3*n:
            raise ValueError('wrong gradient size')
        for i, x in enumerate(components):
            result[f'gradient_{i}'] = _finite(x, 'gradient')
    paths = {'scan': ['xtbscan.log'], 'irc': ['irc_forward.xyz', 'irc_backward.xyz'],
             'opt': ['xtbopt.xyz'], 'ts': ['xtbts.xyz']}
    if 'product' in case:
        paths['ts'].append('path.xyz')
    for name in paths.get(task, []):
        lines = (work/name).read_text().strip().splitlines()
        if not lines or len(lines) % (n+2):
            raise ValueError('incomplete '+name)
        if task == 'scan' and len(lines)//(n+2) != result['n_points']:
            raise ValueError('scan frame count mismatch')
        for i in range(0, len(lines), n+2):
            if int(lines[i]) != n:
                raise ValueError('wrong atom count in '+name)
            # Discard version/commit in XYZ comments, not the frame energy.
            lines[i+1] = ' '.join(lines[i+1].split()[:2])
        result[name+'_fingerprint'] = int.from_bytes(hashlib.sha256('\n'.join(lines).encode()).digest()[:6], 'big')
    artifacts = (("hessian", "vibspectrum") if task == "hess" else
                 ("hessian", "vibspectrum", "vib_normal_modes") if task == "vib" else ())
    for artifact in artifacts:
        artifact_path = work / artifact
        if not artifact_path.is_file():
            raise ValueError("missing %s output" % artifact)
        payload = artifact_path.read_bytes()
        if not payload.strip():
            raise ValueError("empty %s output" % artifact)
        result[artifact + "_fingerprint"] = int.from_bytes(
            hashlib.sha256(payload).digest()[:6], "big")
    if task in ("hess", "vib"):
        frequencies = []
        for line in (work / "vibspectrum").read_text(encoding="utf-8").splitlines():
            fields = line.split()
            if fields and fields[0].isdigit() and len(fields) >= 3:
                try:
                    frequencies.append(float(fields[-3]))
                except ValueError:
                    continue
        if len(frequencies) != 3*n or not all(math.isfinite(value) for value in frequencies):
            raise ValueError("missing or invalid vibrational frequencies")
        result["frequency_count"] = len(frequencies)
        result["frequency_min"] = min(frequencies)
        result["frequency_max"] = max(frequencies)
        result["frequency_imaginary_count"] = sum(value < 0.0 for value in frequencies)
    return result


def compare_observations(left, right):
    """Return mismatch reasons; a non-empty result forbids a speed claim."""
    reasons = []
    for key in ("task_code", "method_code", "n_atoms"):
        if key not in left or key not in right:
            reasons.append("missing comparison key %s" % key)
        elif left[key] != right[key]:
            reasons.append("%s differs (%s vs %s)" % (key, left[key], right[key]))
    exact_keys = {"n_eval", "n_cache_miss", "n_steps", "n_points", "n_fail",
                  "n_unconverged", "n_valid", "n_imag", "n_fwd", "n_bwd", "n_iter",
                  "geometry_fingerprint", "hessian_fingerprint",
                  "vibspectrum_fingerprint", "vib_normal_modes_fingerprint",
                  "frequency_count", "frequency_imaginary_count"}
    for key in sorted(set(left) | set(right)):
        if key not in left or key not in right:
            reasons.append("observation key %s is missing on one side" % key)
            continue
        a, b = left[key], right[key]
        if key in exact_keys or key in ("task_code", "method_code", "n_atoms",
                                        "charge", "spin"):
            if a != b:
                reasons.append("%s differs (%s vs %s)" % (key, a, b))
        elif isinstance(a, (int, float)) and isinstance(b, (int, float)):
            tolerance = (1.0e-8 if key.startswith(('energy', 'e_min_', 'zpe')) else
                         1.0 if key.startswith("frequency_") else 1.0e-7)
            if abs(a - b) > tolerance:
                reasons.append("%s differs (%s vs %s)" % (key, a, b))
    return reasons
