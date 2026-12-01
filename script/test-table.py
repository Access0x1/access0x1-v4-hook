#!/usr/bin/env python3
"""THE TESTS PER FILE, AS docs/PROOF.md STATES THEM: read a saved `forge test` log and print the markdown table.

    forge test > .forge/test.out 2>&1; python3 script/test-table.py .forge/test.out

Each `Ran N tests for <file>:<suite>` line is one suite; a file with more than one suite gets "(in K suites)". The last row is
the totals, which must equal the run's own summary line (`... N tests passed, 0 failed, 0 skipped (N total tests)`), or it stops.
"""
import re
import sys
from collections import OrderedDict

if len(sys.argv) != 2:
    sys.exit("usage: python3 script/test-table.py <forge test log>")
text = open(sys.argv[1], encoding="utf-8").read()
suite = re.compile(r"^Ran (\d+) tests? for (\S+?):(\w+)$", re.M)
summary = re.compile(r"Ran (\d+) test suites? in .*?: (\d+) tests passed, (\d+) failed, (\d+) skipped \((\d+) total tests\)")
files = OrderedDict()
for n, path, _ in suite.findall(text):
    t, k = files.get(path, (0, 0))
    files[path] = (t + int(n), k + 1)
tail = summary.findall(text)
if not files or not tail:
    sys.exit("STOP: no suite lines or no summary line in the log")
n_suites, passed, failed, skipped, total = map(int, tail[-1])
tests = sum(t for t, _ in files.values())
suites = sum(k for _, k in files.values())
if failed or skipped or passed != total:
    sys.exit(f"STOP: the run did not pass whole: {passed} passed, {failed} failed, {skipped} skipped of {total}")
if tests != total or suites != n_suites:
    sys.exit(f"STOP: the suite lines add up to {tests} tests in {suites} suites; the summary says {total} in {n_suites}")
print("| File | Tests |")
print("|---|---|")
for path in sorted(files):
    t, k = files[path]
    print(f"| `{path}` | {t}{f' (in {k} suites)' if k > 1 else ''} |")
print(f"| **{len(files)} files, {suites} suites** | **{tests}** |")
