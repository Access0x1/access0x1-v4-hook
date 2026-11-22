// THE DAILY DRAW PAGE (plan 13 part M3b): nothing of the jar is shown or pressable until the record check passed; a jar with no draw says
// so and builds no draw call; every number the page shows is the jar's answer at one block (lens.drawOf); CLOSE, EXPIRE and CLAIM are offered
// exactly when the jar would take them (TipJar.close, expire, claim); ENTER carries no value; and every call the page sends is one
// extend/calls.ts lets through, and only with the passed check.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { decodeFunctionData, type Address } from "viem";
import { describe, expect, it } from "vitest";
import { assertOurCall, buildClaimPrize, buildClose, buildEnter, buildExpire, buildTip, NotOurCall, PARTR_ABI } from "../calls";
import { mandate } from "../deployment";
import { DAY_STATES, daysBack, drawOf, type DrawDay } from "../lens";
import { ZERO_ADDRESS } from "../record";
import { ANSWER_WAIT_SECONDS, DrawPage, canClose, canExpire, claimable, dayDate, enterBlocker, jarSentence, stateWords, tipApproval } from "../screens/draw";
import { startOf } from "../use-partr";
import { NOT_DEPLOYED, draw } from "./helpers";
import { a, JAR, liveFor, partRRecord } from "./partr-fixture";

const USDC = a(0x0b);
const ME = a(0xe1);
const SOMEONE = a(0xe2);
const REC = partRRecord();
const NO_DRAW = partRRecord({ tipJar: { address: JAR, draw: false } });
const NO_JAR = partRRecord({ tipJar: null });
const buttons = (html: string) => html.match(/<button\b[^>]*>/g) ?? [];

describe("the daily draw page before the check", () => {
  it("the live test network's record names no part R contract: the page says so and has nothing to press", () => {
    expect(mandate.tipJar).toBeNull();
    const html = draw(DrawPage, { rec: mandate });
    expect(html).toContain("Not on Unichain Sepolia yet");
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(buttons(html)).toEqual([]);
  });

  it("a network with nothing deployed says not deployed, and has nothing to press", () => {
    const html = draw(DrawPage, { rec: NOT_DEPLOYED });
    expect(html).toContain("Not deployed yet");
    expect(buttons(html)).toEqual([]);
  });

  it("a record that names the jar shows only that it is checking: no entry, no tip, no close, no claim, until the chain agrees", () => {
    const html = draw(DrawPage, { rec: REC });
    expect(html).toContain("Checking these contracts on the chain before anything is shown");
    expect(buttons(html)).toEqual([]);
    for (const t of ["1. Today", "2. Enter", "3. Add to the prize", "4. Close", "5. The last", 'data-primary="true"']) expect(html).not.toContain(t);
  });
});

describe("the page's sentence about the jar", () => {
  const checked = (rec: typeof REC) => ({ ...startOf(rec), checking: false, check: liveFor(rec), block: 7n });

  it("a checked jar with its draw is live", () => {
    expect(jarSentence(checked(REC), REC)).toEqual({ live: true, tone: "info", words: "Checked on the chain at block 7: every contract here is the one the record names." });
  });

  it("a checked jar with no draw is not live and says the draw does not run there; a record with no jar says it names none", () => {
    const off = jarSentence(checked(NO_DRAW), NO_DRAW);
    expect(off.live).toBe(false);
    expect(off.words).toMatch(/^The daily draw does not run on Unichain Sepolia/);
    const none = jarSentence(checked(NO_JAR), NO_JAR);
    expect(none).toEqual({ live: false, tone: "info", words: "Not on Unichain Sepolia yet: this network's record names no tip jar, so there is nothing to press here." });
  });

  it("before the check passes the jar is never live, whatever the record says", () => {
    expect(jarSentence(startOf(REC), REC).live).toBe(false);
    expect(jarSentence({ ...startOf(REC), checking: false, problem: "fetch failed" }, REC).words).toMatch(/^The chain was not read \(fetch failed\)/);
  });
});

/** A made-up jar that answers each view, and keeps every call it was asked, with its block. */
function jarOf(days: Record<string, { entries: number; state: number; askedAt: number; winner: Address; requestId: bigint }>) {
  const calls: { functionName: string; args: readonly unknown[]; blockNumber: bigint | undefined; address: Address }[] = [];
  const empty = { entries: 0, state: 0, askedAt: 0, winner: ZERO_ADDRESS, requestId: 0n };
  const reader = {
    async readContract(p: { address: Address; functionName: string; args?: readonly unknown[]; blockNumber?: bigint }) {
      const args = p.args ?? [];
      calls.push({ functionName: p.functionName, args, blockNumber: p.blockNumber, address: p.address });
      switch (p.functionName) {
        case "today":
          return 20_413n;
        case "subId":
          return 42n;
        case "coins":
          return [ZERO_ADDRESS, USDC.toLowerCase()];
        case "nextToClose":
          return [true, 20_412n];
        case "open":
          return (args[0] as string).toLowerCase() === ZERO_ADDRESS ? 5n * 10n ** 15n : 7_000_000n;
        case "isHuman":
          return true;
        case "entered":
          return false;
        case "dayOf":
          return days[String(args[0])] ?? empty;
        case "prizeOf":
          return BigInt(args[0] as bigint) * 10n + ((args[1] as string).toLowerCase() === ZERO_ADDRESS ? 1n : 2n);
        case "claimed":
          return (args[1] as string).toLowerCase() !== ZERO_ADDRESS;
      }
      throw new Error(`not a view of the jar: ${p.functionName}`);
    },
  };
  return { reader: reader as never, calls };
}

describe("the draw, read at one block", () => {
  const DAYS = {
    "20413": { entries: 3, state: 0, askedAt: 0, winner: ZERO_ADDRESS, requestId: 0n },
    "20412": { entries: 2, state: 1, askedAt: 1_763_600_000, winner: ZERO_ADDRESS, requestId: 9n },
    "20411": { entries: 5, state: 2, askedAt: 1_763_500_000, winner: ME, requestId: 8n },
    "20410": { entries: 0, state: 3, askedAt: 0, winner: ZERO_ADDRESS, requestId: 0n },
  };

  it("every number is the jar's answer, today first and seven days back, and every read is at the same block", async () => {
    const { reader, calls } = jarOf(DAYS);
    const r = await drawOf(JAR, ME, 77n, 7, reader);
    expect(r.block).toBe(77n);
    const v = r.value;
    expect(v.today).toBe(20_413n);
    expect(v.subId).toBe(42n);
    expect(v.coins).toEqual([ZERO_ADDRESS, USDC]);
    expect(v.open).toEqual([5n * 10n ** 15n, 7_000_000n]);
    expect(v.next).toEqual({ any: true, day: 20_412n });
    expect(v.human).toBe(true);
    expect(v.entered).toBe(false);
    expect(v.days.map((d) => d.day)).toEqual([20_413n, 20_412n, 20_411n, 20_410n, 20_409n, 20_408n, 20_407n, 20_406n]);
    expect(v.days.slice(0, 4).map((d) => [d.entries, d.state])).toEqual([
      [3, "Open"],
      [2, "Asked"],
      [5, "Won"],
      [0, "Lapsed"],
    ]);
    const won = v.days[2]!;
    expect(won.winner).toBe(ME);
    expect(won.askedAt).toBe(1_763_500_000n);
    expect(won.requestId).toBe(8n);
    expect(won.prizes).toEqual([
      { coin: ZERO_ADDRESS, amount: 204_111n, claimed: false },
      { coin: USDC, amount: 204_112n, claimed: true },
    ]);
    // an asked day has its prize but nothing claimed yet; open and lapsed days carry no prize
    expect(v.days[1]!.prizes).toEqual([
      { coin: ZERO_ADDRESS, amount: 204_121n, claimed: false },
      { coin: USDC, amount: 204_122n, claimed: false },
    ]);
    expect(v.days[0]!.prizes).toEqual([]);
    expect(v.days[3]!.prizes).toEqual([]);
    expect(calls.every((c) => c.blockNumber === 77n && c.address === JAR)).toBe(true);
    // the prize is read only for an asked or won day, whether it was claimed only for a won day, whether you entered only for today
    expect(calls.filter((c) => c.functionName === "prizeOf").map((c) => c.args[0])).toEqual([20_412n, 20_412n, 20_411n, 20_411n]);
    expect(calls.filter((c) => c.functionName === "claimed").map((c) => c.args[0])).toEqual([20_411n, 20_411n]);
    expect(calls.filter((c) => c.functionName === "entered").map((c) => c.args)).toEqual([[20_413n, ME]]);
  });

  it("with no wallet nothing is read about one, and the answers about you are none rather than no", async () => {
    const { reader, calls } = jarOf(DAYS);
    const v = (await drawOf(JAR, null, 77n, 7, reader)).value;
    expect(v.human).toBeNull();
    expect(v.entered).toBeNull();
    expect(calls.some((c) => c.functionName === "isHuman" || c.functionName === "entered")).toBe(false);
  });

  it("a day state the page does not know is an error, never shown as something else", async () => {
    expect(DAY_STATES).toEqual(["Open", "Asked", "Won", "Lapsed"]);
    const { reader } = jarOf({ "20413": { entries: 1, state: 4, askedAt: 0, winner: ZERO_ADDRESS, requestId: 0n } });
    await expect(drawOf(JAR, ME, 77n, 7, reader)).rejects.toThrow(/day state this page does not know \(4\)/);
  });

  it("the days back stop at day 0", () => {
    expect(daysBack(3n, 7)).toEqual([3n, 2n, 1n, 0n]);
    expect(daysBack(10n, 2)).toEqual([10n, 9n, 8n]);
    expect(daysBack(0n, 7)).toEqual([0n]);
  });
});

const day = (over: Partial<DrawDay>): DrawDay => ({ day: 20_411n, entries: 1, state: "Open", askedAt: 0n, winner: ZERO_ADDRESS, requestId: 0n, prizes: [], ...over });

describe("what the page offers, exactly when the jar takes it", () => {
  it("the wait before an asked day may expire is the jar's own ANSWER_WAIT, three days", () => {
    expect(ANSWER_WAIT_SECONDS).toBe(3n * 86_400n);
    const source = readFileSync(join(process.cwd(), "..", "src", "helpers", "TipJar.sol"), "utf8");
    expect(source).toMatch(/uint256 public constant ANSWER_WAIT = 3 days;/);
  });

  it("CLOSE only for a day with entries that is over, and only once the subscription is set", () => {
    const ok = { next: { any: true, day: 20_412n }, today: 20_413n, subId: 42n };
    expect(canClose(ok)).toBe(true);
    expect(canClose({ ...ok, next: { any: false, day: 0n } })).toBe(false);
    expect(canClose({ ...ok, next: { any: true, day: 20_413n } })).toBe(false);
    expect(canClose({ ...ok, subId: 0n })).toBe(false);
  });

  it("EXPIRE only for an asked day, from exactly three days after it was asked", () => {
    const asked = day({ state: "Asked", askedAt: 1_000n });
    expect(canExpire(asked, 1_000n + 259_200n)).toBe(true);
    expect(canExpire(asked, 1_000n + 259_199n)).toBe(false);
    expect(canExpire(day({ state: "Won", askedAt: 1_000n }), 10n ** 12n)).toBe(false);
    expect(canExpire(day({ state: "Open" }), 10n ** 12n)).toBe(false);
  });

  it("CLAIM only for the winner, each prize coin with something in it and not yet claimed", () => {
    const prizes = [
      { coin: ZERO_ADDRESS, amount: 5n, claimed: false },
      { coin: USDC, amount: 7n, claimed: true },
      { coin: a(0x0c), amount: 0n, claimed: false },
    ];
    const won = day({ state: "Won", winner: ME, prizes });
    expect(claimable(won, ME)).toEqual([prizes[0]]);
    expect(claimable(won, ME.toLowerCase())).toEqual([prizes[0]]);
    expect(claimable(won, SOMEONE)).toEqual([]);
    expect(claimable(won, null)).toEqual([]);
    expect(claimable(day({ state: "Asked", winner: ME, prizes }), ME)).toEqual([]);
  });

  it("Enter says the first thing missing, in order, and nothing once it can be pressed", () => {
    const ok = { busy: false, account: ME, human: true, entered: false };
    expect(enterBlocker(ok)).toBeNull();
    expect(enterBlocker({ ...ok, busy: true, account: null })).toBeNull();
    expect(enterBlocker({ ...ok, account: null, human: null })).toMatch(/^Connect your wallet/);
    expect(enterBlocker({ ...ok, human: null })).toMatch(/^Reading your wallet/);
    expect(enterBlocker({ ...ok, entered: null })).toMatch(/^Reading your wallet/);
    expect(enterBlocker({ ...ok, human: false, entered: true })).toMatch(/^Only a verified human can enter/);
    expect(enterBlocker({ ...ok, entered: true })).toMatch(/^You are in today's draw/);
  });

  it("days in words: the date in UTC and where the day stands", () => {
    expect(dayDate(0n)).toBe("1970-01-01");
    expect(dayDate(20_413n)).toBe("2025-11-21");
    expect(stateWords(day({ day: 20_413n }), 20_413n, ME)).toBe("taking entries");
    expect(stateWords(day({ entries: 2 }), 20_413n, ME)).toBe("over, waiting to be closed");
    expect(stateWords(day({ entries: 0 }), 20_413n, ME)).toBe("nobody entered");
    expect(stateWords(day({ state: "Asked" }), 20_413n, ME)).toBe("closed, waiting for Chainlink VRF's answer");
    expect(stateWords(day({ state: "Won", winner: ME }), 20_413n, ME)).toBe("won by you");
    expect(stateWords(day({ state: "Won", winner: SOMEONE }), 20_413n, ME)).toBe(`won by ${SOMEONE}`);
    expect(stateWords(day({ state: "Lapsed" }), 20_413n, ME)).toBe("ended with no winner");
  });
});

describe("what the page sends", () => {
  const LIVE = liveFor(REC);

  it("ENTER goes to the jar with no arguments and no value, and passes only with the check", () => {
    const call = buildEnter(REC, null);
    expect(call.to).toBe(JAR);
    expect(call.value).toBe(0n);
    expect(decodeFunctionData({ abi: PARTR_ABI.TipJar, data: call.data }).functionName).toBe("enter");
    expect(assertOurCall(REC, call, { partR: LIVE }).name).toBe("enter");
    expect(() => assertOurCall(REC, call, {})).toThrow(/not checked on this network/);
    expect(() => assertOurCall(REC, { ...call, value: 1n }, { partR: LIVE })).toThrow(/carries no value/);
  });

  it("a jar with no draw builds no draw call at all", () => {
    for (const build of [() => buildEnter(NO_DRAW, null), () => buildClose(NO_DRAW, null), () => buildExpire(NO_DRAW, 1n, null), () => buildTip(NO_DRAW, { coin: ZERO_ADDRESS, amount: 1n }, null)]) {
      expect(build).toThrow(/daily draw does not run on this network/);
    }
  });

  it("a tip in ETH carries exactly its amount; a tip in a token carries none and is approved to the jar for exactly that amount", () => {
    const eth = buildTip(REC, { coin: ZERO_ADDRESS, amount: 5n }, null);
    expect(eth.value).toBe(5n);
    expect(assertOurCall(REC, eth, { partR: LIVE }).name).toBe("tip");
    const { call, forCall } = tipApproval(REC, USDC, 7_000_000n, null);
    expect(call.to).toBe(USDC);
    expect(forCall.value).toBe(0n);
    expect(assertOurCall(REC, call, { partR: LIVE, spender: "tipJar", forCall }).args).toEqual([JAR, 7_000_000n]);
    expect(assertOurCall(REC, forCall, { partR: LIVE }).name).toBe("tip");
    const other = tipApproval(REC, USDC, 6_000_000n, null).forCall;
    expect(() => assertOurCall(REC, call, { partR: LIVE, spender: "tipJar", forCall: other })).toThrow(/exact amount/);
    expect(() => assertOurCall(REC, call, { partR: LIVE, spender: "tipJar" })).toThrow(/goes with that call/);
  });

  it("CLOSE, EXPIRE and CLAIM carry no value; a claim goes to the wallet named, never to nobody", () => {
    const close = buildClose(REC, null);
    const expire = buildExpire(REC, 20_412n, null);
    const claim = buildClaimPrize(REC, { day: 20_411n, coin: USDC, to: ME }, null);
    for (const c of [close, expire, claim]) expect(c.value).toBe(0n);
    expect(assertOurCall(REC, close, { partR: LIVE }).name).toBe("close");
    expect(assertOurCall(REC, expire, { partR: LIVE }).args).toEqual([20_412n]);
    expect(assertOurCall(REC, claim, { partR: LIVE }).args).toEqual([20_411n, USDC, ME]);
    const nobody = buildClaimPrize(REC, { day: 20_411n, coin: USDC, to: ZERO_ADDRESS }, null);
    expect(() => assertOurCall(REC, nobody, { partR: LIVE })).toThrow(/never to nobody/);
  });

  it("nothing of the jar passes without the record check", () => {
    const calls = [buildEnter(REC, null), buildClose(REC, null), buildExpire(REC, 1n, null), buildClaimPrize(REC, { day: 1n, coin: USDC, to: ME }, null), buildTip(REC, { coin: ZERO_ADDRESS, amount: 1n }, null)];
    for (const c of calls) {
      expect(() => assertOurCall(REC, c, {})).toThrow(NotOurCall);
      expect(() => assertOurCall(REC, c, {})).toThrow(/not checked on this network/);
    }
    const { call, forCall } = tipApproval(REC, USDC, 1n, null);
    expect(() => assertOurCall(REC, call, { spender: "tipJar", forCall })).toThrow(/not checked on this network/);
  });
});
