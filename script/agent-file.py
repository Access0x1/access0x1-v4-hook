#!/usr/bin/env python3
"""THE FILE AN APP OR AN AGENT READS to use Mandate: generated from forge's own build output, never typed.

  python3 script/agent-file.py           writes app/extend/mandate.abi.json, app/extend/partr.abi.json, app/extend/stock.abi.json and
                                         app/extend/public/mandate.agent.json
  python3 script/agent-file.py --check   writes nothing; exits 1 if any of them differs from what the build says now

Sources, and nothing else:
  .forge/out/<Name>.sol/<Name>.json   the ABIs forge compiled (run `forge build` first); every selector is checked against
                                      forge's own methodIdentifiers, so a wrong hash stops the script
  app/deployment.json                 addresses, only once `deployed` is true (set after the chain read-back, never from broadcast/);
                                      its "draw" record (Ethereum's daily draw) as the export's "draw", exactly as recorded, but
                                      ONLY while the draw can run (draw_can_run below)
  app/extend/calls.json               the writes the pages may build, with their words

THE FILE SAYS ONLY WHAT RUNS (twenty-fifth review of G-D4, 2026-11-26): while the draw cannot run (draw_can_run, the port of
app/extend/draw-runs.mjs, the one rule the pages use), the file has no "draw" record, no call with "page": "draw" (tip, enter, close,
expire and claimPrize of the jar), no daily-draw words and no sentence telling an agent the draw's rule; when it can, all of them come back
exactly as before. The jar's ABI stays under "abi" (the contract's interface, which its donate uses too). Parity with draw-runs.mjs is held
by app/extend/tests/agent.test.ts, which runs both on the same records.

Why the libraries: Mandate's linked libraries revert with their own errors (BadBounds from Compass and Opening,
SafeERC20FailedOperation from Money, Orders and Waits). They are not in `forge inspect Mandate abi`, so a revert from them would
not decode. Every library error and event is merged in here.
"""
import json
import sys
from pathlib import Path

from Crypto.Hash import keccak

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / ".forge" / "out"
ABI_FILE = ROOT / "app" / "extend" / "mandate.abi.json"
AGENT_FILE = ROOT / "app" / "extend" / "public" / "mandate.agent.json"
PARTR_FILE = ROOT / "app" / "extend" / "partr.abi.json"
# Part R (file 08): the human check, the pot that pays a verified human part of the fee back, the tip jar with the daily draw, and the
# floor-token sale. Each is its own contract beside the hook; the pages read and call them only where the record names them.
PARTR = ["HumanCheck", "HumanRebate", "TipJar", "FloorToDollars"]
# Robinhood Chain's Stock Token door: the money page's "Join with a Stock Token" calls StockGate.enter (and approves it). Its own network.
STOCK_FILE = ROOT / "app" / "extend" / "stock.abi.json"
STOCK = ["StockGate"]
# The Lend page's StockLend (src/helpers/StockLend.sol): checked against forge's ABI like a part R contract, and in the file only where the
# record names a stockLend (today only the testnet records of app/deployment.json "lend" do, and those are not this file's record).
LEND = ["StockLend", "StockStarter", "LenderPot"]  # StockStarter opens a stock pool (START); LenderPot holds the verified humans' tenth (STAKE)
# THE MAIN NETWORKS, AS THE FRONT PAGE STATES THEM (extend/proof.ts reads this file): the ones script/mainnet.sh deploys to, then
# script/robinhood.sh's one, each LIVE once deployments/<id>.mandate.json names its hook (written by the live run and read back from the
# chain), else rehearsed when deployments/<id>.rehearsal.json exists. Never typed into the page: a send moves a network from next to live.
NETWORKS_FILE = ROOT / "app" / "extend" / "networks.json"
MAINNETS = ((1, "Ethereum", "https://etherscan.io"), (8453, "Base", "https://basescan.org"), (130, "Unichain", "https://uniscan.xyz"),
            (5042, "Arc", "https://arc.etherscan.io"), (57073, "Ink", "https://explorer.inkonchain.com"), (4663, "Robinhood Chain", "https://robinhoodchain.blockscout.com"))
HELPERS = ["StrategyRegistry", "MandateStats", "StockDoor", "StockGate", "StockLens", "StockShelf", "AgentFloat", "ChainlinkSource"]
# calls that move money in and so must name their limits; exit is the one that never needs a price or a permission
NATIVE_VALUE_RULE = (
    "Send native value only to join, place or park, only when the pool's currency0 is native ETH (address 0), and only the "
    "amount you allow for currency0 (join: max0). The hook refunds what it does not use. The one other call with value is the "
    "restoring swap to the record's swapRouter when it puts ETH in (its value is its most; the router sends back what it did not use). "
    "Beside the hook, each contract refuses any value but its own: the pot's swap carries exactly amountIn when ETH goes in, a donation "
    "exactly amount0 when currency0 is ETH, a tip exactly its amount when the coin is ETH. Every other call sends 0: enter, close, "
    "expire, claim, collect and sell never carry value."
)
# The same two rules while the draw cannot run (twenty-fifth review: no tip and no draw call named, no draw rule given), built from the part R
# contracts the record NAMES: a part the record does not name is not in the file at all (owner: "a part that does not run is not on the page").
# Each part: (record key, what it is with its calls, its value rule or None, what it is approved for).
PARTS_NO_DRAW = (
    ("pot", "the pot (swap with the human rebate, collect)", "the pot's swap carries exactly amountIn when ETH goes in", "the pot for the token a swap puts in"),
    ("tipJar", "the tip jar (donate)", "a donation exactly amount0 when currency0 is ETH", "the jar for a donation's token"),
    ("floorToDollars", "the floor sale (sell; its buy wraps ETH into NFTX's flETH and swaps that for the floor token through the swapRouter)",
     "a floor buy's wrap exactly the ETH it turns into flETH", "the floor sale for the floor token, the swapRouter for the flETH a floor buy puts in"),
)


def _and(items: list) -> str:
    return items[0] if len(items) == 1 else ", ".join(items[:-1]) + " and " + items[-1]


def no_draw_rules(m: dict) -> list:
    """The value rule and the part R rule while the draw cannot run, naming only the parts the record m names (none: no part R rule)."""
    parts = [p for p in PARTS_NO_DRAW if m.get(p[0])]
    values = [p[2] for p in parts if p[2]]
    zero = [c for c, k in (("collect", "pot"), ("sell", "floorToDollars")) if m.get(k)]
    value = (
        "Send native value only to join, place or park, only when the pool's currency0 is native ETH (address 0), and only the "
        "amount you allow for currency0 (join: max0). The hook refunds what it does not use. The one other call with value is the "
        "restoring swap to the record's swapRouter when it puts ETH in (its value is its most; the router sends back what it did not use)."
        + (f" Beside the hook, each contract refuses any value but its own: {_and(values)}." if values else "")
        + (f" Every other call sends 0: {_and(zero)} never carry value." if len(zero) > 1 else f" Every other call sends 0: {zero[0]} never carries value." if zero else "")
    )
    if not parts:
        return [value]
    one = len(parts) == 1
    partr = (
        f"{_and([p[1] for p in parts])[0].upper()}{_and([p[1] for p in parts])[1:]} {'is its own contract' if one else 'are their own contracts'} "
        f"beside the hook; {'its' if one else 'their'} calls go to the address the deployment names, never to the hook. Approve the contract a "
        f"call goes to for exactly the token amount that call takes: {_and([p[3] for p in parts])}; never for ETH."
    )
    return [value, partr]
PARTR_RULE = (
    "The pot (swap with the human rebate, collect), the tip jar (donate, tip, the daily draw) and the floor sale (sell) are their own "
    "contracts beside the hook; their calls go to the address the deployment names, never to the hook, and a network whose deployment "
    "names none has none. Tip, enter, close, expire and claim need the jar's draw (tipJar.draw true). Approve the contract a call goes "
    "to for exactly the token amount that call takes: the pot for the token a swap puts in, the jar for a donation's or a tip's token, "
    "the floor sale for the floor token; never for ETH."
)
RESTORE_RULE = (
    "A join is let in only while the pool's tick is within offsetMax of Chainlink's. When the pool is further than half that, the pages "
    "first send one exact-input swap through the record's swapRouter (Uniswap v4-core's PoolSwapTest) whose sqrtPriceLimitX96 is "
    "Chainlink's square-root price, so the swap stops there; then the join. Never when Chainlink's price is outside the hook's range."
)


def _named(v) -> bool:
    return v is not None


def _block(v) -> bool:
    # a positive safe integer, as JavaScript's Number.isSafeInteger(v) && v > 0 reads it (JSON 5.0 is 5 there; true is not a number)
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return False
    return float(v).is_integer() and 0 < v <= 2**53 - 1


def draw_can_run(d) -> bool:
    """THE ONE RULE (app/extend/draw-runs.mjs drawCanRun), ported: the jar named and deployed with the draw (tipJar.draw true), its badges
    and human check named, and the jar set and read back: jarSetAt, a positive integer block number the lead (G-D5) writes only after the
    owner's Safe batch was read back from the chain at that block (the jar's human() equal to humanCheck and its subId() non-zero)."""
    if not isinstance(d, dict):
        return False
    jar = d.get("tipJar")
    return (
        _named(jar)
        and isinstance(jar, dict)
        and jar.get("draw") is True
        and _named(d.get("badges"))
        and _named(d.get("humanCheck"))
        and _block(d.get("jarSetAt"))
    )


def k256(text: str) -> str:
    h = keccak.new(digest_bits=256)
    h.update(text.encode())
    return "0x" + h.hexdigest()


def canon(t: dict) -> str:
    """The canonical type of one ABI input, tuples written out, as the selector hash needs it."""
    ty = t["type"]
    if ty.startswith("tuple"):
        return "(" + ",".join(canon(c) for c in t["components"]) + ")" + ty[len("tuple"):]
    return ty


def sig(item: dict) -> str:
    return f'{item["name"]}({",".join(canon(i) for i in item["inputs"])})'


def artifact(name: str) -> dict:
    path = OUT / f"{name}.sol" / f"{name}.json"
    if not path.exists():
        sys.exit(f"STOP: {path.relative_to(ROOT)} is missing; run `forge build` first")
    return json.loads(path.read_text())


def checked_selectors(art: dict, name: str) -> dict:
    """Function signature -> selector, computed here and refused unless forge computed the same."""
    forge = {k: "0x" + v for k, v in art.get("methodIdentifiers", {}).items()}
    ours = {sig(f): k256(sig(f))[:10] for f in art["abi"] if f["type"] == "function"}
    if forge != ours:
        sys.exit(f"STOP: {name}: selectors computed here differ from forge's methodIdentifiers")
    return ours


def merged_abi() -> list:
    """Mandate's ABI, then every error and event of its linked libraries that the hook's ABI does not already carry."""
    abi = list(artifact("Mandate")["abi"])
    seen = {(x["type"], sig(x)) for x in abi if x["type"] in ("error", "event")}
    for lib in sorted(p.stem for p in (ROOT / "src" / "libraries").glob("*.sol")):
        for x in artifact(lib)["abi"]:
            if x["type"] in ("error", "event") and (x["type"], sig(x)) not in seen:
                seen.add((x["type"], sig(x)))
                abi.append(x)
    return abi


def params(items: list) -> list:
    return [{"name": i.get("name", ""), "type": canon(i)} for i in items]


def describe(abi: list, selectors: dict) -> dict:
    fns = [f for f in abi if f["type"] == "function"]
    reads = [
        {"name": f["name"], "signature": sig(f), "selector": selectors[sig(f)], "inputs": params(f["inputs"]), "outputs": params(f["outputs"])}
        for f in fns
        if f["stateMutability"] in ("view", "pure")
    ]
    errors = [{"signature": sig(e), "selector": k256(sig(e))[:10]} for e in abi if e["type"] == "error"]
    events = [{"signature": sig(e), "topic0": k256(sig(e))} for e in abi if e["type"] == "event"]
    by = lambda x: x["signature"]  # noqa: E731
    return {"reads": sorted(reads, key=by), "errors": sorted(errors, key=by), "events": sorted(events, key=by)}


# the record's key for each contract a call may name beside the hook; the Stock Token door is named by the stocks block (deployed, gate)
NAMED_BY = {"HumanCheck": "humanCheck", "HumanRebate": "pot", "TipJar": "tipJar", "FloorToDollars": "floorToDollars"}
# the part R contracts the draw record names (draw_record: tipJar, humanCheck): their ABIs come with the draw (twenty-sixth review)
DRAW_ABIS = ["TipJar", "HumanCheck"]
# the Stock Token door's contracts (src/stocks): one part, named by the record's stocks block (twenty-sixth review)
STOCK_FAMILY = ["StockDoor", "StockGate", "StockLens", "StockShelf"]


# The Borrow page's Morpho Blue calls (Robinhood Chain): Morpho is not built here, so its four functions are written from Morpho Blue's
# signatures (each selector read in the live contract's code on chain 4663, 2026-11-30), named only while the record's stocks.borrow block
# lists a market with dollars to lend (script/borrow.py).
_MP = {"name": "marketParams", "type": "tuple", "components": [{"name": "loanToken", "type": "address"}, {"name": "collateralToken", "type": "address"},
       {"name": "oracle", "type": "address"}, {"name": "irm", "type": "address"}, {"name": "lltv", "type": "uint256"}]}
_U = lambda n: {"name": n, "type": "uint256"}  # noqa: E731
_A = lambda n: {"name": n, "type": "address"}  # noqa: E731
MORPHO_FNS = [
    {"type": "function", "name": "supplyCollateral", "stateMutability": "nonpayable", "inputs": [_MP, _U("assets"), _A("onBehalf"), {"name": "data", "type": "bytes"}]},
    {"type": "function", "name": "borrow", "stateMutability": "nonpayable", "inputs": [_MP, _U("assets"), _U("shares"), _A("onBehalf"), _A("receiver")]},
    {"type": "function", "name": "repay", "stateMutability": "nonpayable", "inputs": [_MP, _U("assets"), _U("shares"), _A("onBehalf"), {"name": "data", "type": "bytes"}]},
    {"type": "function", "name": "withdrawCollateral", "stateMutability": "nonpayable", "inputs": [_MP, _U("assets"), _A("onBehalf"), _A("receiver")]},
]


# NFTX's flETH (the floor sale's own flEth(), read in the record check): the money page's floor buy wraps ETH with deposit(0), the ETH as the
# call's value. flETH is not built here, so its one call is written from its selector (0xb6b55f25, in flETH's code on Ethereum; read
# 2026-12-06 on a fork at block 26568317: deposit(0) with 0.00005 ETH gave exactly that flETH; deposit(1) reverts), named only
# where the record names the floor sale.
FLETH_FNS = [{"type": "function", "name": "deposit", "stateMutability": "payable", "inputs": [{"name": "", "type": "uint256"}]}]


def borrow_named(m: dict) -> bool:
    b = (m.get("stocks") or {}).get("borrow") or {}
    return bool(b.get("morpho")) and len(b.get("markets") or []) > 0


def contract_named(m: dict, contract: str) -> bool:
    """Whether the record m names the contract a call goes to: a call to a contract it does not name is left out of the file."""
    if contract == "Morpho":
        return borrow_named(m)
    if contract == "flETH":
        return bool(m.get("floorToDollars"))
    if contract in LEND:
        return bool(m.get("stockLend"))
    if contract in STOCK:
        st = m.get("stocks") or {}
        return st.get("deployed") is True and bool(st.get("gate"))
    return bool(m.get(NAMED_BY[contract]))


# the coin spenders beside the hook and the swap router: the part R contracts whose own call takes a coin, by the record's key
APPROVE_PARTS = [("HumanRebate", "pot", "the pot"), ("TipJar", "tipJar", "the tip jar"), ("FloorToDollars", "floorToDollars", "the floor sale")]


def approve_for(m: dict) -> dict:
    """The approve entry's target, spender and words for the record m: only the spenders m names (twenty-sixth review: a part that does
    not run is not in the file). calls.json keeps the whole sentence for the pages, which build an approve only for a part that runs."""
    parts = [(key, label) for contract, key, label in APPROVE_PARTS if contract_named(m, contract)]
    stock = contract_named(m, "StockGate")
    target = "token0 or token1 of the pool"
    spender = "hook; swapRouter for the coin a restoring swap puts in"
    words = "Let the hook take exactly the amount shown of one token, for a JOIN; or let the swap router take exactly the most a price-restoring swap may put in"
    if parts:
        target += ", the coin a part R call takes"
        spender += f"; the part R contract whose call takes the coin ({', '.join(k for k, _ in parts)})"
        labels = [l for _, l in parts]
        words += f"; or let {labels[0] if len(labels) == 1 else ', '.join(labels[:-1]) + ' or ' + labels[-1]} take exactly what its own call takes"
    if contract_named(m, "FloorToDollars"):
        target += ", the flETH a BUY A FLOOR TOKEN puts in"
        spender += "; swapRouter for the flETH a BUY A FLOOR TOKEN puts in"
        words += "; or let the swap router take exactly the flETH a floor buy puts in"
    if stock:
        target += ", or the Stock Token a JOIN WITH A STOCK TOKEN pays in"
        spender += "; or the record's stockGate for a JOIN WITH A STOCK TOKEN"
    if borrow_named(m):
        target += "; on the Borrow page, the stock a PUT YOUR STOCK UP moves or the USDG a PAY BACK pays"
        spender += "; Morpho, for exactly the amount of the Borrow page's call it goes with"
    if contract_named(m, "StockLend"):
        target += "; on the Lend page, the USDG a LEND or REPAY pays, the coin a LEND WITH pays, or the token a BRING moves"
        spender += "; StockLend, for exactly the amount of the Lend page's call it goes with"
    words += ". Never an unlimited amount, and never for ETH (it is sent with the call)."
    if stock:
        words += " For a JOIN WITH A STOCK TOKEN: let Mandate's StockGate take exactly the amount of the Stock Token you typed."
    return {"target": target, "spender": spender, "words": words}


def writes(abi: list, selectors: dict, partr: dict, partr_sel: dict, draw_runs: bool = True, m: "dict | None" = None) -> list:
    """partr and partr_sel hold the part R contracts AND the Stock Token door (STOCK): a call naming either is checked the same way. With
    the record m, a call to a contract m does not name is left out (checked against the ABI first all the same)."""
    table = json.loads((ROOT / "app" / "extend" / "calls.json").read_text())["calls"]
    fns = {sig(f): f for f in abi if f["type"] == "function"}
    out = []
    router = {sig(f): f for f in artifact("PoolSwapTest")["abi"] if f["type"] == "function"}
    for c in table:
        # while the draw cannot run, its calls (the draw page's) are not in the file (twenty-fifth review)
        if c.get("page") == "draw" and not draw_runs:
            continue
        if c.get("contract") == "Morpho":
            f = {sig(x): x for x in MORPHO_FNS}.get(c["signature"])
            if f is None or c["selector"] != k256(c["signature"])[:10]:
                sys.exit(f"STOP: calls.json {c['name']} does not match Morpho Blue's {c['signature']}")
            if m is None or contract_named(m, "Morpho"):
                out.append({**c, "inputs": params(f["inputs"]), "payable": False})
            continue
        if c.get("contract") == "flETH":
            f = {sig(x): x for x in FLETH_FNS}.get(c["signature"])
            if f is None or c["selector"] != k256(c["signature"])[:10] or "value" not in c:
                sys.exit(f"STOP: calls.json {c['name']} does not match flETH's payable {c['signature']}")
            if m is None or contract_named(m, "flETH"):
                out.append({**c, "inputs": params(f["inputs"]), "payable": True})
            continue
        if "contract" in c:
            # a call to a part R contract: its signature must be a function of that contract, with forge's selector
            if c["contract"] not in PARTR + STOCK + LEND:
                sys.exit(f"STOP: calls.json {c['name']} names {c['contract']}, which is neither a part R contract nor the Stock Token door")
            f = {sig(x): x for x in partr[c["contract"]] if x["type"] == "function"}.get(c["signature"])
            if f is None or partr_sel[c["contract"]].get(c["signature"]) != c["selector"]:
                sys.exit(f"STOP: calls.json {c['name']} does not match {c['contract']}'s ABI")
            if ("value" in c) != (f["stateMutability"] == "payable"):
                sys.exit(f"STOP: calls.json {c['name']} gives a value rule exactly when {c['contract']} takes value, and here it does not")
            # the draw page's calls go to the draw record's jar (judged by draw_runs above); every other call to a contract the pages'
            # record does not name is left out, whether or not the draw runs
            if c.get("page") == "draw" or m is None or contract_named(m, c["contract"]):
                out.append({**c, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
            continue
        if c["name"] == "swap":
            f = router.get(c["signature"])
            if f is None or c["selector"] != k256(c["signature"])[:10]:
                sys.exit("STOP: calls.json swap does not match v4-core's PoolSwapTest")
            # the floor buy's words only where the record names the floor sale (a part that does not run is not in the file)
            entry = {k: v for k, v in c.items() if k != "floorWords" or m is None or contract_named(m, "FloorToDollars")}
            out.append({**entry, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
            continue
        if c["name"] == "approve":
            if c["selector"] != k256(c["signature"])[:10]:
                sys.exit("STOP: calls.json approve selector is wrong")
            out.append({**c, **(approve_for(m) if m is not None else {}), "payable": False})
            continue
        f = fns.get(c["signature"])
        if f is None or selectors[c["signature"]] != c["selector"]:
            sys.exit(f"STOP: calls.json {c['name']} does not match the hook's ABI")
        out.append({**c, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
    return out


def deployment() -> dict:
    return json.loads((ROOT / "app" / "deployment.json").read_text())


def record(dep: dict) -> dict:
    m = dep["mandate"]
    if m.get("deployed") is not True:
        return {"status": "not deployed", "chainId": m["chainId"], "chainName": m["chainName"], "mask": m["mask"], "contracts": None, "pools": []}
    names = ("hook", "poolManager", "lens", "priceSource", "swapRouter", "humanCheck", "badges", "pot", "tipJar", "floorToDollars")
    missing = [n for n in names[:2] if not m.get(n)]
    if missing:
        sys.exit(f"STOP: deployment.json says deployed but has no {', '.join(missing)}")
    return {
        "status": "deployed",
        "chainId": m["chainId"],
        "chainName": m["chainName"],
        "mask": m["mask"],
        "contracts": {n: m.get(n) for n in names},
        "pools": m.get("pools", []),
    }


def draw_record(dep: dict) -> "dict | None":
    """Ethereum's daily draw (uhi11 from-scratch/08 R4): app/deployment.json "draw", in the shape access0x1.com's human route reads
    (lib/hook-human.ts recordsOf: {chainId: 1, contracts: {badges, humanCheck}}). Every address is the record's own; none is added."""
    d = dep.get("draw")
    if d is None:
        return None
    if d.get("chainId") != 1:
        sys.exit("STOP: deployment.json draw is for Ethereum (chain 1) only")
    if (d.get("badges") is None) != (d.get("humanCheck") is None):
        sys.exit("STOP: deployment.json draw names badges and humanCheck together, or neither")
    return {
        "chainId": 1,
        "chainName": d["chainName"],
        "contracts": {"tipJar": d.get("tipJar"), "badges": d.get("badges"), "humanCheck": d.get("humanCheck")},
    }


def build(dep: "dict | None" = None) -> tuple[str, str, str, str]:
    dep = deployment() if dep is None else dep
    draw_runs = draw_can_run(dep.get("draw"))
    abi = merged_abi()
    sel = checked_selectors(artifact("Mandate"), "Mandate")
    helpers = {}
    for h in HELPERS:
        art = artifact(h)
        checked_selectors(art, h)
        helpers[h] = art["abi"]
    partr = {}
    partr_sel = {}
    for h in PARTR:
        art = artifact(h)
        partr_sel[h] = checked_selectors(art, h)
        partr[h] = art["abi"]
    stock = {}
    for h in STOCK:
        stock[h] = artifact(h)["abi"]
        partr_sel[h] = checked_selectors(artifact(h), h)
    lend = {}
    for h in LEND:
        lend[h] = artifact(h)["abi"]
        partr_sel[h] = checked_selectors(artifact(h), h)
    agent = {
        "about": (
            "The Access0x1 Hook (its contract is named Mandate), a Uniswap v4 hook, for any app or agent: the chain and addresses, every read, the writes the public pages build, "
            "every error and event (the linked libraries' included), and the rules. Generated by script/agent-file.py from forge's build "
            "and app/deployment.json; never edited by hand."
        ),
        "format": "mandate.agent/1",
        "deployment": record(dep),
        "live": live_networks(),
        **({"draw": draw_record(dep)} if draw_runs else {}),
        "rules": [
            "Exit needs no price, no permission and no one else: exit(key, shares, min0, min1, to, deadline) always works for a holder.",
            "Join and steer refuse while the pool's price is further from Chainlink's than the pool allows; read before you send.",
            "Approve the hook for exactly the amount a join will take, never an unlimited amount.",
            RESTORE_RULE,
            *([NATIVE_VALUE_RULE, PARTR_RULE] if draw_runs else no_draw_rules(dep["mandate"])),
            "Every write takes a deadline; use a few minutes, not a far future.",
            "A curator moves the range only inside the bounds fixed when the pool opened; nothing it signs can move members' coins.",
            "Decode any revert with the errors below; an unknown selector means the call did not reach this hook.",
        ],
        "writes": writes(abi, sel, {**partr, **stock, **lend}, partr_sel, draw_runs, dep["mandate"]),
        **describe(abi, sel),
        # TWENTY-SIXTH REVIEW: only the ABIs of contracts the file can name (while the draw cannot run, a part R contract the record
        # does not name is left out: no payable tip with no jar to send it to); the pages keep every part R ABI (partr.abi.json)
        "abi": {
            "Mandate": abi,
            # the Stock Token door's family only where the record names a readable door (contract_named, as its writes)
            **{h: v for h, v in helpers.items() if h not in STOCK_FAMILY or contract_named(dep["mandate"], "StockGate")},
            **{h: v for h, v in partr.items() if contract_named(dep["mandate"], h) or (draw_runs and h in DRAW_ABIS)},
        },
    }
    return (
        json.dumps(abi, indent=2) + "\n",
        json.dumps(partr, indent=2) + "\n",
        json.dumps(stock, indent=2) + "\n",
        json.dumps(agent, indent=2) + "\n",
    )


def live_networks() -> list:
    """WHERE MANDATE IS LIVE (owner, 2026-11-30: the helper said "test network only" while the hook was live on four main networks): each
    main network whose record names a hook, with the hook, its open pool (or none yet) and its PrivateSwap when the record names one. Read
    from deployments/<id>.mandate.json only, never typed. `deployment` above stays the network these pages' buttons use."""
    out = []
    for cid, name, explorer in MAINNETS:
        rec = ROOT / "deployments" / f"{cid}.mandate.json"
        data = json.loads(rec.read_text()) if rec.exists() else {}
        if not data.get("hook"):
            continue
        pool = data.get("pool")
        out.append({
            "chainId": cid,
            "chainName": name,
            "explorer": explorer,
            "hook": data["hook"],
            "pool": ({"id": pool["poolId"], "currency0": pool["currency0"], "currency1": pool["currency1"], "tickSpacing": pool["tickSpacing"]}
                     if pool else None),
            **({"privateSwap": data["privateSwap"]} if data.get("privateSwap") else {}),
        })
    return out


def networks() -> list:
    """Each main network: live (its record names a hook, with the address, and whether it names a pool yet) or rehearsed (its pin exists);
    a network with neither STOPS."""
    out = []
    for cid, name, explorer in MAINNETS:
        rec, pin = ROOT / "deployments" / f"{cid}.mandate.json", ROOT / "deployments" / f"{cid}.rehearsal.json"
        data = json.loads(rec.read_text()) if rec.exists() else {}
        hook = data.get("hook")
        if hook:
            # "pool": the record names the pool once the pool stage was sent and read back (script/mainnet.sh writes "pool"); until then
            # the hook is live with no pool open, and the page says so instead of showing a pool
            out.append({"chainId": cid, "name": name, "status": "live", "hook": hook, "explorer": explorer, "pool": bool(data.get("pool"))})
        elif pin.exists():
            out.append({"chainId": cid, "name": name, "status": "rehearsed", "hook": None, "explorer": explorer})
        else:
            sys.exit(f"STOP: {name} ({cid}) has neither deployments/{cid}.mandate.json nor a rehearsal pin")
    return out


def main() -> None:
    abi_text, partr_text, stock_text, agent_text = build()
    files = ((ABI_FILE, abi_text), (PARTR_FILE, partr_text), (STOCK_FILE, stock_text), (AGENT_FILE, agent_text),
             (NETWORKS_FILE, json.dumps(networks(), indent=2) + "\n"))
    if "--check" in sys.argv:
        drift = [p for p, t in files if not p.exists() or p.read_text() != t]
        for p in drift:
            print(f"DRIFT: {p.relative_to(ROOT)} differs from the build; run python3 script/agent-file.py", file=sys.stderr)
        sys.exit(1 if drift else 0)
    AGENT_FILE.parent.mkdir(parents=True, exist_ok=True)
    for p, t in files:
        p.write_text(t)
    print("wrote " + ", ".join(str(p.relative_to(ROOT)) for p, _ in files))


if __name__ == "__main__":
    main()
