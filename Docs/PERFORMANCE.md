# Performance and soak verification

## Representative core workload

`Scripts/performance-soak.sh` creates a bounded temporary portfolio of real Git
repositories, then measures the production `RepositoryScanner`, `GitClient`, and
four-wide `RepositoryInspectionCoordinator` path repeatedly. Every repository
must be discovered and inspected successfully, and every iteration must remain
below the configured duration ceiling.

Defaults are 250 repositories, five iterations, and 120 seconds per iteration.
Safety caps are 1,000 repositories, 50 iterations, and 600 seconds. The script
removes only its own `mktemp` directory and emits one JSON measurement per
iteration. It never scans the user's portfolio. The release-mode harness is a
target of the main package, so it uses the repository's checked-in
`Package.resolved` and refuses to update dependency versions while running.

```sh
./Scripts/performance-soak.sh

PROJECT_CONTROL_PERFORMANCE_REPOSITORIES=500 \
PROJECT_CONTROL_PERFORMANCE_ITERATIONS=10 \
PROJECT_CONTROL_PERFORMANCE_MAXIMUM_MILLISECONDS=120000 \
  ./Scripts/performance-soak.sh
```

To retain a reviewable evidence bundle, first create a private parent directory
and provide a new absolute child path:

```sh
install -d -m 700 .build/performance-evidence-parent
PROJECT_CONTROL_PERFORMANCE_EVIDENCE_DIRECTORY="$PWD/.build/performance-evidence-parent/run" \
  ./Scripts/performance-soak.sh
```

The new directory contains canonical JSON Lines measurements, a metadata JSON
record with the result, timing summary, source revision/cleanliness, OS,
hardware, Swift toolchain, and dependency-lock digest, plus the exact
`Package.resolved` used by the run. The script refuses an existing destination
instead of replacing prior evidence.

CI runs a 50-repository smoke. The scheduled/manual soak workflow runs the
500-repository, ten-iteration release profile. The soak workflow uploads the
complete evidence bundle for every successful run.

In a private repository GitHub bills macOS runners, so CI and the scheduled soak are skipped
there. Start either by hand under Actions with Run workflow (or `gh workflow run ci.yml` or
`gh workflow run soak.yml`), or set the repository variable `CI_IN_PRIVATE` to `true` to have
both run by themselves.

## Many sessions at once

A command to all projects starts as many sessions as `MacRoom` allows: one for each 400 MB
of memory, no more than one start for each processor core at a time, and none while macOS
reports too little memory, too much load, or heat. The next ones begin as soon as those
before them work.

Measured on 2026-12-25 with an optimised build, Home on the page, and a stand-in for the
tool that streams 25 pieces of text a second and brings a history of 300 steps, on a recent
Mac:

| Projects in one command | All begun after | At the same time | Main thread of the app | Its memory | All done after |
|---|---|---|---|---|---|
| 100 | 3.4 s | 100 | 6 % | 256 MB | 22 s, each worked 18 s |
| 150 | 20 s | 122, the most its memory allowed | not measured | 317 MB | 56 s |

In the cloud no room on this Mac is needed. Up to 16 sessions (as many as the Mac has
processor cores, and at least four) begin at the same time, and the next ones when those have
begun. Changes that come together are saved together. Measured the same way with 100 projects on a
folder that plays GitHub, and a stand-in for both clouds:

| Tool | Where each project can run was known after | All begun after | Main thread while they begin, and while all work | Memory of the app |
|---|---|---|---|---|
| Claude Code | 2.8 s | 5.9 s | 48 %, 4 % | 114 MB |
| Codex | 2.2 s | 4.7 s | 41 %, 2 % | 118 MB |

The real tools and GitHub take longer to answer. Each project with a session at work is asked
for once a minute, six projects at a time. For Codex one small program stays open for each
session that works.

The tools themselves need more than the app: a session of Claude Code took 47 MB before it
ran anything, and 60 threads of Codex together 172 MB, both without a network. What the
sessions run, such as compilers and tests, decides how many a Mac can really take.

## Interpretation and additional profiling

The ceiling is a regression guard, not a universal latency promise. Compare
median, maximum, and failure count only on equivalent hardware. Investigate any
timeout, repository-count mismatch, inspection failure, monotonic slowdown, or
unbounded memory growth.

Before public release, profile the notarized UI with a representative encrypted
database and verify launch, search, section switching, source rendering, backup,
restore, and snapshot publication. Record peak resident memory, main-thread
stalls, energy impact, and database growth. That UI/instrumentation run requires
a full Xcode/Instruments environment and representative owner-approved data; it
is external evidence until actually executed.
