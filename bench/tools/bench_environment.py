"""Collect reproducibility metadata for the performance benchmark driver.

This module is deliberately observational: it does not invoke a build system or
infer build flags from a nearby build directory.  Facts that cannot be established safely are reported as
``unknown`` rather than inferred from the current checkout.
"""

from __future__ import annotations

import hashlib
import os
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Mapping


_VERSION_TIMEOUT = 30
_THREAD_ENV_NAMES = (
    "OMP_NUM_THREADS",
    "OMP_THREAD_LIMIT",
    "OMP_DYNAMIC",
    "OMP_PROC_BIND",
    "OMP_PLACES",
    "OMP_WAIT_POLICY",
    "OPENBLAS_NUM_THREADS",
    "GOTO_NUM_THREADS",
    "MKL_NUM_THREADS",
    "MKL_DYNAMIC",
    "BLIS_NUM_THREADS",
    "VECLIB_MAXIMUM_THREADS",
    "NUMEXPR_NUM_THREADS",
)


def _run(command: list[str], *, cwd: Path | None = None,
         env: Mapping[str, str] | None = None, timeout: int = _VERSION_TIMEOUT):
    """Run a metadata command without a shell; return output and status."""
    try:
        result = subprocess.run(
            command, cwd=cwd, env=None if env is None else dict(env),
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, errors="replace", timeout=timeout, check=False,
        )
        return result.stdout.strip(), result.returncode, None
    except subprocess.TimeoutExpired as exc:
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        return str(output).strip(), None, "timeout"
    except OSError as exc:
        return "", None, str(exc)


def _sha256(path: Path) -> str | None:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return None


def _git_metadata(root: Path) -> dict:
    sha, code, error = _run(["git", "-C", str(root), "rev-parse", "HEAD"])
    if code != 0 or not sha:
        return {"sha": None, "dirty": None,
                "status": error or "git rev-parse failed"}
    status, status_code, status_error = _run(
        ["git", "-C", str(root), "status", "--porcelain", "--untracked-files=normal"]
    )
    return {
        "sha": sha,
        "dirty": bool(status) if status_code == 0 else None,
        "status": status_error or (None if status_code == 0 else "git status failed"),
    }


def _binary_metadata(binary: Path) -> dict:
    info = {"path": str(binary), "sha256": None,
            "version": {"text": None, "returncode": None, "error": None},
            "linkage": {"tool": None, "needed": [], "status": "unknown"},
            "compiler": "unknown", "flags": "unknown", "blas": "unknown"}
    info["sha256"] = _sha256(binary)
    if not binary.is_file():
        info["version"]["error"] = "binary does not exist or is not a regular file"
        info["linkage"]["status"] = "binary unavailable"
        return info

    # Keep version probing away from the caller's working directory and HOME;
    # some executables create configuration or output files during startup.
    with tempfile.TemporaryDirectory(prefix="oxtb-bench-version-") as temporary:
        probe_dir = Path(temporary)
        probe_env = {"PATH": os.environ.get("PATH", ""),
                     "HOME": str(probe_dir / "home"),
                     "LANG": "C", "LC_ALL": "C"}
        Path(probe_env["HOME"]).mkdir()
        output, code, error = _run([str(binary), "--version"], cwd=probe_dir,
                                   env=probe_env)
    info["version"] = {"text": output or None, "returncode": code, "error": error}
    # The oxtb 'compiled by' line names an author, not a compiler.

    # readelf is an inspection utility; unlike ldd it does not execute the
    # target.  Restrict parsing to dynamic NEEDED records and mark absence or
    # unsupported formats explicitly.
    readelf = shutil.which("readelf")
    if readelf:
        dynamic, rc, err = _run([readelf, "-d", str(binary)])
        if rc == 0:
            needed = re.findall(r"Shared library: \[([^]]+)\]", dynamic)
            info["linkage"] = {"tool": "readelf -d", "needed": needed,
                               "status": "inspected"}
            blas_names = [name for name in needed
                          if any(token in name.lower() for token in
                                 ("blas", "openblas", "mkl", "blis"))]
            info["blas"] = ", ".join(blas_names) if blas_names else "unknown"
        else:
            info["linkage"] = {"tool": "readelf -d", "needed": [],
                               "status": err or "inspection failed"}
    else:
        info["linkage"]["status"] = "readelf unavailable"
    return info


def environment(root, binaries, env) -> dict:
    """Return JSON-serializable machine, checkout, binary and thread metadata.

    ``root`` is the repository root, ``binaries`` maps descriptive roles to
    executable paths, and ``env`` is the effective environment intended for
    benchmark subprocesses.  Only explicitly whitelisted thread controls from
    that environment are returned; credentials and unrelated settings are not.
    """
    root = Path(root).resolve()
    thread_environment = {name: str(env[name]) for name in _THREAD_ENV_NAMES
                          if name in env}

    affinity = None
    if hasattr(os, "sched_getaffinity"):
        try:
            affinity = sorted(os.sched_getaffinity(0))
        except OSError:
            pass
    cpu_count = os.cpu_count()
    processor = platform.processor() or None
    try:
        cpuinfo = Path('/proc/cpuinfo').read_text(errors='replace')
        model = re.search(r'^model name\s*:\s*(.*)$', cpuinfo, re.M)
        if model:
            processor = model.group(1)
    except OSError:
        pass
    machine = {
        "system": platform.system(),
        "release": platform.release(),
        "version": platform.version(),
        "machine": platform.machine(),
        "processor": processor,
        "logical_cpus": cpu_count,
        "available_cpus": len(affinity) if affinity is not None else cpu_count,
        "cpu_affinity": affinity,
    }
    return {
        "root": str(root),
        "git": _git_metadata(root),
        "machine": machine,
        "python": {"version": platform.python_version(),
                   "implementation": platform.python_implementation()},
        "thread_environment": thread_environment,
        "binaries": {str(role): _binary_metadata(Path(path).resolve())
                     for role, path in binaries.items()},
        "toolchain": {
            "compiler": "unknown (see verbatim --version output)",
            "flags": "unknown (not inferred from checkout)",
            "linking_and_blas": "per-binary linkage inspection; static details may be unknown",
        },
    }
