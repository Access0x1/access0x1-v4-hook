#!/usr/bin/env python3
"""Every contract a deploy created, source-verified on the explorer the Uniswap hooklist reads for that chain.

    python3 script/utils/explorer_verify.py status <broadcast record> <chain id>
    python3 script/utils/explorer_verify.py verify <broadcast record> <chain id>
    python3 script/utils/explorer_verify.py json   <broadcast record> <chain id>
    python3 script/utils/explorer_verify.py free   <verified address> <chain id>

The hooklist (github.com/Uniswap/hooklist, chains.json) reads Etherscan's v2 API on Ethereum, Unichain, Base and Arc, and Blockscout's
own API on Robinhood Chain; a hook whose source is not verified THERE is labelled unverified and never analysed. A Sourcify match
alone is not read. script/mainnet.sh and script/robinhood.sh verify on Sourcify inside the deploy run and call this right after.

  status   sends nothing anywhere: asks the explorer whether each contract is verified (on Etherscan, also that the constructor
           arguments it holds are the ones the deploy sent)
  verify   status, then `forge verify-contract` for each contract that is not verified yet, then status again; never a transaction.
           If Etherscan ever says the key's plan does not cover the chain (it did on Base on 2026-10-25; on 2026-11-26 the
           contract module answered the free key on every chain asked, Arc and Base included), it writes `json` instead.
  free     sends nothing: proves verification costs nothing on this chain with the free key, by reading the source of a
           contract the explorer already holds (the chain's PoolManager). Etherscan's free plan refuses the account and proxy
           modules on Arc, Base and others ("Free API access is not supported for this chain", measured 2026-11-26) but answers
           the contract module (getsourcecode, verifysourcecode, checkverifystatus) on every chain: the only module this file
           calls. Blockscout's API needs no key at all.
  json     writes each contract's standard JSON input and constructor arguments into .forge/verify-json/<chain id>/, for the
           explorer's own Verify and Publish page (Solidity, Standard-Json-Input), which needs no paid plan

The contracts are the record's CREATE and CREATE2 transactions and its linked libraries (some already on chain from an earlier run).
The constructor arguments are encoded from the record's own argument list, and each is checked to be the tail of the bytes the deploy
sent; a mismatch stops everything. The Etherscan key is read from ENV_FILE (default ~/.config/estate/etherscan.env), passed to forge in
its environment and to curl on its standard input, never on a command line, never printed.
"""
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
OUT = os.path.join(ROOT, ".forge", "out")
EXPLORERS = {
    1: ("etherscan", "https://api.etherscan.io/v2/api?chainid=1"),
    130: ("etherscan", "https://api.etherscan.io/v2/api?chainid=130"),
    8453: ("etherscan", "https://api.etherscan.io/v2/api?chainid=8453"),
    5042: ("etherscan", "https://api.etherscan.io/v2/api?chainid=5042"),
    1301: ("etherscan", "https://api.etherscan.io/v2/api?chainid=1301"),  # Unichain Sepolia: not on the hooklist, the same API
    4663: ("blockscout", "https://robinhoodchain.blockscout.com/api"),
    57073: ("blockscout", "https://explorer.inkonchain.com/api"),  # Ink: Etherscan's API does not list 57073 (read 2026-11-21)
}
USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
PLAN_REFUSED = ("free api access is not supported", "upgrade your api plan", "not supported for this chain")


def stop(msg):
    sys.exit(f"STOP: {msg}")


def key():
    path = os.environ.get("ENV_FILE", os.path.expanduser("~/.config/estate/etherscan.env"))
    if not os.path.exists(path):
        stop(f"no Etherscan key file at {path}")
    for line in open(path):
        m = re.match(r"\s*(?:export\s+)?ETHERSCAN_API_KEY\s*=\s*['\"]?([^'\"\s]+)", line)
        if m:
            return m.group(1)
    stop(f"ETHERSCAN_API_KEY is not set in {path}")


def get(url, secret=None, tries=4):
    body = ""
    for attempt in range(tries):
        with tempfile.NamedTemporaryFile(delete=False) as f:
            out = f.name
        full = url + (f"&apikey={secret}" if secret else "")
        cfg = f'url = "{full}"\noutput = "{out}"\nuser-agent = "{USER_AGENT}"\nheader = "Accept: application/json"\nsilent\nmax-time = 30\n'
        subprocess.run(["curl", "-K", "-"], input=cfg, capture_output=True, text=True)
        body = open(out).read() if os.path.exists(out) else ""
        os.unlink(out)
        try:
            data = json.loads(body)
            if not (isinstance(data, dict) and "rate limit" in str(data.get("result", "")).lower()):
                return data
        except ValueError:
            pass
        time.sleep(2 + 2 * attempt)
    stop(f"the explorer gave no JSON after {tries} tries: {body[:160]!r}")


def source_path(name):
    for base in ("src", "script"):
        for path in glob.glob(os.path.join(ROOT, base, "**", "*.sol"), recursive=True):
            if re.search(rf"^\s*(abstract\s+)?(contract|library)\s+{re.escape(name)}\b", open(path).read(), re.M):
                return os.path.relpath(path, ROOT)
    stop(f"no source file declares {name}")


def constructor_args(name, path, arguments):
    artifact = os.path.join(OUT, os.path.basename(path), f"{name}.json")
    if not os.path.exists(artifact):
        stop(f"no build artifact {artifact}: run forge build first")
    abi = json.load(open(artifact))["abi"]
    ctor = next((x for x in abi if x["type"] == "constructor"), None)
    if not ctor or not ctor["inputs"]:
        return ""

    def kind(p):
        if p["type"].startswith("tuple"):
            return "(" + ",".join(kind(c) for c in p["components"]) + ")" + p["type"][5:]
        return p["type"]

    sig = "constructor(" + ",".join(kind(p) for p in ctor["inputs"]) + ")"
    run = subprocess.run(["cast", "abi-encode", sig, *[str(a) for a in arguments]], capture_output=True, text=True)
    if run.returncode != 0:
        stop(f"cast abi-encode {sig} for {name}: {run.stderr.strip()[:200]}")
    return run.stdout.strip()


def contracts(record_path):
    rec = json.load(open(record_path))
    found, seen = [], set()
    for t in rec["transactions"]:
        if t.get("transactionType") not in ("CREATE", "CREATE2") or not t.get("contractAddress"):
            continue
        name, addr = t["contractName"], t["contractAddress"]
        path = source_path(name)
        args = constructor_args(name, path, t.get("arguments") or [])
        sent = (t.get("transaction") or {}).get("input", "").lower()
        if args and not sent.endswith(args[2:].lower()):
            stop(f"{name}: the encoded constructor arguments are not the tail of the bytes the deploy sent")
        found.append({"name": name, "path": path, "address": addr, "args": args})
        seen.add(addr.lower())
    for lib in rec.get("libraries") or []:
        path, name, addr = lib.split(":")
        if addr.lower() not in seen:
            found.append({"name": name, "path": path, "address": addr, "args": "", "earlier": True})
            seen.add(addr.lower())
    return found, rec.get("libraries") or []


def verified(chain, c, secret):
    kind, url = EXPLORERS[chain]
    if kind == "etherscan":
        d = get(f"{url}&module=contract&action=getsourcecode&address={c['address']}", secret)
        r = (d.get("result") or [{}])[0] if isinstance(d.get("result"), list) else {}
        if not r.get("SourceCode"):
            return False, "not verified"
        held = (r.get("ConstructorArguments") or "").lower()
        if c["args"] and held != c["args"][2:].lower():
            return False, "verified, but with other constructor arguments than the deploy sent"
        return True, f"{r.get('ContractName')} ({r.get('CompilerVersion')})"
    d = get(f"{url}/v2/smart-contracts/{c['address']}")
    if d.get("is_verified"):
        return True, f"{d.get('name')} ({d.get('compiler_version')})"
    return False, "not verified"


def forge_verify(chain, c, libraries, secret, json_only=False):
    kind, url = EXPLORERS[chain]
    cmd = ["forge", "verify-contract", c["address"], f"{c['path']}:{c['name']}", "--chain", str(chain), "--verifier", kind,
           "--verifier-url", url if kind == "etherscan" else url + "/"]
    if c["args"]:
        cmd += ["--constructor-args", c["args"]]
    for lib in libraries:
        cmd += ["--libraries", lib]
    cmd += ["--show-standard-json-input"] if json_only else ["--watch"]
    env = {k: v for k, v in os.environ.items() if k not in ("FOUNDRY_BROADCAST", "FOUNDRY_CACHE_PATH")}  # a fork run's; the main cache
    if secret:
        env["ETHERSCAN_API_KEY"] = secret
    run = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, env=env)
    text = (run.stdout + run.stderr).replace(secret, "<key>") if secret else run.stdout + run.stderr
    return run.returncode, run.stdout, text


def write_json(chain, todo, libraries, secret):
    folder = os.path.join(ROOT, ".forge", "verify-json", str(chain))
    os.makedirs(folder, exist_ok=True)
    for c in todo:
        code, out, text = forge_verify(chain, c, libraries, secret, json_only=True)
        if code != 0:
            stop(f"forge could not write the standard JSON input for {c['name']}: {text.strip()[-300:]}")
        path = os.path.join(folder, f"{c['name']}-{c['address']}.json")
        open(path, "w").write(out)
        open(path[:-5] + ".args.txt", "w").write((c["args"][2:] if c["args"] else "") + "\n")
        print(f"json {c['name']} {c['address']}: {os.path.relpath(path, ROOT)} (constructor arguments in the .args.txt beside it)")
    print("on the explorer: the contract's page, Verify and Publish, compiler type Solidity (Standard-Json-Input), compiler "
          "v0.8.38, licence \"No License (None)\" (the sources say UNLICENSED); upload the .json, paste the .args.txt as the constructor arguments (empty for a library)")


def free(chain, address, secret):
    kind, url = EXPLORERS[chain]
    if kind == "etherscan":
        d = get(f"{url}&module=contract&action=getsourcecode&address={address}", secret)
        r = d.get("result")
        if any(p in str(r).lower() for p in PLAN_REFUSED):
            stop(f"Etherscan refuses the free key's contract calls on chain {chain} ({str(r)[:120]}): use `json` and the explorer's own "
                 "Verify and Publish page, which costs nothing")
        row = r[0] if isinstance(r, list) and r else {}
        if str(d.get("status")) != "1" or not row.get("SourceCode"):
            stop(f"Etherscan holds no source for {address} on chain {chain}, so this proves nothing: {str(r)[:120]}")
        print(f"ok   verification on Etherscan costs nothing on chain {chain}: the free key reads {row.get('ContractName')} "
              f"at {address} through the contract module, the only module verification uses")
        return 0
    d = get(f"{url}/v2/smart-contracts/{address}")
    if not d.get("is_verified"):
        stop(f"Blockscout does not hold {address} as verified on chain {chain}, so this proves nothing")
    print(f"ok   verification on Blockscout costs nothing on chain {chain}: its API answers with no key ({d.get('name')} at {address})")
    return 0


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("status", "verify", "json", "free"):
        sys.exit(__doc__)
    mode, record, chain = sys.argv[1], sys.argv[2], int(sys.argv[3])
    if chain not in EXPLORERS:
        stop(f"chain {chain} has no explorer here")
    kind = EXPLORERS[chain][0]
    secret = key() if kind == "etherscan" else None
    if mode == "free":
        return free(chain, record, secret)
    found, libraries = contracts(record)
    print(f"{len(found)} contracts in {os.path.relpath(record, ROOT)}, on {kind} for chain {chain}")
    if mode == "json":
        write_json(chain, found, libraries, secret)
        return 0
    todo = []
    for c in found:
        good, why = verified(chain, c, secret)
        tag = " (on chain from an earlier run)" if c.get("earlier") else ""
        print(f"{'ok  ' if good else 'MISS'} {c['name']} {c['address']}{tag}: {why}")
        if not good:
            todo.append(c)
        time.sleep(0.4)  # Etherscan's free plan answers 3 calls a second
    if mode == "status" or not todo:
        print(f"explorer: {len(found) - len(todo)} of {len(found)} verified")
        return 1 if todo else 0
    for c in todo:
        code, _, text = forge_verify(chain, c, libraries, secret)
        if any(p in text.lower() for p in PLAN_REFUSED):
            print(f"note the key's plan does not cover chain {chain} for verification: writing the files for the explorer's own page")
            write_json(chain, todo, libraries, secret)
            return 2
        last = [l for l in text.strip().splitlines() if l.strip()][-1:] or ["(no output)"]
        print(f"{'sent' if code == 0 else 'FAIL'} {c['name']}: {last[0][:200]}")
        time.sleep(1)
    left = [c for c in todo if not verified(chain, c, secret)[0]]
    print(f"explorer: {len(found) - len(left)} of {len(found)} verified")
    return 1 if left else 0


if __name__ == "__main__":
    sys.exit(main())
