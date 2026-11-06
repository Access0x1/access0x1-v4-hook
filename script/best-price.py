#!/usr/bin/env python3
"""best-price.py: what a swapper gets for the same ETH on every ETH/USDC pool of Unichain, read from the chain at one
block, so "best price" is only ever said with a date, a block and a number.

    python3 -I script/best-price.py [rpc] [block]

Reads: the Uniswap v3 pools (factory getPool, QuoterV2.quoteExactInputSingle) at 0.01%, 0.05% and 0.30%, and the v4
pools (Quoter.quoteExactInputSingle on the official PoolManager) at the same tiers with no hook; prints USDC out for
1 ETH and 10 ETH. A hooked v4 pool of our kit is read the same way when its key is given in `--pool` (fee, spacing, hook).
Reads only; no key.
"""
import json, sys, urllib.request

RPC = sys.argv[1] if len(sys.argv) > 1 else "https://mainnet.unichain.org"
WETH = "0x4200000000000000000000000000000000000006"
USDC = "0x078D782b760474a361dDA0AF3839290b0EF57AD6"
V3_FACTORY = "0x1f98400000000000000000000000000000000003"
V3_QUOTER = "0x385a5cf5f83e99f7bb2852b6a19c3538b9fa7658"
V4_QUOTER = "0x333e3c607b141b18ff6de9f258db6e77fe7491e0"
POOL_MANAGER = "0x1F98400000000000000000000000000000000004"


def rpc(method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(RPC, body, {"Content-Type": "application/json", "User-Agent": "best-price"})
    with urllib.request.urlopen(req, timeout=30) as r:
        out = json.load(r)
    if "error" in out:
        return None
    return out["result"]


def sel(sig):
    import hashlib
    try:
        from Crypto.Hash import keccak  # noqa
    except Exception:
        pass
    # keccak-256 via the sha3 module shipped with Python >= 3.6 as hashlib.sha3_256 is NOT keccak; use a small impl
    return keccak256(sig.encode())[:4]


def keccak256(data):
    # minimal keccak-256 (FIPS-202 Keccak-f[1600], pad 0x01) for selectors, no dependency
    RC = [0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000, 0x000000000000808B,
          0x0000000080000001, 0x8000000080008081, 0x8000000000008009, 0x000000000000008A, 0x0000000000000088,
          0x0000000080008009, 0x000000008000000A, 0x000000008000808B, 0x800000000000008B, 0x8000000000008089,
          0x8000000000008003, 0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
          0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008]
    ROT = [[0, 36, 3, 41, 18], [1, 44, 10, 45, 2], [62, 6, 43, 15, 61], [28, 55, 25, 21, 56], [27, 20, 39, 8, 14]]
    M = (1 << 64) - 1
    rate = 136
    msg = bytearray(data) + b"\x01"
    while len(msg) % rate:
        msg += b"\x00"
    msg[-1] |= 0x80
    st = [[0] * 5 for _ in range(5)]
    for off in range(0, len(msg), rate):
        blk = msg[off:off + rate]
        for i in range(rate // 8):
            st[i % 5][i // 5] ^= int.from_bytes(blk[8 * i:8 * i + 8], "little")
        for rnd in range(24):
            C = [st[x][0] ^ st[x][1] ^ st[x][2] ^ st[x][3] ^ st[x][4] for x in range(5)]
            D = [C[(x - 1) % 5] ^ (((C[(x + 1) % 5] << 1) | (C[(x + 1) % 5] >> 63)) & M) for x in range(5)]
            st = [[st[x][y] ^ D[x] for y in range(5)] for x in range(5)]
            B = [[0] * 5 for _ in range(5)]
            for x in range(5):
                for y in range(5):
                    r = ROT[x][y]
                    B[y][(2 * x + 3 * y) % 5] = ((st[x][y] << r) | (st[x][y] >> (64 - r))) & M if r else st[x][y]
            st = [[B[x][y] ^ ((~B[(x + 1) % 5][y]) & B[(x + 2) % 5][y]) for y in range(5)] for x in range(5)]
            st[0][0] ^= RC[rnd]
    out = b""
    for i in range(4):
        out += st[i % 5][i // 5].to_bytes(8, "little")
    return out


def word(x):
    return x.to_bytes(32, "big") if isinstance(x, int) else bytes.fromhex(x[2:]).rjust(32, b"\x00")


def call(to, data, block):
    r = rpc("eth_call", [{"to": to, "data": "0x" + data.hex()}, block])
    return bytes.fromhex(r[2:]) if r else None


def main():
    block = rpc("eth_blockNumber", []) if len(sys.argv) < 3 else hex(int(sys.argv[2]))
    print(f"ETH/USDC on Unichain at block {int(block, 16)} (read {RPC})")
    amounts = [(10 ** 18, "1 ETH"), (10 * 10 ** 18, "10 ETH")]
    rows = []
    # Uniswap v3: getPool(address,address,uint24) and QuoterV2.quoteExactInputSingle((tokenIn,tokenOut,amountIn,fee,sqrtPriceLimitX96))
    for fee in (100, 500, 3000):
        pool = call(V3_FACTORY, sel("getPool(address,address,uint24)") + word(WETH) + word(USDC) + word(fee), block)
        pool = "0x" + pool[12:].hex() if pool else None
        if not pool or int(pool, 16) == 0:
            continue
        liq = call(pool, sel("liquidity()"), block)
        outs = []
        for amt, _ in amounts:
            data = sel("quoteExactInputSingle((address,address,uint256,uint24,uint160))") + word(WETH) + word(USDC) + word(amt) + word(fee) + word(0)
            q = call(V3_QUOTER, data, block)
            outs.append(int.from_bytes(q[:32], "big") if q else None)
        rows.append((f"v3 {fee / 1e4:.2f}%", pool, int.from_bytes(liq, "big") if liq else 0, outs))
    # Uniswap v4, no hook: Quoter.quoteExactInputSingle((poolKey,zeroForOne,exactAmount,hookData)); ETH is currency0 (address 0)
    for fee, spacing in ((100, 1), (500, 10), (3000, 60)):
        outs = []
        for amt, _ in amounts:
            key = word(0) + word(USDC) + word(fee) + word(spacing) + word(0)
            head = sel("quoteExactInputSingle(((address,address,uint24,int24,address),bool,uint128,bytes))")
            # struct is dynamic (bytes): offset 0x20, then key(5 words), zeroForOne, exactAmount, hookData offset, length 0
            body = key + word(1) + word(amt) + word(0x100) + word(0)
            q = call(V4_QUOTER, head + word(0x20) + body, block)
            outs.append(int.from_bytes(q[:32], "big") if q else None)
        rows.append((f"v4 {fee / 1e4:.2f}% (no hook)", "PoolManager " + POOL_MANAGER, None, outs))
    print(f"{'pool':24} {'1 ETH -> USDC':>16} {'10 ETH -> USDC':>18}  liquidity / address")
    for name, where, liq, outs in rows:
        f = lambda v: f"{v / 1e6:,.6f}" if v is not None else "no quote"
        print(f"{name:24} {f(outs[0]):>16} {f(outs[1]):>18}  {liq if liq is not None else ''} {where}")


main()
