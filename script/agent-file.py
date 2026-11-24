#!/usr/bin/env python3
"""THE FILE AN APP OR AN AGENT READS to use Mandate: generated from forge's own build output, never typed.

  python3 script/agent-file.py           writes app/extend/mandate.abi.json, app/extend/partr.abi.json, app/extend/stock.abi.json and
                                         app/extend/public/mandate.agent.json
  python3 script/agent-file.py --check   writes nothing; exits 1 if any of them differs from what the build says now

Sources, and nothing else:
  .forge/out/<Name>.sol/<Name>.json   the ABIs forge compiled (run `forge build` first); every selector is checked against
                                      forge's own methodIdentifiers, so a wrong hash stops the script
  app/deployment.json                 addresses, only once `deployed` is true (set after the chain read-back, never from broadcast/);
                                      its "draw" record (Ethereum's daily draw) as the export's "draw", exactly as recorded
  app/extend/calls.json               the writes the pages may build, with their words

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


def writes(abi: list, selectors: dict, partr: dict, partr_sel: dict) -> list:
    """partr and partr_sel hold the part R contracts AND the Stock Token door (STOCK): a call naming either is checked the same way."""
    table = json.loads((ROOT / "app" / "extend" / "calls.json").read_text())["calls"]
    fns = {sig(f): f for f in abi if f["type"] == "function"}
    out = []
    router = {sig(f): f for f in artifact("PoolSwapTest")["abi"] if f["type"] == "function"}
    for c in table:
        if "contract" in c:
            # a call to a part R contract: its signature must be a function of that contract, with forge's selector
            if c["contract"] not in PARTR + STOCK:
                sys.exit(f"STOP: calls.json {c['name']} names {c['contract']}, which is neither a part R contract nor the Stock Token door")
            f = {sig(x): x for x in partr[c["contract"]] if x["type"] == "function"}.get(c["signature"])
            if f is None or partr_sel[c["contract"]].get(c["signature"]) != c["selector"]:
                sys.exit(f"STOP: calls.json {c['name']} does not match {c['contract']}'s ABI")
            if ("value" in c) != (f["stateMutability"] == "payable"):
                sys.exit(f"STOP: calls.json {c['name']} gives a value rule exactly when {c['contract']} takes value, and here it does not")
            out.append({**c, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
            continue
        if c["name"] == "swap":
            f = router.get(c["signature"])
            if f is None or c["selector"] != k256(c["signature"])[:10]:
                sys.exit("STOP: calls.json swap does not match v4-core's PoolSwapTest")
            out.append({**c, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
            continue
        if c["name"] == "approve":
            if c["selector"] != k256(c["signature"])[:10]:
                sys.exit("STOP: calls.json approve selector is wrong")
            out.append({**c, "payable": False})
            continue
        f = fns.get(c["signature"])
        if f is None or selectors[c["signature"]] != c["selector"]:
            sys.exit(f"STOP: calls.json {c['name']} does not match the hook's ABI")
        out.append({**c, "inputs": params(f["inputs"]), "payable": f["stateMutability"] == "payable"})
    return out


def record() -> dict:
    m = json.loads((ROOT / "app" / "deployment.json").read_text())["mandate"]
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


def draw_record() -> "dict | None":
    """Ethereum's daily draw (uhi11 from-scratch/08 R4): app/deployment.json "draw", in the shape access0x1.com's human route reads
    (lib/hook-human.ts recordsOf: {chainId: 1, contracts: {badges, humanCheck}}). Every address is the record's own; none is added."""
    d = json.loads((ROOT / "app" / "deployment.json").read_text()).get("draw")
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


def build() -> tuple[str, str, str, str]:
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
    agent = {
        "about": (
            "Mandate, a Uniswap v4 hook, for any app or agent: the chain and addresses, every read, the writes the public pages build, "
            "every error and event (the linked libraries' included), and the rules. Generated by script/agent-file.py from forge's build "
            "and app/deployment.json; never edited by hand."
        ),
        "format": "mandate.agent/1",
        "deployment": record(),
        "draw": draw_record(),
        "rules": [
            "Exit needs no price, no permission and no one else: exit(key, shares, min0, min1, to, deadline) always works for a holder.",
            "Join and steer refuse while the pool's price is further from Chainlink's than the pool allows; read before you send.",
            "Approve the hook for exactly the amount a join will take, never an unlimited amount.",
            RESTORE_RULE,
            NATIVE_VALUE_RULE,
            PARTR_RULE,
            "Every write takes a deadline; use a few minutes, not a far future.",
            "A curator moves the range only inside the bounds fixed when the pool opened; nothing it signs can move members' coins.",
            "Decode any revert with the errors below; an unknown selector means the call did not reach this hook.",
        ],
        "writes": writes(abi, sel, {**partr, **stock}, partr_sel),
        **describe(abi, sel),
        "abi": {"Mandate": abi, **helpers, **partr},
    }
    return (
        json.dumps(abi, indent=2) + "\n",
        json.dumps(partr, indent=2) + "\n",
        json.dumps(stock, indent=2) + "\n",
        json.dumps(agent, indent=2) + "\n",
    )


def main() -> None:
    abi_text, partr_text, stock_text, agent_text = build()
    files = ((ABI_FILE, abi_text), (PARTR_FILE, partr_text), (STOCK_FILE, stock_text), (AGENT_FILE, agent_text))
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
