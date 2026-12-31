"""Measure a command's elapsed time and Linux process resource use.

The returned ``peak_rss_kib`` is ``wait4``'s peak-RSS value; Linux may
account for waited descendants and retain a pre-exec floor from the Python
launcher. It is neither a process-tree sum nor a per-worker memory measurement.
``tree_rss_kib`` is the largest sampled sum for the process and descendants.
Tree RSS can double-count shared pages, and periodic sampling can miss short
peaks. ``peak_threads`` is the largest observed thread count of the leader.
Unavailable metrics are ``None`` rather than zero.
"""

import os
import select
import signal
import subprocess
import time


def _read_proc(path):
    # Avoid importing pathlib in the small-job launcher: its resident pages
    # can exceed the peak of a 12-atom gradient. Keep the RSS guard below.
    with open(path, encoding='ascii', errors='replace') as stream:
        return stream.read()


def _proc_snapshot(leader_pid):
    """Return current (tree RSS KiB, leader threads, process count)."""
    members = []
    pending = [leader_pid]
    threads = None
    rss_pages = {}
    page_kib = os.sysconf("SC_PAGE_SIZE") // 1024
    while pending:
        pid = pending.pop()
        if pid in members:
            continue
        proc = f'/proc/{pid}'
        try:
            children = _read_proc(f'{proc}/task/{pid}/children').split()
            statm = _read_proc(f'{proc}/statm').split()
            rss_pages[pid] = int(statm[1])
            if pid == leader_pid:
                for line in _read_proc(f'{proc}/status').splitlines():
                    if line.startswith("Threads:"):
                        threads = int(line.split()[1])
                        break
            members.append(pid)
            pending.extend(int(child) for child in children)
        except (OSError, ValueError, IndexError):
            # Processes can exit between reading the parent and its children.
            continue
    if leader_pid not in members:
        return None, None, None
    rss = sum(rss_pages.values()) * page_kib
    return rss or None, threads, len(members)


def run_measured(argv, cwd, env, timeout, interval_ms=5):
    """Run *argv* and return timing and resource metrics.

    Output is merged as raw bytes into ``cwd/console.log``. A new session lets
    timeout handling terminate the complete process group. The direct child is
    reaped with ``wait4`` so its peak RSS is not confused with sampled tree RSS.
    """
    if not isinstance(argv, list) or not argv or any(not isinstance(arg, str) for arg in argv):
        raise ValueError("argv must be a non-empty list of strings")
    cwd = os.fspath(cwd)
    if timeout <= 0 or interval_ms <= 0:
        raise ValueError("timeout and interval_ms must be positive")
    env = dict(env)
    output_path = os.path.join(cwd, 'console.log')
    started = time.monotonic()
    with open(output_path, 'wb') as output:
        process = subprocess.Popen(argv, cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                                   stdout=output, stderr=subprocess.STDOUT,
                                   start_new_session=True, close_fds=True)
        peak_tree = peak_threads = peak_processes = None
        samples = 0
        deadline = started + timeout
        wait_status = None
        usage = None
        timed_out = False
        interval = interval_ms / 1000.0
        next_sample = started
        pidfd = None
        try:
            pidfd = os.pidfd_open(process.pid)
            while True:
                # Reap/check first, so a completed command is not mistaken for
                # a live sample and exit wakeups are not delayed by polling.
                waited, status, child_usage = os.wait4(process.pid, os.WNOHANG)
                if waited:
                    wait_status, usage = status, child_usage
                    break
                now = time.monotonic()
                if now >= deadline:
                    timed_out = True
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    _, wait_status, usage = os.wait4(process.pid, 0)
                    break
                if now >= next_sample:
                    tree, threads, count = _proc_snapshot(process.pid)
                    samples += 1
                    if tree is not None:
                        peak_tree = tree if peak_tree is None else max(peak_tree, tree)
                    if threads is not None:
                        peak_threads = threads if peak_threads is None else max(peak_threads, threads)
                    if count is not None:
                        peak_processes = count if peak_processes is None else max(peak_processes, count)
                    next_sample = time.monotonic() + interval
                delay = min(max(0.0, next_sample - time.monotonic()),
                            max(0.0, deadline - time.monotonic()))
                select.select([pidfd], [], [], delay)
        finally:
            if pidfd is not None:
                os.close(pidfd)
            # A command that exits while leaving background workers must not
            # leave those workers behind. This group is private to this run.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            if wait_status is None:
                _, wait_status, usage = os.wait4(process.pid, 0)
            process.returncode = os.waitstatus_to_exitcode(wait_status)
        elapsed_ms = (time.monotonic() - started) * 1000.0
    returncode = process.returncode
    return {
        "returncode": None if timed_out else returncode,
        "elapsed_ms": elapsed_ms,
        "peak_rss_kib": int(usage.ru_maxrss) if usage is not None else None,
        "tree_rss_kib": peak_tree,
        "peak_threads": peak_threads,
        "peak_processes": peak_processes,
        "samples": samples,
        "timed_out": timed_out,
    }


if __name__ == '__main__':
    # Lightweight private launcher for decision_gate.py. Only measure this
    # process's current RSS: its own wait4 high-water mark can predate exec.
    import json
    import sys

    def resident_kib():
        return int(_read_proc('/proc/self/statm').split()[1]) * os.sysconf('SC_PAGE_SIZE') // 1024

    # Start the actual monitor after importing its modules. A fresh fork
    # avoids charging all the import-time file-backed pages to a small job.
    # The monitor remains single-threaded and the job is its direct child.
    monitor = os.fork()
    if monitor:
        sys.exit(os.waitstatus_to_exitcode(os.waitpid(monitor, 0)[1]))
    before = resident_kib()
    result = run_measured(sys.argv[2:], os.getcwd(), os.environ, float(sys.argv[1]))
    result['launcher_peak_kib'] = max(before, resident_kib())
    print(json.dumps(result))
