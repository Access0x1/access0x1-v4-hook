#!/usr/bin/env python3
"""live_rehearses.py: a live stage never sends the owner back to run a check; it rehearses again itself.

Every wrapper's live stage that rests on a rehearsal (a pin or a rehearsal record) must, before its guard and its SEND prompt:
  1. ask a staleness function why the rehearsal no longer holds (no record, the deployed files changed, the nonce moved),
  2. run the check itself, on a fork (it sends nothing), when there is a reason,
  3. ask again, and stop only if it is still stale.
And no message anywhere may tell the owner to "run check ... again" or "run check ... first": the wrapper knows, so it does it.

  python3 script/utils/live_rehearses.py                 # the three wrappers
  python3 script/utils/live_rehearses.py <file>...        # given copies (the sabotage runs a copy with the old STOP put back)
"""
import re
import sys

STAGES = {
    "script/unichain-sepolia.sh": [("pot", "pot_stale", r'bash "\$self" check pot')],
    "script/mainnet.sh": [("kit", "pin_stale", r'bash "\$self" "\$CHAIN" check')],
    "script/robinhood.sh": [("kit", "fresh_pin kit", None), ("pools", "fresh_pin pools", None)],
}
FRESH = r'bash "\$self" check "\$1"'  # robinhood's fresh_pin runs the check for the stage it is given


def live_block(text, stage):
    m = re.search(r"\n  live\)\n(.*?)\n  [a-z]+\)\n", text, re.S)
    if not m:
        return None
    body = m.group(1)
    s = re.search(r"\n      " + stage + r"\)\n(.*?)\n        ;;", "\n" + body, re.S)
    return s.group(1) if s else None


def check(path, text, stages):
    bad = []
    for line in text.splitlines():
        if re.search(r"stop .*run (bash script/\S+ )?(\$CHAIN )?check( pot| pool| pools)? (again|first)", line):
            bad.append(f"{path}: tells the owner to run a check: {line.strip()[:100]}")
    for stage, stale, runs in stages:
        block = live_block(text, stage)
        if block is None:
            bad.append(f"{path}: no live {stage} stage found")
            continue
        head = block.split("confirm ")[0]
        if stale not in head:
            bad.append(f"{path}: live {stage} does not ask {stale.split()[0]} before its SEND prompt")
        if runs and not re.search(runs, head):
            bad.append(f"{path}: live {stage} does not run the check itself when stale")
        if not runs and not re.search(FRESH, text):
            bad.append(f"{path}: fresh_pin does not run the check itself")
        if stale in head and "guard" in head and head.index(stale) > head.index("guard"):
            bad.append(f"{path}: live {stage} guards the nonce before it asks whether the rehearsal is stale")
    return bad


if __name__ == "__main__":
    files = sys.argv[1:]
    bad = []
    if files:
        for f in files:
            name = next((k for k in STAGES if f.endswith(k.split("/")[-1])), None)
            if not name:
                sys.exit(f"which wrapper is {f}?")
            bad += check(f, open(f).read(), STAGES[name])
    else:
        for name, stages in STAGES.items():
            bad += check(name, open(name).read(), stages)
    if bad:
        print("\n".join(bad))
        sys.exit(1)
    print(f"ok   every live stage rehearses again itself when its rehearsal is stale ({sum(len(v) for v in STAGES.values())} stages, 3 wrappers)")
