#!/usr/bin/env python3
"""Run the hooklist's own deterministic steps on a deployed Mandate before the issue is filed.

    python3 script/hooklist-check.py <chain> <hook address>
    python3 script/hooklist-check.py unichain-sepolia "$(python3 -c "import json;print(json.load(open('deployments/1301.mandate.json'))['hook'])")"

The steps mirror github.com/Uniswap/hooklist at commit 3017a8368cb2d610d63dacff7feba8a850e9186d (2026-11-16):
  1. prefilter.py       the address shape, the chain on the hooklist's list, the name and description the issue will carry
  2. compute_flags.py   the 14 permission flags read from the address's low 14 bits (verify_flags.FLAG_BITS)
  3. fetch_source.py    the verified source from the ONE explorer chains.json names for the chain (Etherscan v2 or Blockscout v2),
                        with the same browser user agent and retries; a contract that is not verified there stops the hooklist
  4. classify-hook.md   the markers its classifier searches for, counted in the fetched code with comments and strings removed
                        (the classifier is told to read the logic, not the comments), and getHookPermissions() against the flags
The classifier itself is Claude reading the code; this script does not stand in for it. It checks that nothing the classifier
looks for would surprise anyone, and that the issue's name and description pass the rules the classifier applies to them.
It sends nothing to any chain. The Etherscan key is read from ENV_FILE (default ~/.config/estate/etherscan.env) and goes to
curl on its standard input, never on a command line or into the output.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time

HOOKLIST_COMMIT = "3017a8368cb2d610d63dacff7feba8a850e9186d"

# chains.json at that commit, the chains Mandate deploys on; unichain-sepolia is NOT on the hooklist (it lists main networks only)
# and is here so the check can run today against the live test deployment, through the same Etherscan v2 API.
CHAINS = {
    "ethereum": {"chainId": 1, "explorer": "etherscan", "explorerUrl": "https://api.etherscan.io/v2/api?chainid=1"},
    "unichain": {"chainId": 130, "explorer": "etherscan", "explorerUrl": "https://api.etherscan.io/v2/api?chainid=130"},
    "base": {"chainId": 8453, "explorer": "etherscan", "explorerUrl": "https://api.etherscan.io/v2/api?chainid=8453"},
    "arc": {"chainId": 5042, "explorer": "etherscan", "explorerUrl": "https://api.etherscan.io/v2/api?chainid=5042"},
    "robinhood": {"chainId": 4663, "explorer": "blockscout-v2", "explorerUrl": "https://robinhoodchain.blockscout.com/api"},
    "unichain-sepolia": {"chainId": 1301, "explorer": "etherscan", "explorerUrl": "https://api.etherscan.io/v2/api?chainid=1301",
                         "notListed": True},
}

# verify_flags.FLAG_BITS at that commit
FLAG_BITS = {
    "beforeInitialize": 13, "afterInitialize": 12, "beforeAddLiquidity": 11, "afterAddLiquidity": 10,
    "beforeRemoveLiquidity": 9, "afterRemoveLiquidity": 8, "beforeSwap": 7, "afterSwap": 6, "beforeDonate": 5,
    "afterDonate": 4, "beforeSwapReturnsDelta": 3, "afterSwapReturnsDelta": 2, "afterAddLiquidityReturnsDelta": 1,
    "afterRemoveLiquidityReturnsDelta": 0,
}
MASK = 0x28C8  # Mandate's flags (the constructor refuses any other address)

# fetch_source.FETCH_USER_AGENT at that commit (Chrome-free: Blockscout's challenge blocks Chrome strings)
USER_AGENT = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 "
              "(KHTML, like Gecko) Version/17.6 Safari/605.1.15 hooklist-fetch")

# classify-hook.md: the words it searches for, by property
MARKERS = {
    "upgradeable": ["delegatecall", "ERC1967", "_implementation", "upgradeTo", "SELFDESTRUCT", "selfdestruct"],
    "dynamicFee": ["lpFeeOverride", "updateDynamicLPFee", "OVERRIDE_FEE_FLAG"],
}
# classify-hook.md §6 and §7: words that make it reject a submitted name or description
REJECTED_WORDS = ["official", "verified", "audited", "audit", "safe", "safety", "secure", "trusted", "premium", "best",
                  "guarantee", "guaranteed"]

results = []


def ok(msg):
    results.append(True)
    print(f"ok   {msg}")


def bad(msg):
    results.append(False)
    print(f"FAIL {msg}")


def note(msg):
    print(f"note {msg}")


def explorer_key():
    path = os.environ.get("ENV_FILE", os.path.expanduser("~/.config/estate/etherscan.env"))
    if not os.path.exists(path):
        sys.exit(f"STOP: no Etherscan key file at {path}")
    for line in open(path):
        m = re.match(r"\s*(?:export\s+)?ETHERSCAN_API_KEY\s*=\s*['\"]?([^'\"\s]+)", line)
        if m:
            return m.group(1)
    sys.exit(f"STOP: ETHERSCAN_API_KEY is not set in {path}")


def fetch(url, key=None, attempts=5):
    """fetch_source.fetch_with_retry: retries curl failures, 403 challenges, 429 and 5xx, and empty bodies."""
    for attempt in range(1, attempts + 1):
        with tempfile.NamedTemporaryFile(delete=False) as out:
            body_path = out.name
        full = url + (f"&apikey={key}" if key else "")
        config = f'url = "{full}"\noutput = "{body_path}"\nwrite-out = "%{{http_code}}"\nuser-agent = "{USER_AGENT}"\n' \
                 f'header = "Accept: application/json"\nsilent\nmax-time = 30\n'
        run = subprocess.run(["curl", "-K", "-"], input=config, capture_output=True, text=True)
        code = run.stdout.strip() if run.returncode == 0 else "000"
        body = open(body_path).read() if os.path.exists(body_path) else ""
        os.unlink(body_path)
        if run.returncode == 0 and code not in {"403", "429", "500", "502", "503", "504"} and body:
            return code, body
        if attempt < attempts:
            time.sleep(2 * 2 ** (attempt - 1))
    sys.exit(f"STOP: the explorer did not answer after {attempts} tries (HTTP {code}): not a verification verdict, try later")


def sources_etherscan(body):
    data = json.loads(body)
    result = data.get("result")
    if not result or not isinstance(result, list):
        sys.exit(f"STOP: the explorer returned no result: {str(data.get('message') or data)[:200]}")
    r = result[0]
    src = r.get("SourceCode") or ""
    meta = {"contractName": r.get("ContractName", ""), "proxy": r.get("Proxy", "0") == "1", "verified": bool(src),
            "compiler": r.get("CompilerVersion", ""), "runs": r.get("Runs", ""), "evm": r.get("EVMVersion", "")}
    files = {}
    if src.startswith("{{"):
        files = {name: c["content"] for name, c in json.loads(src[1:-1])["sources"].items()}
    elif src:
        files = {"main.sol": src}
    return meta, files


def sources_blockscout(body):
    d = json.loads(body)
    meta = {"contractName": d.get("name", ""), "proxy": bool(d.get("implementations")), "verified": bool(d.get("is_verified")),
            "compiler": d.get("compiler_version", ""), "runs": "", "evm": d.get("evm_version", "")}
    files = {}
    if d.get("source_code"):
        files[d.get("file_path") or "main.sol"] = d["source_code"]
    for extra in d.get("additional_sources") or []:
        files[extra.get("file_path", f"extra{len(files)}.sol")] = extra.get("source_code", "")
    return meta, files


def strip_comments_and_strings(code):
    out, i, n = [], 0, len(code)
    while i < n:
        c = code[i]
        if code.startswith("//", i):
            j = code.find("\n", i)
            i = n if j < 0 else j
        elif code.startswith("/*", i):
            j = code.find("*/", i + 2)
            i = n if j < 0 else j + 2
        elif c in "\"'":
            j = i + 1
            while j < n and code[j] != c:
                j += 2 if code[j] == "\\" else 1
            out.append('""')
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def issue_text():
    """The Name and Description rows of HOOKLIST.md's issue form, as the issue will carry them."""
    text = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "HOOKLIST.md")).read()
    name = re.search(r"^\| Name \| (.*?) \|$", text, re.M)
    desc = re.search(r"^\| Description \| (.*?) \|$", text, re.M)
    if not name or not desc:
        sys.exit("STOP: HOOKLIST.md has no Name or Description row")
    return name.group(1).strip(), desc.group(1).strip()


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    chain, address = sys.argv[1], sys.argv[2]
    print(f"the hooklist's steps at commit {HOOKLIST_COMMIT[:12]}, for {chain} {address}")

    # 1. prefilter
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", address):
        sys.exit(f"STOP: {address!r} is not an address")
    if chain not in CHAINS:
        sys.exit(f"STOP: {chain} is not one of {', '.join(CHAINS)}")
    info = CHAINS[chain]
    if info.get("notListed"):
        note(f"{chain} is not on the hooklist (main networks only); the same steps run against it through the same API")
    else:
        ok(f"{chain} is on the hooklist's chain list (chain id {info['chainId']}, explorer {info['explorer']})")
    name, desc = issue_text()
    for label, value, limit in (("name", name, 100), ("description", desc, 500)):
        words = [w for w in REJECTED_WORDS if re.search(rf"\b{w}\b", value, re.I)]
        if len(value) > limit:
            bad(f"the issue's {label} is {len(value)} characters; the classifier rejects more than {limit}")
        if words:
            bad(f"the issue's {label} carries {', '.join(words)}: the classifier rejects claims the source does not show")
        if len(value) <= limit and not words:
            ok(f"the issue's {label} is {len(value)} characters (at most {limit}) with none of the words the classifier rejects")

    # 2. compute_flags
    flags = {k: bool(int(address, 16) & (1 << b)) for k, b in FLAG_BITS.items()}
    bits = int(address, 16) & 0x3FFF
    if bits == MASK:
        ok(f"the address's low 14 bits are {bits:#06x}: " + ", ".join(k for k, v in flags.items() if v))
    else:
        bad(f"the address's low 14 bits are {bits:#06x}, not Mandate's {MASK:#06x}")

    # 3. fetch_source
    if info["explorer"] == "etherscan":
        code, body = fetch(f"{info['explorerUrl']}&module=contract&action=getsourcecode&address={address}", explorer_key())
        meta, files = sources_etherscan(body)
    else:
        code, body = fetch(f"{info['explorerUrl']}/v2/smart-contracts/{address}")
        meta, files = sources_blockscout(body)
    if not meta["verified"]:
        bad(f"the source is NOT verified on {info['explorer']} (HTTP {code}): the hooklist labels the issue unverified and stops")
        return finish()
    ok(f"verified on {info['explorer']}: {meta['contractName']}, {len(files)} source files, {meta['compiler']}"
       + (f", {meta['runs']} runs" if meta["runs"] else "") + (f", evm {meta['evm']}" if meta["evm"] else ""))
    if meta["contractName"] == "Mandate":
        ok("the explorer names the contract Mandate, the issue's name")
    else:
        bad(f"the explorer names the contract {meta['contractName']!r}, not Mandate")
    if meta["proxy"]:
        bad("the explorer reads the hook as a proxy")
    else:
        ok("the explorer does not read the hook as a proxy")

    # 4. the classifier's markers, in code only
    code_only = {f: strip_comments_and_strings(s) for f, s in files.items()}
    for prop, words in MARKERS.items():
        hits = {}
        for f, s in code_only.items():
            for w in words:
                k = len(re.findall(rf"\b{re.escape(w)}\b", s))
                if k:
                    hits.setdefault(f, []).append(f"{w} x{k}")
        listing = "; ".join(f"{f.split('/')[-1]}: {', '.join(h)}" for f, h in sorted(hits.items()))
        if prop == "upgradeable":
            if hits:
                bad(f"the code carries words the classifier reads as upgradeable: {listing}")
            else:
                ok(f"no {', '.join(words)} in the code of any of the {len(files)} files: upgradeable reads false")
        else:
            if any("Swapping" in f or "Mandate.sol" in f for f in hits):
                ok(f"the fee override is in the hook's swap code ({listing}): dynamicFee reads true")
            else:
                bad(f"no fee override found in the hook's swap code: {listing or 'none'}")

    mandate = next((s for f, s in code_only.items() if f.endswith("src/Mandate.sol") or f == "main.sol"), None)
    if mandate is None:
        bad("no src/Mandate.sol among the verified files")
    else:
        block = re.search(r"function getHookPermissions\(\).*?Hooks\.Permissions\((\{.*?\})\)", mandate, re.S)
        declared = dict(re.findall(r"(\w+)\s*:\s*(true|false)", block.group(1))) if block else {}
        declared = {k.replace("ReturnDelta", "ReturnsDelta"): v == "true" for k, v in declared.items()}
        if declared == flags:
            ok("getHookPermissions() in the verified source declares exactly the flags the address encodes")
        else:
            diff = [k for k in flags if declared.get(k) != flags[k]]
            bad(f"getHookPermissions() differs from the address on: {', '.join(diff) or 'every flag (not found)'}")
        if re.search(r"function _beforeSwap.*?if\s+tload\s*\(\s*0\s*\)\s*\{", mandate, re.S):
            ok("beforeSwap refuses only a swap sent while a hook action holds the transient lock: swapAccess reads none")
        else:
            bad("beforeSwap's transient lock was not found where expected")

    print("expected classification: dynamicFee true, upgradeable false, requiresCustomSwapData false, vanillaSwap false "
          "(the returns-delta bit, the fee override, the range move), swapAccess none")
    return finish()


def finish():
    failed = results.count(False)
    print(f"hooklist-check: {results.count(True)} ok, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
