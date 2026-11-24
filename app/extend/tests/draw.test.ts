// THE DAILY DRAW PAGE, ON ETHEREUM (plan 13 part M3b; plan 08 R4 gate G-D4): the page reads deployment.json's "draw" record (chain 1), never
// the Unichain Sepolia record; nothing of the jar is shown or pressable until the jar was checked on Ethereum at one block AND its human
// check and its VRF subscription are both set (human() and subId(), read live from the jar); until then the page names what is left, each
// with its address; every number the page shows is the jar's answer at one block (lens.drawOf) through Ethereum's own client; CLOSE,
// EXPIRE and CLAIM are offered exactly when the jar would take them; ENTER carries no value; and every call the page sends is one
// extend/calls.ts assertDrawCall lets through, only with the passed check, after the wallet was asked to switch to Ethereum (never to add it).

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { decodeFunctionData, encodeFunctionResult, getAddress, toHex, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { assertDrawCall, buildClaimPrize, buildClose, buildDrawApprove, buildDonate, buildEnter, buildExpire, buildJoin, buildTip, drawNotOpen, NotOurCall, PARTR_ABI, type Built, type DrawContext } from "../calls";
import { DRAW_NETWORK, draw as drawRec, parseDraw, type DrawRecord } from "../deployment";
import { DAY_STATES, daysBack, drawCheckOf, drawClient, drawOf, lensClient, NATIVE, tokenOf, type DrawDay } from "../lens";
import { checkDraw, ZERO_ADDRESS } from "../record";
import { ANSWER_WAIT_SECONDS, DRAW_GAS_WORDS, DrawPage, EnterPanel, canClose, canExpire, claimable, dayDate, drawSentence, drawTipApproval, enterBlocker, randomnessWords, readDraw, stateWords } from "../screens/draw";
import { drawStartOf, runDrawCheck } from "../use-partr";
import { connectToDraw, sendDrawCall } from "../wallet";
import { CONTENT_POLICY } from "../components/site";
import { draw, DEPLOYED, readOurs } from "./helpers";
import raw from "../../deployment.json";
import { a, BADGES, drawRecord, goodDrawRead, HUMAN, JAR, OTHER, readyFor, SAFE, VRF } from "./partr-fixture";

const USDC = a(0x0b);
const ME = a(0xe1);
const SOMEONE = a(0xe2);
const REC = drawRecord();
const NO_DRAW = drawRecord({ tipJar: { address: JAR, draw: false } });
const NO_JAR = drawRecord({ tipJar: null, badges: null, humanCheck: null });
const buttons = (html: string) => html.match(/<button\b[^>]*>/g) ?? [];

describe("the draw record: Ethereum's, beside the Unichain Sepolia record", () => {
  it("deployment.json names Ethereum's jar with its draw; the badges and the check are null until G-D5 reads them back", () => {
    const r = (raw as unknown as { draw: Record<string, unknown> }).draw;
    expect(r.chainId).toBe(1);
    expect(drawRec).toEqual({
      chainId: 1,
      chainName: "Ethereum",
      tipJar: { address: getAddress("0xb2467E28CA57987Cc4d58FD46902661D98bb951d"), draw: true },
      badges: null,
      humanCheck: null,
    });
  });

  it("Ethereum's network is written once: chain 1, the two public reads, etherscan.io, ETH", () => {
    expect(DRAW_NETWORK).toEqual({
      chainId: 1,
      chainName: "Ethereum",
      rpcUrls: ["https://ethereum-rpc.publicnode.com", "https://eth.llamarpc.com"],
      explorer: "https://etherscan.io",
      nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    });
  });

  it("a wrong shape is an error, never a guess; no block is no jar", () => {
    expect(parseDraw(undefined)).toEqual({ chainId: 1, chainName: "Ethereum", tipJar: null, badges: null, humanCheck: null });
    expect(() => parseDraw({ chainId: 1301, tipJar: null })).toThrow(/Ethereum \(chain 1\) only/);
    expect(() => parseDraw({ chainId: 1, tipJar: { address: "0x1234", draw: true } })).toThrow(/draw.tipJar.address is not an address/);
    expect(() => parseDraw({ chainId: 1, tipJar: { address: JAR } })).toThrow(/needs an address and draw true or false/);
    expect(() => parseDraw({ chainId: 1, tipJar: { address: JAR, draw: true }, badges: "nope", humanCheck: HUMAN })).toThrow(/draw.badges is not an address/);
    expect(() => parseDraw({ chainId: 1, tipJar: { address: JAR, draw: true }, badges: BADGES, humanCheck: null })).toThrow(/badges and humanCheck together/);
    expect(() => parseDraw({ chainId: 1, tipJar: { address: JAR, draw: true }, badges: null, humanCheck: HUMAN })).toThrow(/badges and humanCheck together/);
    expect(() => parseDraw({ chainId: 1, tipJar: null, badges: BADGES, humanCheck: HUMAN })).toThrow(/no tip jar/);
    expect(REC.tipJar).toEqual({ address: JAR, draw: true });
    expect([REC.badges, REC.humanCheck]).toEqual([BADGES, HUMAN]);
  });
});

describe("the daily draw page before the check", () => {
  it("the live record names Ethereum's jar: the page only says it is checking it on Ethereum, and has nothing to press", () => {
    const html = draw(DrawPage, {});
    expect(html).toContain("Checking the jar on Ethereum before anything is shown");
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(buttons(html)).toEqual([]);
    expect(html).not.toContain("Unichain Sepolia");
  });

  it("a record with no jar says so, and has nothing to press", () => {
    const html = draw(DrawPage, { rec: NO_JAR });
    expect(html).toContain("Not on Ethereum yet");
    expect(buttons(html)).toEqual([]);
  });

  it("a record that names the jar shows no entry, no tip, no close, no claim, until the chain agrees", () => {
    const html = draw(DrawPage, { rec: REC });
    expect(buttons(html)).toEqual([]);
    for (const t of ["1. Today", "2. Enter", "3. Add to the prize", "4. Close", "5. The last", 'data-primary="true"']) expect(html).not.toContain(t);
  });
});

describe("the jar's check on Ethereum, and what is left", () => {
  const at = (rec: DrawRecord, jar: Parameters<typeof goodDrawRead>[1] = {}) => {
    const read = goodDrawRead(rec, jar);
    return { check: checkDraw(rec, read), read, block: 7n, checking: false, problem: null };
  };

  it("both set and every row agreeing: ready, and the sentence says so", () => {
    const s = at(REC);
    expect(s.check.ready).toBe(true);
    expect(drawSentence(s, REC)).toEqual({ live: true, tone: "info", words: "Checked on Ethereum at block 7: the jar is the one the record names, and its human check and its VRF subscription are set." });
  });

  it("neither set and nothing deployed yet: not ready, and the sentence names every step left, the owner's send and the Safe's one batch, with each address it has", () => {
    const rec = drawRecord({ badges: null, humanCheck: null });
    const s = at(rec, { human: ZERO_ADDRESS, subId: 0n });
    expect(s.check.live).toBe(true);
    expect(s.check.ready).toBe(false);
    const w = drawSentence(s, rec);
    expect(w).toMatchObject({ live: false, tone: "info" });
    expect(w.words.startsWith(`${drawNotOpen("Ethereum")} `)).toBe(true);
    expect(w.words).toContain("the owner's live send deploys the badges and the human check, and creates and funds the VRF subscription");
    expect(w.words).toContain(`the Safe ${SAFE} signs one batch: grant the issuer its role, name the check on the jar and the pot, name the subscription`);
    for (const addr of [JAR, SAFE, VRF]) expect(w.words).toContain(addr);
    expect(w.words).toContain("Nothing can be entered, tipped, closed or claimed");
  });

  it("only the subscription left: only that is named; only the check left: only that, with the check's and the badges' addresses", () => {
    const sub = drawSentence(at(REC, { subId: 0n }), REC).words;
    expect(sub).toContain(`the Safe ${SAFE} signs one batch: name the subscription of Chainlink VRF's coordinator ${VRF} (setSubscription)`);
    for (const addr of [JAR, SAFE, VRF]) expect(sub).toContain(addr);
    expect(sub).not.toContain("setHuman");
    expect(sub).not.toContain("owner's live send");
    const human = drawSentence(at(REC, { human: ZERO_ADDRESS }), REC).words;
    expect(human).toContain(`grant the issuer its role on the badges ${BADGES}`);
    expect(human).toContain(`name the check ${HUMAN} on the jar and the pot (setHuman)`);
    for (const addr of [JAR, SAFE, HUMAN, BADGES]) expect(human).toContain(addr);
    expect(human).not.toContain("setSubscription");
    // each one alone keeps the jar closed: the check agrees, and still it is not ready
    for (const one of [{ subId: 0n }, { human: ZERO_ADDRESS }]) {
      const c = checkDraw(REC, goodDrawRead(REC, one));
      expect([c.live, c.ready], JSON.stringify(one, (_, x) => (typeof x === "bigint" ? x.toString() : x))).toEqual([true, false]);
      expect(() => assertDrawCall(REC, buildEnter(REC, null), { draw: c })).toThrow(/not open/);
    }
  });

  it("a jar that names another check, has no coordinator, holds no code, or a check counting other badges: a mismatch, never ready", () => {
    for (const [why, c] of [
      ["another check", checkDraw(REC, goodDrawRead(REC, { human: OTHER }))],
      ["no coordinator", checkDraw(REC, goodDrawRead(REC, { coordinator: ZERO_ADDRESS }))],
      ["no code", checkDraw(REC, { ...goodDrawRead(REC), code: false })],
      ["views that do not answer", checkDraw(REC, { ...goodDrawRead(REC), jar: null })],
      ["other badges", checkDraw(REC, { ...goodDrawRead(REC), badges: OTHER })],
      ["a check with no code", checkDraw(REC, { ...goodDrawRead(REC), checkCode: false })],
    ] as const) {
      expect(c.live, why).toBe(false);
      expect(c.ready, why).toBe(false);
    }
    const s = { check: checkDraw(REC, goodDrawRead(REC, { human: OTHER })), read: goodDrawRead(REC, { human: OTHER }), block: 7n, checking: false, problem: null };
    expect(drawSentence(s, REC)).toMatchObject({ live: false, tone: "warn" });
    expect(drawSentence(s, REC).words).toMatch(/^The jar on Ethereum does not match the draw record/);
  });

  it("while the owner's send is being read back (the jar names a check, the record names none yet): 'being set up', never a mismatch, never ready", () => {
    const rec = drawRecord({ badges: null, humanCheck: null });
    for (const subId of [0n, 42n]) {
      const s = at(rec, { human: HUMAN, subId });
      expect(s.check).toMatchObject({ live: true, ready: false, settingUp: true });
      expect(s.check.says).not.toMatch(/MISMATCH/);
      const w = drawSentence(s, rec);
      expect(w).toMatchObject({ live: false, tone: "info" });
      expect(w.words).toMatch(/being set up/);
      expect(w.words).not.toMatch(/does not match/);
      expect(w.words).toContain(HUMAN);
      expect(() => assertDrawCall(rec, buildEnter(rec, null), { draw: s.check })).toThrow(/not open/);
    }
    // a real mismatch, both named and different, still warns
    const wrong = at(REC, { human: OTHER });
    expect(wrong.check).toMatchObject({ live: false, ready: false, settingUp: false });
    expect(drawSentence(wrong, REC)).toMatchObject({ live: false, tone: "warn" });
  });

  it("a failed read is 'not read', never a mismatch (runDrawCheck)", async () => {
    const fails = { getCode: async () => Promise.reject(new Error("fetch failed")), readContract: async () => Promise.reject(new Error("fetch failed")) };
    for (const s of [await runDrawCheck(REC, async () => 9n, fails as never), await runDrawCheck(REC, async () => Promise.reject(new Error("fetch failed")), fails as never)]) {
      expect(s.problem).toMatch(/fetch failed/);
      expect(s.checking).toBe(false);
      expect(s.read).toBeNull();
      expect(s.check).toMatchObject({ live: false, ready: false });
      expect(s.check.says).not.toMatch(/MISMATCH/);
      expect(s.check.rows).toEqual([]);
      expect(drawSentence(s, REC).words).toMatch(/^Ethereum was not read \(.*fetch failed/);
    }
    // a good read through the same function is checked
    const good = { getCode: async () => "0x60", readContract: async (p: { functionName: string }) => ({ coordinator: VRF, human: HUMAN, subId: 42n, safe: SAFE, badges: BADGES } as Record<string, unknown>)[p.functionName] };
    expect((await runDrawCheck(REC, async () => 9n, good as never)).check.ready).toBe(true);
  });

  it("a jar with no draw says the draw does not run there; before the check it is never live", () => {
    expect(drawSentence(at(NO_DRAW), NO_DRAW).words).toMatch(/^The daily draw does not run on Ethereum/);
    expect(drawSentence(drawStartOf(REC), REC)).toEqual({ live: false, tone: "info", words: "Checking the jar on Ethereum before anything is shown…" });
    expect(drawSentence({ ...drawStartOf(REC), checking: false, problem: "fetch failed" }, REC).words).toMatch(/^Ethereum was not read \(fetch failed\)/);
  });

  it("the check reads the jar (and the check, when named) at one block, through the reader it is given", async () => {
    const seen: { what: string; address: Address; block: bigint | undefined }[] = [];
    const reader = {
      async getCode(p: { address: Address; blockNumber?: bigint }) {
        seen.push({ what: "code", address: p.address, block: p.blockNumber });
        return "0x60";
      },
      async readContract(p: { address: Address; functionName: string; blockNumber?: bigint }) {
        seen.push({ what: p.functionName, address: p.address, block: p.blockNumber });
        return ({ coordinator: VRF, human: HUMAN, subId: 42n, safe: SAFE, badges: BADGES } as Record<string, unknown>)[p.functionName];
      },
    };
    const r = await drawCheckOf(REC, 99n, reader as never);
    expect(r.value).toEqual(goodDrawRead(REC));
    expect(r.block).toBe(99n);
    expect(seen.every((x) => x.block === 99n)).toBe(true);
    expect(seen.filter((x) => x.address === JAR).map((x) => x.what).sort()).toEqual(["code", "coordinator", "human", "safe", "subId"]);
    expect(seen.filter((x) => x.address === HUMAN).map((x) => x.what).sort()).toEqual(["badges", "code"]);
  });

  it("Ethereum's reads have their own client, never Unichain Sepolia's", () => {
    const eth = drawClient() as unknown as { chain: { id: number } };
    expect(eth.chain.id).toBe(1);
    expect(drawClient()).toBe(drawClient());
    expect(drawClient()).not.toBe(lensClient());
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

describe("the page's reads all go to Ethereum", () => {
  it("the draw, the head, the coins, the balances and the allowances are read through the one reader given, at one block", async () => {
    const { reader, calls } = jarOf({});
    const got: string[] = [];
    const eth = {
      ...(reader as object),
      async getBlock() {
        got.push("head");
        return { number: 500n, timestamp: 1_763_700_000n };
      },
      async getBalance(p: { blockNumber?: bigint }) {
        got.push(`balance@${p.blockNumber}`);
        return 9n;
      },
      async readContract(p: { address: Address; functionName: string; args?: readonly unknown[]; blockNumber?: bigint }) {
        if (p.functionName === "symbol") return "USDC";
        if (p.functionName === "decimals") return 6;
        if (p.functionName === "balanceOf" || p.functionName === "allowance") {
          got.push(`${p.functionName}@${p.blockNumber}`);
          return 3n;
        }
        return (reader as { readContract: (q: unknown) => Promise<unknown> }).readContract(p);
      },
    };
    const r = await readDraw(JAR, ME, 0n, eth as never);
    expect(r.draw.block).toBe(500n);
    expect(r.coins).toEqual([{ symbol: "ETH", decimals: 18 }, { symbol: "USDC", decimals: 6 }]);
    expect(r.balances).toEqual([9n, 3n]);
    expect(r.allowances).toEqual([null, 3n]);
    expect(got).toEqual(["head", "balance@500", "balanceOf@500", "allowance@500"]);
    expect(calls.every((c) => c.blockNumber === 500n)).toBe(true);
  });

  it("the page names no client but Ethereum's, and its links go to etherscan.io", () => {
    const src = readOurs("screens/draw.tsx");
    expect(src).not.toMatch(/lensClient|\bmandate\b|[^_]NETWORK\./);
    expect(src).toMatch(/drawClient\(\)/);
    expect(src).toMatch(/\$\{DRAW_NETWORK\.explorer\}\/tx\//);
    expect(src).toMatch(/receiptOf\(hash, eth\)/);
    // Ethereum's own coin is named from DRAW_NETWORK, never from Unichain Sepolia's NETWORK
    expect(src).toMatch(/tokenOf\(x, block, c, DRAW_NETWORK\.nativeCurrency\)/);
  });

  it("the network's own coin is named by the network the reader is given, not always Unichain Sepolia's", async () => {
    const none = { readContract: async () => Promise.reject(new Error("no contract to read")) } as never;
    expect((await tokenOf(NATIVE, 3n, none, { name: "Zed", symbol: "ZED", decimals: 9 })).value).toEqual({ symbol: "ZED", decimals: 9 });
    expect((await tokenOf(NATIVE, 3n, none)).value).toEqual({ symbol: "ETH", decimals: 18 });
  });

  it("the randomness line says a subscription is named, never that it is paid for", () => {
    expect(randomnessWords(42n)).toBe("a subscription is named: Chainlink VRF subscription 42");
    expect(randomnessWords(0n)).toMatch(/^no subscription is named yet/);
    for (const n of [0n, 42n]) expect(randomnessWords(n)).not.toMatch(/paid/);
    expect(readOurs("screens/draw.tsx")).not.toMatch(/paid for/);
  });

  it("the content policy lets the page reach both of Ethereum's public reads", () => {
    for (const u of DRAW_NETWORK.rpcUrls) expect(CONTENT_POLICY).toContain(new URL(u).origin);
  });

  it("the cost in real ETH is said once, on the open page, before its first button: the badge claim about 212000 gas, entering up to about 179000", () => {
    // the figures measured on the Ethereum fork on 2026-11-24 by `bash script/mainnet.sh ethereum check draw`: claim 211690, the day's first entrant 178544
    expect(DRAW_GAS_WORDS).toBe(
      "On Ethereum every step is paid in real ETH, as gas at the price of the moment: claiming the badge takes about 212000 gas, and entering the draw up to about 179000 gas, less after the day's first entrant.",
    );
    const given = { check: readyFor(REC), read: goodDrawRead(REC), block: 7n, checking: false, problem: null };
    const html = draw(DrawPage, { rec: REC, given });
    const shown = DRAW_GAS_WORDS.replace(/'/g, "&#x27;");
    expect(html.split(shown).length - 1).toBe(1);
    expect(html.indexOf("<button")).toBeGreaterThan(-1);
    expect(html.indexOf(shown)).toBeLessThan(html.indexOf("<button"));
    // a page that is not open says no cost and offers nothing
    const closed = draw(DrawPage, { rec: REC, given: { ...given, check: checkDraw(REC, goodDrawRead(REC, { subId: 0n })), read: goodDrawRead(REC, { subId: 0n }) } });
    expect(closed).not.toContain("212000");
    expect(buttons(closed)).toEqual([]);
  });
});

describe("one primary action: Verify while the wallet is not counted, Enter once it is", () => {
  const primaries = (html: string) => [...html.matchAll(/<button\b[^>]*data-primary="true"[^>]*>([^<]*)</g)].map((m) => m[1]);
  const base = { rec: REC, on: true, account: ME, connect: () => {}, busy: false, phase: null, enter: () => {}, onDone: () => {} };

  it("a wallet the jar does not count: the panel's Verify is the one primary; Enter is there and not primary", () => {
    const html = draw(EnterPanel, { ...base, v: { human: false, entered: false } });
    expect(primaries(html)).toEqual(["Verify with World ID"]);
    expect(html).toContain("Enter today");
  });

  it("a counted wallet: Enter is the one primary, and there is no Verify", () => {
    const html = draw(EnterPanel, { ...base, v: { human: true, entered: false } });
    expect(primaries(html)).toEqual(["Enter today&#x27;s draw"]);
    expect(html).not.toContain("Verify with World ID");
  });

  it("the open page, before any read of the wallet: Enter is the one primary", () => {
    const html = draw(DrawPage, { rec: REC, given: { check: readyFor(REC), read: goodDrawRead(REC), block: 7n, checking: false, problem: null } });
    expect(primaries(html)).toEqual(["Enter today&#x27;s draw"]);
  });
});

describe("what the page sends", () => {
  const READY = readyFor(REC);
  const NOT_READY = checkDraw(REC, goodDrawRead(REC, { subId: 0n }));

  it("ENTER goes to the jar with no arguments and no value, and passes only with the check passed and both set", () => {
    const call = buildEnter(REC, null);
    expect(call.to).toBe(JAR);
    expect(call.value).toBe(0n);
    expect(decodeFunctionData({ abi: PARTR_ABI.TipJar, data: call.data }).functionName).toBe("enter");
    expect(assertDrawCall(REC, call, { draw: READY }).name).toBe("enter");
    expect(() => assertDrawCall(REC, call, {})).toThrow(/not open/);
    expect(() => assertDrawCall(REC, call, { draw: NOT_READY })).toThrow(/not open/);
    expect(() => assertDrawCall(REC, { ...call, value: 1n }, { draw: READY })).toThrow(/carries no value/);
    expect(() => assertDrawCall(REC, { ...call, to: OTHER }, { draw: READY })).toThrow(/jar in the draw record/);
  });

  it("a jar with no draw builds no draw call at all", () => {
    for (const build of [() => buildEnter(NO_DRAW, null), () => buildClose(NO_DRAW, null), () => buildExpire(NO_DRAW, 1n, null), () => buildTip(NO_DRAW, { coin: ZERO_ADDRESS, amount: 1n }, null)]) {
      expect(build).toThrow(/daily draw does not run on this network/);
    }
  });

  it("a tip in ETH carries exactly its amount; a tip in a token carries none and is approved to the jar for exactly that amount", () => {
    const eth = buildTip(REC, { coin: ZERO_ADDRESS, amount: 5n }, null);
    expect(eth.value).toBe(5n);
    expect(assertDrawCall(REC, eth, { draw: READY }).name).toBe("tip");
    const { call, forCall } = drawTipApproval(REC, USDC, 7_000_000n, null);
    expect(call.to).toBe(USDC);
    expect(forCall.value).toBe(0n);
    expect(assertDrawCall(REC, call, { draw: READY, forCall }).args).toEqual([JAR, 7_000_000n]);
    expect(assertDrawCall(REC, forCall, { draw: READY }).name).toBe("tip");
    const other = drawTipApproval(REC, USDC, 6_000_000n, null).forCall;
    expect(() => assertDrawCall(REC, call, { draw: READY, forCall: other })).toThrow(/exact amount/);
    expect(() => assertDrawCall(REC, call, { draw: READY })).toThrow(/goes with the tip/);
    expect(() => buildDrawApprove(REC, ZERO_ADDRESS, 1n, null)).toThrow(/needs no approval/);
  });

  it("CLOSE, EXPIRE and CLAIM carry no value; a claim goes to the wallet named, never to nobody", () => {
    const close = buildClose(REC, null);
    const expire = buildExpire(REC, 20_412n, null);
    const claim = buildClaimPrize(REC, { day: 20_411n, coin: USDC, to: ME }, null);
    for (const c of [close, expire, claim]) expect(c.value).toBe(0n);
    expect(assertDrawCall(REC, close, { draw: READY }).name).toBe("close");
    expect(assertDrawCall(REC, expire, { draw: READY }).args).toEqual([20_412n]);
    expect(assertDrawCall(REC, claim, { draw: READY }).args).toEqual([20_411n, USDC, ME]);
    const nobody = buildClaimPrize(REC, { day: 20_411n, coin: USDC, to: ZERO_ADDRESS }, null);
    expect(() => assertDrawCall(REC, nobody, { draw: READY })).toThrow(/never to nobody/);
  });

  it("nothing of the Unichain Sepolia table passes as a draw call: a join, a donation, the hook's calls are refused", () => {
    const key = { ...DEPLOYED.pools[0]!.key, hooks: DEPLOYED.hook! };
    expect(() => assertDrawCall(REC, buildJoin(DEPLOYED, key, { shares: 1n, max0: 1n, max1: 1n, to: ME, deadline: 9n }, null), { draw: READY })).toThrow(/not a call of the daily draw/);
    const jarRec = { ...DEPLOYED, tipJar: { address: JAR, draw: true } };
    expect(() => assertDrawCall(REC, buildDonate(jarRec, key, { amount0: 0n, amount1: 1n }, null), { draw: READY })).toThrow(/not a call of the daily draw/);
  });

  it("nothing of the jar passes without the check", () => {
    const calls = [buildEnter(REC, null), buildClose(REC, null), buildExpire(REC, 1n, null), buildClaimPrize(REC, { day: 1n, coin: USDC, to: ME }, null), buildTip(REC, { coin: ZERO_ADDRESS, amount: 1n }, null)];
    for (const c of calls) {
      expect(() => assertDrawCall(REC, c, {})).toThrow(NotOurCall);
      expect(() => assertDrawCall(REC, c, { draw: NOT_READY })).toThrow(/not open/);
    }
    const { call, forCall } = drawTipApproval(REC, USDC, 1n, null);
    expect(() => assertDrawCall(REC, call, { forCall })).toThrow(/not open/);
  });
});

describe("every send asks the wallet for Ethereum first, and never adds it", () => {
  type Jar = { human: Address; subId: bigint };
  /** A wallet: its chain, whether it really moves when asked to switch, and what ITS OWN node answers for the jar's human() and subId(). */
  const wallet = (start: number, opts: { switchError?: unknown; stays?: boolean; jar?: Jar | "fails" } = {}) => {
    const asked: { method: string; params?: unknown }[] = [];
    let chain = start;
    const jar = opts.jar ?? { human: HUMAN, subId: 42n };
    return {
      asked,
      methods: () => asked.map((r) => r.method),
      provider: {
        async request(r: { method: string; params?: unknown[] }) {
          asked.push(r);
          if (r.method === "eth_requestAccounts") return [ME];
          if (r.method === "eth_chainId") return toHex(chain);
          if (r.method === "wallet_switchEthereumChain") {
            if (opts.switchError) throw opts.switchError;
            if (!opts.stays) chain = Number((r.params?.[0] as { chainId: string }).chainId);
            return null;
          }
          if (r.method === "eth_call") {
            if (jar === "fails") throw new Error("the wallet's node did not answer");
            const [tx, tag] = r.params as [{ to: Address; data: Hex }, string];
            expect(tag).toBe("latest");
            expect(getAddress(tx.to)).toBe(JAR);
            const fn = decodeFunctionData({ abi: PARTR_ABI.TipJar, data: tx.data }).functionName as "human" | "subId";
            return encodeFunctionResult({ abi: PARTR_ABI.TipJar, functionName: fn, result: jar[fn] } as never);
          }
          if (r.method === "eth_sendTransaction") return `0x${"11".repeat(32)}`;
          throw new Error(`unexpected ${r.method}`);
        },
      } as never,
    };
  };
  const READY = readyFor(REC);
  const usdcTip = drawTipApproval(REC, USDC, 7n, null);
  const EVERY: [string, Built, DrawContext][] = [
    ["enter", buildEnter(REC, null), { draw: READY }],
    ["tip", buildTip(REC, { coin: ZERO_ADDRESS, amount: 5n }, null), { draw: READY }],
    ["approve", usdcTip.call, { draw: READY, forCall: usdcTip.forCall }],
    ["close", buildClose(REC, null), { draw: READY }],
    ["claim", buildClaimPrize(REC, { day: 1n, coin: USDC, to: ME }, null), { draw: READY }],
    ["expire", buildExpire(REC, 1n, null), { draw: READY }],
  ];

  it("a wallet on Unichain Sepolia is asked to switch to 0x1, the jar is read through the wallet, then the checked call is sent with chainId 0x1", async () => {
    const w = wallet(1301);
    const enter = buildEnter(REC, null);
    expect(await sendDrawCall(w.provider, REC, ME, enter, { draw: READY })).toBe(`0x${"11".repeat(32)}`);
    expect(w.asked.filter((r) => r.method === "wallet_switchEthereumChain")).toEqual([{ method: "wallet_switchEthereumChain", params: [{ chainId: "0x1" }] }]);
    expect(w.methods()).toEqual(["eth_chainId", "wallet_switchEthereumChain", "eth_chainId", "eth_call", "eth_call", "eth_sendTransaction"]);
    expect(w.asked.filter((r) => r.method === "eth_sendTransaction")).toEqual([{ method: "eth_sendTransaction", params: [{ from: ME, to: JAR, data: enter.data, value: "0x0", chainId: "0x1" }] }]);
  });

  it("every draw send (enter, tip, approve, close, claim, expire) reads human() and subId() through the wallet's own network first, and goes with chainId 0x1", async () => {
    for (const [name, call, ctx] of EVERY) {
      const w = wallet(1);
      await sendDrawCall(w.provider, REC, ME, call, ctx);
      const reads = w.asked.filter((r) => r.method === "eth_call").map((r) => decodeFunctionData({ abi: PARTR_ABI.TipJar, data: (r.params as [{ data: Hex }])[0].data }).functionName);
      expect(reads, name).toEqual(["human", "subId"]);
      expect(w.methods().indexOf("eth_call"), name).toBeLessThan(w.methods().indexOf("eth_sendTransaction"));
      expect((w.asked.at(-1)!.params as [{ chainId: string; value: string }])[0], name).toMatchObject({ chainId: "0x1", value: toHex(call.value) });
    }
  });

  it("the wallet's own network says human() or subId() is 0 (a fork build read 'ready' elsewhere): every draw send is refused in the page's words, nothing sent", async () => {
    for (const jar of [{ human: ZERO_ADDRESS, subId: 42n }, { human: HUMAN, subId: 0n }, { human: ZERO_ADDRESS, subId: 0n }]) {
      for (const [name, call, ctx] of EVERY) {
        const w = wallet(1, { jar });
        const e = await sendDrawCall(w.provider, REC, ME, call, ctx).then(() => null, (x: Error) => x);
        expect(e?.message.startsWith(`${drawNotOpen("Ethereum")} `), name).toBe(true);
        expect(e?.message, name).toMatch(/nothing was sent/);
        expect(w.methods(), name).not.toContain("eth_sendTransaction");
      }
    }
    // the page's own not-ready sentence begins with the same words
    expect(drawSentence({ check: checkDraw(REC, goodDrawRead(REC, { subId: 0n })), read: goodDrawRead(REC, { subId: 0n }), block: 7n, checking: false, problem: null }, REC).words.startsWith(drawNotOpen("Ethereum"))).toBe(true);
    // a wallet that cannot read the jar sends nothing either
    const w = wallet(1, { jar: "fails" });
    await expect(sendDrawCall(w.provider, REC, ME, buildEnter(REC, null), { draw: READY })).rejects.toThrow(/could not read the jar on Ethereum: nothing was sent/);
    expect(w.methods()).not.toContain("eth_sendTransaction");
  });

  it("a wallet that says yes to the switch but stays on Base (8453) is refused before any read or eth_sendTransaction", async () => {
    for (const [name, call, ctx] of EVERY) {
      const w = wallet(8453, { stays: true });
      await expect(sendDrawCall(w.provider, REC, ME, call, ctx), name).rejects.toThrow(/Switch your wallet to Ethereum \(chain 1\)/);
      expect(w.methods(), name).toEqual(["eth_chainId", "wallet_switchEthereumChain", "eth_chainId"]);
    }
  });

  it("a wallet that does not switch sends nothing and is never asked to add Ethereum, even when it says it does not know the chain", async () => {
    for (const switchError of [{ code: 4001 }, { code: 4902 }]) {
      const w = wallet(1301, { switchError });
      await expect(sendDrawCall(w.provider, REC, ME, buildEnter(REC, null), { draw: READY })).rejects.toThrow(/Switch your wallet to Ethereum \(chain 1\)/);
      expect(w.methods()).not.toContain("wallet_addEthereumChain");
      expect(w.methods()).not.toContain("eth_sendTransaction");
      const c = wallet(1301, { switchError });
      await expect(connectToDraw(c.provider, REC)).rejects.toThrow(/Switch your wallet to Ethereum \(chain 1\)/);
      expect(c.methods()).not.toContain("wallet_addEthereumChain");
    }
  });

  it("a call that is not the draw's never reaches the wallet: nothing is asked at all", async () => {
    const w = wallet(1);
    await expect(sendDrawCall(w.provider, REC, ME, buildEnter(REC, null), {})).rejects.toThrow(NotOurCall);
    expect(w.asked).toEqual([]);
  });

  it("connecting moves the wallet to Ethereum and gives the account", async () => {
    const w = wallet(1301);
    expect(await connectToDraw(w.provider, REC)).toBe(ME);
    expect(w.methods()).toEqual(["eth_requestAccounts", "eth_chainId", "wallet_switchEthereumChain", "eth_chainId"]);
  });
});
