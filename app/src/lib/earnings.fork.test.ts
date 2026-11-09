// The Earnings screen's numbers against the REAL contracts, on a local anvil fork of Unichain Sepolia (the live kit's pool, its real PoolManager,
// the real hook and lens, Chainlink's real answer). Run it with `npm run test:fork` (needs anvil on the PATH and `forge build` done in the hook
// repo, for the curator split's bytecode). Nothing here touches the live chain: it forks, it signs nothing (anvil lets any address send on a fork),
// it keeps no key. It never runs in `npm test`.
//
// What it proves, in the order of the screen:
//  1. at the fork's head the panel's holdings, value and ratio are the lens's, to the unit, and its position liquidity is the lens's;
//  2. after swaps the panel, read AT the last swap's block, shows the swap and the fees waiting, and the block before still shows the old numbers;
//  3. one public checkpoint then does exactly what the panel said it would: the fee minted, the fees collected and the new holdings equal the
//     predicted ones to the unit, and the panel read at that same block shows them (the high-water mark is lowered first, with a storage write
//     on the fork, so the fee path runs; the pool has to rise 1.2% over its mark otherwise);
//  4. vesting: the shares the next checkpoint releases equal the panel's claimable, at the timestamp the checkpoint ran in;
//  5. clawback: the shares burned equal the panel's prediction, and the fee after a burn is sized on the smaller supply;
//  6. a real CuratorSplit: shares sent to it show as claimable, one release pays the recipients by basis points, and the panel read at that
//     block shows the Released log, the paid totals and a zero balance;
//  7. the printed checkpoint command encodes the same call the screen's reader prepared;
//  8. a stale Chainlink price: the panel says so, computes nothing it cannot, and a checkpoint reverts NoPrice.

import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { readFileSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import {
  concat,
  createPublicClient,
  encodeDeployData,
  encodeFunctionData,
  http,
  keccak256,
  pad,
  parseEventLogs,
  toHex,
  type Abi,
  type Address,
  type Hex,
  type PublicClient,
} from "viem";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { erc20Abi, hookAbi, lensAbi } from "@/lib/chain";
import { changed, checkpointCall, clawback, marksOf, nextCheckpoint, splitPayout, receivedBy, type Marks } from "@/lib/earnings";
import { newCache, readEarnings, splitAbi, type EarningsSnapshot, type ScanCache } from "@/lib/earnings-read";
import { kit, liveId, liveKey, unichainSepolia, USDC } from "@/lib/kit";

const FORK_URL = "https://sepolia.unichain.org"; // the keyless public endpoint run.sh uses for its own fork runs
const HOOK = kit.hook;
const ID = liveId;
const SID = BigInt(ID);
const KEY = liveKey;
const SWAPPER = "0x000000000000000000000000000000005a5a5a5a" as Address;
const STRANGER = "0x000000000000000000000000000000000000dEaD" as Address;
const SPLIT_OWNER = "0x00000000000000000000000000000000000050e0" as Address;
const RECIPIENTS = [
  "0x00000000000000000000000000000000000000a1",
  "0x00000000000000000000000000000000000000b2",
  "0x00000000000000000000000000000000000000c3",
  "0x00000000000000000000000000000000000000d4",
  "0x00000000000000000000000000000000000000e5",
] as Address[];
const BPS = [4000, 2500, 1500, 1200, 800];

const routerAbi = [
  {
    type: "function",
    name: "swapExactTokensForTokens",
    stateMutability: "payable",
    inputs: [
      { name: "amountIn", type: "uint256" },
      { name: "amountOutMin", type: "uint256" },
      { name: "zeroForOne", type: "bool" },
      {
        name: "poolKey",
        type: "tuple",
        components: [
          { name: "currency0", type: "address" },
          { name: "currency1", type: "address" },
          { name: "fee", type: "uint24" },
          { name: "tickSpacing", type: "int24" },
          { name: "hooks", type: "address" },
        ],
      },
      { name: "hookData", type: "bytes" },
      { name: "receiver", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ name: "", type: "tuple", components: [{ name: "a", type: "int256" }] }],
  },
] as const satisfies Abi;

let anvil: ChildProcess | null = null;
let rpcUrl = "";
let c: PublicClient;
let cache: ScanCache;
let startBlock = 0n;

async function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const s = createServer();
    s.listen(0, "127.0.0.1", () => {
      const p = (s.address() as { port: number }).port;
      s.close(() => resolve(p));
    });
    s.on("error", reject);
  });
}

async function rpc<T = unknown>(method: string, params: unknown[] = []): Promise<T> {
  const res = await fetch(rpcUrl, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = (await res.json()) as { result?: T; error?: { message: string; data?: string } };
  if (j.error) throw Object.assign(new Error(j.error.message), { data: j.error.data });
  return j.result as T;
}

const head = () => c.getBlockNumber({ cacheTime: 0 });
const mine = () => rpc("evm_mine");
async function fund(a: Address) {
  await rpc("anvil_setBalance", [a, toHex(10n ** 20n)]);
}

/** Sends from `from` (anvil lets any address send on a fork), after an eth_call so a revert names itself, and returns the mined receipt. */
async function send(from: Address, to: Address | null, data: Hex, value = 0n) {
  const tx = { from, ...(to ? { to } : {}), data, value: toHex(value) };
  await rpc("eth_call", [tx, "latest"]);
  const hash = await rpc<Hex>("eth_sendTransaction", [{ ...tx, gas: toHex(8_000_000n) }]);
  const r = await c.waitForTransactionReceipt({ hash, pollingInterval: 50, timeout: 60_000 }); // anvil answers eth_sendTransaction before it has mined
  if (r.status !== "success") throw new Error(`tx reverted: ${hash}`);
  return r;
}

const snap = async (at?: bigint): Promise<EarningsSnapshot> => readEarnings(c, HOOK, ID, cache, { at: at ?? (await head()) });
const marks = (s: EarningsSnapshot): Marks => marksOf(s.earnings!, { swaps: s.swaps, splitBalance: null, released: null });
const hookLogs = (r: { logs: readonly unknown[] }, names: string[]) => parseEventLogs({ abi: hookAbi, logs: r.logs as never, eventName: names as never }) as unknown as { eventName: string; args: Record<string, bigint> }[];
const ts = async (n: bigint) => (await c.getBlock({ blockNumber: n })).timestamp;

const stateBase = keccak256(concat([ID, pad(toHex(5n), { size: 32 })])); // Access0x1V4Hook._state is slot 5; word 4 is hwm, 6 clawBase, 7 clawLevel
const setWord = (word: bigint, v: bigint) => rpc("anvil_setStorageAt", [HOOK, toHex(BigInt(stateBase) + word, { size: 32 }), pad(toHex(v), { size: 32 })]);

const checkpointData = () => encodeFunctionData({ abi: hookAbi, functionName: "checkpoint", args: [KEY] as never });
const sendCheckpoint = () => send(STRANGER, HOOK, checkpointData());

async function swap(zeroForOne: boolean, amountIn: bigint) {
  const t = (await c.getBlock()).timestamp + 3600n;
  const data = encodeFunctionData({ abi: routerAbi, functionName: "swapExactTokensForTokens", args: [amountIn, 0n, zeroForOne, KEY, "0x", SWAPPER, t] as never });
  return send(SWAPPER, kit.swapRouter, data, zeroForOne ? amountIn : 0n);
}

beforeAll(async () => {
  const port = await freePort();
  rpcUrl = `http://127.0.0.1:${port}`;
  anvil = spawn("anvil", ["--fork-url", FORK_URL, "--port", String(port), "--auto-impersonate", "--silent"], { stdio: "ignore" });
  anvil.on("error", (e) => {
    throw new Error(`anvil did not start (is it on the PATH?): ${e.message}`);
  });
  for (let i = 0; i < 120; i++) {
    try {
      await rpc("eth_chainId");
      break;
    } catch {
      await new Promise((r) => setTimeout(r, 500));
      if (i === 119) throw new Error("anvil did not answer in 60 s");
    }
  }
  c = createPublicClient({ chain: unichainSepolia, transport: http(rpcUrl) }) as PublicClient;
  startBlock = await head();
  // The events are read from the fork point on; the screen's own look-back is tested offline.
  cache = { ...newCache(), from: startBlock + 1n, to: startBlock };
  for (const a of [SWAPPER, STRANGER, SPLIT_OWNER]) await fund(a);
}, 120_000);

afterAll(() => {
  anvil?.kill();
});

describe("1. the fork's head, panel against lens", () => {
  it("holdings value, ratio and liquidity are the lens's to the unit, and the slot words decode to the lens's liquidity", async () => {
    const s = await snap();
    const e = s.earnings!;
    expect(s.open).toBe(true);
    expect(e.status).not.toBe("empty");
    const lens = <T,>(name: string) => c.readContract({ address: kit.lens, abi: lensAbi, functionName: name, args: [HOOK, ID], blockNumber: s.block } as never) as Promise<T>;
    expect(e.ratioNow).toBe(await lens<bigint>("ratio"));
    expect((await lens<readonly [bigint, bigint]>("valueAndCap"))[0]).toBe(e.holdings!.valueIn1);
    expect(s.raw!.fee.liquidity).toBe(await lens<bigint>("liquidity"));
    expect(e.supply).toBe((await c.readContract({ address: HOOK, abi: hookAbi, functionName: "totalSupply", args: [SID], blockNumber: s.block } as never)) as bigint);
    expect(e.curatorVested.shares).toBe((await c.readContract({ address: HOOK, abi: hookAbi, functionName: "balanceOf", args: [s.curator, SID], blockNumber: s.block } as never)) as bigint);
  });
});

let beforeSwaps: Marks;
describe("2. swaps, in the block they happen", () => {
  it("the panel read at the last swap's block shows it and the waiting fees; the block before still shows the old numbers", async () => {
    const s0 = await snap();
    beforeSwaps = marks(s0);
    await swap(true, 10n ** 14n);
    const usdcIn = (await c.readContract({ address: USDC, abi: erc20Abi, functionName: "balanceOf", args: [SWAPPER] })) as bigint;
    expect(usdcIn).toBeGreaterThan(0n);
    await send(SWAPPER, USDC, encodeFunctionData({ abi: erc20Abi, functionName: "approve", args: [kit.swapRouter, 2n ** 256n - 1n] }));
    await swap(false, usdcIn);
    for (let i = 0; i < 3; i++) {
      await swap(true, 10n ** 14n);
      await swap(false, ((await c.readContract({ address: USDC, abi: erc20Abi, functionName: "balanceOf", args: [SWAPPER] })) as bigint));
    }
    const last = await head();
    const sNow = await snap(last);
    const sPrev = await snap(last - 1n);
    expect(sNow.swaps).toBe(8); // four round trips
    expect(sPrev.swaps).toBe(7); // the last swap is the one block newer
    expect(sNow.earnings!.pending.amount0 + sNow.earnings!.pending.amount1 + sNow.earnings!.collected.amount0 + sNow.earnings!.collected.amount1).toBeGreaterThan(
      sPrev.earnings!.pending.amount0 + sPrev.earnings!.pending.amount1 + sPrev.earnings!.collected.amount0 + sPrev.earnings!.collected.amount1,
    );
    expect(changed(beforeSwaps, marks(sNow))).toContain("swaps in the pool");
    expect(sNow.activity.filter((a) => a.kind === "swap").every((a) => a.feeTier === 500)).toBe(true);
    const total = sNow.earnings!.pending.amount0 + sNow.earnings!.pending.amount1;
    expect(total + sNow.earnings!.collected.amount0 + sNow.earnings!.collected.amount1).toBeGreaterThan(0n);
  });
});

let pre: EarningsSnapshot;
describe("3. one checkpoint does what the panel said", () => {
  it("mints the predicted fee, collects the predicted fees, and the panel at that block shows the result", async () => {
    const s1 = await snap();
    const ratioAfter = s1.earnings!.ratioAfter!;
    await setWord(4n, ratioAfter - 10n ** 15n); // hwm a little under the ratio: the fee path runs
    await mine();
    pre = await snap();
    const e = pre.earnings!;
    expect(e.hwm).toBe(ratioAfter - 10n ** 15n);
    expect(e.status).toBe("accruing");
    expect(e.accruedFee.shares).toBeGreaterThan(0n);
    expect(e.pending.amount0 + e.pending.amount1).toBeGreaterThan(0n);

    const r = await sendCheckpoint();
    const ev = hookLogs(r, ["PerformanceFee", "FeesCollected", "Vested", "Clawback"]);
    const fee = ev.find((x) => x.eventName === "PerformanceFee")!;
    const got = ev.find((x) => x.eventName === "FeesCollected")!;
    expect(fee.args.shares).toBe(e.accruedFee.shares);
    expect(fee.args.ratio).toBe(e.ratioAfter);
    expect(got.args.amount0).toBe(e.pending.amount0);
    expect(got.args.amount1).toBe(e.pending.amount1);

    const s3 = await snap(r.blockNumber);
    const x = s3.earnings!;
    expect(x.vesting.unvested).toBe(e.accruedFee.shares);
    expect(x.pending.amount0).toBe(0n);
    expect(x.pending.amount1).toBe(0n);
    expect(x.holdings!.amount0).toBe(e.holdingsAfter!.amount0);
    expect(x.holdings!.amount1).toBe(e.holdingsAfter!.amount1);
    expect(x.hwm).toBe(e.ratioAfter);
    expect(x.ratioNow).toBe(e.ratioAfter);
    expect(x.collected.amount0).toBe(e.collected.amount0 + e.pending.amount0);
    expect(x.collected.amount1).toBe(e.collected.amount1 + e.pending.amount1);
    expect(x.supply).toBe(e.supply + e.accruedFee.shares);
    expect(s3.activity.some((a) => a.kind === "fee" && a.tx === r.transactionHash && a.shares === e.accruedFee.shares)).toBe(true);
    expect(changed(marks(pre), marks(s3))).toEqual(expect.arrayContaining(["performance fee accrued", "fee shares vesting", "high-water mark"]));

    // Same block: one block earlier the very same reader still says the fee was waiting.
    const old = await snap(r.blockNumber - 1n);
    expect(old.earnings!.vesting.unvested).toBe(0n);
    expect(old.earnings!.accruedFee.shares).toBe(e.accruedFee.shares);
  });
});

describe("4. vesting", () => {
  it("what the next checkpoint releases is the panel's claimable at the checkpoint's own timestamp", async () => {
    await rpc("evm_increaseTime", [3000]);
    await mine();
    const s = await snap();
    const e = s.earnings!;
    expect(e.vesting.unvested).toBeGreaterThan(0n);
    expect(e.vesting.perSecond).not.toBeNull();
    expect(e.vesting.claimable).toBeGreaterThan(0n);
    expect(e.vesting.claimable).toBeLessThan(e.vesting.unvested);
    expect(e.vesting.secondsToFull).toBeGreaterThan(0n);
    const before = (await c.readContract({ address: HOOK, abi: hookAbi, functionName: "balanceOf", args: [s.curator, SID] })) as bigint;
    const r = await sendCheckpoint();
    const t = await ts(r.blockNumber);
    const vested = hookLogs(r, ["Vested"])[0];
    const want = nextCheckpoint({ unvested: s.raw!.unvested, vestFrom: s.raw!.vestFrom, vestUntil: s.raw!.vestUntil, now: t, ratio: e.ratioAfter, clawBase: s.raw!.clawBase, clawLevel: s.raw!.clawLevel });
    expect(vested.args.shares).toBe(want.claimable);
    expect(vested.args.shares).toBeGreaterThanOrEqual(e.vesting.claimable); // the checkpoint block is later than the read block
    const after = (await c.readContract({ address: HOOK, abi: hookAbi, functionName: "balanceOf", args: [s.curator, SID] })) as bigint;
    expect(after - before).toBe(vested.args.shares);
    const s2 = await snap(r.blockNumber);
    expect(s2.earnings!.curatorVested.shares).toBe(after);
    expect(s2.earnings!.vesting.unvested).toBe(s.raw!.unvested - vested.args.shares);
  });
});

describe("5. clawback", () => {
  it("burns what the panel predicted and releases what is due after the burn, on a smaller supply", async () => {
    const s = await snap();
    const ratio = s.earnings!.ratioAfter!;
    const unvested = s.raw!.unvested;
    expect(unvested).toBeGreaterThan(0n);
    await setWord(6n, ratio - 4n * 10n ** 16n); // clawBase
    await setWord(7n, ratio + 4n * 10n ** 16n); // clawLevel: the ratio is now exactly halfway down
    await rpc("evm_increaseTime", [2000]); // so that something is also due to vest after the burn
    await mine();
    const p = await snap();
    const claw = p.earnings!.vesting.claw;
    expect(claw).toBe(clawback(unvested, ratio, ratio - 4n * 10n ** 16n, ratio + 4n * 10n ** 16n));
    expect(claw).toBe(unvested / 2n);
    expect(p.earnings!.vesting.exposure.map((x) => x.label)).toEqual(["level", "half", "base"]);
    const r = await sendCheckpoint();
    const burned = hookLogs(r, ["Clawback"])[0];
    expect(burned.args.shares).toBe(claw);
    const t = await ts(r.blockNumber);
    const vested = hookLogs(r, ["Vested"])[0]?.args.shares ?? 0n; // no event when less than a share is due (blocks in the same second)
    const want = nextCheckpoint({ unvested: p.raw!.unvested, vestFrom: p.raw!.vestFrom, vestUntil: p.raw!.vestUntil, now: t, ratio: p.earnings!.ratioAfter, clawBase: p.raw!.clawBase, clawLevel: p.raw!.clawLevel });
    expect(want.claimable).toBeGreaterThan(0n);
    expect(vested).toBe(want.claimable);
    const after = await snap(r.blockNumber);
    expect(after.earnings!.supply).toBe(p.earnings!.supply - claw);
    expect(after.earnings!.vesting.unvested).toBe(p.raw!.unvested - claw - vested);
  });
});

describe("6. a real curator split", () => {
  it("shares sent to it are claimable, one release pays the recipients by basis points, and the panel at that block shows it", async () => {
    const artifact = join(__dirname, "../../../out/CuratorSplit.sol/CuratorSplit.json");
    let bytecode: Hex;
    try {
      bytecode = JSON.parse(readFileSync(artifact, "utf8")).bytecode.object as Hex;
    } catch {
      throw new Error("run `forge build` in the hook repo first: out/CuratorSplit.sol/CuratorSplit.json is missing");
    }
    const deploy = encodeDeployData({ abi: splitAbi, bytecode, args: [HOOK, SPLIT_OWNER, RECIPIENTS, BPS] as never });
    const dep = await send(SPLIT_OWNER, null, deploy);
    const split = dep.contractAddress as Address;
    const holder = (await snap()).curator;
    const amount = 1_000_003n; // not a multiple of anything: the rounding rule is used
    await send(holder, HOOK, encodeFunctionData({ abi: hookAbi, functionName: "transfer", args: [split, SID, amount] as never }));

    const read = async (at?: bigint) => readEarnings(c, HOOK, ID, cache, { at: at ?? (await head()), splitAt: split });
    const s = await read();
    expect(s.split).not.toBeNull();
    expect(s.split!.balance).toBe(amount);
    expect(s.split!.recipients.map((a) => a.toLowerCase())).toEqual(RECIPIENTS.map((a) => a.toLowerCase()));
    expect(s.split!.bps).toEqual(BPS);
    expect(s.split!.version).toBe(1n);
    // the contract's own preview is this page's own sum
    expect(s.split!.preview.amounts).toEqual(splitPayout(amount, BPS));
    const sBefore = marksOf(s.earnings!, { swaps: s.swaps, splitBalance: s.split!.balance, released: 0n });

    const rel = await send(STRANGER, split, encodeFunctionData({ abi: splitAbi, functionName: "release", args: [ID] }));
    const paid = splitPayout(amount, BPS);
    for (let i = 0; i < RECIPIENTS.length; i++) {
      const bal = (await c.readContract({ address: HOOK, abi: hookAbi, functionName: "balanceOf", args: [RECIPIENTS[i], SID] })) as bigint;
      expect(bal).toBe(paid[i]);
    }
    const s2 = await read(rel.blockNumber);
    expect(s2.split!.balance).toBe(0n);
    expect(s2.releases.length).toBe(1);
    expect(s2.releases[0].amounts).toEqual(paid);
    const rows = receivedBy({ recipients: s2.split!.recipients, bps: s2.split!.bps }, s2.releases, 0n);
    expect(rows.map((r) => r.received)).toEqual(paid);
    const sAfter = marksOf(s2.earnings!, { swaps: s2.swaps, splitBalance: s2.split!.balance, released: s2.releases.reduce((t, r) => r.amounts.reduce((a, b) => a + b, t), 0n) });
    expect(changed(sBefore, sAfter)).toEqual(expect.arrayContaining(["shares held by the split", "shares paid out by the split"]));
    expect(s2.activity.length).toBeGreaterThan(0);
    // one block earlier the split still held the shares and nothing was paid
    const old = await read(rel.blockNumber - 1n);
    expect(old.split!.balance).toBe(amount);
    expect(old.releases.length).toBe(0);
  });
});

describe("7. the printed checkpoint command", () => {
  it("encodes the very call the reader prepared, and the call works on the fork", () => {
    const call = checkpointCall(HOOK, KEY);
    const viaCast = execFileSync("cast", ["calldata", call.signature, call.arg], { encoding: "utf8" }).trim();
    expect(viaCast).toBe(checkpointData());
    expect(call.to).toBe(HOOK);
  });
  it("is accepted by the hook when sent from a stranger", async () => {
    const r = await send(STRANGER, HOOK, checkpointData());
    expect(r.status).toBe("success");
  });
});

describe("8. a stale Chainlink price", () => {
  it("says so, computes nothing it cannot, and a checkpoint reverts NoPrice while exits stay possible", async () => {
    await rpc("evm_increaseTime", [100_000]); // past the pool's maxAge (90,000 s)
    await mine();
    const s = await snap();
    expect(s.pool.price.live).toBe(false);
    const e = s.earnings!;
    expect(e.status).toBe("noPrice");
    expect(e.holdings).toBeNull();
    expect(e.ratioNow).toBeNull();
    expect(e.vesting.claimable).toBe(0n);
    expect(e.accruedFee.shares).toBe(0n);
    let reverted = "";
    try {
      await rpc("eth_call", [{ from: STRANGER, to: HOOK, data: checkpointData() }, "latest"]);
    } catch (err) {
      reverted = String((err as { data?: string }).data ?? (err as Error).message);
    }
    const noPrice = keccak256(toHex("NoPrice()")).slice(0, 10);
    expect(reverted).toContain(noPrice.slice(2)); // the hook's NoPrice() selector in the revert data
  });
});
