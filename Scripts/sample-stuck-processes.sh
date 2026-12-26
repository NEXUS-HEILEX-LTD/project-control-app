#!/bin/sh
# Waits, then records what this job's long-running processes are doing, so a
# run that never finishes leaves evidence of where it blocked. Read-only: it
# never stops or changes a process.
#   usage: sample-stuck-processes.sh <delay-seconds> <output-directory>
set -eu
delay=${1:?usage: $0 <delay-seconds> <output-directory>}
output=${2:?usage: $0 <delay-seconds> <output-directory>}
mkdir -p "$output"
sleep "$delay"
/bin/ps -axo pid,ppid,etime,stat,command > "$output/processes.txt" 2>&1 || true
for pattern in swiftpm-testing-helper xctest ProjectControlPerformanceHarness sandbox-exec xcrun /git python3 project-control; do
    /usr/bin/pgrep -f "$pattern" > "$output/pids.txt" 2>/dev/null || continue
    while IFS= read -r pid; do
        /usr/bin/sample "$pid" 5 -file "$output/sample-$pid.txt" > /dev/null 2>&1 || true
    done < "$output/pids.txt"
done
rm -f "$output/pids.txt"
