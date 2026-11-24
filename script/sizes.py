"""Runtime and init sizes of every deployed contract and linked library in one build folder (EIP-170: 24,576 / 49,152).
forge build --sizes leaves out libraries that are linked into others, so this reads the artifacts directly.
    python3 script/sizes.py .forge/sizes/20/out
"""
import json, pathlib, re, sys

DEPLOYED = ["Mandate", "Curation", "Waits", "Opening", "Orders", "Swapping", "Money", "ChainlinkSource", "StockDoor", "StockGate", "StockLens", "StockShelf", "AgentFloat",
            # AgentFloat links FloatBook (its loss stop's marks) to stay under EIP-170 (2026-11-24)
            "FloatBook",
            "MandateStats", "StrategyRegistry", "PriceRelay", "PriceMirrorSender", "PriceMirrorReceiver",
            # part R, deployed by script/mainnet.sh stage 1 (left out of this list until 2026-11-22, so no size check saw them)
            "HumanCheck", "HumanRebate", "TipJar", "FloorToDollars",
            # part S (08), beside the hook
            "PrivateSwap"]
out = pathlib.Path(sys.argv[1])
worst = 0
for name in DEPLOYED:
    hits = [p for p in out.glob(f"*/{name}.json") if (pathlib.Path("src") / p.parent.name).exists() or list(pathlib.Path("src").rglob(p.parent.name))]
    if not hits:
        print(f"{name:20} MISSING"); worst = 10**9; continue
    a = json.load(open(hits[0]))
    size = lambda h: len(re.sub(r"^0x", "", h)) // 2
    run, init = size(a["deployedBytecode"]["object"]), size(a["bytecode"]["object"])
    worst = max(worst, run)
    print(f"{name:20} runtime {run:6} (margin {24576 - run:6})  init {init:6}")
print(f"largest runtime {worst}")
sys.exit(0 if worst <= 24576 else 1)
