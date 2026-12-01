// THE POOL PAGE: the render with the sample, the picture against its own numbers, and the loader against a scripted chain (no network:
// a fake client that answers each call and records the block it was asked at).

import { encodeAbiParameters, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { RangeBand, scaleOf, type BandProps } from "../components/range-band";
import { parseRecord } from "../deployment";
import { slot0SlotOf, type Reader } from "../lens";
import { bounds, poolIdOf, sqrtAtTick } from "../math";
import { PoolBody, PoolPage, bpsToPercent, feeOf, feeSentence } from "../screens/pool";
import { loadPoolView, priceAge, sampleView } from "../pool-view";
import { FLAGS } from "../record";
import { SAMPLE_SETTINGS } from "../sample";
import { DEPLOYED, NOT_DEPLOYED, draw, MADE_UP_HOOK } from "./helpers";

describe("the pool page with the sample", () => {
  const html = draw(PoolPage, { rec: NOT_DEPLOYED });

  it("says not deployed, labels every panel a sample, and has one h1 and one primary action, Put money in (2026-11-29: every customer page has one)", () => {
    expect(html).toContain("Not deployed yet");
    expect((html.match(/Sample data/g) ?? []).length).toBeGreaterThanOrEqual(4);
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    const primaries = html.match(/<(a|button)\b[^>]*data-primary="true"[^>]*>/g) ?? [];
    expect(primaries).toHaveLength(1);
    expect(primaries[0]).toContain('href="/money/?net=test"');
    expect(html).toContain('data-exit-link="true"');
    expect(html).not.toMatch(/block \d/);
  });

  it("the fee sentence and table are the sample's numbers: 500 base + 40 ticks x 2 + 20 ticks x 5 = 680 pips", () => {
    const fee = feeOf(sampleView(), true);
    expect(fee).toMatchObject({ fee: 680, base: 500, gapPart: 80, movePart: 100 });
    expect(html).toContain(feeSentence(fee).replace(/'/g, "&#x27;"));
    expect(html).toContain("0.068%");
    expect(html).toContain("Nothing a swapper sends can lower this fee");
  });

  it("each fee part says where it comes from in its own row, under its name, and the table has three columns that fit a phone", () => {
    const table = html.slice(html.indexOf("The swap fee, part by part"), html.indexOf("</table>", html.indexOf("The swap fee, part by part")));
    expect(table.match(/<th scope="col"/g)).toHaveLength(3);
    for (const from of ["settings.feeBase", "40 ticks x gapSlope 2", "20 ticks x moveSlope 5", "settings.feeCap", "computed by this page from the readings below"])
      expect(table).toMatch(new RegExp(`<th scope="row">[^<]*<span class="cell-note">${from.replace(/\./g, "\\.")}`));
  });

  it("the price age is 840 seconds against a maxAge of 3600", () => {
    expect(priceAge(sampleView())).toEqual({ age: 840n, maxAge: 3600, live: true });
    expect(html).toContain("840 seconds old");
  });
});

describe("the range band equals its numbers", () => {
  const b = bounds(SAMPLE_SETTINGS, 120);
  const props: BandProps = { ...b, lower: -480, upper: 720, refTick: 120, poolTick: 160 };
  const svg = draw(RangeBand, props);
  const attr = (part: string, name: string) => Number(new RegExp(`data-part="${part}"[^>]*?\\b${name}="([-\\d.]+)"`).exec(svg)?.[1]);

  it("bounds are Chainlink's tick plus and minus offsetMax plus half of widthMax", () => {
    expect(b).toEqual({ outerLow: 120 - 120 - 3000, outerHigh: 120 + 120 + 3000, centreLow: 0, centreHigh: 240 });
  });

  it("each shape starts and ends where its ticks are, and the table under it says the same", () => {
    const x = scaleOf(props);
    expect(attr("outer", "x")).toBeCloseTo(x(b.outerLow), 6);
    expect(attr("outer", "width")).toBeCloseTo(x(b.outerHigh) - x(b.outerLow), 6);
    expect(attr("range", "x")).toBeCloseTo(x(-480), 6);
    expect(attr("range", "width")).toBeCloseTo(x(720) - x(-480), 6);
    expect(svg).toMatch(new RegExp(`data-part="ref"><line x1="${x(120)}"`));
    expect(svg).toMatch(new RegExp(`data-part="pool"><line x1="${x(160)}"`));
    for (const cell of [">-480 to 720<", ">-3000 to 3240<", "40 ticks"]) expect(svg).toContain(cell);
  });

  it("without a price there is no Chainlink line, and the table says so", () => {
    const none = draw(RangeBand, { ...props, refTick: null });
    expect(none).not.toContain('data-part="ref"');
    expect(none).toContain("no live price");
  });
});

describe("the loader reads one pool at one block through the client it is given", () => {
  const key = { currency0: "0x000000000000000000000000000000000000000a", currency1: "0x000000000000000000000000000000000000000b", fee: 8388608, tickSpacing: 60 } as const;
  const id = poolIdOf({ ...key, hooks: MADE_UP_HOOK });
  const rec = parseRecord({ mandate: { ...DEPLOYED, pools: [{ id, label: "Made-up pool", key }] } });

  function fakeChain() {
    const blocks: bigint[] = [];
    const slot0Word = encodeAbiParameters([{ type: "uint256" }], [(BigInt(160) << 160n) | sqrtAtTick(160)]);
    const c: Reader = {
      getBlock: (async () => ({ number: 777n, timestamp: 5_000n })) as never,
      getBlockNumber: (async () => 777n) as never,
      getBalance: (async () => 0n) as never,
      getTransactionReceipt: (async () => {
        throw new Error("not used");
      }) as never,
      simulateContract: (async () => {
        throw new Error("not used");
      }) as never,
      readContract: (async (a: { functionName: string; blockNumber?: bigint; args?: readonly unknown[] }) => {
        blocks.push(a.blockNumber ?? -1n);
        switch (a.functionName) {
          case "settingsOf":
            return { ...SAMPLE_SETTINGS, source: "0x00000000000000000000000000000000000000d1" };
          case "bookOf":
            return { lower: -480, upper: 720, lookedBlock: 770n, movedBlock: 700n, nonce: 1n, lastRefTick: 100, moveTicks: 0, moveBlock: 770n, idle0: 0n, idle1: 0n, hold0: 0n, hold1: 0n, marks: { hwm: 0n, clawBase: 0n, clawTop: 0n, unvested: 0n, vestLast: 0n, vestEnd: 0n } };
          case "extsload":
            // slot0 at its slot; any other slot is the range's position: liquidity 4,321 in the low 128 bits, junk above them
            return (a.args?.[0] === slot0SlotOf(id) ? slot0Word : `0x${"ff".repeat(16)}${(4321).toString(16).padStart(32, "0")}`) as Hex;
          case "totalSupply":
            return 5000n;
          case "symbol":
            return "TKN";
          case "decimals":
            return 6;
          case "price":
            return [sqrtAtTick(120), 4_500n];
          case "splitOf":
            return { to: ["0x00000000000000000000000000000000000000a1"], bps: [10_000] };
          case "shareOf":
            return { to: [], bps: [] };
          case "getHookPermissions":
            return Object.fromEntries(FLAGS.map(([name, bit]) => [name, (0x28c8 & bit) !== 0]));
          default:
            throw new Error(`unexpected ${a.functionName}`);
        }
      }) as never,
    };
    return { c, blocks };
  }

  it("every read is pinned to the block the page started at, and each Reading names it", async () => {
    const { c, blocks } = fakeChain();
    const v = await loadPoolView(rec, 0, c);
    expect(new Set(blocks)).toEqual(new Set([777n]));
    for (const r of [v.settings, v.book, v.slot0, v.ref, v.supply, v.liquidity, v.lists, v.token0, v.token1, v.now]) expect(r.block).toBe(777n);
    expect(v.lists.value.split.bps).toEqual([10_000]);
    expect(v.liquidity.value).toBe(4321n);
    expect(v.refTick).toBe(120);
    expect(v.slot0.value.tick).toBe(160);
    expect(priceAge(v)).toEqual({ age: 500n, maxAge: 3600, live: true });
    expect(v.sample).toBe(false);
    const html = draw(PoolBody, { view: v });
    expect(html).toContain("block 777");
    expect(html).not.toContain("Sample data");
    // who is paid: the split read from the hook, with its percent
    expect(html).toContain("Who is paid");
    expect(html).toContain("0x00000000000000000000000000000000000000a1</code>: 100%");
    expect(v.permissions?.block).toBe(777n);
  });

  it("a record whose pool id is not the hash of its key is refused, not shown", async () => {
    await expect(loadPoolView(DEPLOYED, 0, fakeChain().c)).rejects.toThrow(/not the hash of its key/);
  });
});

describe("basis points in words", () => {
  it("are exact percents", () => {
    expect([2000, 125, 10_000, 1, 0].map(bpsToPercent)).toEqual(["20%", "1.25%", "100%", "0.01%", "0%"]);
  });
});
