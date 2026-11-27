#!/usr/bin/env bash
# COVERAGE OF src/, AS docs/PROOF.md AND THE FRONT PAGE STATE IT: forge coverage over every test but the fork suites (they need a chain and
# return at once without one, so they would add nothing), then the lines, branches and functions of the files under src/ summed from lcov.
#
#   bash script/coverage.sh                 run forge coverage (slow: several minutes on this Mac) and print the sums
#   bash script/coverage.sh --sum <file>    only sum an lcov report already on disk
#
# Prints one line: `coverage of src/: lines H of F, branches H of F, functions H of F` (thousands written out, as PROOF.md writes them).
# One heavy job at a time on this Mac: it refuses to start while forge, anvil, vitest or next build is running.
set -euo pipefail

self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$self_dir/.." && pwd)"

sum() {
  python3 - "$1" <<'EOF'
import sys
t = {k: 0 for k in ("LF", "LH", "BRF", "BRH", "FNF", "FNH")}
src = False
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.strip()
    if line.startswith("SF:"):
        src = line[3:].startswith("src/")
    elif src and ":" in line:
        k, v = line.split(":", 1)
        if k in t:
            t[k] += int(v)
if t["LF"] == 0:
    sys.exit(f"STOP: no src/ file in {sys.argv[1]}")
f = lambda x: f"{x:,}"
print(f"coverage of src/: lines {f(t['LH'])} of {f(t['LF'])}, branches {f(t['BRH'])} of {f(t['BRF'])}, functions {f(t['FNH'])} of {f(t['FNF'])}")
EOF
}

if [ "${1:-}" = "--sum" ]; then
  [ -f "${2:-}" ] || { echo "STOP: --sum needs an lcov file" >&2; exit 1; }
  sum "$2"
  exit 0
fi

# A job WAITING for the machine's lock (lockf -k <lock> <command>) only names the tool in its command line; it is not running it.
# Nor is a shell whose command line merely names one of them (script/heavy-jobs.sh says how a job is told from its mention).
. "$self_dir/heavy-jobs.sh"
if [ -n "$(heavy_jobs 'forge (test|build|script|coverage)|anvil|vitest|next build')" ]; then
  echo "STOP: another heavy job is running (forge, anvil, vitest or next build); one at a time on this Mac" >&2
  exit 1
fi

cd "$repo"
out="$repo/.forge/lcov.info"
mkdir -p "$repo/.forge"
# FORGE_SNAPSHOT_EMIT=false: the gas tests would otherwise rewrite snapshots/*.json with the INSTRUMENTED build's gas (a plain v4 swap
# read 160,978 against 140,723 in a real build). That happened on 2026-11-27 and was caught before it was pushed.
FORGE_SNAPSHOT_EMIT=false forge coverage --report lcov --report-file "$out" --no-match-path 'test/fork/*' >"$repo/.forge/coverage.log" 2>&1 || {
  echo "STOP: forge coverage failed; see .forge/coverage.log" >&2
  exit 1
}
sum "$out"
