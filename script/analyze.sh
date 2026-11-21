#!/usr/bin/env bash
# Static analysis gate for src/: forge lint, slither and aderyn. Fails on any finding that is not reviewed in
# analysis/accepted.json (each entry carries the reason it is safe), and on any reviewed entry no longer found.
# Run alone (the three tools compile the tree): bash script/analyze.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for t in forge slither aderyn python3; do command -v "$t" >/dev/null || { echo "STOP: $t not installed" >&2; exit 1; }; done
# every deployed contract and linked library fits EIP-170 at foundry.toml's optimizer setting
nice forge build --skip test --skip script > /dev/null
python3 script/sizes.py .forge/out > /dev/null || { python3 script/sizes.py .forge/out; echo "STOP: a contract is over 24,576 bytes" >&2; exit 1; }
# the app's ABI copy and the agent file are the build's, not a hand copy (a stale copy decodes wrong silently)
python3 script/agent-file.py --check || { echo "STOP: the app's ABI or agent file is stale: python3 script/agent-file.py" >&2; exit 1; }
python3 script/on-chain-check.py --self-test > /dev/null && python3 script/on-chain-check.py > /dev/null || { python3 script/on-chain-check.py; echo "STOP: docs/ON-CHAIN.md does not name the chain record" >&2; exit 1; }
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
nice forge lint src --json > "$out/forge.json" 2> "$out/forge.err" || { cat "$out/forge.err" >&2; exit 1; }
# slither exits non-zero whenever it finds anything; its JSON is checked below instead
nice slither . --filter-paths "lib/|test/|script/" --exclude-dependencies --json "$out/slither.json" > "$out/slither.log" 2>&1 || true
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get('success') else 1)" "$out/slither.json" \
  || { tail -20 "$out/slither.log" >&2; echo "STOP: slither did not finish" >&2; exit 1; }
nice aderyn . --src src --output "$out/aderyn.json" > "$out/aderyn.log" 2>&1 || { tail -20 "$out/aderyn.log" >&2; exit 1; }
python3 analysis/findings.py "$out/forge.json" "$out/slither.json" "$out/aderyn.json" > "$out/current.jsonl"
[ -s "$out/current.jsonl" ] || { echo "STOP: the analysers reported nothing at all, which is not believable" >&2; exit 1; }
[ -n "${ANALYZE_KEEP:-}" ] && cp "$out/current.jsonl" "$ANALYZE_KEEP"
python3 analysis/check.py "$out/current.jsonl"
