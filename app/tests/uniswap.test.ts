// UNISWAP, READ NOT SENT: a pool's identity, its storage, a quote, and the verdict on whether the pools can be believed. Every number here was read from Base Sepolia at ONE block
// (59,212,560, tests/fixtures-uniswap.ts) and the arithmetic was checked a second way, in Python with big integers, before it was written down. The pool ids and the storage slots
// are from `cast keccak` on the same fields, so a mistake in how this library derives them cannot hide behind the library agreeing with itself.

import { describe, expect, it } from "vitest";
import type { Address, Hex } from "viem";

import type { FeedReader } from "../lib/feeds";
import {
  MAX_DEVIATION_BPS,
  NATIVE,
  REFERENCE_USD,
  STANDARD_SHAPES,
  coinText,
  decodeSlot0,
  describePriceCheck,
  deviationBps,
  deviationWords,
  fairInput,
  feeText,
  isRevert,
  liquiditySlot,
  oracleWords,
  poolId,
  priceCheck,
  readOracle,
  readPoolState,
  readSwapVenue,
  sortedPair,
  stateSlot,
  venueWords,
  type OracleResult,
  type UniReader,
} from "../lib/uniswap";
import { SNAPSHOT } from "./fixtures-uniswap";

const PM = "0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408" as Address;
const QUOTER = "0x5e6B8B8AFA7e5CEF6C09dd2A67aBA9FB12C75623" as Address;
const USDC = "0x036CbD53842c5426634e7929541eC2318f3dCF7e" as Address;
const ROUTER = "0xe92244e3368561faf21648146511DeDE3a475EB5" as Address;
const record = { poolManager: { address: PM, codeHash: SNAPSHOT.codeHashes.poolManager as Hex }, v4Quoter: { address: QUOTER, codeHash: SNAPSHOT.codeHashes.quoter as Hex } };

// From `cast keccak $(cast abi-encode 'f(bytes32,uint256)' <poolId> 6)` and that plus 3: where each pool keeps its price and its liquidity in the PoolManager.
const SLOTS: Record<number, { state: Hex; liquidity: Hex }> = {
  100: { state: "0x24111bea495a900585bf1c1f09a67ae9aa6c6aadacf902b78872950a5ae635c3", liquidity: "0x24111bea495a900585bf1c1f09a67ae9aa6c6aadacf902b78872950a5ae635c6" },
  500: { state: "0x42a311dc7a7db86e9e3458212bc2325666279cb7bdfc88f698b8a41db278d41e", liquidity: "0x42a311dc7a7db86e9e3458212bc2325666279cb7bdfc88f698b8a41db278d421" },
  3000: { state: "0xbaeea7cd45327269f9e7944844a727a7bab5a716aa50b8597cbeb158b2385ac9", liquidity: "0xbaeea7cd45327269f9e7944844a727a7bab5a716aa50b8597cbeb158b2385acc" },
  10000: { state: "0x4fdeb38addf4d2c0b9de0cd36d8f7333ec61e27da312e252a5bc4ea8bcf35070", liquidity: "0x4fdeb38addf4d2c0b9de0cd36d8f7333ec61e27da312e252a5bc4ea8bcf35073" },
};
const ZERO_WORD = `0x${"0".repeat(64)}` as Hex;

/** A node that answers the way Base Sepolia answered at the snapshot's block. `over` changes what it says. */
function chain(over: { word?: (slot: Hex) => Hex | undefined; quote?: (fee: number, out: bigint) => { amountIn: bigint; gas: bigint } | null | "network"; swapExecutor?: () => Address | "revert" | "network"; calls?: string[] } = {}): UniReader {
  return {
    async readContract({ functionName, args }) {
      over.calls?.push(functionName);
      if (functionName === "extsload") {
        const slot = (args?.[0] as Hex).toLowerCase() as Hex;
        const custom = over.word?.(slot);
        if (custom !== undefined) return custom;
        for (const shape of SNAPSHOT.shapes) {
          if (slot === SLOTS[shape.fee]?.state) return shape.slot0;
          if (slot === SLOTS[shape.fee]?.liquidity) return shape.liquidity;
        }
        return ZERO_WORD;
      }
      if (functionName === "quoteExactOutputSingle") {
        const params = args?.[0] as { poolKey: { fee: number }; exactAmount: bigint };
        const answer = over.quote ? over.quote(params.poolKey.fee, params.exactAmount) : (SNAPSHOT.shapes.find((s) => s.fee === params.poolKey.fee)?.quotes as Record<number, { amountIn: bigint; gas: bigint } | null>)[Number(params.exactAmount)] ?? null;
        if (answer === "network") throw new Error("HTTP request failed.\nURL: http://x");
        if (answer === null) throw new Error("execution reverted: UnexpectedRevertBytes(0x7a5ed734)");
        return [answer.amountIn, answer.gas];
      }
      if (functionName === "swapExecutor") {
        const answer = over.swapExecutor ? over.swapExecutor() : "revert";
        if (answer === "network") throw new Error("fetch failed");
        if (answer === "revert") throw new Error('The contract function "swapExecutor" reverted.');
        return answer;
      }
      throw new Error(`unexpected read: ${functionName}`);
    },
  };
}

const feed = SNAPSHOT.feed;
/** The real feed, as Chainlink answered at that block. */
const oracleReader = (over: { answer?: bigint; updatedAt?: bigint; description?: string } = {}): FeedReader => ({
  async readContract({ functionName }) {
    if (functionName === "description") return over.description ?? feed.description;
    if (functionName === "decimals") return feed.decimals;
    return [feed.roundId, over.answer ?? feed.answer, feed.startedAt, over.updatedAt ?? feed.updatedAt, feed.answeredInRound];
  },
});
const ETH_FEED = { id: "eth-usd", pair: "ETH / USD", address: "0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1" as Address, maxAgeS: 3 * 3600 };
const freshOracle = (): Promise<OracleResult> => readOracle(oracleReader(), ETH_FEED, SNAPSHOT.timestamp);
const run = (reader: UniReader, oracle: OracleResult, usdOut: bigint = REFERENCE_USD) => priceCheck({ reader, record, usdc: USDC, usdDecimals: 6, usdOut, oracle });

describe("a pool's identity and where it keeps its state", () => {
  it("is the hash of its key: the four standard ETH/USDC pools have the ids the chain has", () => {
    expect(STANDARD_SHAPES.map((s) => `${s.fee}/${s.tickSpacing}`)).toEqual(["100/1", "500/10", "3000/60", "10000/200"]);
    for (const shape of SNAPSHOT.shapes) expect(poolId({ currency0: NATIVE, currency1: USDC, fee: shape.fee, tickSpacing: shape.tickSpacing, hooks: NATIVE }), `${shape.fee}`).toBe(shape.id);
  });

  it("keeps a pool's price at slot 6 of the PoolManager's pool table and its liquidity three words after (the slots `cast` gives)", () => {
    for (const shape of SNAPSHOT.shapes) {
      expect(stateSlot(shape.id as Hex), `${shape.fee} state`).toBe(SLOTS[shape.fee]?.state);
      expect(liquiditySlot(shape.id as Hex), `${shape.fee} liquidity`).toBe(SLOTS[shape.fee]?.liquidity);
    }
  });

  it("sorts a pair by address, the lower first, and the network's own coin (the zero address) is always first", () => {
    expect(sortedPair(USDC, NATIVE)).toEqual([NATIVE, USDC]);
    expect(sortedPair(NATIVE, USDC)).toEqual([NATIVE, USDC]);
    expect(sortedPair("0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238", "0x0A374b6c2E9748bfEB17837E273e6325d16450DD")[0]).toBe("0x0A374b6c2E9748bfEB17837E273e6325d16450DD");
  });
});

describe("the packed first word of a pool", () => {
  it("is price, tick, protocol fee and the pool's fee, from the bottom up, with a negative tick signed", () => {
    expect(decodeSlot0(SNAPSHOT.shapes[1]?.slot0 as Hex)).toEqual({ sqrtPriceX96: 3635961846880245144147698n, tick: -199795, protocolFee: 0, lpFee: 500 });
    expect(decodeSlot0(SNAPSHOT.shapes[2]?.slot0 as Hex)).toEqual({ sqrtPriceX96: 3084564274029164699870451n, tick: -203084, protocolFee: 0, lpFee: 3000 });
    expect(decodeSlot0(SNAPSHOT.shapes[3]?.slot0 as Hex)).toEqual({ sqrtPriceX96: 3591634548126129946980501n, tick: -200040, protocolFee: 0, lpFee: 10000 });
    expect(decodeSlot0(SNAPSHOT.shapes[0]?.slot0 as Hex)).toEqual({ sqrtPriceX96: 3899055128087866051007893n, tick: -198397, protocolFee: 0, lpFee: 100 });
  });

  it("reads a positive tick too: a real permissioned pool on Sepolia (N3XT's dollar against USDC), read the same day", () => {
    expect(decodeSlot0("0x000000000bb80000000167d30000000000000064090d7d6af246a6a494be875c")).toEqual({ sqrtPriceX96: 7925617924819103909902402094940n, tick: 92115, protocolFee: 0, lpFee: 3000 });
  });

  it("says a pool that was never created has no price (the word is zero)", async () => {
    const state = await readPoolState(chain(), PM, `0x${"ab".repeat(32)}` as Hex);
    expect(state).toMatchObject({ initialized: false, sqrtPriceX96: 0n, liquidity: 0n });
  });

  it("reads the price and the liquidity of a real pool through two reads of the PoolManager", async () => {
    const calls: string[] = [];
    const state = await readPoolState(chain({ calls }), PM, SNAPSHOT.shapes[1]?.id as Hex);
    expect(state).toEqual({ initialized: true, sqrtPriceX96: 3635961846880245144147698n, tick: -199795, protocolFee: 0, lpFee: 500, liquidity: 243657687031n });
    expect(calls).toEqual(["extsload", "extsload"]);
  });
});

describe("the arithmetic of a fair price", () => {
  it("is what a dollar of USDC is worth in ETH at the oracle's price, in whole wei (checked in Python)", () => {
    const oracle = { answer: feed.answer, decimals: 8, ageS: 217 };
    expect(fairInput(1_000_000n, 6, oracle)).toBe(553432761546092n);
    expect(fairInput(10_000_000n, 6, oracle)).toBe(5534327615460921n);
  });

  it("measures how far a pool's input is from the fair input, once the pool's own fee is taken out, in basis points (negative: cheaper)", () => {
    const fair1 = 553432761546092n;
    const fair10 = 5534327615460921n;
    expect(deviationBps(521703912593220n, fair1, 500)).toBe(-579);
    expect(deviationBps(517020658371963n, fair1, 10000)).toBe(-751);
    expect(deviationBps(44940764292986007n, fair10, 500)).toBe(71163);
    expect(deviationBps(9699540747186410n, fair10, 10000)).toBe(7352);
  });

  it("is zero for a pool that asks exactly the fair input plus its fee, and the fee is not counted as a deviation", () => {
    const fair = 1_000_000_000_000_000n;
    expect(deviationBps(fair, fair, 0)).toBe(0);
    expect(deviationBps((fair * 1_003_000n) / 1_000_000n, fair, 3000)).toBe(0);
  });
});

describe("the oracle is a second opinion only while it is fresh", () => {
  it("is the reading, with its age, when Chainlink's answer is fresh", async () => {
    expect(await freshOracle()).toEqual({ ok: true, reading: { answer: 180690423387n, decimals: 8, ageS: 217 } });
  });

  it("is the reason, never a number, when the answer is late, wrong, or cannot be read", async () => {
    const late = await readOracle(oracleReader({ updatedAt: feed.updatedAt - 20_000n }), ETH_FEED, SNAPSHOT.timestamp);
    expect(late).toMatchObject({ ok: false });
    expect(late.ok === false && late.reason).toContain("ETH / USD is late");
    const wrong = await readOracle(oracleReader({ description: "BTC / USD" }), ETH_FEED, SNAPSHOT.timestamp);
    expect(wrong.ok === false && wrong.reason).toContain("is unusable");
    const down = await readOracle({ async readContract() { throw new Error("HTTP request failed.\nURL: http://x"); } }, ETH_FEED, SNAPSHOT.timestamp);
    expect(down).toEqual({ ok: false, reason: "ETH / USD could not be read: HTTP request failed." });
  });
});

describe("the price check at the snapshot's block, for one dollar", () => {
  it("asks every standard pool, says what each answered, and finds that none agrees with Chainlink (the pools on this network are far off)", async () => {
    const check = await run(chain(), await freshOracle());
    expect(check.verdict).toBe("disagrees");
    expect(check.best).toBeNull();
    expect(check.fairIn).toBe(553432761546092n);
    expect(check.pools.map((p) => `${p.shape.fee}:${p.status}`)).toEqual(["100:no-liquidity", "500:quoted", "3000:too-thin", "10000:quoted"]);
    const quoted = check.pools.filter((p) => p.status === "quoted");
    expect(quoted.map((p) => (p.status === "quoted" ? [p.amountIn, p.gas, p.deviationBps, p.liquidity] : null))).toEqual([
      [521703912593220n, 36610n, -579, 243657687031n],
      [517020658371963n, 36546n, -751, 447213595499n],
    ]);
  });

  it("says in words what it found for every pool, and that the check is a price (the lines are exact)", async () => {
    const described = describePriceCheck(await run(chain(), await freshOracle()));
    expect(described.headline).toBe("Uniswap's pools and Chainlink are more than 2% apart, so no pool is used to price $1.00.");
    expect(described.lines).toEqual([
      "0.01% pool: it exists and holds no liquidity.",
      "0.05% pool: $1.00 costs 0.00052170 ETH, 5.8% less than Chainlink's price implies. Not used: more than 2% apart.",
      "0.3% pool: it cannot give $1.00; it holds too little.",
      "1% pool: $1.00 costs 0.00051702 ETH, 7.5% less than Chainlink's price implies. Not used: more than 2% apart.",
    ]);
  });

  it("gives each pool a tag a page can print as a chip, a word as well as a tone: apart, empty, too thin", async () => {
    const described = describePriceCheck(await run(chain(), await freshOracle()));
    expect(described.rows.map((r) => [r.fee, r.tag, r.tone])).toEqual([[100, "Empty", "muted"], [500, "Apart", "unknown"], [3000, "Too thin", "muted"], [10000, "Apart", "unknown"]]);
    expect(described.rows.map((r) => r.text)).toEqual(described.lines);
  });

  it("asks for the amount that is being paid: for ten dollars the same pools are nearly an order of magnitude off, because they hold almost nothing", async () => {
    const check = await run(chain(), await freshOracle(), 10_000_000n);
    expect(check.verdict).toBe("disagrees");
    expect(check.pools.filter((p) => p.status === "quoted").map((p) => (p.status === "quoted" ? p.deviationBps : null))).toEqual([71163, 7352]);
    expect(describePriceCheck(check).lines[1]).toBe("0.05% pool: $10.00 costs 0.044941 ETH, 711.6% more than Chainlink's price implies. Not used: more than 2% apart.");
  });

  it("with no second opinion, shows what the pools said and trusts none of them", async () => {
    const check = await run(chain(), { ok: false, reason: "ETH / USD is late: The answer is older than 3 hours." });
    expect(check.verdict).toBe("no-oracle");
    expect(check.best).toBeNull();
    expect(check.fairIn).toBeNull();
    expect(check.pools.filter((p) => p.status === "quoted").every((p) => p.status === "quoted" && p.deviationBps === null)).toBe(true);
    const described = describePriceCheck(check);
    expect(described.headline).toBe("Uniswap's prices are shown but not trusted: ETH / USD is late: The answer is older than 3 hours.");
    expect(described.lines[1]).toBe("0.05% pool: $1.00 costs 0.00052170 ETH. There is no second price to check it against.");
    expect(described.rows.map((r) => r.tag)).toEqual(["Empty", "Unchecked", "Too thin", "Unchecked"]);
  });
});

describe("when the pools do agree with Chainlink", () => {
  // An oracle price of $1,917.75 (answer 191775445008), at which the 0.05% pool is 1 basis point off and the 1% pool 183 (inside two percent). Computed in Python.
  const agreeing = async () => readOracle(oracleReader({ answer: 191775445008n }), ETH_FEED, SNAPSHOT.timestamp);

  it("uses the cheapest of the pools that agree, and says which and what it costs", async () => {
    const check = await run(chain(), await agreeing());
    expect(check.verdict).toBe("agrees");
    expect(check.pools.filter((p) => p.status === "quoted").map((p) => (p.status === "quoted" ? p.deviationBps : null))).toEqual([-1, -183]);
    expect(check.best).toMatchObject({ status: "quoted", amountIn: 517020658371963n });
    expect(check.best?.shape.fee).toBe(10000);
    expect(describePriceCheck(check).headline).toBe("Uniswap and Chainlink agree within 2%: $1.00 costs 0.00051702 ETH in the 1% pool.");
    // both quoted pools agree; only the cheaper one is the one that is used
    expect(describePriceCheck(check).rows.map((r) => r.tag)).toEqual(["Empty", "Agrees", "Too thin", "Used"]);
  });

  it("holds the line at two percent, on either side: a pool exactly 200 basis points off is used, one 201 off is not", async () => {
    expect(MAX_DEVIATION_BPS).toBe(200);
    const fair = fairInput(REFERENCE_USD, 6, { answer: feed.answer, decimals: 8, ageS: 0 });
    /**
     * The input a 0.05% pool must ask so that it is `bps` off the fair input: the exact ceiling of the fair input scaled by the pool's fee and the deviation. It is
     * worked out, not searched for: a search loop would never end if the formula under test changed (a deliberate break once made this test run for 25 minutes), where
     * a worked-out answer simply fails the check below.
     */
    const askFor = (bps: number): bigint => {
      const numerator = BigInt(10_000 + bps) * fair * 1_000_500n;
      const denominator = 10_000n * 1_000_000n;
      return (numerator + denominator - 1n) / denominator;
    };
    const only500 = (bps: number) => run(chain({ quote: (fee) => (fee === 500 ? { amountIn: askFor(bps), gas: 1n } : null) }), { ok: true, reading: { answer: feed.answer, decimals: 8, ageS: 0 } });
    for (const [bps, verdict] of [[-200, "agrees"], [200, "agrees"], [-201, "disagrees"], [201, "disagrees"], [0, "agrees"]] as const) {
      const check = await only500(bps);
      const pool = check.pools.find((p) => p.shape.fee === 500);
      expect(pool?.status === "quoted" && pool.deviationBps, `${bps}`).toBe(bps);
      expect(check.verdict, `${bps}`).toBe(verdict);
      expect(check.best === null, `${bps}`).toBe(verdict === "disagrees");
    }
  });
});

describe("a pool or a read that does not work is said, never skipped", () => {
  it("says there is no pool when none exists", async () => {
    const check = await run(chain({ word: () => ZERO_WORD }), await freshOracle());
    expect(check.verdict).toBe("no-pool");
    expect(check.pools.map((p) => p.status)).toEqual(["no-pool", "no-pool", "no-pool", "no-pool"]);
    const described = describePriceCheck(check);
    expect(described.headline).toBe("No Uniswap pool can give $1.00 right now.");
    expect(described.lines).toEqual(["0.01% pool: there is no pool of this shape.", "0.05% pool: there is no pool of this shape.", "0.3% pool: there is no pool of this shape.", "1% pool: there is no pool of this shape."]);
    expect(described.rows.map((r) => [r.tag, r.tone])).toEqual([["No pool", "muted"], ["No pool", "muted"], ["No pool", "muted"], ["No pool", "muted"]]);
  });

  it("does not say there is no pool when the node did not answer: that is 'could not be read'", async () => {
    const reader: UniReader = { async readContract() { throw new Error("HTTP request failed.\nURL: https://secret.example/key"); } };
    const check = await run(reader, await freshOracle());
    expect(check.verdict).toBe("unread");
    expect(check.pools.every((p) => p.status === "unread")).toBe(true);
    const described = describePriceCheck(check);
    expect(described.headline).toBe("Uniswap could not be read: HTTP request failed.");
    expect(JSON.stringify(described)).not.toContain("secret.example");
  });

  it("calls a quote that the node did not answer 'not read' (a network failure), and one the pool refused 'too thin' (a revert), and keeps the pools that did answer", async () => {
    const check = await run(chain({ quote: (fee, out) => (fee === 500 ? "network" : (SNAPSHOT.shapes.find((s) => s.fee === fee)?.quotes as Record<number, { amountIn: bigint; gas: bigint } | null>)[Number(out)] ?? null) }), await freshOracle());
    expect(check.pools.map((p) => `${p.shape.fee}:${p.status}`)).toEqual(["100:no-liquidity", "500:unread", "3000:too-thin", "10000:quoted"]);
    expect(check.verdict).toBe("disagrees");
  });

  it("asks the quoter only about pools that hold liquidity (no call is wasted on a pool that cannot answer)", async () => {
    const calls: string[] = [];
    await run(chain({ calls }), await freshOracle());
    expect(calls.filter((c) => c === "quoteExactOutputSingle")).toHaveLength(3); // 500, 3000 and 10000: the 0.01% pool holds nothing
    expect(calls.filter((c) => c === "extsload")).toHaveLength(8);
  });

  it("never sends anything: the check only calls the PoolManager's extsload and the quoter's quote", async () => {
    const calls: string[] = [];
    await run(chain({ calls }), await freshOracle());
    expect([...new Set(calls)].sort()).toEqual(["extsload", "quoteExactOutputSingle"]);
  });
});

describe("what a revert is, and what a network failure is", () => {
  it("knows a refusal by the contract from a failure to ask", () => {
    expect(isRevert(new Error("execution reverted: UnexpectedRevertBytes(0x7a5ed734)"))).toBe(true);
    expect(isRevert(new Error('The contract function "swapExecutor" reverted.'))).toBe(true);
    expect(isRevert(new Error('The contract function "swapExecutor" returned no data ("0x").'))).toBe(true);
    expect(isRevert(new Error("HTTP request failed.\nURL: http://x"))).toBe(false);
    expect(isRevert(new Error("fetch failed"))).toBe(false);
    expect(isRevert("a plain string")).toBe(false);
  });
});

describe("could the router take the payment?", () => {
  it("says there is no swap venue when the function is not there (the recorded test router: swapExecutor() reverts, read 2026-11-15)", async () => {
    expect(await readSwapVenue(chain(), ROUTER)).toEqual({ status: "none" });
  });

  it("says there is none when the router has the function and it is set to nothing, and names the executor when it is set", async () => {
    expect(await readSwapVenue(chain({ swapExecutor: () => NATIVE }), ROUTER)).toEqual({ status: "none" });
    const executor = "0x1234567890123456789012345678901234567890" as Address;
    expect(await readSwapVenue(chain({ swapExecutor: () => executor }), ROUTER)).toEqual({ status: "available", executor });
  });

  it("says it does not know when the router could not be asked, which is not 'none'", async () => {
    expect(await readSwapVenue(chain({ swapExecutor: () => "network" }), ROUTER)).toEqual({ status: "unknown", reason: "fetch failed" });
  });

  it("puts each in words, and the 'none' sentence names the finding it rests on", () => {
    expect(venueWords({ status: "none" })).toContain("the recorded router has none (swapExecutor() is not there)");
    expect(venueWords({ status: "available", executor: NATIVE })).toContain("possible on this network");
    expect(venueWords({ status: "unknown", reason: "fetch failed" })).toContain("could not be read (fetch failed)");
  });
});

describe("the words", () => {
  it("writes a fee the way a person reads it", () => {
    expect([100, 500, 3000, 10000].map(feeText)).toEqual(["0.01%", "0.05%", "0.3%", "1%"]);
  });

  it("writes an amount of ETH with enough digits to read, and a deviation with its direction", () => {
    expect(coinText(521703912593220n)).toBe("0.00052170 ETH");
    expect(coinText(44940764292986007n)).toBe("0.044941 ETH");
    expect(coinText(1_000_000_000_000_000_000n, "WETH")).toBe("1.000000 WETH");
    expect(deviationWords(-579)).toBe("5.8% less than");
    expect(deviationWords(7352)).toBe("73.5% more than");
    expect(deviationWords(0)).toBe("about the same as");
    expect(deviationWords(4)).toBe("about the same as");
    expect(deviationWords(-4)).toBe("about the same as");
    expect(deviationWords(5)).toBe("0.1% more than");
  });

  it("says what the price was checked against and how old it is", async () => {
    expect(oracleWords(await freshOracle())).toBe("Chainlink ETH / USD, updated 4 minutes ago");
    expect(oracleWords({ ok: false, reason: "ETH / USD could not be read: HTTP request failed." })).toBe("ETH / USD could not be read: HTTP request failed.");
  });
});
