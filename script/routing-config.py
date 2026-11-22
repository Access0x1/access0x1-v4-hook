#!/usr/bin/env python3
"""Gate G-RH3 (plan 08 part P) and its twin on every chain Uniswap routes: read Uniswap's public routing config
(github.com/Uniswap/guidestar-public, config/<chain>.json) on the day, and say where Mandate's hook stands in it.

Run: python3 script/routing-config.py            (reads through `gh api`; sends nothing, signs nothing)

For each chain the config lists (1, 130, 4663, 8453) it prints the config commit it read, the two switches
(adhoc_hook_quotes_enabled, unknown_hook_admission_enabled), how many pools `hooks` names (by pool key, with customQuote)
and how many hook addresses `adhoc_hooks` names (and how many of those bypass the depth gate), then whether the hook
address this repository will deploy on that chain (deployments/<id>.rehearsal.json; script/robinhood.sh EXPECT_HOOK on 4663)
appears in either list.

PASS (G-RH3): the config was read today and the two switches are printed; the allowlist request then names the list that
fits Mandate. Mandate returns a swap delta (beforeSwapReturnDelta), so the router cannot quote it from the pool's curve alone:
the request asks for a `hooks` entry (the pool key with customQuote true), the shape the one delta-returning pool already on
4663 has. `adhoc_hooks` admits a hook by address and is still subject to the depth gate (G-RH2) unless bypassDepthGate is set.
Exit status 1 if a config cannot be read or a switch is missing (the file's shape changed: read it by hand before filing).
"""
import base64, json, os, re, subprocess, sys

REPO = "Uniswap/guidestar-public"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def gh(path):
    out = subprocess.run(["gh", "api", path], capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"STOP: gh api {path}: {out.stderr.strip()}")
    return json.loads(out.stdout)


def our_hook(chain):
    pin = os.path.join(ROOT, "deployments", f"{chain}.rehearsal.json")
    if os.path.exists(pin):
        return json.load(open(pin)).get("hook")
    if chain == 4663:
        m = re.search(r"^EXPECT_HOOK=(0x[0-9a-fA-F]{40})", open(os.path.join(HERE, "robinhood.sh")).read(), re.M)
        return m.group(1) if m else None
    return None


def main():
    head = gh(f"repos/{REPO}/commits?path=config&per_page=1")[0]
    sha, when = head["sha"], head["commit"]["committer"]["date"]
    print(f"{REPO} config at {sha[:10]} ({when})")
    names = [e["name"] for e in gh(f"repos/{REPO}/contents/config?ref={sha}")]
    chains = sorted(int(n[:-5]) for n in names if re.fullmatch(r"\d+\.json", n))
    bad = 0
    for chain in chains:
        d = json.loads(base64.b64decode(gh(f"repos/{REPO}/contents/config/{chain}.json?ref={sha}")["content"]))
        adhoc_on, admit_on = d.get("adhoc_hook_quotes_enabled"), d.get("unknown_hook_admission_enabled")
        if adhoc_on is None or admit_on is None:
            print(f"  {chain}: a switch is missing (keys: {sorted(d)})")
            bad = 1
            continue
        hooks, adhoc = d.get("hooks", []), d.get("adhoc_hooks", [])
        bypass = sum(1 for a in adhoc if a.get("bypassDepthGate"))
        custom = sum(1 for h in hooks if h.get("customQuote"))
        mine = our_hook(chain)
        found = "no hook pinned for this chain"
        if mine:
            low = mine.lower()
            in_hooks = any(h.get("poolKey", {}).get("hooks", "").lower() == low for h in hooks)
            in_adhoc = any(a.get("address", "").lower() == low for a in adhoc)
            found = f"our hook {mine}: in hooks {in_hooks}, in adhoc_hooks {in_adhoc}"
        print(f"  {chain}: adhoc_hook_quotes_enabled {adhoc_on}, unknown_hook_admission_enabled {admit_on}; "
              f"hooks {len(hooks)} ({custom} customQuote); adhoc_hooks {len(adhoc)} ({bypass} bypass the depth gate); {found}")
    print("request: a `hooks` entry (pool key, customQuote true) for each Mandate pool, after its stage 2; Mandate returns a swap delta")
    return bad


if __name__ == "__main__":
    sys.exit(main())
