// THE PAGES' OWN READS ON THE MAINNET KIT'S FORK (plan 13 M4). script/mainnet.sh <chain> check pool builds the whole kit on an anvil fork
// (stage 1, the pool with every switch on, a swap each way, the pot's COLLECT), writes the addresses it made to a facts file, and runs
// this file against that fork. Every test here holds the pages' own functions (the record check, the reads, the sentences, the calls they
// build and check) to the kit's contracts at the same block. "Render" means exactly that: the numbers and words a page would show are the
// contracts' own answers, and the call a page would send pays what the page said it would.
//
// M4a: the record check, live on the real kit and broken twice; HUMAN: the terms the page shows are the pot's, and the page's read of the
// swap (previewPotSwap) equals what the page's own swap call then pays, out and rebate, exactly.
//
// Skipped unless MANDATE_RPC_URL (the fork) and MANDATE_FORK_FACTS (the facts file) are both set. Nothing here signs: every account is
// impersonated by anvil on the fork only. The Safe is impersonated ONCE, on the fork only, to name a human check that says yes to everyone
// (a stand-in, never a real check), so a rebate is paid; the fork is put back after each test.

import { readFileSync } from "node:fs";
import { createPublicClient, createTestClient, decodeEventLog, decodeFunctionData, encodeAbiParameters, encodeFunctionData, getAddress, http, keccak256, parseUnits, type Address, type Hex } from "viem";
import { describe, expect, it, vi } from "vitest";
import { PARTR_ABI } from "../calls";
import type { MandateRecord, PoolKey } from "../deployment";
import { balanceOf, potTermsOf, previewPotSwap, type PartRReader, type Reader } from "../lens";
import { capLeft, DEADLINE_SECONDS, minOutOf, potSentence, potSwapCall, termsText } from "../screens/human";
import { runCheck, type PartRState } from "../use-partr";
import { sendOurCall, type Eip1193 } from "../wallet";

vi.setConfig({ testTimeout: 180_000 }); // a fork reads the network the first time it is asked for a piece of state

const RPC = process.env.MANDATE_RPC_URL;
const FACTS = process.env.MANDATE_FORK_FACTS;
const ON = Boolean(RPC && FACTS);

/** What the kit put on the fork (script/mainnet.sh pages_on_fork): addresses only, no split, no key. */
type Facts = {
  chainId: number;
  chainName: string;
  poolManager: Address;
  hook: Address;
  pot: Address;
  tipJar: Address;
  floor: Address;
  stats: Address;
  source: Address;
  safe: Address;
  coin0: Address;
  coin1: Address;
};

const ZERO: Address = "0x0000000000000000000000000000000000000000";
/** The kit's pools (script/MainnetKit.s.sol): a changing fee (v4's DYNAMIC_FEE_FLAG) and a tick spacing of 10. */
const DYNAMIC_FEE = 0x800000;
const SPACING = 10;
/** Runtime code that answers every call with the 32-byte word 1: isHuman says yes to everyone. A stand-in, on the fork only. */
const YES_TO_EVERYONE: Hex = "0x600160005260206000f3";
const STAND_IN: Address = getAddress("0x00000000000000000000000000000000000a11ce");
const SWAPPER: Address = getAddress("0x00000000000000000000000000000000000b0b03");
/** The kit's chains that are OP-stack rollups (Base, Unichain, Ink): their fork charges an L1 data fee beside gas. */
const OP_STACK = new Set([8453, 130, 57073]);

const poolIdOf = (k: PoolKey): Hex =>
  keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
      [k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks],
    ),
  );

describe.skipIf(!ON)("the pages' own reads on the mainnet kit, on a fork (plan 13 M4)", () => {
  // the body is collected even when skipped: the clients need some URL, and none is ever called without a fork
  const facts: Facts = ON ? JSON.parse(readFileSync(FACTS as string, "utf8")) : ({} as Facts);
  const transport = http(RPC ?? "http://127.0.0.1:1", { timeout: 60_000 });
  const pub = createPublicClient({ transport });
  const test = createTestClient({ mode: "anvil", transport });
  const reader = pub as unknown as Reader;
  const partRReader = pub as unknown as PartRReader;
  /** A wallet as the page sees one: anvil answers eth_chainId and eth_sendTransaction for any impersonated account. */
  const wallet: Eip1193 = { request: (a) => pub.request(a as never) as Promise<unknown> };

  const key: PoolKey = ON
    ? { currency0: getAddress(facts.coin0), currency1: getAddress(facts.coin1), fee: DYNAMIC_FEE, tickSpacing: SPACING, hooks: getAddress(facts.hook) }
    : ({} as PoolKey);
  const poolId = ON ? poolIdOf(key) : ("0x" as Hex);

  /** The record a page would carry for this network, built here because the app's parser takes the live test network's record only (M5
   *  adds one record per network). Every address is the kit's own, from the facts file. */
  const recordOf = (o: { draw: boolean; pot?: Address; humanCheck?: Address | null }): MandateRecord => ({
    chainId: facts.chainId,
    chainName: facts.chainName,
    deployed: true,
    poolManager: getAddress(facts.poolManager),
    hook: getAddress(facts.hook),
    lens: null,
    priceSource: getAddress(facts.source),
    swapRouter: null,
    mask: "0x28C8",
    pools: [{ id: poolId, label: "The kit's pool", note: null, key: { currency0: key.currency0, currency1: key.currency1, fee: key.fee, tickSpacing: key.tickSpacing } }],
    humanCheck: o.humanCheck ?? null,
    badges: null,
    pot: getAddress(o.pot ?? facts.pot),
    tipJar: { address: getAddress(facts.tipJar), draw: o.draw },
    floorToDollars: facts.floor && facts.floor !== ZERO ? getAddress(facts.floor) : null,
    floorPools: [],
  });

  const headBlock = async () => pub.getBlockNumber();
  const check = (rec: MandateRecord): Promise<PartRState> => runCheck(rec, headBlock, partRReader);
  const wrongRows = (s: PartRState) => s.check.rows.filter((r) => !r.ok);
  /** The jar's own answer: a coordinator means the daily draw runs on this network. */
  const drawOnChain = async (): Promise<boolean> =>
    ((await pub.readContract({ address: getAddress(facts.tipJar), abi: PARTR_ABI.TipJar, functionName: "coordinator" })) as Address) !== ZERO;

  /** Runs `body` and puts the fork back as it was, so each test starts from the kit as the script left it. */
  async function onCopy(body: () => Promise<void>) {
    const snap = await test.snapshot();
    try {
      await body();
    } finally {
      await test.revert({ id: snap });
    }
  }

  /** FORK ONLY, said aloud: the Safe (impersonated) names the yes-to-everyone stand-in as the pot's human check. */
  async function safeNamesStandIn() {
    const pot = getAddress(facts.pot);
    const before = (await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "human" })) as Address;
    expect(before, "the kit names no human check before the owner's World action").toBe(ZERO);
    await test.setCode({ address: STAND_IN, bytecode: YES_TO_EVERYONE });
    await test.impersonateAccount({ address: getAddress(facts.safe) });
    await test.setBalance({ address: getAddress(facts.safe), value: 10n ** 18n });
    const hash = await test.request({
      method: "eth_sendTransaction",
      params: [{ from: getAddress(facts.safe), to: pot, data: encodeFunctionData({ abi: PARTR_ABI.HumanRebate, functionName: "setHuman", args: [STAND_IN] }) }],
    } as never);
    expect((await pub.waitForTransactionReceipt({ hash: hash as Hex })).status, "the Safe's setHuman on the fork").toBe("success");
    const after = (await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "human" })) as Address;
    expect(getAddress(after)).toBe(STAND_IN);
  }

  describe("M4a: the record check", () => {
    it("on the real kit every row agrees, the jar's draw read from the jar itself", async () => {
      const s = await check(recordOf({ draw: await drawOnChain() }));
      expect(s.problem, "the chain was read").toBeNull();
      expect(wrongRows(s), s.check.says).toEqual([]);
      expect(s.check.live).toBe(true);
      expect(s.check.named).toEqual(facts.floor && facts.floor !== ZERO ? ["pot", "tipJar", "floorToDollars"] : ["pot", "tipJar"]);
      // the views the check compared are the kit's own
      expect(getAddress(s.read?.pot?.hook as Address)).toBe(getAddress(facts.hook));
      expect(getAddress(s.read?.pot?.safe as Address)).toBe(getAddress(facts.safe));
      expect(getAddress(s.read?.tipJar?.safe as Address)).toBe(getAddress(facts.safe));
      expect(potSentence(s, recordOf({ draw: await drawOnChain() })).live).toBe(true);
    });

    it("broken once: a record naming the stats helper as the pot fails on the pot's own rows only, and nothing is shown", async () => {
      const rec = recordOf({ draw: await drawOnChain(), pot: getAddress(facts.stats) });
      const s = await check(rec);
      expect(s.problem).toBeNull();
      expect(s.check.live).toBe(false);
      const wrong = wrongRows(s).map((r) => r.name);
      expect(wrong.length, s.check.says).toBeGreaterThan(0);
      expect(wrong.every((n) => n.startsWith("pot")), wrong.join("; ")).toBe(true);
      expect(potSentence(s, rec)).toEqual({ live: false, tone: "warn", words: "These contracts do not match this network's record, so none of them is shown and nothing can be sent to them." });
    });

    it("broken twice: a record whose draw is the opposite of the jar's coordinator fails on that one row", async () => {
      const s = await check(recordOf({ draw: !(await drawOnChain()) }));
      expect(s.problem).toBeNull();
      expect(s.check.live).toBe(false);
      expect(wrongRows(s).map((r) => r.name)).toEqual(["tipJar.coordinator() matches draw"]);
    });
  });

  describe("M4a: HUMAN", () => {
    it("the terms the page shows are the pot's own: rate, caps, held, lowest fee, and the words for them", async () => {
      const block = await headBlock();
      const t = (await potTermsOf(getAddress(facts.pot), key, poolId, null, block, reader)).value;
      const pot = getAddress(facts.pot);
      const read = (functionName: string, args: readonly unknown[]) => pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName, args, blockNumber: block });
      const [rate, cap0, cap1] = (await read("termsOf", [poolId])) as [number, bigint, bigint];
      const [held0, held1] = (await read("potOf", [poolId])) as [bigint, bigint];
      expect({ rateBps: t.rateBps, cap0: t.cap0, cap1: t.cap1, held0: t.held0, held1: t.held1 }).toEqual({ rateBps: Number(rate), cap0, cap1, held0, held1 });
      // the kit's terms (MainnetKit._potTerms): the most the pot allows, and a daily cap on each coin
      expect(t.rateBps).toBe(Number(await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "MAX_RATE_BPS" })));
      expect(t.cap0 > 0n && t.cap1 > 0n, "a daily cap on each coin").toBe(true);
      expect(t.lowestFee, "the pool's lowest fee: its curve's base").toBeGreaterThan(0);
      expect(t.held0 + t.held1, "COLLECT left something in the pot").toBeGreaterThan(0n);
      expect(t.used0 === 0n && t.used1 === 0n, "no account named: nothing used").toBe(true);
      // the words, as numbers again: the rate in percent, the fee in percent, and what comes back as lowest fee x rate
      const words = termsText(t);
      expect(parseUnits(words.rate.replace(/%$/, ""), 2)).toBe(BigInt(t.rateBps));
      expect(parseUnits(words.fee.replace(/%$/, ""), 4)).toBe(BigInt(t.lowestFee));
      expect(parseUnits(words.back.replace(/%$/, ""), 8)).toBe(BigInt(t.lowestFee) * BigInt(t.rateBps));
    });

    it("before the Safe names a human check, nobody is paid back: the page's read says 0 and so does the pot", async () => {
      await onCopy(async () => {
        await test.setBalance({ address: SWAPPER, value: 10n ** 18n });
        const block = await headBlock();
        const now = (await pub.getBlock({ blockNumber: block })).timestamp;
        const amountIn = 10n ** 14n;
        const p = (await previewPotSwap(getAddress(facts.pot), key, true, amountIn, SWAPPER, now + DEADLINE_SECONDS, block, reader)).value;
        expect(p.out, "the pool pays something for 0.0001 of the native coin").toBeGreaterThan(0n);
        expect(p.rebate).toBe(0n);
      });
    });

    it("the page's read of the swap equals what the page's own swap call then pays, out and rebate, exactly (the rebate's differential test)", async () => {
      await onCopy(async () => {
        await safeNamesStandIn();
        const rec = recordOf({ draw: await drawOnChain(), humanCheck: STAND_IN });
        const s = await check(rec);
        expect(wrongRows(s), s.check.says).toEqual([]);
        expect(potSentence(s, rec).live).toBe(true);

        await test.setBalance({ address: SWAPPER, value: 10n ** 18n });
        const pot = getAddress(facts.pot);
        const block = await headBlock();
        const now = (await pub.getBlock({ blockNumber: block })).timestamp;
        const deadline = now + DEADLINE_SECONDS;
        const amountIn = 10n ** 14n; // 0.0001 of the native coin in (currency0), so no approval is needed
        const t = (await potTermsOf(pot, key, poolId, SWAPPER, block, reader)).value;
        const preview = (await previewPotSwap(pot, key, true, amountIn, SWAPPER, deadline, block, reader)).value;

        // what the page's terms say should come back: lowest fee x rate, then the cap left, then what the pot holds
        const byRate = (amountIn * BigInt(t.lowestFee) * BigInt(t.rateBps)) / (1_000_000n * 10_000n);
        const left = capLeft(t.cap0, t.used0);
        const expected = [byRate, left, t.held0].reduce((m, x) => (x < m ? x : m));
        expect(expected, "a rebate is due").toBeGreaterThan(0n);
        expect(preview.rebate).toBe(expected);
        expect(preview.rebate).toBe(
          (await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "rebateOf", args: [key, true, amountIn, SWAPPER], blockNumber: block })) as bigint,
        );

        // the page's own swap call, checked by the page's own check, sent the page's own way
        const call = potSwapCall(rec, key, { zeroForOne: true, amountIn, out: preview.out, deadline }, null);
        expect(call.value).toBe(amountIn);
        const eth0 = (await balanceOf(key.currency0, SWAPPER, block, reader)).value;
        const usd0 = (await balanceOf(key.currency1, SWAPPER, block, reader)).value;
        const potEth0 = await pub.getBalance({ address: pot, blockNumber: block });
        const hash = await sendOurCall(wallet, rec, SWAPPER, call, { partR: s.check });
        const receipt = await pub.waitForTransactionReceipt({ hash });
        expect(receipt.status).toBe("success");
        expect(receipt.blockNumber).toBe(block + 1n);

        const events = receipt.logs
          .filter((l) => getAddress(l.address) === pot)
          .map((l) => decodeEventLog({ abi: PARTR_ABI.HumanRebate, data: l.data, topics: l.topics }) as unknown as { eventName: string; args: Record<string, unknown> });
        const swapped = events.find((e) => e.eventName === "Swapped");
        const rebated = events.find((e) => e.eventName === "Rebated");
        expect(swapped?.args.amountOut, "the pool paid what the page read").toBe(preview.out);
        expect(rebated?.args.amount, "the pot paid back what the page read").toBe(preview.rebate);
        // the call the chain ran is the page's, with the page's minimum (the read's output less half a percent) and deadline
        const sent = await pub.getTransaction({ hash });
        const ran = decodeFunctionData({ abi: PARTR_ABI.HumanRebate, data: sent.input });
        expect(ran.functionName).toBe("swap");
        expect((ran.args as readonly unknown[]).slice(1)).toEqual([true, amountIn, minOutOf(preview.out), deadline]);
        expect(sent.value).toBe(amountIn);

        // and the account's own balances, at the receipt's block
        const eth1 = (await balanceOf(key.currency0, SWAPPER, receipt.blockNumber, reader)).value;
        const usd1 = (await balanceOf(key.currency1, SWAPPER, receipt.blockNumber, reader)).value;
        expect(usd1 - usd0).toBe(preview.out);
        // the pot paid exactly the rebate, in the native coin: nothing else left it
        expect(potEth0 - (await pub.getBalance({ address: pot, blockNumber: receipt.blockNumber }))).toBe(preview.rebate);
        // the swapper: amountIn out, the rebate back, and the network fee. Gas at its price is in the receipt. On an OP-stack chain
        // (Base, Unichain, Ink) the fork also charges the L1 data fee and its receipt does not name it (anvil 1.8.3, measured
        // 2026-11-21 on a Base fork: a plain 200-byte transfer paid 175,746,262,478 wei against 174,000,000,000 of gas at its
        // price). So that part is exact on the other chains and bounded here: more than nothing, under a hundred-thousandth of a coin.
        const unnamed = eth0 - amountIn + preview.rebate - receipt.gasUsed * receipt.effectiveGasPrice - eth1;
        if (OP_STACK.has(facts.chainId)) {
          expect(unnamed > 0n && unnamed < 10n ** 13n, `the L1 data fee ${unnamed}`).toBe(true);
        } else {
          expect(unnamed).toBe(0n);
        }

        // the page's next read shows today's rebate as used
        const after = (await potTermsOf(pot, key, poolId, SWAPPER, receipt.blockNumber, reader)).value;
        expect(after.used0).toBe(preview.rebate);
        expect(after.held0).toBe(t.held0 - preview.rebate);
      });
    });
  });
});
