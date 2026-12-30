# Cold resource and scaling study

Local Linux measurements on the 0.7.7 development tree with the GFN probes
and resource counters. These are not release-binary timings, an optimization
patch, a cross-method ranking or an automatic thread recommendation.
[Commands and output files](README.md#resource-and-thread-studies-linux).

## What is measured

One fresh process per point. An isolated working directory and HOME, no
restart, the same checkout for parameters. CPU mask 0–7 on a Core Ultra 7
155H, four cores with two logical CPUs each as exposed to Linux. GNU Fortran
Release `-O2`, OpenBLAS, dynamic and static builds. Wall time includes launch,
input, initialization, computation, output, shutdown and monitoring overhead;
parsing and summary writing are outside the measured interval. A pidfd wakes
the monitor on exit, independently of the memory sampling interval. Warmup
is a separate process: it does **not** turn the next SCF into a warm restart.
The same CPU mask applies to every level, not one pinned core per thread.

Three memory quantities answer different questions:

1. `peak_rss_kib` is Linux `wait4` high-water accounting. It may include the
   largest waited descendant and a floor inherited from the launching Python
   process. In a control experiment, launching the same `/bin/true` before
   and after allocating a 64 MiB buffer in the parent gave 7,872 and 73,640
   KiB. Do not infer small-program or per-worker memory from this field.
2. `tree_rss_kib` is the largest observed sum of resident pages in one `/proc`
   traversal, not a sum of individual lifetime peaks. Children are found via
   the leader's `children` file, suitable for the single-thread fork path
   studied here. Reads are not atomic; short processes can disappear between
   reads, and shared pages count once per mapping process. It is **not**
   physical memory, proportional set size or an enforced memory limit.
3. `*_bytes` counters use the actual Fortran element counts and element size
   of selected allocated arrays. They are not total heap traffic or resident
   memory. For example, for M AOs and S independent spin densities, a dense
   real(wp) density requires 8 M² S bytes in these builds. A dense 3N × 3N
   Hessian requires 72 N² bytes. These formulas check the measurements; they
   are not added to RSS. Repeated SCFs overwrite dimensions instead of summing
   them. Orbital coefficient and density arrays are counted separately.

`electrons` counts active electrons, not nuclear charge. `spin_channels`
counts independent spatial density channels, not multiplicity. The classical
force field has no such AO metadata. SCF/SCC and CG iterations are totals
across actual solves. Numerical Hessians issue 6N displaced gradients, while
response and analytic paths count 3N response columns, not 6N new SCFs.
The response gradient functional is not a cold energy/gradient call. Absent
quantities are omitted or null; the driver never substitutes zero for missing RSS.

Scale runs require successful profiles, consistent timing partitions, work
counts, finite output of the required shape and identical output bytes for
repeats of each size. Thread runs use the ordinary CLI and compare scientific
observables across levels and repeats, including every gradient component or
vibrational artifacts and 6N+1 evaluations. These gates detect drift, not an
identical wrong answer; the independent probe and scientific tests still apply.

## C2: water-family size series

Dynamic build, OMP and BLAS at 1, 1 ms target sampling interval. Each row
shows atom counts and median **internal** cold probe times (ms). One warmup
per size, five measured gradient runs or three Hessian runs. The grid grows
by appending copies 4 Å apart, x fastest, with four columns and three rows
per layer. This is a scaling fixture, not a sequence of optimized minima.

| Task | N | Median ms, in order | log-log slope [bootstrap 95%] | R² |
|---|---|---|---|---:|
| GFN-FF gradient | 3/12/48/96 | 0.48/0.75/2.28/6.76 | 0.74 [0.70, 0.82] | 0.919 |
| GFN0 gradient | 3/12/48/96 | 5.80/6.37/15.11/39.48 | 0.53 [0.50, 0.57] | 0.836 |
| GFN1 gradient | 3/12/48/96 | 2.78/3.90/19.50/70.96 | 0.93 [0.90, 0.96] | 0.898 |
| GFN2 gradient | 3/12/48/96 | 6.05/7.04/18.13/53.60 | 0.60 [0.57, 0.63] | 0.847 |
| g-xTB gradient | 3/6/12/24 | 1.31/3.53/9.92/37.75 | 1.61 [1.49, 1.64] | 0.995 |
| g-xTB numerical Hessian | 3/6/12 | 17.69/118.37/750.87 | 2.70 [2.65, 2.80] | >0.999 |
| g-xTB response Hessian | 3/6/12 | 19.25/126.28/742.75 | 2.64 [2.55, 2.74] | >0.999 |
| g-xTB analytic Hessian | 3 | 252.65 | not fit | — |

The fit uses ordinary least squares on log medians, with 2,000 deterministic
within-size resamples. These intervals describe repeat noise, not chemistry,
hardware, choice of range or asymptotic complexity. Initialization dominates
small GFN cases: the last two GFN2 points alone give a local slope of 1.56,
not 0.60. The summary includes local slopes. Do not infer sublinear kernels
from the full-range fits. The analytic sample is a budget check only.

At 96 atoms GFN2 had 192 AOs, 128 shells, 256 active electrons and eight SCC
iterations; the density and coefficient arrays each held 294,912 bytes.
At 12 atoms the numerical g-xTB Hessian took 72 cold gradients and 1,064
SCF iterations; response used one 14-iteration SCF, 36 columns and 388 CG
iterations. Both allocated 10,368 bytes for the final Hessian. The difference
between their median timings is too small to claim an advantage.

## C3: independent parallel layers

One warmup and five formal rounds per setting; 5 ms target sampling interval.
Values are end-to-end median ± MAD, in ms. Each axis is a separate run with
its own control. The ordinary GFN2 gradient uses Taxol (113 atoms). For the
first two axes the other library is set to one thread before process start.
The runtime-limit rows start an eight-thread OpenBLAS pool with OMP=1.

| Build / swept axis | 1 | 2 | 4 | 8 |
|---|---:|---:|---:|---:|
| Dynamic OMP | 171.1 ± 12.0 | 144.6 ± 8.0 | 137.3 ± 3.3 | 161.3 ± 14.7 |
| Static OMP | 150.7 ± 2.9 | 131.5 ± 2.7 | 130.4 ± 0.5 | 135.0 ± 1.5 |
| Dynamic pre-start BLAS | 158.8 ± 1.2 | 161.0 ± 9.0 | 158.4 ± 1.3 | 226.7 ± 20.9 |
| Static pre-start BLAS | 154.9 ± 0.6 | 151.3 ± 0.4 | 142.3 ± 4.3 | 210.0 ± 17.3 |
| Dynamic runtime limit | 175.3 ± 1.3 | 169.0 ± 2.9 | 174.9 ± 2.4 | 208.8 ± 15.2 |
| Static runtime limit | 170.7 ± 7.4 | 167.0 ± 13.1 | 157.8 ± 4.6 | 190.2 ± 11.1 |

At OMP=8 and BLAS=1, ACTIVE/PASSIVE gave 150.3 ± 6.1 / 146.0 ± 2.7 ms
(dynamic) and 139.6 ± 12.4 / 137.1 ± 1.8 ms (static). An earlier three-round
static pilot gave 646.0 / 156.2 ms. The large difference did not reproduce;
there is no general wait-policy recommendation. The runtime limit did read
back 1/2/4/8 while the leader retained eight OS threads. Pre-start BLAS
settings have no direct CLI readback; observed thread counts alone are not
proof of BLAS utilization.

### Numerical Hessian workers

GFN2 `--lvib` on the 33-atom anthracene/maleic anhydride product, 199
reported evaluations in every run. OMP=BLAS=1 throughout. Corresponding
Hessian, spectrum and normal-mode fingerprints matched the serial run.

| Build / metric | 1 | 2 | 4 | 8 |
|---|---:|---:|---:|---:|
| Dynamic ms | 1577.1 ± 14.4 | 1048.0 ± 13.5 | 586.6 ± 16.6 | 396.4 ± 19.6 |
| Static ms | 1538.6 ± 14.7 | 1014.9 ± 15.0 | 562.0 ± 14.6 | 388.7 ± 1.0 |
| Dynamic sampled tree MiB | 27.1 | 72.6 | 117.8 | 208.5 |
| Static sampled tree MiB | 23.5 | 65.8 | 108.7 | 194.4 |
| Observed processes, both builds | 1 | 3 | 5 | 9 |

Eight workers delivered 3.98× and 3.96× the respective serial throughput
on this fixture. The parent is included in the process count. Sampled RSS
grew sharply, but shared pages prevent converting this into a physical-memory
multiplier. This is an existing numerical worker path, not a speedup of the
analytic Hessian or a change to production scheduling.
