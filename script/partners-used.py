#!/usr/bin/env python3
"""WHAT IS USED, not only deployed: counts each partner helper's own events on the live networks. Reads, sends nothing.

  python3 script/partners-used.py            Ethereum and Ink from their Blockscout, Base from a public node

"Deployed" is in the chain record; "used" is an event the contract wrote. Every count is as of the printed time; a "+" means more pages.
"""
import json
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NETS = {  # name: (chain id, the network's Blockscout)
    "ethereum": (1, "https://eth.blockscout.com"),
    "ink": (57073, "https://explorer.inkonchain.com"),
}
KEYS = ("rangeDesk", "floor", "mandateFill", "privateSwap", "hook")
MAX_PAGES = 20
# Base: its explorer refuses scripts, so the logs come from a public node, in its largest range, from the kit's first block.
BASE_RPC = "https://base-rpc.publicnode.com"
BASE_FROM = 63_800_000
BASE_STEP = 50_000
# a node names nothing: names are learned from the explorers' logs above (same code, same topics); these two were only written on Base
NAMES = {"0x2202018d": "Chosen", "0xae13abc3": "Moved"}


def get(url: str) -> dict:
    last = ""
    for wait in (0, 3, 8):
        time.sleep(wait)
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "partners-used", "Accept": "application/json"}), timeout=40) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001
            last = str(e)[:120]
    raise RuntimeError(last)


def events(base: str, address: str) -> tuple[dict[str, int], bool]:
    """Every log the address wrote, by event name (or its first topic when the explorer has no name), and whether all pages were read."""
    counts: dict[str, int] = {}
    page = ""
    for _ in range(MAX_PAGES):
        body = get(f"{base}/api/v2/addresses/{address}/logs{page}")
        for log in body["items"]:
            call = (log.get("decoded") or {}).get("method_call", "")
            topic = (log["topics"][0] or "")[:10]
            name = call.split("(")[0]
            if name:
                NAMES.setdefault(topic, name)
            name = name or NAMES.get(topic, topic)
            counts[name] = counts.get(name, 0) + 1
        nxt = body.get("next_page_params")
        if not nxt:
            return counts, True
        page = "?" + urllib.parse.urlencode(nxt)
    return counts, False


def rpc(method: str, params: list):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    last = ""
    for wait in (0, 3, 8, 20):
        time.sleep(wait)
        try:
            with urllib.request.urlopen(urllib.request.Request(BASE_RPC, data=body, headers={"User-Agent": "partners-used", "Content-Type": "application/json"}), timeout=60) as r:
                out = json.load(r)
            if "result" in out:
                return out["result"]
            last = str(out.get("error"))[:120]
        except Exception as e:  # noqa: BLE001
            last = str(e)[:120]
    raise RuntimeError(last)


def base_events() -> int:
    rec = json.loads((ROOT / "deployments" / "8453.mandate.json").read_text())
    if int(rpc("eth_chainId", []), 16) != 8453:
        sys.exit("STOP: base: wrong chain at the endpoint")
    found = {}
    for key in KEYS:
        entry = rec.get(key)
        address = entry.get("address") if isinstance(entry, dict) else entry
        if address and int(address, 16):
            found[address.lower()] = (key, {})
    head = int(rpc("eth_blockNumber", []), 16) - 20
    for a in range(BASE_FROM, head + 1, BASE_STEP):
        for log in rpc("eth_getLogs", [{"address": list(found), "fromBlock": hex(a), "toBlock": hex(min(a + BASE_STEP - 1, head))}]):
            counts = found[log["address"].lower()][1]
            name = NAMES.get(log["topics"][0][:10], log["topics"][0][:10])
            counts[name] = counts.get(name, 0) + 1
    print(f"== base, blocks {BASE_FROM} to {head} from {BASE_RPC}")
    for address, (key, counts) in found.items():
        print(f"  {key} {address}: {sum(counts.values())} events {dict(sorted(counts.items()))}")
    return 0


def main() -> int:
    unread = 0
    for name, (chain, base) in NETS.items():
        rec = json.loads((ROOT / "deployments" / f"{chain}.mandate.json").read_text())
        print(f"== {name}, read {time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime())} from {base}")
        for key in KEYS:
            entry = rec.get(key)
            address = entry.get("address") if isinstance(entry, dict) else entry
            if not address or int(address, 16) == 0:
                print(f"  {key}: not on this network")
                continue
            try:
                counts, whole = events(base, address)
            except RuntimeError as err:
                unread += 1
                print(f"  {key} {address}: NOT READ ({err})")
                continue
            print(f"  {key} {address}: {sum(counts.values())}{'' if whole else '+'} events {dict(sorted(counts.items()))}")
    unread += base_events()
    return 1 if unread else 0


if __name__ == "__main__":
    sys.exit(main())
