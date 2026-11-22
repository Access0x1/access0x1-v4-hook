#!/usr/bin/env python3
"""Gate G-R4's free-entry check (plan 08 part R4): TipJar's `enter` takes no coin.

The draw is free to enter, so `enter` must neither accept a value nor pull a token. Two readings, both required:
  1. the compiled ABI (`forge inspect src/helpers/TipJar.sol:TipJar abi --json`): `enter` is there once, takes no input and is
     `nonpayable`; `isHuman`, which it calls, is `view`;
  2. the source of `enter`'s body: no value, transfer, settle, take, unlock, low-level call or payable anywhere in it, and the
     only things it calls are the ones listed in CALLS (a new call, of any kind, fails the check until it is read and listed).

Usage:  python3 script/enter-is-free.py              check the repository's TipJar (compiles it through forge inspect)
        python3 script/enter-is-free.py --self-test  the checker breaks on a payable ABI, a token pull, a value read and a
                                                    new call, and passes the real source (no compile)
Exit 0 when free, 1 with the reasons otherwise.
Sabotaged 2026-11-21 (restored): `enter` declared payable in TipJar.sol -> red twice ("enter is payable in the ABI, not
nonpayable"; "enter's header says payable"). The one-entry sabotage (a second entry allowed) is script/sabotage.sh's, on the
unit tests.
"""
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "src", "helpers", "TipJar.sol")
TARGET = "src/helpers/TipJar.sol:TipJar"

# Words that move or read a coin, or reach another contract with one.
FORBIDDEN = ["msg.value", "transferFrom", "transfer(", "safeTransfer", ".call", "delegatecall", "settle", "take(", "unlock(",
             "payable", "send("]
# What enter's body may call: its two checks, the day, its two errors, the queue's push and its event.
CALLS = {"_drawOn", "isHuman", "today", "NotHuman", "AlreadyIn", "push", "Entered"}
KEYWORDS = {"if", "for", "while", "return", "returns", "require", "emit", "revert"}


def abi_problems(abi):
    out = []
    enter = [x for x in abi if x.get("type") == "function" and x.get("name") == "enter"]
    if len(enter) != 1:
        return [f"the ABI has {len(enter)} functions named enter, not 1"]
    e = enter[0]
    if e.get("stateMutability") != "nonpayable":
        out.append(f"enter is {e.get('stateMutability')} in the ABI, not nonpayable")
    if e.get("inputs"):
        out.append(f"enter takes {len(e['inputs'])} inputs in the ABI, not 0")
    human = [x for x in abi if x.get("type") == "function" and x.get("name") == "isHuman"]
    if len(human) != 1 or human[0].get("stateMutability") != "view":
        out.append("isHuman is not one view function in the ABI")
    return out


def body_of(source, name):
    m = re.search(r"function\s+" + re.escape(name) + r"\s*\(\s*\)[^{;]*\{", source)
    if not m:
        return None
    depth, i = 1, m.end()
    while i < len(source) and depth:
        depth += {"{": 1, "}": -1}.get(source[i], 0)
        i += 1
    return source[m.start():i]


def source_problems(source):
    body = body_of(source, "enter")
    if body is None:
        return ["no `function enter()` with a body in the source"]
    header, inside = body.split("{", 1)
    out = []
    if "payable" in header:
        out.append("enter's header says payable")
    code = re.sub(r"//[^\n]*", "", inside)
    for word in FORBIDDEN:
        if word in code:
            out.append(f"enter's body holds {word!r}")
    called = set(re.findall(r"\b([A-Za-z_]\w*)\s*\(", code)) - KEYWORDS
    extra = sorted(called - CALLS)
    if extra:
        out.append(f"enter's body calls something not listed: {', '.join(extra)}")
    return out


def compiled_abi():
    r = subprocess.run(["forge", "inspect", TARGET, "abi", "--json"], cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"forge inspect failed:\n{r.stderr}")
    return json.loads(r.stdout)


def self_test():
    source = open(SOURCE).read()
    good_abi = [
        {"type": "function", "name": "enter", "inputs": [], "stateMutability": "nonpayable"},
        {"type": "function", "name": "isHuman", "inputs": [{"type": "address"}], "stateMutability": "view"},
    ]
    payable_abi = json.loads(json.dumps(good_abi))
    payable_abi[0]["stateMutability"] = "payable"
    anchor = "        if (entered[day][msg.sender]) revert AlreadyIn();\n"
    if source.count(anchor) != 1:
        sys.exit("self-test: the anchor line is not in TipJar.sol exactly once")
    pull = source.replace(anchor, anchor + "        IERC20(Currency.unwrap(_coins[0])).safeTransferFrom(msg.sender, address(this), 1);\n")
    value = source.replace(anchor, anchor + "        if (msg.value != 0) revert BadValue();\n")
    call = source.replace(anchor, anchor + "        hook.poolManager();\n")
    cases = [
        ("the real source", source_problems(source), False),
        ("a good ABI", abi_problems(good_abi), False),
        ("a payable ABI", abi_problems(payable_abi), True),
        ("a token pull", source_problems(pull), True),
        ("a value read", source_problems(value), True),
        ("a new call", source_problems(call), True),
    ]
    ok = True
    for name, problems, should_fail in cases:
        fine = bool(problems) == should_fail
        ok &= fine
        print(f"{'ok ' if fine else 'BAD'}  {name}: {'; '.join(problems) if problems else 'free'}")
    return 0 if ok else 1


def main():
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    problems = abi_problems(compiled_abi()) + source_problems(open(SOURCE).read())
    for p in problems:
        print("NOT FREE  " + p)
    if not problems:
        print("free: enter is nonpayable with no inputs, isHuman is view, and enter's body moves and reads no coin")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
