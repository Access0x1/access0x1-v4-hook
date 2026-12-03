// THE VERIFIED HUMANS PAGE (plan 13 part M3a): nothing of the pot is shown or pressable until the record check passed on a read of the
// chain; the check's three outcomes (checked, a mismatch, not read) each say so in their own words; the numbers the page shows are exact;
// and the approval and the swap it sends are the ones extend/calls.ts lets through, and only with the passed check.

import { decodeFunctionData, type Address } from "viem";
import { describe, expect, it } from "vitest";
import { assertOurCall, buildCollect, NotOurCall, PARTR_ABI } from "../calls";
import { fullKey, mandate, type MandateRecord, type PoolKey } from "../deployment";
import { ZERO_ADDRESS, type PartRRead } from "../record";
import { HumanPage, capLeft, minOutOf, potApproval, potSentence, potSwapCall, swapAmount, swapBlocker, termsText } from "../screens/human";
import { partRSentence, runCheck, startOf } from "../use-partr";
import { NOT_DEPLOYED, draw } from "./helpers";
import { a, BADGES, FLOOR, HUMAN, JAR, liveFor, OTHER, partRRecord, POT, goodRead } from "./partr-fixture";

const USDC = a(0x0b);
const ME = a(0xe1);
const POOLS = [{ id: "0x" + "22".repeat(32), label: "Made-up ETH pool", key: { currency0: ZERO_ADDRESS, currency1: USDC, fee: 8388608, tickSpacing: 20 } }];
const REC = partRRecord({ pools: POOLS });
const ETH_KEY: PoolKey = fullKey(REC, REC.pools[0]!.key);

/** A made-up chain that answers what `read` says, by address: the code reads and every view partROf asks. */
function chainOf(read: PartRRead, network?: Error) {
  const views = new Map<string, Record<string, Address>>([
    [HUMAN.toLowerCase(), read.humanCheck ?? {}],
    [BADGES.toLowerCase(), {}],
    [POT.toLowerCase(), read.pot ?? {}],
    [JAR.toLowerCase(), read.tipJar ?? {}],
    [FLOOR.toLowerCase(), read.floorToDollars ?? {}],
  ]);
  return {
    async getCode() {
      if (network) throw network;
      return "0x6080" as const;
    },
    async readContract({ address, functionName }: { address: Address; functionName: string }) {
      if (network) throw network;
      return views.get(address.toLowerCase())?.[functionName];
    },
  } as never;
}

const buttons = (html: string) => html.match(/<button\b[^>]*>/g) ?? [];

describe("the verified humans page before the check", () => {
  it("the live test network's record, whatever the run wrote: no pot leaves the page out of the menu and the build; a pot on test badges says TEST and names them; nothing to press before the check", async () => {
    const html = draw(HumanPage, { rec: mandate });
    if (mandate.pot === null) {
      // the test kit names no pot (2026-11-28): no menu link on the test network; the page is in the export for Base, Unichain and
      // Ethereum (each names a pot, main-networks.json; second review of the switch, 2026-12-01), and on test it says where it runs
      const { navOf } = await import("../components/site");
      expect(navOf(mandate).some((l) => l.href.includes("/human"))).toBe(false);
      const cfg = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] } };
      expect(cfg.default.pageExtensions).toContain("pot.tsx");
      expect(html).toContain("Verified humans runs on Ethereum, Unichain and Base, with real money, not on test coins on Unichain Sepolia.");
      expect(html).not.toMatch(/nothing to press|not yet|missing|coming/i);
    } else {
      expect(html).toContain("Checking these contracts on the chain before anything is shown");
      if (mandate.badgesTest) {
        expect(html).toContain('data-test-badges="true"');
        expect(html).toContain(`(${mandate.badges})`);
      }
    }
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(buttons(html)).toEqual([]);
    expect(html).not.toContain("2. Your wallet");
  });

  it("test badges are named as a TEST list, not World ID; real badges keep the plain verify line", () => {
    const test = draw(HumanPage, { rec: partRRecord({ pools: POOLS, badgesTest: true }) });
    expect(test).toContain('data-test-badges="true"');
    expect(test).toContain("TEST list the owner keeps by hand");
    expect(test).toContain("not World ID");
    expect(test).toContain(`(${BADGES})`);
    expect(test).not.toContain("names no badge issuer");
    const real = draw(HumanPage, { rec: REC });
    expect(real).not.toContain('data-test-badges="true"');
    expect(real).not.toContain("names no badge issuer");
    expect(real).toContain('data-verify-waits="true"');
    expect(real).toContain("Verifying opens here once the chain check above agrees with Unichain Sepolia&#x27;s record.");
  });

  it("only a record that names no badges or no human check says there is no badge issuer", () => {
    for (const rec of [partRRecord({ pools: POOLS, badges: null }), partRRecord({ pools: POOLS, humanCheck: null })]) {
      const html = draw(HumanPage, { rec });
      expect(html).toContain("record names no badge issuer: there is no verifying here.");
      expect(html).not.toContain('data-verify-waits="true"');
    }
  });

  it("a network with nothing deployed says not deployed, and has nothing to press; a record with no pot says where Verified humans runs", () => {
    const html = draw(HumanPage, { rec: partRRecord({ pools: POOLS, deployed: false }) });
    expect(html).toContain("Not deployed yet");
    expect(buttons(html)).toEqual([]);
    const none = draw(HumanPage, { rec: NOT_DEPLOYED });
    expect(none).toContain("Verified humans runs on Ethereum, Unichain and Base");
    expect(buttons(none)).toEqual([]);
  });

  it("a record that names the pot shows only that it is checking: no wallet, no swap, no collect, until the chain agrees", () => {
    const html = draw(HumanPage, { rec: REC });
    expect(html).toContain("Checking these contracts on the chain before anything is shown");
    expect(buttons(html)).toEqual([]);
    for (const t of ["2. Your wallet", "3. Swap", "4. Fill the pot", 'data-primary="true"']) expect(html).not.toContain(t);
  });
});

describe("the record check the page waits for", () => {
  it("a chain that agrees with every name is checked at the block it was read at", async () => {
    const s = await runCheck(REC, async () => 7n, chainOf(goodRead(REC)));
    expect(s.check.live).toBe(true);
    expect(s.block).toBe(7n);
    expect(s.checking).toBe(false);
    expect(potSentence(s, REC)).toEqual({ live: true, tone: "info", words: "Checked on the chain at block 7: every contract here is the one the record names." });
  });

  it("a pot of another hook is a mismatch: nothing shown, said as a mismatch", async () => {
    const read = goodRead(REC);
    const s = await runCheck(REC, async () => 7n, chainOf({ ...read, pot: { ...read.pot!, hook: OTHER } }));
    expect(s.check.live).toBe(false);
    expect(s.problem).toBeNull();
    const w = potSentence(s, REC);
    expect(w.live).toBe(false);
    expect(w.tone).toBe("warn");
    expect(w.words).toContain("do not match this network's record");
  });

  it("a network failure is not read, never a mismatch, and never live: on the block and on the reads", async () => {
    for (const s of [
      await runCheck(REC, async () => 7n, chainOf(goodRead(REC), new Error("fetch failed"))),
      await runCheck(REC, async () => {
        throw new Error("timed out");
      }),
    ]) {
      expect(s.check.live).toBe(false);
      expect(s.problem).not.toBeNull();
      expect(s.checking).toBe(false);
      const w = potSentence(s, REC);
      expect(w.live).toBe(false);
      expect(w.words).toMatch(/^The chain was not read \(/);
    }
  });

  it("checking is shown only where there is something to check; a record with no pot never says the pot is live", async () => {
    expect(startOf(REC).checking).toBe(true);
    // the live test network names its pot since 2026-11-22, so its page checks it; a record with no part R has nothing to check
    expect(startOf(mandate).checking).toBe(mandate.pot !== null);
    expect(startOf(partRRecord({ humanCheck: null, badges: null, pot: null, tipJar: null, floorToDollars: null, pools: POOLS })).checking).toBe(false);
    expect(startOf(NOT_DEPLOYED).checking).toBe(false);
    const noPot = partRRecord({ pot: null, pools: POOLS });
    const s = { ...startOf(noPot), checking: false, check: liveFor(noPot), read: goodRead(noPot), block: 7n };
    expect(partRSentence(s, noPot.chainName).live).toBe(true);
    expect(potSentence(s, noPot)).toEqual({ live: false, tone: "info", words: "Unichain Sepolia's record names no pot: there is nothing to press here." });
  });
});

describe("the numbers the page shows", () => {
  it("the minimum is the output read less half a percent, rounded down, never more than the output", () => {
    expect(minOutOf(1000n)).toBe(995n);
    expect(minOutOf(1999n)).toBe(1989n);
    expect(minOutOf(1n)).toBe(0n);
    expect(minOutOf(0n)).toBe(0n);
    for (const out of [7n, 10n ** 18n, 123_456_789n]) expect(minOutOf(out) <= out && minOutOf(out) >= (out * 994n) / 1000n).toBe(true);
  });

  it("what is left today is the cap less what was paid, never below nothing", () => {
    expect(capLeft(10n, 3n)).toBe(7n);
    expect(capLeft(5n, 5n)).toBe(0n);
    expect(capLeft(3n, 10n)).toBe(0n);
  });

  it("the terms in words are exact: the rate, the lowest fee, and the part of what is put in that comes back", () => {
    expect(termsText({ rateBps: 1000, lowestFee: 500 })).toEqual({ rate: "10%", fee: "0.05%", back: "0.005%" });
    expect(termsText({ rateBps: 1000, lowestFee: 3000 })).toEqual({ rate: "10%", fee: "0.3%", back: "0.03%" });
    expect(termsText({ rateBps: 1, lowestFee: 1 })).toEqual({ rate: "0.01%", fee: "0.0001%", back: "0.00000001%" });
    expect(termsText({ rateBps: 0, lowestFee: 500 }).back).toBe("0%");
    // the contract's own sum (HumanRebate.rebateOf): amountIn x fee x rate / (1,000,000 x 10,000); 1e18 at 500 pips and 1,000 bps is 5e13,
    // which is 0.005% of 1e18
    expect((10n ** 18n * 500n * 1000n) / (1_000_000n * 10_000n)).toBe(5n * 10n ** 13n);
  });

  it("Swap says the first thing missing, in order, and nothing once it can be pressed", () => {
    const ok = { live: true, busy: false, account: ME, pooled: true, amount: 5n, balance: 9n, needsApproval: false, previewed: true };
    expect(swapBlocker(ok)).toBeNull();
    expect(swapBlocker({ ...ok, live: false, account: null })).toBeNull();
    expect(swapBlocker({ ...ok, busy: true, account: null })).toBeNull();
    expect(swapBlocker({ ...ok, account: null, pooled: false })).toMatch(/^Connect your wallet/);
    expect(swapBlocker({ ...ok, pooled: false, amount: null })).toMatch(/lists no pool/);
    expect(swapBlocker({ ...ok, amount: null })).toMatch(/not an amount/);
    expect(swapBlocker({ ...ok, amount: 0n })).toMatch(/^Type how much/);
    // an empty box (what the page holds before anything is typed) asks for an amount; it is never "not an amount" (live check 11-22)
    expect(swapBlocker({ ...ok, amount: swapAmount("", { decimals: 18 }) })).toMatch(/^Type how much/);
    expect(swapBlocker({ ...ok, amount: swapAmount("  ", { decimals: 6 }) })).toMatch(/^Type how much/);
    expect(swapBlocker({ ...ok, amount: swapAmount("1.2.3", { decimals: 18 }) })).toMatch(/not an amount/);
    expect(swapAmount("0.5", { decimals: 6 })).toBe(500_000n);
    expect(swapAmount("1", null)).toBeNull();
    expect(swapBlocker({ ...ok, balance: null, needsApproval: true })).toMatch(/^Reading what your wallet holds/);
    expect(swapBlocker({ ...ok, amount: 10n, needsApproval: true })).toMatch(/more than your wallet holds/);
    expect(swapBlocker({ ...ok, needsApproval: true, previewed: false })).toMatch(/^Approve exactly this amount/);
    expect(swapBlocker({ ...ok, previewed: false })).toMatch(/^Reading exactly what you get/);
  });
});

describe("what the page sends", () => {
  const LIVE = liveFor(REC);

  it("ETH in: the swap goes to the pot, carries exactly its amount, and its minimum is the read less half a percent", () => {
    const call = potSwapCall(REC, ETH_KEY, { zeroForOne: true, amountIn: 10n ** 15n, out: 3_000_000n, deadline: 99n }, null);
    expect(call.to).toBe(POT);
    expect(call.value).toBe(10n ** 15n);
    expect(assertOurCall(REC, call, { partR: LIVE }).name).toBe("swapWithRebate");
    const { args } = decodeFunctionData({ abi: PARTR_ABI.HumanRebate, data: call.data });
    expect(args?.slice(1)).toEqual([true, 10n ** 15n, 2_985_000n, 99n]);
  });

  it("a token in: approved to the pot for exactly what the swap takes, checked against that swap; the swap carries no value", () => {
    const { call, forCall } = potApproval(REC, ETH_KEY, false, 5_000_000n, null);
    expect(call.to).toBe(USDC);
    expect(assertOurCall(REC, call, { partR: LIVE, spender: "pot", forCall }).args).toEqual([POT, 5_000_000n]);
    const swap = potSwapCall(REC, ETH_KEY, { zeroForOne: false, amountIn: 5_000_000n, out: 10n ** 15n, deadline: 99n }, null);
    expect(swap.value).toBe(0n);
    expect(assertOurCall(REC, swap, { partR: LIVE }).name).toBe("swapWithRebate");
  });

  it("an approval checked against a swap of another amount, or with no swap, is refused", () => {
    const { call } = potApproval(REC, ETH_KEY, false, 5_000_000n, null);
    const other = potApproval(REC, ETH_KEY, false, 4_000_000n, null).forCall;
    expect(() => assertOurCall(REC, call, { partR: LIVE, spender: "pot", forCall: other })).toThrow(/exact amount/);
    expect(() => assertOurCall(REC, call, { partR: LIVE, spender: "pot" })).toThrow(/goes with that call/);
  });

  it("nothing of it passes without the record check: the swap, the approval and the collect", () => {
    const swap = potSwapCall(REC, ETH_KEY, { zeroForOne: true, amountIn: 1n, out: 1n, deadline: 99n }, null);
    const { call, forCall } = potApproval(REC, ETH_KEY, false, 5n, null);
    const collect = buildCollect(REC, ETH_KEY, null);
    expect(assertOurCall(REC, collect, { partR: LIVE }).name).toBe("collect");
    for (const [c, ctx] of [
      [swap, {}],
      [collect, {}],
      [call, { spender: "pot" as const, forCall }],
    ] as const) {
      expect(() => assertOurCall(REC, c, ctx)).toThrow(NotOurCall);
      expect(() => assertOurCall(REC, c, ctx)).toThrow(/not checked on this network/);
    }
  });

  it("a record that names no pot builds no pot call at all", () => {
    const noPot: MandateRecord = partRRecord({ pot: null, pools: POOLS });
    expect(() => potSwapCall(noPot, ETH_KEY, { zeroForOne: true, amountIn: 1n, out: 1n, deadline: 99n }, null)).toThrow(/names no pot/);
  });
});
