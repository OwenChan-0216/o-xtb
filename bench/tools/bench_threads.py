"""Thread-control matrix and observational readback helpers for benchmarks.

The helpers describe requested settings separately from values that oxtb
actually reports. In particular, a request is never treated as runtime proof.
"""

from __future__ import annotations

import os
import re


def available_cpus() -> list[int]:
    """Return available logical CPU IDs, respecting process affinity if known."""
    if hasattr(os, "sched_getaffinity"):
        try:
            return sorted(os.sched_getaffinity(0))
        except OSError:
            pass
    return list(range(os.cpu_count() or 1))


def matrix(axis: str, counts, budget: int) -> list[dict]:
    """Build flat configurations for one controlled axis.

    ``level`` is the swept integer setting (for wait, 1=ACTIVE and
    2=PASSIVE). Each measured thread count is bounded by ``budget``.
    """
    axes = {"omp", "blas", "wait", "limit", "workers"}
    if axis not in axes:
        raise ValueError("axis must be one of: " + ", ".join(sorted(axes)))
    if isinstance(budget, bool) or not isinstance(budget, int) or budget < 1:
        raise ValueError("budget must be a positive integer")
    if axis == "wait":
        return [
            {"axis": axis, "level": 1, "omp": budget, "blas": 1,
             "workers": 1, "wait": "ACTIVE", "limit": None},
            {"axis": axis, "level": 2, "omp": budget, "blas": 1,
             "workers": 1, "wait": "PASSIVE", "limit": None},
        ]

    levels = []
    for value in counts:
        if isinstance(value, bool) or not isinstance(value, int) or value < 1:
            raise ValueError("counts must contain positive integers")
        if value <= budget and value not in levels:
            levels.append(value)
    rows = []
    for level in levels:
        row = {"axis": axis, "level": level, "omp": 1, "blas": 1,
               "workers": 1, "wait": None, "limit": None}
        if axis == "omp":
            row["omp"] = level
        elif axis == "blas":
            row["blas"] = level
        elif axis == "workers":
            row["workers"] = level
        else:  # limit sweeps runtime --blas-threads against a fixed pre-start maximum
            row["blas"] = budget
            row["limit"] = level
        rows.append(row)
    return rows


def thread_env(config: dict) -> dict[str, str]:
    """Return thread-related environment overrides requested by ``config``."""
    overrides = {}
    if config.get("omp") is not None:
        overrides["OMP_NUM_THREADS"] = str(config["omp"])
    if config.get("wait") is not None:
        overrides["OMP_WAIT_POLICY"] = str(config["wait"])
    if config.get("blas") is not None:
        # OpenBLAS reads this before its worker pool is initialized. ``limit``
        # is the runtime --blas-threads request and must not alter this value.
        overrides["OPENBLAS_NUM_THREADS"] = str(config["blas"])
    return overrides


_BLAS_READBACK = re.compile(
    r"^blas threads:\s*\d+\s*\([^\n]*?read back\s+(\d+)\s*\)", re.I | re.M
)
_OMP_READBACK = re.compile(r"^\s*omp threads\s*:\s*(\d+)\s*$", re.I | re.M)
_WORKERS_READBACK = re.compile(r"\b(\d+)\s+worker processes\b", re.I)


def readback(log_text: str, config: dict) -> dict:
    """Extract actual runtime thread values only where output proves them.

    Values are populated only from explicit output, never from requested
    settings in ``config``.
    """
    blas = _BLAS_READBACK.search(log_text)
    omp = _OMP_READBACK.search(log_text)
    workers = _WORKERS_READBACK.search(log_text)
    return {
        "omp_readback": int(omp.group(1)) if omp else None,
        "blas_readback": int(blas.group(1)) if blas else None,
        "workers_readback": int(workers.group(1)) if workers else None,
    }
