#!/usr/bin/env python3
"""Every contract a deploy created, source-verified on Sourcify and on the explorer the Uniswap hooklist reads for that chain, retried
until it is (never a transaction).

    python3 script/utils/explorer_verify.py status   <source> <chain id>
    python3 script/utils/explorer_verify.py verify   <source> <chain id> [minutes]
    python3 script/utils/explorer_verify.py sourcify <source> <chain id> [minutes]
    python3 script/utils/explorer_verify.py json     <source> <chain id>
    python3 script/utils/explorer_verify.py manifest <broadcast record> <chain id>
    python3 script/utils/explorer_verify.py free     <verified address> <chain id>

<source> is where the contracts are named, each with its name, address and constructor arguments:
  - a live record deployments/<id>.mandate.json holding "contracts" (written by the wrappers from the stage's own manifest), or
  - a broadcast record whose "returns" hold the kit's "manifest" (MainnetKit.kit(), RobinhoodChain.kit(): every contract is created
    through CreateX's CREATE3, so forge's record shows each as a CALL to CreateX, not a creation, and its contractName is not the
    contract's), each entry checked against the record's own deployCreate3 call (the address CreateX gives that salt and sender; the
    arguments the tail of the init code sent), or
  - an older broadcast record of plain creations (its CREATE and CREATE2 transactions, by contractName).
Linked libraries come from the record's "libraries" (some already on chain from an earlier run).

The hooklist (github.com/Uniswap/hooklist, chains.json) reads Etherscan's v2 API on Ethereum, Unichain, Base and Arc, and Blockscout's
own API on Robinhood Chain; a hook whose source is not verified THERE is labelled unverified and never analysed.

  status    one pass, sends nothing anywhere but reads: is each contract verified on the explorer (on Etherscan, also with the
            constructor arguments the deploy sent)
  verify    the explorer: status, `forge verify-contract` for each contract not verified yet, status again, and AGAIN after a wait
            while anything is left: 30 s, 60 s, 120 s, then every 5 minutes, up to [minutes] (default 30). One line per try. A rate
            limit, a "pending" answer, an HTML challenge page ("Just a moment...") and HTTP 403, 429 or 5xx are reasons to wait and
            try again, never to stop and never to work around: the requests say plainly what sends them. Ends 0 when every contract
            is verified, 3 when some are left (it prints which, and the command that carries on); it never ends a stage. Safe to run
            any number of times: a contract already verified is skipped. If Etherscan says the key's plan does not cover the chain
            (it did on Base on 2026-10-25), it writes `json` instead and ends 2.
  sourcify  the same loop on Sourcify (no key): asks sourcify.dev for each contract, submits each not matched with `forge
            verify-contract --verifier sourcify`, asks again
  json      writes each contract's standard JSON input and constructor arguments into .forge/verify-json/<chain id>/, for the
            explorer's own Verify and Publish page (Solidity, Standard-Json-Input), which needs no paid plan
  manifest  prints {"contracts": [...], "libraries": [...]} for a broadcast record (the wrappers write it into the live record)
  free      sends nothing: proves verification costs nothing on this chain with the free key, by reading the source of a contract
            the explorer already holds (the chain's PoolManager). Etherscan's free plan refuses the account and proxy modules on
            Arc, Base and others ("Free API access is not supported for this chain", measured 2026-11-26) but answers the contract
            module (getsourcecode, verifysourcecode, checkverifystatus) on every chain: the only module this file calls.
            Blockscout's API needs no key at all.

The Etherscan key is read from ENV_FILE (default ~/.config/estate/etherscan.env), passed to forge in its environment and to the API in
this process's own request, never on a command line, never printed. VERIFY_WAITS (seconds, comma separated) replaces the waits, for
the offline test (test/script/verify_retry_test.py).
"""
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

sys.dont_write_bytecode = True  # no __pycache__ in script/utils: a rehearsal's clean-tree check would stop on it

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
OUT = os.path.join(ROOT, ".forge", "out")
EXPLORERS = {
    1: ("etherscan", "https://api.etherscan.io/v2/api?chainid=1"),
    130: ("etherscan", "https://api.etherscan.io/v2/api?chainid=130"),
    8453: ("etherscan", "https://api.etherscan.io/v2/api?chainid=8453"),
    5042: ("etherscan", "https://api.etherscan.io/v2/api?chainid=5042"),
    1301: ("etherscan", "https://api.etherscan.io/v2/api?chainid=1301"),  # Unichain Sepolia: not on the hooklist, the same API
    4663: ("blockscout", "https://robinhoodchain.blockscout.com/api"),
    11155111: ("etherscan", "https://api.etherscan.io/v2/api?chainid=11155111"),  # Ethereum Sepolia: the testnet e2e (docs/TESTNET-E2E.md)
    46630: ("blockscout", "https://explorer.testnet.chain.robinhood.com/api"),  # Robinhood Chain testnet: the testnet e2e
    57073: ("blockscout", "https://explorer.inkonchain.com/api"),  # Ink: Etherscan's API does not list 57073 (read 2026-11-21)
}
SOURCIFY = os.environ.get("SOURCIFY_URL", "https://sourcify.dev/server")
# what sends the requests, said plainly: never a browser's name (a challenge page is waited out, not dodged)
USER_AGENT = "kit-verify/1 (python urllib; source verification by address)"
PLAN_REFUSED = ("free api access is not supported", "upgrade your api plan", "not supported for this chain")
CREATEX = "0xba5ed099633d3b313e4d5f7bdc1305d3c28ba5ed"
CREATE3_PROXY_INITCODE_HASH = "21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f"
DEPLOY_CREATE3 = "9c36a286"  # deployCreate3(bytes32,bytes)
WAIT_TEXT = ("rate limit", "max calls per sec", "pending", "too many requests", "try again", "busy", "timeout", "temporarily")


def stop(msg):
    sys.exit(f"STOP: {msg}")


class Wait(Exception):
    """An answer that says: not now. Waited out and tried again, never a reason to stop."""


def key():
    path = os.environ.get("ENV_FILE", os.path.expanduser("~/.config/estate/etherscan.env"))
    if not os.path.exists(path):
        stop(f"no Etherscan key file at {path}")
    for line in open(path):
        m = re.match(r"\s*(?:export\s+)?ETHERSCAN_API_KEY\s*=\s*['\"]?([^'\"\s]+)", line)
        if m:
            return m.group(1)
    stop(f"ETHERSCAN_API_KEY is not set in {path}")


def classify(code, body):
    """(data) for an answer to read, or raises Wait(why) for one to wait out: HTTP 403, 429 or 5xx, an HTML page (a challenge such as
    "Just a moment..."), no JSON, or a JSON answer that says rate limit or pending."""
    text = body if isinstance(body, str) else body.decode("utf-8", "replace")
    if "<html" in text[:2000].lower() or "just a moment" in text[:4000].lower():
        raise Wait(f"an HTML page (HTTP {code}{', a challenge' if 'just a moment' in text.lower() else ''})")
    if code in (403, 429) or code >= 500:
        raise Wait(f"HTTP {code}")
    try:
        data = json.loads(text)
    except ValueError:
        raise Wait(f"no JSON (HTTP {code}): {text[:80]!r}")
    if isinstance(data, dict):
        said = data.get("result")
        if isinstance(said, str) and any(w in said.lower() for w in WAIT_TEXT):
            raise Wait(f"the explorer said {said[:80]!r}")
    return data


def get(url, secret=None):
    """One GET, classified (see classify). The key goes into this process's own request, never onto a command line."""
    full = url + (f"&apikey={secret}" if secret else "")
    req = urllib.request.Request(full, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return classify(r.status, r.read())
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return classify(200, e.read() or b"{}")  # Sourcify answers 404 with JSON for a contract it does not hold
        return classify(e.code, e.read() or b"")
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise Wait(f"no answer ({str(e)[:80]})")


def waits():
    """30 s, 60 s, 120 s, then every 5 minutes; VERIFY_WAITS replaces them (the offline test)."""
    given = os.environ.get("VERIFY_WAITS")
    if given:
        return [float(x) for x in given.split(",")]
    return [30, 60, 120, 300]


def keep_trying(attempt, minutes, what, sleep=time.sleep, clock=time.monotonic, say=print):
    """Calls attempt() -> (done, summary, why_not) until it is done or `minutes` have passed, waiting between tries (waits()). One
    line per try. Returns True when done, False when time ran out: it never raises on what attempt() reports."""
    plan, start, n, challenged = waits(), clock(), 0, 0
    while True:
        n += 1
        try:
            done, summary, why = attempt()
        except Wait as w:
            done, summary, why = False, "no answer to read", str(w)
        elapsed = clock() - start
        if done:
            say(f"try {n} ({int(elapsed)} s): {what}: {summary}")
            return True
        # An explorer that answers with its challenge page three times running is not going to let a script in during this run: a
        # live stage stops waiting on it (the page is never worked around) and the slow loop, one try every 30 minutes, carries on.
        challenged = challenged + 1 if "a challenge" in (why or "") else 0
        if challenged >= 3:
            say(f"try {n} ({int(elapsed)} s): {what}: {summary}; {why}; the explorer keeps answering with its challenge page: left to a later run")
            return False
        pause = plan[min(n - 1, len(plan) - 1)]
        if elapsed + pause > minutes * 60:
            say(f"try {n} ({int(elapsed)} s): {what}: {summary}; {why}; out of the {minutes} minutes given")
            return False
        say(f"try {n} ({int(elapsed)} s): {what}: {summary}; {why}; waiting {int(pause)} s")
        sleep(pause)


def keccak_hex(data):
    from Crypto.Hash import keccak as k  # pycryptodome, as script/utils/build_hashes.py has it

    h = k.new(digest_bits=256)
    h.update(data)
    return h.hexdigest()


def create3_address(sender, salt_hex):
    """Where CreateX puts a CREATE3 deployment from `sender` with `salt` (byte 21 = 0x00): script/utils/OneAddress.sol's arithmetic."""
    guarded = keccak_hex(bytes(12) + bytes.fromhex(sender[2:]) + bytes.fromhex(salt_hex))
    proxy = keccak_hex(b"\xff" + bytes.fromhex(CREATEX[2:]) + bytes.fromhex(guarded) + bytes.fromhex(CREATE3_PROXY_INITCODE_HASH))[24:]
    return "0x" + keccak_hex(b"\xd6\x94" + bytes.fromhex(proxy) + b"\x01")[24:]


def one_address(label):
    """Where a contract TYPE lands on every network (try n = 0; the hook's own try is HOOK_TRY): the salt rule of
    script/utils/OneAddress.sol, with its DEPLOYER and NAMESPACE read from that file, never typed here."""
    text = open(os.path.join(ROOT, "script", "utils", "OneAddress.sol")).read()
    deployer = re.search(r"address internal constant DEPLOYER = (0x[0-9a-fA-F]{40});", text).group(1)
    namespace = re.search(r'string internal constant NAMESPACE = "([^"]+)";', text).group(1)

    def word(n):
        return n.to_bytes(32, "big")

    def tail(t):
        b = t.encode()
        return word(len(b)) + b + bytes((32 - len(b) % 32) % 32)

    a, b = tail(namespace), tail(label)
    encoded = word(96) + word(96 + len(a)) + word(0) + a + b  # abi.encode(NAMESPACE, label, 0)
    salt = deployer[2:].lower() + "00" + keccak_hex(encoded)[:22]
    return create3_address(deployer.lower(), salt)


def _declares(root, bases, name):
    for base in bases:
        for path in glob.glob(os.path.join(root, base, "**", "*.sol"), recursive=True):
            if re.search(rf"^\s*(abstract\s+)?(contract|library)\s+{re.escape(name)}\b", open(path).read(), re.M):
                return os.path.relpath(path, root)
    return None


def source_path(name):
    path = _declares(ROOT, ("src", "script"), name)
    if path is None:
        stop(f"no source file declares {name}")
    return path


# A contract a stage creates from ANOTHER repository's build (World ID's badges: CredentialSbt, built in the Access0x1 repository and
# passed to the stage as CRED_CODE) is verified from that repository, named in a record by the environment variable that locates it.
OTHER_ROOTS = {"ACCESS0X1_REPO": os.path.expanduser("~/Desktop/access0x1/Access0x1")}


def root_dir(tag):
    return ROOT if not tag else os.environ.get(tag) or OTHER_ROOTS[tag]


def source_of(name):
    """(path, root tag): this repository's own source first, then each other repository's src/ (tag None for this one)."""
    path = _declares(ROOT, ("src", "script"), name)
    if path is not None:
        return path, None
    for tag in OTHER_ROOTS:
        path = _declares(root_dir(tag), ("src",), name)
        if path is not None:
            return path, tag
    stop(f"no source file declares {name}, here or in {', '.join(OTHER_ROOTS)}")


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


def _libraries(rec, found, seen):
    for lib in rec.get("libraries") or []:
        path, name, addr = lib.split(":")
        if addr.lower() not in seen:
            found.append({"name": name, "path": path, "address": addr, "args": "", "earlier": True})
            seen.add(addr.lower())
    return rec.get("libraries") or []


def contracts(record_path):
    """An older broadcast record's plain creations (CREATE and CREATE2 by contractName) and its linked libraries."""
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
    return found, _libraries(rec, found, seen)


def create3_calls(rec):
    """Every deployCreate3(salt, initCode) call of a broadcast record: {address CreateX gives it: init code (hex)}."""
    calls = {}
    for t in rec["transactions"]:
        tx = t.get("transaction") or {}
        data = (tx.get("input") or "").lower().removeprefix("0x")
        if (tx.get("to") or "").lower() != CREATEX or not data.startswith(DEPLOY_CREATE3):
            continue
        body = bytes.fromhex(data[8:])
        salt = body[0:32].hex()
        offset = int.from_bytes(body[32:64], "big")
        length = int.from_bytes(body[offset:offset + 32], "big")
        init = body[offset + 32:offset + 32 + length].hex()
        calls[create3_address(tx["from"].lower(), salt)] = init
    return calls


def _manifest_text(rec):
    """The kit's manifest in a broadcast record: forge files each return under its Solidity name (kit()'s `manifest_`)."""
    returns = rec.get("returns")
    if not isinstance(returns, dict):
        return None
    for name in ("manifest_", "manifest"):
        if isinstance(returns.get(name), dict) and "value" in returns[name]:
            return returns[name]["value"]
    return None


def manifest_contracts(rec):
    """The kit's own manifest ("Name:address:args;" per contract, in the record's returns), each held to the record's CreateX call."""
    text = _manifest_text(rec)
    calls = create3_calls(rec)
    found, seen = [], set()
    for entry in [e for e in text.split(";") if e]:
        name, addr, args = entry.split(":")
        init = calls.get(addr.lower())
        if init is None:
            stop(f"{name} {addr}: no deployCreate3 call of this record lands there")
        args = "" if args.lower() in ("0x", "") else args.lower()
        if args and not init.endswith(args[2:]):
            stop(f"{name}: its constructor arguments in the manifest are not the tail of the init code sent to CreateX")
        path, tag = source_of(name)
        found.append({"name": name, "path": path, "address": addr, "args": args, **({"root": tag} if tag else {})})
        seen.add(addr.lower())
    for t in rec["transactions"]:  # plain creations of the same run (a library new on this chain)
        if t.get("transactionType") in ("CREATE", "CREATE2") and t.get("contractAddress") and t["contractAddress"].lower() not in seen:
            name, addr = t["contractName"], t["contractAddress"]
            path = source_path(name)
            found.append({"name": name, "path": path, "address": addr, "args": constructor_args(name, path, t.get("arguments") or [])})
            seen.add(addr.lower())
    return found, _libraries(rec, found, seen)


def load(path):
    d = json.load(open(path))
    if "contracts" in d:  # a live record
        return [dict(c) for c in d["contracts"]], d.get("libraries") or []
    if _manifest_text(d) is not None:
        return manifest_contracts(d)
    return contracts(path)


def verified(chain, c, secret):
    kind, url = EXPLORERS[chain]
    if kind == "etherscan":
        d = get(f"{url}&module=contract&action=getsourcecode&address={c['address']}", secret)
        r = (d.get("result") or [{}])[0] if isinstance(d.get("result"), list) else {}
        if not r.get("SourceCode"):
            return False, "not verified"
        held = (r.get("ConstructorArguments") or "").lower()
        if c["args"] and held != c["args"][2:].lower():
            # A contract created through CreateX has no creation transaction of its own, so an Etherscan that matched its code to an
            # earlier copy keeps that copy's arguments and answers "already verified" to every new submission. Waiting does not
            # change it: the source IS verified; the exact arguments are held by Sourcify and by the deploy's record.
            return True, f"{r.get('ContractName')} ({r.get('CompilerVersion')}); NOTE the explorer shows other constructor arguments than the deploy sent"
        return True, f"{r.get('ContractName')} ({r.get('CompilerVersion')})"
    d = get(f"{url}/v2/smart-contracts/{c['address']}")
    if d.get("is_verified"):
        return True, f"{d.get('name')} ({d.get('compiler_version')})"
    return False, "not verified"


def on_sourcify(chain, c):
    d = get(f"{SOURCIFY}/v2/contract/{chain}/{c['address']}")
    m = d.get("match") if isinstance(d, dict) else None
    if m in ("exact_match", "match"):
        return True, m
    return False, (d.get("customCode") or d.get("error") or d.get("message") or "not verified") if isinstance(d, dict) else "unknown"


def forge_verify(chain, c, libraries, secret, json_only=False, verifier=None):
    kind, url = EXPLORERS[chain]
    verifier = verifier or kind
    cmd = ["forge", "verify-contract", c["address"], f"{c['path']}:{c['name']}", "--chain", str(chain), "--verifier", verifier]
    if verifier != "sourcify":
        cmd += ["--verifier-url", url if kind == "etherscan" else url + "/"]
    if c["args"]:
        cmd += ["--constructor-args", c["args"]]
    for lib in [] if c.get("root") else libraries:  # this build's libraries; another repository's contract links none of them
        cmd += ["--libraries", lib]
    cmd += ["--show-standard-json-input"] if json_only else (["--watch"] if verifier != "sourcify" else [])
    env = {k: v for k, v in os.environ.items() if k not in ("FOUNDRY_BROADCAST", "FOUNDRY_CACHE_PATH")}  # a fork run's; the main cache
    if secret:
        env["ETHERSCAN_API_KEY"] = secret
    run = subprocess.run(cmd, cwd=root_dir(c.get("root")), capture_output=True, text=True, env=env)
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
    query = f"{url}&module=contract&action=getsourcecode&address={address}" if kind == "etherscan" else f"{url}/v2/smart-contracts/{address}"
    d = None
    for pause in (0, 10, 30, 60):  # a rate limit or a challenge page is waited out here too; a check stops only after these
        time.sleep(pause)
        try:
            d = get(query, secret)
            break
        except Wait as w:
            print(f"wait the explorer gave no answer to read ({w}); trying again")
    if d is None:
        stop(f"the explorer gave no answer to read on chain {chain} after four tries over 100 s")
    if kind == "etherscan":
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
    if not d.get("is_verified"):
        stop(f"Blockscout does not hold {address} as verified on chain {chain}, so this proves nothing")
    print(f"ok   verification on Blockscout costs nothing on chain {chain}: its API answers with no key ({d.get('name')} at {address})")
    return 0


def run_loop(where, chain, found, libraries, secret, minutes, check, verifier):
    """The retry loop over every contract: check each, submit each not verified, until all are or the time runs out."""
    state = {c["address"].lower(): False for c in found}
    plan_refused = []

    def attempt():
        why = []
        for c in found:
            a = c["address"].lower()
            if state[a]:
                continue
            try:
                good, said = check(c)
            except Wait as w:
                why.append(f"{c['name']}: {w}")
                continue
            if good:
                state[a] = True
                print(f"ok   {where} {c['name']} {c['address']}: {said}")
                continue
            code, _, text = forge_verify(chain, c, libraries, secret, verifier=verifier)
            if verifier != "sourcify" and any(p in text.lower() for p in PLAN_REFUSED):
                plan_refused.append(c)
                state[a] = None  # not this loop's to finish: the explorer's own page
                continue
            last = ([l for l in text.strip().splitlines() if l.strip()][-1:] or ["(no output)"])[0][:160]
            print(f"{'sent' if code == 0 else 'wait'} {where} {c['name']} {c['address']}: {last}")
            time.sleep(1 if verifier == "sourcify" else 0.5)  # Etherscan's free plan answers 3 calls a second
            try:
                good, said = check(c)
            except Wait as w:
                good, said = False, str(w)
            if good:
                state[a] = True
                print(f"ok   {where} {c['name']} {c['address']}: {said}")
            else:
                why.append(f"{c['name']}: {said}")
        done = sum(1 for v in state.values() if v)
        left = [v for v in state.values() if v is False]
        return not left, f"{done} of {len(found)} verified", "; ".join(why)[:300] or "waiting on the explorer"

    keep_trying(attempt, minutes, where)
    if plan_refused:
        print(f"note the key's plan does not cover chain {chain} for verification: writing the files for the explorer's own page")
        write_json(chain, plan_refused, libraries, secret)
    left = [c for c in found if state[c["address"].lower()] is False]
    print(f"{where}: {sum(1 for v in state.values() if v)} of {len(found)} verified" + ("" if not left else ": left " + ", ".join(
        f"{c['name']} {c['address']}" for c in left)))
    if plan_refused:
        return 2
    return 3 if left else 0


def main():
    if len(sys.argv) not in (4, 5) or sys.argv[1] not in ("status", "verify", "sourcify", "json", "manifest", "free"):
        sys.exit(__doc__)
    mode, source, chain = sys.argv[1], sys.argv[2], int(sys.argv[3])
    minutes = float(sys.argv[4]) if len(sys.argv) == 5 else float(os.environ.get("VERIFY_MINUTES", "30"))
    if chain not in EXPLORERS:
        stop(f"chain {chain} has no explorer here")
    kind = EXPLORERS[chain][0]
    if mode == "manifest":
        found, libraries = load(source)
        json.dump({"contracts": [{k: c[k] for k in ("name", "path", "address", "args", "root") if k in c} for c in found],
                   "libraries": libraries},
                  sys.stdout, indent=2)
        print()
        return 0
    if mode == "sourcify":
        found, libraries = load(source)
        print(f"{len(found)} contracts in {os.path.relpath(source, ROOT)}, on Sourcify for chain {chain}, for up to {minutes:g} minutes")
        return run_loop("Sourcify", chain, found, libraries, None, minutes, lambda c: on_sourcify(chain, c), "sourcify")
    secret = key() if kind == "etherscan" else None
    if mode == "free":
        return free(chain, source, secret)
    found, libraries = load(source)
    print(f"{len(found)} contracts in {os.path.relpath(source, ROOT)}, on {kind} for chain {chain}")
    if mode == "json":
        write_json(chain, found, libraries, secret)
        return 0
    if mode == "status":
        left = 0
        for c in found:
            try:
                good, why = verified(chain, c, secret)
            except Wait as w:
                good, why = False, f"no answer to read ({w})"
            tag = " (on chain from an earlier run)" if c.get("earlier") else ""
            print(f"{'ok  ' if good else 'MISS'} {c['name']} {c['address']}{tag}: {why}")
            left += not good
            time.sleep(0.4)  # Etherscan's free plan answers 3 calls a second
        print(f"explorer: {len(found) - left} of {len(found)} verified")
        return 3 if left else 0
    print(f"for up to {minutes:g} minutes")
    return run_loop(kind.capitalize(), chain, found, libraries, secret, minutes, lambda c: verified(chain, c, secret), kind)


if __name__ == "__main__":
    sys.exit(main())
