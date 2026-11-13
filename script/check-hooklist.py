#!/usr/bin/env python3
"""Lint the Description row of HOOKLIST.md (one column per hook) against what Uniswap's hooklist review rejects (read 2026-11-13):
no audit claim, no safety guarantee, no marketing word, no governance claim the source does not make. Percentages only warn. The 450 cap is ours.
`--self-test` proves it fails on ReservHook's two rejected texts and passes on ours."""
import re, sys
from pathlib import Path
LIMIT = 450
BANNED = ["official","verified","audited","audit","safe","trusted","secure","security","guarantee","guaranteed","trustless","battle-tested","production-ready","best","multisig","multi-sig","2-of-3","timelock","insured","never"]
PCT = re.compile(r"\d+(?:\.\d+)?\s?%")
def descriptions(md):
    rows=[l for l in md.splitlines() if l.startswith("| Description |")]
    if len(rows)!=1: raise SystemExit("HOOKLIST.md must hold exactly one '| Description |' row")
    return [c.strip() for c in rows[0].strip().strip("|").split("|")[1:]]
def check(t):
    f,w=[],[]
    if len(t)>LIMIT: f.append(f"{len(t)} characters (cap {LIMIT})")
    for b in BANNED:
        if re.search(rf"(?<![\w-]){re.escape(b)}(?![\w-])",t,re.I): f.append(f"'{b}': a claim the source does not make")
    for m in PCT.findall(t): w.append(f"percent '{m}': recompute from the constants today")
    return f,w
BAD1="The owner, a 2-of-3 Safe, can only set the VRF subscription. Not upgradeable."
BAD2="ETH fees are split 20% to a business share, 20% to a prize pot, and 60% donated."
def self_test():
    md=Path(__file__).resolve().parent.parent.joinpath("HOOKLIST.md").read_text()
    ok=[("fails on ReservHook's 2-of-3 Safe text",bool(check(BAD1)[0])),("warns on every percent of the wrong split",len(check(BAD2)[1])==3),
        ("passes on our descriptions",all(not check(d)[0] and not check(d)[1] for d in descriptions(md))),("fails past the cap",bool(check(descriptions(md)[0]+" x"*200)[0]))]
    for n,k in ok: print(("PASS " if k else "FAIL ")+n)
    return 0 if all(k for _,k in ok) else 1
def main():
    if "--self-test" in sys.argv: return self_test()
    bad=0
    for i,d in enumerate(descriptions(Path(__file__).resolve().parent.parent.joinpath("HOOKLIST.md").read_text())):
        f,w=check(d); print(f"description {i+1}: {len(d)} chars"); [print("  FAIL",m) for m in f]; [print("  warn",m) for m in w]; bad+=len(f)
    return 1 if bad else 0
if __name__=="__main__": sys.exit(main())
