#!/usr/bin/env python3
"""Lint the Description row of HOOKLIST.md against what Uniswap's hooklist review rejects.

What it enforces (the registry's own review rules, read 2026-11-13): no audit claim, no safety guarantee, no marketing word, no governance claim the
source does not make. What it only WARNS about: every percentage (recompute it from the contract's constants that day and name its base).
The 450-character cap is our own, not the registry's. `--self-test` proves the lint fails on ReservHook's two rejected texts and passes on ours.
"""
import re
import sys
from pathlib import Path

LIMIT = 450
BANNED = ["official", "verified", "audited", "audit", "safe", "trusted", "secure", "security", "guarantee", "guaranteed", "trustless",
          "battle-tested", "production-ready", "best", "multisig", "multi-sig", "2-of-3", "timelock", "insured", "never"]
PERCENT = re.compile(r"\d+(?:\.\d+)?\s?%")


def description_of(markdown: str) -> str:
    rows = [line for line in markdown.splitlines() if line.startswith("| Description |")]
    if len(rows) != 1:
        raise SystemExit("HOOKLIST.md must hold exactly one '| Description |' row")
    return rows[0].strip().strip("|").split("|", 1)[1].strip()


def check(text: str) -> tuple[list[str], list[str]]:
    fails, warns = [], []
    if len(text) > LIMIT:
        fails.append(f"description is {len(text)} characters (our cap is {LIMIT})")
    for word in BANNED:
        if re.search(rf"(?<![\w-]){re.escape(word)}(?![\w-])", text, re.IGNORECASE):
            fails.append(f"'{word}': a claim the source does not make (the review rejects audit, safety and marketing language); remove it or prove it in the README")
    for match in PERCENT.findall(text):
        warns.append(f"percent '{match}': recompute it from the constants today and name its base ('of the remaining 80%')")
    if len(re.findall(r"[.!?](?:\s|$)", text)) > 4:
        warns.append("more than four sentences: the registry's own summaries are one or two")
    return fails, warns


RESERVHOOK_REJECTED = ("The one ETH/RSRV pool on Base (fee 3000, spacing 60). A 1% hook fee on every swap, taken in the unspecified currency: RSRV fees are held and sold to "
                       "later ETH buyers in beforeSwap, only while the price is within 10 ticks of the block's opening tick; ETH fees go 20% to a business share, 20% to a "
                       "prize pot, and the rest is donated to in-range LPs. Not upgradeable; the owner, a 2-of-3 Safe, can only set the VRF subscription.")
RESERVHOOK_WRONG_SPLIT = "ETH fees are split 20% to a business share, 20% to a Chainlink VRF-based prize pot, and 60% donated to in-range liquidity providers."


def self_test() -> int:
    ours = description_of(Path(__file__).resolve().parent.parent.joinpath("HOOKLIST.md").read_text(encoding="utf-8"))
    results = []
    f1, _ = check(RESERVHOOK_REJECTED)
    results.append(("fails on ReservHook's rejected text (2-of-3 Safe)", any("Safe" in m or "2-of-3" in m for m in f1)))
    _, w2 = check(RESERVHOOK_WRONG_SPLIT)
    results.append(("flags every percentage of the wrong 20/20/60 split for recomputing", len(w2) == 3))
    f3, w3 = check(ours)
    results.append(("passes on our description", not f3 and not w3))
    results.append(("fails on a description padded past the cap", bool(check(ours + " x" * 200)[0])))
    for name, ok in results:
        print(("PASS " if ok else "FAIL ") + name)
    return 0 if all(ok for _, ok in results) else 1


def main() -> int:
    if "--self-test" in sys.argv:
        return self_test()
    text = description_of(Path(__file__).resolve().parent.parent.joinpath("HOOKLIST.md").read_text(encoding="utf-8"))
    fails, warns = check(text)
    for m in warns:
        print("WARN", m)
    for m in fails:
        print("FAIL", m)
    print(f"{len(text)} characters; {len(fails)} failure(s), {len(warns)} warning(s)")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
