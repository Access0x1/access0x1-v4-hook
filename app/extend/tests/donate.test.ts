// DONATE ON THE POOL PAGE (plan 13 part M3c): nothing of the jar is shown or pressable until the record check passed; a record with no
// jar says so; a jar with no draw still takes donations; the donation carries exactly its ETH and nothing else; each token side is
// approved to the jar for exactly that side's amount, checked against the donation itself; and nothing passes without the check.

import { type Address } from "viem";
import { describe, expect, it } from "vitest";
import { assertOurCall, buildDonate, NotOurCall } from "../calls";
import { DonatePanel, donateApprovals, donateBlocker, donateSentence } from "../components/donate-panel";
import { boxAmount } from "../shares";
import { fullKey, mandate, type PoolKey } from "../deployment";
import { ZERO_ADDRESS } from "../record";
import { startOf } from "../use-partr";
import { draw } from "./helpers";
import { donateShown } from "../screens/pool";
import { a, JAR, liveFor, OTHER, partRRecord } from "./partr-fixture";

const USDC = a(0x0b);
const WETH = a(0x0c);
const ME = a(0xe1);
const POOLS = [
  { id: "0x" + "22".repeat(32), label: "Made-up ETH pool", key: { currency0: ZERO_ADDRESS, currency1: USDC, fee: 8388608, tickSpacing: 20 } },
  { id: "0x" + "33".repeat(32), label: "Made-up token pool", key: { currency0: USDC, currency1: WETH, fee: 8388608, tickSpacing: 20 } },
];
const REC = partRRecord({ pools: POOLS });
const ETH_KEY: PoolKey = fullKey(REC, REC.pools[0]!.key);
const TOKEN_KEY: PoolKey = fullKey(REC, REC.pools[1]!.key);
const COINS: [{ address: Address; symbol: string; decimals: number }, { address: Address; symbol: string; decimals: number }] = [
  { address: ZERO_ADDRESS, symbol: "ETH", decimals: 18 },
  { address: USDC, symbol: "USDC", decimals: 6 },
];
const buttons = (html: string) => html.match(/<button\b[^>]*>/g) ?? [];

describe("the pool page carries the panel only where it runs", () => {
  it("a pool read from the chain whose record names the jar: shown; no jar, the sample or no reading: not shown", () => {
    const J = { address: "0x0000000000000000000000000000000000000007", draw: false } as const;
    expect(donateShown({ sample: false }, { tipJar: J })).toBe(true);
    expect(donateShown({ sample: false }, { tipJar: null })).toBe(false);
    expect(donateShown({ sample: true }, { tipJar: J })).toBe(false);
    expect(donateShown(null, { tipJar: J })).toBe(false);
    expect(donateShown({ sample: false }, mandate)).toBe(mandate.tipJar !== null);
  });
});

describe("the donate panel before the check", () => {
  it("the live test network's record names no tip jar: the panel says so and has nothing to press", () => {
    const html = draw(DonatePanel, { rec: mandate, poolKey: ETH_KEY, coins: COINS });
    expect(html).toContain("Donate to this pool");
    expect(html).toContain("Unichain Sepolia&#x27;s record names no tip jar: there is no donation here.");
    expect(buttons(html)).toEqual([]);
  });

  it("a record that names the jar shows only that it is checking: no amounts, no approval, no donate, until the chain agrees", () => {
    const html = draw(DonatePanel, { rec: REC, poolKey: ETH_KEY, coins: COINS });
    expect(html).toContain("Checking these contracts on the chain before anything is shown");
    expect(buttons(html)).toEqual([]);
    expect(html).not.toContain("<input");
  });
});

describe("the panel's sentence", () => {
  const checked = (rec: typeof REC) => ({ ...startOf(rec), checking: false, check: liveFor(rec), block: 7n });

  it("a checked jar is live, with its draw or without one: DONATE needs no draw", () => {
    expect(donateSentence(checked(REC), REC).live).toBe(true);
    const noDraw = partRRecord({ pools: POOLS, tipJar: { address: JAR, draw: false } });
    expect(donateSentence(checked(noDraw), noDraw).live).toBe(true);
  });

  it("a record that names no jar says so, and before the check passes nothing is live", () => {
    const noJar = partRRecord({ pools: POOLS, tipJar: null });
    expect(donateSentence(checked(noJar), noJar)).toEqual({
      live: false,
      tone: "info",
      words: "Unichain Sepolia's record names no tip jar: there is no donation here.",
    });
    expect(donateSentence(startOf(REC), REC).live).toBe(false);
  });
});

describe("the amounts and the button", () => {
  it("an empty box is none of that coin; anything else must be an exact amount of it", () => {
    expect(boxAmount("", 6)).toBe(0n);
    expect(boxAmount("  ", 6)).toBe(0n);
    expect(boxAmount("1.5", 6)).toBe(1_500_000n);
    expect(boxAmount("1.0000001", 6)).toBeNull();
    expect(boxAmount("abc", 18)).toBeNull();
  });

  it("Donate says the first thing missing, in order, and nothing once it can be pressed", () => {
    const held = { block: 7n, balance: [10n, 10n] as [bigint, bigint], allowance: [null, 10n] as [bigint | null, bigint | null] };
    const ok = { busy: false, account: ME, amounts: [5n, 7n] as [bigint | null, bigint | null], held, needsApproval: false };
    expect(donateBlocker(ok)).toBeNull();
    expect(donateBlocker({ ...ok, busy: true, account: null })).toBeNull();
    expect(donateBlocker({ ...ok, account: null, amounts: [null, null] })).toMatch(/^Connect your wallet/);
    expect(donateBlocker({ ...ok, amounts: [5n, null], held: null })).toMatch(/not an amount/);
    expect(donateBlocker({ ...ok, amounts: [0n, 0n], held: null })).toMatch(/^Type how much/);
    expect(donateBlocker({ ...ok, held: null, needsApproval: true })).toMatch(/^Reading what your wallet holds/);
    expect(donateBlocker({ ...ok, amounts: [11n, 7n], needsApproval: true })).toMatch(/more than your wallet holds/);
    expect(donateBlocker({ ...ok, amounts: [5n, 11n], needsApproval: true })).toMatch(/more than your wallet holds/);
    expect(donateBlocker({ ...ok, needsApproval: true })).toMatch(/^Approve exactly these amounts/);
    // one side only is a donation too
    expect(donateBlocker({ ...ok, amounts: [0n, 7n] })).toBeNull();
  });
});

describe("what the panel sends", () => {
  const LIVE = liveFor(REC);

  it("into an ETH pool: the donation carries exactly its ETH; only the token side is approved, to the jar, for exactly its amount", () => {
    const call = buildDonate(REC, ETH_KEY, { amount0: 5n, amount1: 7n }, null);
    expect(call.to).toBe(JAR);
    expect(call.value).toBe(5n);
    expect(assertOurCall(REC, call, { partR: LIVE }).name).toBe("donate");
    const approvals = donateApprovals(REC, ETH_KEY, [5n, 7n], null);
    expect(approvals.map((x) => [x.side, x.call.to])).toEqual([[1, USDC]]);
    expect(assertOurCall(REC, approvals[0]!.call, { partR: LIVE, spender: "tipJar", forCall: approvals[0]!.forCall }).args).toEqual([JAR, 7n]);
    expect(donateApprovals(REC, ETH_KEY, [5n, 0n], null)).toEqual([]);
  });

  it("into a token pool: no value, and one approval per side that gives something, each for exactly that side", () => {
    const call = buildDonate(REC, TOKEN_KEY, { amount0: 3n, amount1: 4n }, null);
    expect(call.value).toBe(0n);
    expect(assertOurCall(REC, call, { partR: LIVE }).name).toBe("donate");
    const approvals = donateApprovals(REC, TOKEN_KEY, [3n, 4n], null);
    expect(approvals.map((x) => [x.side, x.call.to])).toEqual([
      [0, USDC],
      [1, WETH],
    ]);
    expect(approvals.map((x) => assertOurCall(REC, x.call, { partR: LIVE, spender: "tipJar", forCall: x.forCall }).args)).toEqual([
      [JAR, 3n],
      [JAR, 4n],
    ]);
    expect(donateApprovals(REC, TOKEN_KEY, [0n, 4n], null).map((x) => x.side)).toEqual([1]);
  });

  it("an approval checked against a donation of another amount, or with none, is refused", () => {
    const [x] = donateApprovals(REC, ETH_KEY, [5n, 7n], null);
    const other = buildDonate(REC, ETH_KEY, { amount0: 5n, amount1: 6n }, null);
    expect(() => assertOurCall(REC, x!.call, { partR: LIVE, spender: "tipJar", forCall: other })).toThrow(/exact amount/);
    expect(() => assertOurCall(REC, x!.call, { partR: LIVE, spender: "tipJar" })).toThrow(/goes with that call/);
  });

  it("a donation of nothing, with the wrong value, or into a pool of another hook is refused", () => {
    expect(() => assertOurCall(REC, buildDonate(REC, ETH_KEY, { amount0: 0n, amount1: 0n }, null), { partR: LIVE })).toThrow(/more than nothing/);
    const call = buildDonate(REC, ETH_KEY, { amount0: 5n, amount1: 7n }, null);
    expect(() => assertOurCall(REC, { ...call, value: 4n }, { partR: LIVE })).toThrow(/exactly its ETH amount/);
    expect(() => buildDonate(REC, { ...ETH_KEY, hooks: OTHER }, { amount0: 5n, amount1: 0n }, null)).toThrow(/hook in the record only/);
  });

  it("nothing of it passes without the record check", () => {
    const call = buildDonate(REC, TOKEN_KEY, { amount0: 3n, amount1: 4n }, null);
    expect(() => assertOurCall(REC, call, {})).toThrow(NotOurCall);
    expect(() => assertOurCall(REC, call, {})).toThrow(/not checked on this network/);
    const [x] = donateApprovals(REC, TOKEN_KEY, [3n, 4n], null);
    expect(() => assertOurCall(REC, x!.call, { spender: "tipJar", forCall: x!.forCall })).toThrow(/not checked on this network/);
  });
});
