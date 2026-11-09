import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { EarningsView } from "./EarningsScreen";
import { BLOCK, fakeClient, WORDS, type FakeOptions } from "@/lib/earnings-fake-client";
import { newCache, readEarnings } from "@/lib/earnings-read";
import { kit, liveId, type PoolChoice } from "@/lib/kit";

// What the Earnings screen says, rendered from snapshots of the live pool (and of pools in the states the live one is not in). The words matter
// here: earned, accrued, vesting and paid are kept apart, an empty or priceless pool says so, and nothing implies a yield.

const render = async (opts: FakeOptions = {}, extra: { readError?: string | null; which?: PoolChoice } = {}) => {
  const { client } = fakeClient(opts);
  const snap = await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
  return renderToStaticMarkup(
    <EarningsView which={extra.which ?? "routed"} onPick={() => undefined} snap={snap} readError={extra.readError ?? null} lastChange={null} reads={1} />,
  );
};
const text = (html: string) => html.replace(/<[^>]*>/g, " ").replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#x27;/g, "'").replace(/\s+/g, " ");

describe("the live pool, below its high-water mark", () => {
  it("names the block, keeps earned, accrued, vesting and paid apart, and says nothing has accrued", async () => {
    const t = text(await render());
    expect(t).toContain("Read at block 67,391,224");
    for (const w of ["Earned", "Accrued", "Vesting", "Paid"]) expect(t).toContain(w);
    expect(t).toContain("Fees earned by the pool");
    expect(t).toContain("Performance fee accrued, not yet crystallised");
    expect(t).toContain("Fee shares vesting, and the clawback");
    expect(t).toContain("0.987838738713108909"); // lens.ratio, to the digit
    expect(t).toContain("3.368132 USDC (3.368132 USD)");
    expect(t).toContain("Nothing has accrued");
    expect(t).toContain("No fee has been minted yet, so there is nothing a clawback could burn");
    expect(t).toContain("No curator split on this pool");
  });
  it("shows the one public checkpoint call with the hook's address and the pool's key", async () => {
    const t = text(await render());
    expect(t).toContain(`cast send ${kit.hook} "checkpoint((address,address,uint24,int24,address))"`);
    expect(t).toContain(`(0x0000000000000000000000000000000000000000,0x31d0220469e10c4E71834a79b1f276d740d3768F,500,10,${kit.hook})`);
  });
  it("claims no yield, return or guarantee", async () => {
    const t = text(await render());
    expect(t).not.toMatch(/\bAPY\b|\bAPR\b|guarantee|will earn|expected return|you will receive|projected/i);
    expect(t).toContain("nothing here is a yield or a promise");
  });
});

describe("an empty pool", () => {
  it("says no liquidity yet and says how to deposit", async () => {
    const html = await render({ supply: 0n });
    const t = text(html);
    expect(t).toContain("No liquidity yet");
    expect(html).toContain('href="/money"');
    expect(t).not.toContain("Performance fee accrued, not yet crystallised");
  });
});

describe("a pool nobody opened", () => {
  it("says it is not open, and shows no numbers", async () => {
    const t = text(await render({ unopened: true }));
    expect(t).toContain("This pool is not open yet");
    expect(t).not.toContain("Fees earned by the pool");
  });
});

describe("accrual states", () => {
  it("accruing: says a fee exists only once a checkpoint is sent", async () => {
    const t = text(await render({ state: { hwm: 987838738713108909n - 10n ** 15n } }));
    expect(t).toContain("A fee has accrued but nobody holds it yet");
    expect(t).toMatch(/Fee a checkpoint would mint [\d,]+ shares\s*, worth /);
  });
  it("no mark yet: says the first checkpoint only sets it and gains before are never paid", async () => {
    const t = text(await render({ state: { hwm: 0n } }));
    expect(t).toContain("The high-water mark is still 0");
    expect(t).toContain("gains before it are never paid");
  });
  it("a stale price: says what cannot be computed, that a checkpoint would revert NoPrice, and that exits stay open", async () => {
    const t = text(await render({ stale: true }));
    expect(t).toContain("cannot be computed");
    expect(t).toContain("NoPrice");
    expect(t).toContain("Withdrawals do not need the price and stay open");
    expect(t).toContain("needs a live Chainlink price");
  });
});

describe("fee shares vesting", () => {
  it("shows the amount vesting, its rate, the time to full vest, what is claimable, and the clawback table", async () => {
    const ratio = 987838738713108909n;
    const t = text(
      await render({
        timestamp: 1_000_000n,
        state: { hwm: ratio, unvested: 6_048_000n, vestFrom: 900_000n, vestUntil: 1_504_800n, clawBase: ratio - 4n * 10n ** 16n, clawLevel: ratio + 4n * 10n ** 16n },
      }),
    );
    expect(t).toContain("6,048,000 shares");
    expect(t).toContain("10 shares per second, 864,000 per day");
    expect(t).toContain("5 d 20 h 13 min 20 s"); // 504,800 s to full vest
    expect(t).toContain("Claimable, not paid");
    expect(t).toContain("Clawback exposure");
    expect(t).toContain("all burns");
  });
});

describe("a curator split", () => {
  it("lists each recipient's basis points, shares paid and the next release, and the split's balance", async () => {
    const html = await render({ split: true });
    const t = text(html);
    expect(t).toContain("The curator split: claimable and paid");
    expect(t).toContain("(a curator split)");
    expect(html).toContain('data-testid="split-table"');
    expect(t).toMatch(/0x0+a1 6000 60 .* 420 /i);
    expect(t).toMatch(/0x0+b2 4000 40 .* 280 /i);
    expect(t).toContain("700 shares"); // vested to the split, not yet paid
    expect(t).toContain("Paid out to recipients, ever");
    expect(t).not.toContain("does not match the contract's preview");
  });
});

describe("failures and the other pool", () => {
  it("a failed read is said, with the block the numbers are from", async () => {
    const t = text(await render({}, { readError: "the network did not answer" }));
    expect(t).toContain("The last read failed: the network did not answer");
    expect(t).toContain("numbers below are from block 67,391,224");
  });
  it("keeps the fee words exact: the fee-slots fixture is ten words", () => {
    expect(WORDS.length).toBe(10);
  });
});

describe("what changed in the last read", () => {
  const view = async (id: string) => {
    const { client } = fakeClient();
    const snap = await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    return text(
      renderToStaticMarkup(
        <EarningsView which="routed" onPick={() => undefined} snap={snap} readError={null} lastChange={{ id, block: 67_391_225n, names: ["swaps in the pool", "performance fee accrued"] }} reads={2} />,
      ),
    );
  };
  it("names the block and the numbers that moved, for this pool only", async () => {
    expect(await view(liveId)).toContain("Last change, block 67,391,225: swaps in the pool, performance fee accrued.");
    expect(await view("0xabc")).not.toContain("Last change");
  });
});
