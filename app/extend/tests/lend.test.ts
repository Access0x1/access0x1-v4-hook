// LEND AND BRING (the testnets): the StockLend calls the page builds, the check every one passes (calls.ts assertLendCall), the record
// script/lend-record.py wrote, and the money (lend.ts) against StockLend's own formulas, worked by hand here. Nothing here reads a chain or
// asks a wallet.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { encodeFunctionData, getAddress, toEventSelector, toFunctionSelector, type AbiEvent, type AbiFunction, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import raw from "../../deployment.json";
import { assertLendCall, buildLendApprove, buildLendCall, CALLS, ERC20_ABI, LEND_CALLS, NotOurCall, STOCK_LEND_ABI, STOCK_STARTER_ABI, LENDER_POT_ABI, assertBorrowCall } from "../calls";
import { lend, parseLend, type LendRecord } from "../deployment";
import { bringSteps, exitSteps, floorOf, idleWords, lendRefusalWords, lendSteps, percentOf, repaySteps, sharesForAmount, valueOfShares, VIRTUAL, withdrawSteps, ZERO, newestOnly } from "../lend";
import { navOf } from "../components/site";
import { mandate, draw, parseBorrow } from "../deployment";

const recs = parseLend((raw as { lend: unknown }).lend);
const sep = recs.find((r) => r.chainId === 11155111)!;
const rht = recs.find((r) => r.chainId === 46630)!;
const ME = getAddress("0x1111111111111111111111111111111111111111");
const OTHER = getAddress("0x2222222222222222222222222222222222222222");
const refuses = (rec: LendRecord, call: { to: string; data: Hex; value?: bigint }, ctx: Parameters<typeof assertLendCall>[2] = { from: ME }) =>
  expect(() => assertLendCall(rec, call, ctx)).toThrow(NotOurCall);
const DEADLINE = 2_000_000_000n;

describe("the lend record", () => {
  it("is the record script/lend-record.py wrote: StockLend on Sepolia and Robinhood Chain testnet, the same kit addresses on both", () => {
    expect(recs.map((r) => r.chainId).sort((a, b) => a - b)).toEqual([4663, 46630, 11155111]);
    expect(lend.map((r) => r.chainId)).toEqual(recs.map((r) => r.chainId));
    expect(sep.stockLend).toBe(getAddress("0x259A48542CFC0A2a33C517c728844c07b0D8f5Cd"));
    expect(rht.stockLend).toBe(getAddress("0x8b181c9505ee6fC56f613F99dbc08E0c8585eDD3"));
    for (const r of recs) {
      expect(r.hook).toBe(getAddress("0x0e35514B94E46FBd75Db57606173f72B3E0628c8"));
      expect(r.gate).toBe(getAddress("0x9a087eFd1fec79aF1E41F22BAA57967F5d095CeE"));
      expect(r.usdg.symbol).toBe("USDG");
      expect(r.usdg.decimals).toBe(6);
      expect(r.coins.length).toBeGreaterThan(0);
      expect(r.coins.some((c) => c.address === ZERO)).toBe(true); // ETH routes to USDG on both
      for (const p of r.pools) expect(p.stock.address).not.toBe(ZERO); // BRING takes a token
    }
    // the pools opened 11-30 (docs/TESTNET-E2E.md E1b, E2b)
    expect(sep.pools.map((p) => p.id.slice(0, 10))).toEqual(["0x9784f321", "0xaf6c17cf"]);
    expect(rht.pools.map((p) => [p.stock.symbol, p.id.slice(0, 10)])).toEqual([["TSLA", "0xcf2df7f5"]]);
  });

  it("refuses a record that is not one of the two testnets, names a chain twice, lists USDG as a coin, or lets BRING take ETH", () => {
    const one = (raw as { lend: Record<string, unknown>[] }).lend[0]!;
    expect(() => parseLend([{ ...one, chainId: 1 }])).toThrow(/Sepolia/);
    expect(() => parseLend([one, one])).toThrow(/twice/);
    expect(() => parseLend([{ ...one, coins: [one.usdg] }])).toThrow(/USDG itself/);
    const pools = one.pools as { stock: Record<string, unknown> }[];
    expect(() => parseLend([{ ...one, pools: [{ ...pools[0], stock: { ...pools[0]!.stock, address: ZERO } }] }])).toThrow();
    expect(() => parseLend([{ ...one, rpcUrls: ["http://plain"] }])).toThrow(/https/);
    expect(parseLend(undefined)).toEqual([]);
  });

  it("the menu names the page while a lend record exists", () => {
    expect(navOf(mandate, draw, parseBorrow(undefined)).some((l) => l.href.endsWith("/lend/"))).toBe(lend.length > 0);
  });
});

describe("the calls table", () => {
  it("lists every StockLend call with the selector of its signature and the ABI's", () => {
    for (const n of LEND_CALLS) {
      const e = CALLS.find((c) => c.name === n)!;
      expect(e, n).toBeTruthy();
      expect(e.page).toBe("lend");
      expect(toFunctionSelector(e.signature)).toBe(e.selector);
      const fn = { lendUsdg: "lend", lendWith: "lendWith", withdrawLend: "withdraw", startPool: "start", bring: "bring", repayLoan: "repay", exitLoan: "exit", stakeLend: "stake", unstakeLend: "withdraw", claimStake: "claim", splitPot: "split" }[n];
      const abi = n === "startPool" ? STOCK_STARTER_ABI : ["stakeLend", "unstakeLend", "claimStake", "splitPot"].includes(n) ? LENDER_POT_ABI : STOCK_LEND_ABI;
      const abiFn = (abi as readonly { type: string; name?: string }[]).find((x) => x.type === "function" && x.name === fn)!;
      expect(toFunctionSelector(abiFn as never)).toBe(e.selector);
    }
  });
});

describe("the builders, checked by assertLendCall", () => {
  const pool = rht.pools[0]!;
  const eth = rht.coins.find((c) => c.address === ZERO)!;
  const tsla = rht.coins.find((c) => c.symbol === "TSLA")!;
  const built = {
    lendUsdg: buildLendCall(rht, { name: "lendUsdg", amount: 5_000_000n }, ME, null),
    lendWithEth: buildLendCall(rht, { name: "lendWith", coin: eth.address, amount: 10n ** 15n, minUsdg: 1_000_000n, deadline: DEADLINE }, ME, null),
    lendWithTsla: buildLendCall(rht, { name: "lendWith", coin: tsla.address, amount: 10n ** 16n, minUsdg: 1_000_000n, deadline: DEADLINE }, ME, null),
    withdraw: buildLendCall(rht, { name: "withdrawLend", shares: 123n }, ME, null),
    bring: buildLendCall(rht, { name: "bring", pool, stockIn: 10n ** 16n, maxBorrow: 2_000_000n, minShares: 7n, deadline: DEADLINE }, ME, null),
    repay: buildLendCall(rht, { name: "repayLoan", id: 1n, amount: 1_000_000n }, ME, null),
    exit: buildLendCall(rht, { name: "exitLoan", id: 1n, min0: 1n, min1: 2n, deadline: DEADLINE }, ME, null),
  };

  it("every call the page builds passes, to the record's StockLend, and only LEND WITH ETH carries a value (exactly its amount)", () => {
    for (const [k, c] of Object.entries(built)) {
      expect(c.to, k).toBe(rht.stockLend);
      expect(assertLendCall(rht, c, { from: ME }).name).toBe(c.name);
      expect(c.value).toBe(k === "lendWithEth" ? 10n ** 15n : 0n);
    }
  });

  it("an approval passes only with its call, for the coin it takes, StockLend as spender, the exact amount", () => {
    const usdgOk = buildLendApprove(rht, rht.usdg.address, 5_000_000n, null);
    expect(assertLendCall(rht, usdgOk, { from: ME, forCall: built.lendUsdg }).name).toBe("approve");
    expect(assertLendCall(rht, buildLendApprove(rht, pool.stock.address, 10n ** 16n, null), { from: ME, forCall: built.bring }).name).toBe("approve");
    expect(assertLendCall(rht, buildLendApprove(rht, tsla.address, 10n ** 16n, null), { from: ME, forCall: built.lendWithTsla }).name).toBe("approve");
    refuses(rht, usdgOk); // alone
    refuses(rht, buildLendApprove(rht, rht.usdg.address, 5_000_001n, null), { from: ME, forCall: built.lendUsdg }); // one unit more
    refuses(rht, buildLendApprove(rht, tsla.address, 5_000_000n, null), { from: ME, forCall: built.lendUsdg }); // the wrong coin
    refuses(rht, buildLendApprove(rht, rht.usdg.address, 10n ** 15n, null), { from: ME, forCall: built.lendWithEth }); // ETH needs none
    refuses(rht, buildLendApprove(rht, rht.usdg.address, 1n, null), { from: ME, forCall: built.withdraw }); // takes nothing
    const otherSpender = { to: rht.usdg.address, data: encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [OTHER, 5_000_000n] }) };
    refuses(rht, otherSpender, { from: ME, forCall: built.lendUsdg });
  });

  it("refuses another target, another network's record, a value where none belongs, a wrong ETH value, someone else's account", () => {
    refuses(rht, { ...built.lendUsdg, to: OTHER });
    refuses(rht, { ...built.lendUsdg, value: 1n });
    refuses(rht, { ...built.lendWithEth, value: 10n ** 15n - 1n });
    refuses(rht, { ...built.lendWithEth, value: 0n });
    refuses(rht, built.lendUsdg, { from: OTHER }); // lends for ME, sent from OTHER
    refuses(rht, built.withdraw, { from: OTHER });
    // a Sepolia call is not a Robinhood testnet call: StockLend's address differs, so the target check refuses it
    const onSep = buildLendCall(sep, { name: "lendUsdg", amount: 1n }, ME, null);
    refuses(rht, onSep);
    // and the Borrow page's checker refuses every Lend call
    expect(() => assertBorrowCall(parseBorrow(undefined), built.lendUsdg, { from: ME })).toThrow();
  });

  it("refuses a coin or pool the record does not list, a zero amount or a zero minimum, and trailing bytes", () => {
    const stranger = getAddress("0x3333333333333333333333333333333333333333");
    refuses(rht, { to: rht.stockLend, data: encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "lendWith", args: [stranger, 1n, 1n, ME, DEADLINE] }) });
    refuses(rht, { to: rht.stockLend, data: encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "lendWith", args: [tsla.address, 1n, 0n, ME, DEADLINE] }) });
    refuses(rht, { to: rht.stockLend, data: encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "lend", args: [0n, ME] }) });
    const badKey = { ...pool.key, fee: 3000, hooks: rht.hook };
    refuses(rht, { to: rht.stockLend, data: encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "bring", args: [badKey, 1n, 0n, 1n, DEADLINE] }) });
    refuses(rht, { to: rht.stockLend, data: encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "bring", args: [{ ...pool.key, hooks: rht.hook }, 1n, 0n, 0n, DEADLINE] }) });
    refuses(rht, { ...built.repay, data: `${built.repay.data}00` as Hex });
    refuses(rht, { to: rht.stockLend, data: "0xdeadbeef" });
  });
});

describe("the steps for one press", () => {
  const pool = sep.pools[0]!;
  it("LEND USDG: approval first when short, none when enough; LEND WITH ETH: one call with its value", () => {
    expect(lendSteps(sep, ME, { coin: sep.usdg.address, amount: 5n, allowance: 0n, minUsdg: 0n, deadline: DEADLINE }).map((s) => s.call.name)).toEqual(["approve", "lendUsdg"]);
    expect(lendSteps(sep, ME, { coin: sep.usdg.address, amount: 5n, allowance: 5n, minUsdg: 0n, deadline: DEADLINE }).map((s) => s.call.name)).toEqual(["lendUsdg"]);
    const eth = lendSteps(sep, ME, { coin: ZERO, amount: 9n, allowance: 0n, minUsdg: 3n, deadline: DEADLINE });
    expect(eth.map((s) => [s.call.name, s.call.value])).toEqual([["lendWith", 9n]]);
    expect(lendSteps(sep, ME, { coin: ZERO, amount: 0n, allowance: 0n, minUsdg: 3n, deadline: DEADLINE })).toEqual([]);
  });
  it("every step of every list passes the checker, approvals with the call they go with", () => {
    const lists = [
      lendSteps(sep, ME, { coin: sep.coins[0]!.address, amount: 7n, allowance: 0n, minUsdg: 1n, deadline: DEADLINE }),
      withdrawSteps(sep, ME, 3n),
      bringSteps(sep, ME, { pool, stockIn: 11n, maxBorrow: 4n, minShares: 2n, allowance: 0n, deadline: DEADLINE }),
      repaySteps(sep, ME, { id: 2n, amount: 6n, allowance: 0n }),
      exitSteps(sep, ME, { id: 2n, min0: 1n, min1: 1n, deadline: DEADLINE }),
    ];
    for (const steps of lists) for (const s of steps) expect(() => assertLendCall(sep, s.call, { from: ME, ...s.ctx })).not.toThrow();
  });
});

describe("the money, StockLend's formulas worked by hand", () => {
  it("a share is worth (totalAssets + 1) / (totalSupply + 1e6), rounded down", () => {
    expect(VIRTUAL).toBe(1_000_000n);
    // an empty pot: 1 USDG raw (1e6) buys 1e6 * (0 + 1e6) / (0 + 1) = 1e12 shares; those are worth 1e12 * 1000001 / (1e12 + 1e6)
    expect(valueOfShares(10n ** 12n, 1_000_000n, 10n ** 12n)).toBe((10n ** 12n * 1_000_001n) / (10n ** 12n + 10n ** 6n));
    expect(valueOfShares(0n, 5n, 5n)).toBe(0n);
  });
  it("a withdrawal burns the fewest shares that pay at least the amount, never more than held", () => {
    const ta = 1_000_000n;
    const ts = 10n ** 12n;
    const s = sharesForAmount(500_000n, ta, ts, ts);
    expect(valueOfShares(s, ta, ts)).toBeGreaterThanOrEqual(500_000n);
    expect(valueOfShares(s - 1n, ta, ts)).toBeLessThan(500_000n);
    expect(sharesForAmount(10n ** 9n, ta, ts, 77n)).toBe(77n);
    expect(sharesForAmount(0n, ta, ts, ts)).toBe(0n);
  });
  it("a read that started before a network switch never lands after it (Chrome e2e 11-30: Sepolia's lists showed Robinhood's pot and wallet)", async () => {
    const guard = newestOnly();
    const shown: string[] = [];
    let finishOld!: () => void;
    const slow = new Promise<void>((r) => (finishOld = r));
    const read = async (net: string, wait: Promise<void>) => {
      const ticket = guard.begin();
      await wait;
      if (guard.current(ticket)) shown.push(net);
    };
    const old = read("robinhood", slow); // started on the first network
    await read("sepolia", Promise.resolve()); // the switch starts a new read, which answers first
    finishOld(); // the first network's read answers last
    await old;
    expect(shown).toEqual(["sepolia"]);
  });
  it("taking all the shares are worth burns every share, leaving none behind (Robinhood testnet 11-30, block 159634278)", () => {
    // the pot as read on chain before the e2e withdrawal: rounding the amount back up to shares left 999998 shares behind
    const ta = 20_000_022n;
    const ts = 20_000_001_999_998n;
    const held = 20_000_000_000_000n;
    const all = valueOfShares(held, ta, ts);
    expect(all).toBe(20_000_019n);
    expect(sharesForAmount(all, ta, ts, held)).toBe(held);
    // less than all still burns the fewest shares that pay it
    expect(sharesForAmount(all - 1n, ta, ts, held)).toBeLessThan(held);
  });
  it("the minimum is half a percent under what the rehearsal got; a rate prints with two decimals", () => {
    expect(floorOf(1_000_000n)).toBe(995_000n);
    expect(floorOf(199n)).toBe(199n);
    expect(percentOf(6000n)).toBe("60.00%");
    expect(percentOf(205n)).toBe("2.05%");
  });
  it("names StockLend's own errors in words", () => {
    // errors encode like a function with no arguments: the selector alone
    const data = (name: string) => toFunctionSelector(`${name}()`) as Hex;
    expect(lendRefusalWords({ ok: false, index: 0, revert: data("ShortCash"), message: "" })).toMatch(/cash/);
    expect(lendRefusalWords({ ok: false, index: 0, revert: data("TooMuchDebt"), message: "" })).toMatch(/borrow less/);
    expect(lendRefusalWords({ ok: false, index: 0, revert: data("NoPrice"), message: "" })).toMatch(/Chainlink/);
    expect(lendRefusalWords({ ok: false, index: 0, revert: null, message: "something else" })).toMatch(/something else/);
  });
  it("every function, event and error of the page's StockLend ABI is in forge's own build of src/helpers/StockLend.sol, with the same signature", () => {
    const forge = (JSON.parse(readFileSync(join(process.cwd(), "..", ".forge", "out", "StockLend.sol", "StockLend.json"), "utf8")) as { abi: (AbiFunction | AbiEvent | { type: "error"; name: string; inputs: { type: string }[] })[] }).abi;
    const key = (x: { type: string }) =>
      x.type === "event" ? `e:${toEventSelector(x as AbiEvent)}` : x.type === "function" || x.type === "error" ? `${x.type[0]}:${toFunctionSelector(x as AbiFunction)}` : "";
    const built = new Set(forge.map(key));
    const ours = STOCK_LEND_ABI.map(key).filter(Boolean);
    expect(ours.length).toBeGreaterThan(20);
    for (const k of ours) expect(built.has(k), k).toBe(true);
  });
});

// 2026-12-05, the owner on Robinhood Chain with 0 USDG: "i just selected lend ... and i dont see anything. or conformation." The button was
// grey and nothing said why. Every grey Lend, Bring and Withdraw now carries its reason.
describe("a grey button always says why", () => {
  const rh = { symbol: "USDG", chainName: "Robinhood Chain" };
  it("an empty wallet is named, with what to do instead", () => {
    expect(idleWords({ act: "lend", ...rh, held: 0n, typed: 0n })).toBe('Your wallet holds no USDG on Robinhood Chain. Pick a coin you hold under "With", or move USDG to this wallet first.');
    expect(idleWords({ act: "bring", symbol: "NVDA", chainName: "Robinhood Chain", held: 0n, typed: 0n })).toBe("Your wallet holds no NVDA on Robinhood Chain: move some to this wallet first.");
    expect(idleWords({ act: "withdraw", ...rh, held: 0n, typed: 0n })).toBe("You have nothing lent in this pot to take back.");
  });
  it("with coins and no amount, it asks for the amount", () => {
    expect(idleWords({ act: "lend", ...rh, held: 5n, typed: 0n })).toBe("Type how much USDG to lend.");
    expect(idleWords({ act: "bring", symbol: "NVDA", chainName: "Robinhood Chain", held: 5n, typed: 0n })).toBe("Type how much NVDA to bring.");
    expect(idleWords({ act: "withdraw", ...rh, held: 5n, typed: 0n })).toBe('Type how much USDG to take out, or press "All I can take now".');
  });
  it("says nothing once an amount is typed, or before the wallet is read", () => {
    expect(idleWords({ act: "lend", ...rh, held: 0n, typed: 1n })).toBeNull();
    expect(idleWords({ act: "lend", ...rh, held: null, typed: 0n })).toBeNull();
  });
  it("the lend screen shows each reason under its button", () => {
    const screen = readFileSync(join(__dirname, "../screens/lend.tsx"), "utf8");
    for (const v of ["lendIdle", "bringIdle", "outIdle"]) expect(screen).toContain(`{${v} && <p className="hint">{${v}}</p>}`);
    expect(screen).toContain("{!account && <p className=\"hint\">Connect a wallet on {rec.chainName} to bring a token.</p>}");
  });

  it("each action says why, in one line under its heading (owner: people need to know why they are doing it)", () => {
    const screen = readFileSync(join(__dirname, "../screens/lend.tsx"), "utf8");
    for (const h of ["Lender: lend dollars", "Holder: bring a token, borrow against it", "Lender: take dollars back"])
      expect(screen).toMatch(new RegExp(`<h2>${h}</h2>\\s*<p className="muted">Why: [^<]{20,140}</p>`));
  });
});

describe("START on Robinhood Chain: StockStarter opens a stock's pool with its first deposit", () => {
  const main = recs.find((r) => r.chainId === 4663)!;
  const tsla = main.pools.find((p) => p.stock.symbol === "TSLA")!;
  const start = buildLendCall(main, { name: "startPool", pool: tsla, tokenIn: tsla.stock.address, amount: 500_000_000_000_000n, minShares: 1n, deadline: DEADLINE }, ME, null);
  it("the record names the starter, and every stock's pool is listed whether open or not", () => {
    expect(main.starter).toBe(getAddress("0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E"));
    expect(main.pools.length).toBeGreaterThanOrEqual(27);
    for (const r of recs.filter((x) => x.chainId !== 4663)) expect(r.starter).toBeNull();
  });
  it("goes to the starter, for the stock in the record, paid in that stock or USDG, its shares to the caller", () => {
    expect(start.to).toBe(main.starter);
    expect(assertLendCall(main, start, { from: ME }).name).toBe("startPool");
    refuses(main, { ...start, to: main.stockLend });
    refuses(main, start, { from: OTHER });
    const usdgIn = buildLendCall(main, { name: "startPool", pool: tsla, tokenIn: main.usdg.address, amount: 1_000_000n, minShares: 1n, deadline: DEADLINE }, ME, null);
    expect(assertLendCall(main, usdgIn, { from: ME }).name).toBe("startPool");
    const other = main.coins.find((c) => c.symbol === "NVDA")!;
    const swapIn = buildLendCall(main, { name: "startPool", pool: tsla, tokenIn: other.address, amount: 1n, minShares: 1n, deadline: DEADLINE }, ME, null);
    expect(assertLendCall(main, swapIn, { from: ME }).name).toBe("startPool"); // any token the gate routes: people pay with what they hold
    const eth = buildLendCall(main, { name: "startPool", pool: tsla, tokenIn: ZERO, amount: 1n, minShares: 1n, deadline: DEADLINE }, ME, null);
    refuses(main, eth); // never ETH: StockStarter refuses it (NativeIn)
    const stray = buildLendCall(main, { name: "startPool", pool: tsla, tokenIn: getAddress("0x3333333333333333333333333333333333333333"), amount: 1n, minShares: 1n, deadline: DEADLINE }, ME, null);
    refuses(main, stray);
  });
  it("its approval names the starter as spender for exactly the amount, never StockLend", () => {
    const good = buildLendApprove(main, tsla.stock.address, 500_000_000_000_000n, null, main.starter!);
    expect(assertLendCall(main, good, { from: ME, forCall: start }).name).toBe("approve");
    refuses(main, buildLendApprove(main, tsla.stock.address, 500_000_000_000_000n, null), { from: ME, forCall: start });
    refuses(main, buildLendApprove(main, tsla.stock.address, 500_000_000_000_001n, null, main.starter!), { from: ME, forCall: start });
  });
});

describe("STAKE in the LenderPot: the verified humans' tenth of the interest fee", () => {
  const main = recs.find((r) => r.chainId === 4663)!;
  const stake = buildLendCall(main, { name: "stakeLend", shares: 5n }, ME, null);
  it("goes to the record's LenderPot, its approval of lend shares names the pot for exactly the amount", () => {
    expect(stake.to).toBe(main.lenderPot);
    expect(assertLendCall(main, stake, { from: ME }).name).toBe("stakeLend");
    refuses(main, { ...stake, to: main.stockLend });
    const ok = buildLendApprove(main, main.stockLend, 5n, null, main.lenderPot);
    expect(assertLendCall(main, ok, { from: ME, forCall: stake }).name).toBe("approve");
    refuses(main, buildLendApprove(main, main.stockLend, 5n, null), { from: ME, forCall: stake });
    refuses(main, buildLendApprove(main, main.usdg.address, 5n, null, main.lenderPot), { from: ME, forCall: stake });
  });
  it("unstake, claim and split go to the pot and carry no value", () => {
    for (const a of [{ name: "unstakeLend", shares: 1n }, { name: "claimStake" }, { name: "splitPot" }] as const) {
      const c = buildLendCall(main, a, ME, null);
      expect(c.to).toBe(main.lenderPot);
      expect(assertLendCall(main, c, { from: ME }).name).toBe(a.name);
      refuses(main, { ...c, value: 1n });
    }
  });
});
