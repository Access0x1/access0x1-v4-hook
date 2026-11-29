// WHAT THE LIVE WALLET TEST OF 2026-11-21 FOUND (one join, one exit, signed in MetaMask on the ETH/USDC pool of hook 0x2a66...68C8, the earlier test deployment, replaced 2026-11-28), each
// pinned here so it cannot come back:
//   1. "Your part of the pool" said 41.8746% after the join: the person's shares were read after it, the pool's total before it. True: 29.5152%.
//   2. A wallet error printed "[object Object]": MetaMask's rejections are plain objects, and the page called String() on them.
//   3. Nothing said a wallet request was open, and the button stayed pressable: a second approval was asked and signed for nothing.
//   4. A connected wallet showed "No wallet connected." on every page until Connect was pressed again.
//   5. The exit page spoke in "Token0 (smallest units)" and asked for a raw number of shares.
// And on an iPhone simulator in Safari (no wallet), the same day:
//   6. With an amount typed, the money page's one button was a pale, dead "Check my wallet" that said nothing; the only Connect was a screen
//      above. The exit page's Exit was dead with no reason given. A browser with no wallet was told to "add one", which a phone cannot.
// And the first live easy-sign try, the same day:
//   7. The approval and the join went to MetaMask as one batch and came back "RPC 0x515 Custom eth_sendRawTransaction: gas limit too
//      high". Nothing was sent (nonce 4 latest and pending). Cause, read from the chain: the hook's own guard. The pool's tick was -202204,
//      Chainlink's -202074 (1,655.24 vs 1,676.94 USDC per ETH), 130 ticks apart where this pool lets new money in only within 60
//      (Money.sol _near, PoolPriceOff 0x324591dc). The join could not be simulated, so the wallet had no fee to put on it. The page now
//      says so before anyone presses, and turns the raw wallet text into words.
// And the first join tried on the live site, access0x1.com/hook/money, the same day:
//   8. The page read the pool at block 68424596: tick -201992, Chainlink's -202014, 22 apart (limit 60), so joining was open. Chainlink's ETH
//      price moved before block 68424700 (its tick -202065, 73 apart) while the page kept its first reading, and the button sent the
//      approval and the join to MetaMask, which could not work out the fee: the hook would have refused. Nothing was sent (nonce 7 latest
//      and pending). The page now reads the two rules again at the chain's head at the moment of sending, and sends nothing when they refuse.

import { getAddress } from "viem";
import { describe, expect, it } from "vitest";
import { WalletLine } from "../components/frame";
import { autoAccount, busyLabel, problemOf } from "../use-account";
import { MoneyPage, leftoverText, partHeld } from "../screens/money";
import { ExitPage, exitAmountsText, exitBlocker, shareOfHolding, sharesForPercent } from "../screens/exit";
import { HomeBody } from "../screens/home";
import { NO_WALLET } from "../wallet";
import { joinBlocker, joinBlockerNow, priceGap, sampleView, ticksAsPercent, type PoolView } from "../pool-view";
import type { Reading } from "../lens";
import { DEPLOYED, NOT_DEPLOYED, draw, readOurs } from "./helpers";

const ME = "0x00000000000000000000000000000000000000e1";
const at = <T,>(value: T, block: bigint): Reading<T> => ({ value, unit: "shares", call: "test", block });

function wallet(opts: { accounts: string[]; chain: string }) {
  const asked: string[] = [];
  return {
    asked,
    provider: {
      request: async ({ method }: { method: string }) => {
        asked.push(method);
        if (method === "eth_accounts") return opts.accounts;
        if (method === "eth_chainId") return opts.chain;
        throw new Error(`unexpected ${method}`);
      },
    },
  };
}

describe("4. a wallet that already lets the page see it is found without a prompt", () => {
  it("returns the account on the record's network, and never asks eth_requestAccounts", async () => {
    const w = wallet({ accounts: [ME], chain: "0x515" });
    expect(await autoAccount(w.provider, DEPLOYED)).toBe(getAddress(ME));
    expect(w.asked).not.toContain("eth_requestAccounts");
  });

  it("returns null when the wallet shows no account, or is on another network (Connect then switches it)", async () => {
    expect(await autoAccount(wallet({ accounts: [], chain: "0x515" }).provider, DEPLOYED)).toBeNull();
    expect(await autoAccount(wallet({ accounts: [ME], chain: "0x1" }).provider, DEPLOYED)).toBeNull();
  });

  it("a connected wallet is said once, with no Connect button; an unconnected one gets the button", () => {
    const on = draw(WalletLine, { account: ME, chainName: "Unichain Sepolia", live: true, connect: () => undefined });
    expect(on).toContain("Connected:");
    expect(on).not.toContain("Connect wallet");
    const off = draw(WalletLine, { account: null, chainName: "Unichain Sepolia", live: true, connect: () => undefined });
    expect(off).toContain("No wallet connected.");
    expect(off).toMatch(/<button[^>]*>Connect wallet<\/button>/);
  });
});

describe("2. a wallet's error is said in words, never as [object Object]", () => {
  it("MetaMask's plain-object rejection, an undescribed object, and an Error", () => {
    expect(problemOf({ code: 4001, message: "MetaMask Tx Signature: User denied transaction signature." })).toBe("You declined it in your wallet. Nothing was sent.");
    expect(problemOf({ code: -32603 })).toBe("That did not work.");
    expect(problemOf(new Error("Read your shares first."))).toBe("Read your shares first.");
    for (const e of [{}, { code: 1 }, { data: { x: 1 } }]) expect(problemOf(e)).not.toContain("[object");
  });
});

describe("3. an open request is said, and nothing can be pressed twice", () => {
  it("the button says what it waits for", () => {
    expect(busyLabel("ready")).toBe("Getting your wallet ready…");
    expect(busyLabel("wallet")).toBe("Confirm in your wallet…");
    expect(busyLabel("network")).toBe("Waiting for the network…");
    expect(busyLabel("reading")).toBe("Reading your wallet…");
    expect(busyLabel(null)).toBeNull();
  });
});

describe("1. your part of the pool comes from your shares and the total read at ONE block", () => {
  it("the live join's numbers: 4,187,468,661,788 of 14,187,468,661,788 shares at block 68413414 is 29.5152%, not 41.8746%", () => {
    const part = partHeld({ shares: at(4187468661788n, 68413414n), supply: at(14187468661788n, 68413414n) });
    expect(part).toBe("29.5152%");
    expect(part).not.toBe("41.8746%");
  });

  it("refuses two readings from different blocks", () => {
    expect(() => partHeld({ shares: at(4187468661788n, 68413414n), supply: at(10000000000000n, 68413400n) })).toThrow(/different blocks/);
  });

  it("what an approval left behind is said after a join (the live join left 35,030 of USDC's smallest units approved)", () => {
    const t = leftoverText(35030n, 6, "USDC");
    expect(t).toContain("0.03503 USDC");
    expect(t).toContain("set it back to 0");
    expect(leftoverText(0n, 6, "USDC")).toBeNull();
  });
});

describe("the money page's words", () => {
  const html = draw(MoneyPage, { rec: NOT_DEPLOYED });
  it("is called Put money in, says a join needs a live price from Chainlink in words, and keeps the builder code out of sight until an amount is typed", () => {
    expect(html).toMatch(/<h1>Put money in<\/h1>/);
    expect(html).toContain("Putting money in needs a live price from Chainlink.");
    expect(html).not.toContain("A JOIN needs");
    expect(html).not.toContain("Builder code");
    expect(html).not.toContain("[object");
  });
});

describe("6. on a phone (iPhone simulator, Safari, no wallet): the next step is always the button, and a disabled button says why", () => {
  it("the money page with no wallet makes its one primary button Connect wallet, pressable, instead of a dead Join far below the only Connect", () => {
    const html = draw(MoneyPage, { rec: DEPLOYED });
    const primaries = html.match(/<button[^>]*data-primary="true"[^>]*>[^<]*<\/button>/g) ?? [];
    expect(primaries.length).toBe(1);
    expect(primaries[0]).toMatch(/>Connect wallet<\/button>$/);
    expect(primaries[0]).not.toContain("disabled");
  });

  it("a browser with no wallet is told what to do on a phone too: open the page in the wallet app's own browser", () => {
    expect(problemOf(new Error(NO_WALLET))).toBe(NO_WALLET);
    expect(NO_WALLET).toMatch(/on a phone, open this page in your wallet app/i);
  });

  it("the exit page says why Exit cannot be pressed yet, one reason at a time, and nothing once it can", () => {
    const base = { live: true, busy: false, account: ME, held: 10n, typed: 5n, previewed: true };
    expect(exitBlocker({ ...base, account: null })).toBe("Connect your wallet first (step 1).");
    expect(exitBlocker({ ...base, held: null })).toBe("Reading your shares…");
    expect(exitBlocker({ ...base, held: 0n })).toBe("This wallet holds no shares of this pool: there is nothing to take out.");
    expect(exitBlocker({ ...base, typed: 0n })).toBe("Choose how much to take out (step 2).");
    expect(exitBlocker({ ...base, typed: 11n })).toBe("That is more than you hold: choose a smaller part (step 2).");
    expect(exitBlocker({ ...base, previewed: false })).toBe("Reading exactly what you get (step 3)…");
    expect(exitBlocker(base)).toBeNull();
    // Not deployed: the page shows a sample and its own banner says why; no reason line about a wallet.
    expect(exitBlocker({ ...base, live: false, account: null })).toBeNull();
    // While a request is open the button itself says what it waits for: no second sentence, even where one would otherwise show.
    expect(exitBlocker({ ...base, account: null, busy: true })).toBeNull();
    expect(exitBlocker({ ...base, previewed: false, busy: true })).toBeNull();
  });
});

describe("5. the exit page speaks in coins and parts", () => {
  it("a part of what you hold, in whole shares, rounded down; All is every share", () => {
    expect(sharesForPercent(3768721795610n, 10)).toBe(376872179561n);
    expect(sharesForPercent(3768721795610n, 100)).toBe(3768721795610n);
    expect(sharesForPercent(3n, 50)).toBe(1n);
    expect(sharesForPercent(0n, 25)).toBe(0n);
  });

  it("the part chosen is said to the nearest hundredth: pressing 25% of 3,768,721,795,610 shares says 25%, not 24.9999%", () => {
    expect(shareOfHolding(sharesForPercent(3768721795610n, 25), 3768721795610n)).toBe("25%");
    expect(shareOfHolding(1n, 3n)).toBe("33.33%");
    expect(shareOfHolding(5n, 10n)).toBe("50%");
    expect(shareOfHolding(3768721795610n, 3768721795610n)).toBe("100%");
    expect(shareOfHolding(1n, 0n)).toBe("0%");
  });

  it("the live exit's amounts in coins: 98,999,999,999,792 wei and 175,145 of USDC's units", () => {
    const [a, b] = exitAmountsText({ out0: 98999999999792n, out1: 175145n }, { symbol: "ETH", decimals: 18 }, { symbol: "USDC", decimals: 6 });
    expect(a).toBe("0.000098999999999792 ETH");
    expect(b).toBe("0.175145 USDC");
  });

  it("offers parts to choose, and the amounts no longer say Token0 or smallest units (only the terminal line does: cast takes smallest units)", () => {
    const html = draw(ExitPage, { rec: DEPLOYED });
    for (const p of [">25%<", ">50%<", ">75%<", ">All<"]) expect(html).toContain(p);
    // the amounts sit between the part buttons and the note that nothing is sent until Exit (2026-11-29: one panel, no numbered headings)
    const amounts = html.slice(html.indexOf('aria-label="Part of your shares"'), html.indexOf("This page sends nothing until you press Exit"));
    expect(amounts.length).toBeGreaterThan(0);
    expect(amounts).not.toMatch(/Token0|Token1|smallest units/);
    expect(html).not.toMatch(/Token0|Token1/);
  });
});

describe("7. a join the hook would refuse is said before anyone presses (the live easy-sign try of 2026-11-21)", () => {
  // The pool as read live at block 68415453: slot0 tick -202204, Chainlink's square-root price 3244431790938961898597487 (tick -202074),
  // offsetMax 60, ETH (18 decimals) / USDC (6).
  const live = (tick: number, refSqrt: bigint, refTick: number, updatedAgo = 100n): PoolView => {
    const v = sampleView();
    const now = 1795267922n;
    return {
      ...v,
      sample: false,
      now: { ...v.now, value: now },
      settings: { ...v.settings, value: { ...v.settings.value, offsetMax: 60, maxAge: 90000 } },
      slot0: { ...v.slot0, value: { ...v.slot0.value, tick, sqrtPriceX96: 3223368363438787732612495n } },
      ref: { ...v.ref, value: { sqrtPriceX96: refSqrt, updatedAt: now - updatedAgo } },
      refTick,
      token0: { ...v.token0, value: { symbol: "ETH", decimals: 18 } },
      token1: { ...v.token1, value: { symbol: "USDC", decimals: 6 } },
    };
  };
  const REF = 3244431790938961898597487n;

  it("the live pool: 130 ticks from Chainlink where 60 is the limit, so joining is paused, with both prices and the limit in words", () => {
    const v = live(-202204, REF, -202074);
    expect(priceGap(v)).toEqual({ gap: -130, offsetMax: 60, near: false });
    const why = joinBlocker(v);
    expect(why).toContain("Joining is paused");
    // prices with no thousands separators (the owner's rule, 2026-11-23): 1655.24, never 1,655.24
    expect(why).toContain("at 1655.24 USDC");
    expect(why).toContain("at 1676.94 USDC");
    expect(why).not.toMatch(/\d,\d{3}/);
    expect(why).toContain("1.31% apart");
    expect(why).toContain("within 0.60%");
    expect(why).toContain("Leaving is always open");
    // it does not promise that a swap fixes it: a swap past the hook's range leaves the pool one-sided (script/nudge.sh, 2026-11-21)
    expect(why).toContain("as soon as the two prices are that close again");
    expect(why).not.toContain("swap");
  });

  it("the edge is the hook's: 60 ticks either way lets a join in, 61 does not", () => {
    expect(joinBlocker(live(-202134, REF, -202074))).toBeNull();
    expect(joinBlocker(live(-202014, REF, -202074))).toBeNull();
    expect(priceGap(live(-202135, REF, -202074)).near).toBe(false);
    expect(priceGap(live(-202013, REF, -202074)).near).toBe(false);
  });

  it("an old or missing Chainlink price pauses joining too, and says which", () => {
    expect(joinBlocker(live(-202074, REF, -202074, 90001n))).toMatch(/90001 seconds old.*under 90000 seconds/);
    expect(joinBlocker(live(-202074, 0n, -202074))).toMatch(/cannot be read/);
    expect(priceGap({ ...live(-202074, REF, -202074), refTick: null }).near).toBe(false);
  });

  // Found by the build check of 2026-11-21 before the deploy: the front page said "joins are open" from the price's age alone while the money
  // page said "Joining paused" (Chainlink at 1,677.54, the pool at 1,690.74, 78 ticks apart). The front page reads the same rule now.
  it("the front page says what the money page says: paused when the pool is too far from Chainlink, open only when a join is let in", () => {
    const far = draw(HomeBody, { view: live(-202204, REF, -202074) });
    expect(far).toContain("Joining is");
    expect(far).toContain("Paused");
    expect(far).toContain("1.31% from Chainlink");
    expect(far).not.toContain("joins are open");
    const near = draw(HomeBody, { view: live(-202074, REF, -202074) });
    expect(near).toContain("Open");
    expect(near).not.toContain("Paused");
    const old = draw(HomeBody, { view: live(-202074, REF, -202074, 90001n) });
    expect(old).toContain("Paused");
    expect(old).toContain("too old");
  });

  it("the money page's one button is dead while the hook would refuse, and says why under it", () => {
    const src = readOurs("screens/money.tsx");
    expect(src).toMatch(/const blocked = view && !view\.sample \? joinBlocker\(view, rec\.swapRouter\) : null;/);
    expect(src).toMatch(/disabled=\{needsWallet \? busy : [^}]*blocked !== null/);
    expect(src).toMatch(/\{blocked && !needsWallet && <p className="hint">\{blocked\}<\/p>\}/);
  });

  it("a tick distance reads as a price difference", () => {
    expect(ticksAsPercent(60)).toBe("0.60");
    expect(ticksAsPercent(-130)).toBe("1.31");
    expect(ticksAsPercent(0)).toBe("0.00");
  });

  it("the wallet's raw refusal is said in words, and the hook's own refusal by name when the wallet passes it on", () => {
    expect(problemOf({ code: -32603, message: "RPC 0x515 Custom eth_sendRawTransaction: gas limit too high" })).toBe(
      "Your wallet could not work out the network fee, which means the network would refuse this as it stands. Nothing was sent.",
    );
    expect(problemOf({ code: 3, message: "execution reverted", data: "0x324591dc" })).toMatch(/too far from Chainlink's/);
    expect(problemOf(new Error("execution reverted: 0x324591dc"))).toMatch(/too far from Chainlink's/);
    // A person's own no is still a no, whatever else the message says.
    expect(problemOf({ code: 4001, message: "User denied transaction signature. gas limit too high" })).toBe("You declined it in your wallet. Nothing was sent.");
  });
});

describe("8. a join is checked again at the chain's head when it is sent (the first join on access0x1.com/hook, 2026-11-21)", () => {
  // The two readings of that day, at blocks 68424596 and 68424700: the pool at tick -201992 both times, Chainlink at -202014, then -202065.
  const REF = 3244431790938961898597487n;
  const read = (tick: number, refTick: number, sample = false): PoolView => {
    const v = sampleView();
    const now = 1795276976n;
    return {
      ...v,
      sample,
      now: { ...v.now, value: now },
      settings: { ...v.settings, value: { ...v.settings.value, offsetMax: 60, maxAge: 172800 } },
      slot0: { ...v.slot0, value: { ...v.slot0.value, tick } },
      ref: { ...v.ref, value: { sqrtPriceX96: REF, updatedAt: now - 7606n } },
      refTick,
      token0: { ...v.token0, value: { symbol: "ETH", decimals: 18 } },
      token1: { ...v.token1, value: { symbol: "USDC", decimals: 6 } },
    };
  };

  it("a fresh reading 73 ticks apart refuses, 22 apart lets the join through, and the sample never blocks", async () => {
    const at596 = await joinBlockerNow(DEPLOYED, 0, async () => read(-201992, -202014));
    expect(at596.blocked).toBeNull();
    const at700 = await joinBlockerNow(DEPLOYED, 0, async () => read(-201992, -202065));
    expect(at700.view.refTick).toBe(-202065);
    expect(at700.blocked).toContain("Joining is paused");
    expect(at700.blocked).toContain("Leaving is always open");
    expect((await joinBlockerNow(DEPLOYED, 0, async () => read(-201992, -202065, true))).blocked).toBeNull();
  });

  it("the money page asks the chain again before the wallet is asked for anything, batched or alone, and sends nothing when it refuses", () => {
    const src = readOurs("screens/money.tsx");
    const primary = src.slice(src.indexOf("const primary = run("), src.indexOf("const label: Record<"));
    // one path for every call (2026-11-21): the fresh reading, then the calls built from it, then the try against the chain,
    // and only then the wallet, batched or one call at a time
    const check = primary.indexOf("const now = await mayJoin();");
    expect(check).toBeGreaterThan(-1);
    for (const later of ["joinItems(", "rehearseCalls(", "sendOurBatch(", "sendOurCall("]) {
      expect(primary.indexOf(later), later).toBeGreaterThan(check);
    }
    expect(primary.indexOf("rehearseCalls(")).toBeLessThan(primary.indexOf("sendOurBatch("));
    expect(primary.indexOf("rehearseCalls(")).toBeLessThan(primary.indexOf("sendOurCall("));
    expect(primary).toContain("planJoin(now.view, side, amount, fresh)");
    // the pre-flight's verdict stops the send: a refusal throws before the wallet is asked (preflightStop is tested in restore.test.ts)
    expect(primary).toMatch(/const stop = preflightStop\(tried, steps\);\s*if \(stop\) \{\s*refresh\(\);\s*throw new Error\(stop\);\s*\}/);
    expect(primary.indexOf("preflightStop(")).toBeLessThan(primary.indexOf("sendOurBatch("));
    expect(src).toMatch(/const mayJoin = async \(\) => \{[\s\S]*?joinBlockerNow\(rec, index\)[\s\S]*?Nothing was sent\.[\s\S]*?return now;[\s\S]*?\};/);
  });
});
