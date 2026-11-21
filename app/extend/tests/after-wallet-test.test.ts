// WHAT THE LIVE WALLET TEST OF 2026-11-21 FOUND (one join, one exit, signed in MetaMask on the ETH/USDC pool of hook 0x2a66...68C8), each
// pinned here so it cannot come back:
//   1. "Your part of the pool" said 41.8746% after the join: the person's shares were read after it, the pool's total before it. True: 29.5152%.
//   2. A wallet error printed "[object Object]": MetaMask's rejections are plain objects, and the page called String() on them.
//   3. Nothing said a wallet request was open, and the button stayed pressable: a second approval was asked and signed for nothing.
//   4. A connected wallet showed "No wallet connected." on every page until Connect was pressed again.
//   5. The exit page spoke in "Token0 (smallest units)" and asked for a raw number of shares.
// And on an iPhone simulator in Safari (no wallet), the same day:
//   6. With an amount typed, the money page's one button was a pale, dead "Check my wallet" that said nothing; the only Connect was a screen
//      above. The exit page's Exit was dead with no reason given. A browser with no wallet was told to "add one", which a phone cannot.

import { getAddress } from "viem";
import { describe, expect, it } from "vitest";
import { WalletLine } from "../components/frame";
import { autoAccount, busyLabel, problemOf } from "../use-account";
import { MoneyPage, leftoverText, partHeld } from "../screens/money";
import { ExitPage, exitAmountsText, exitBlocker, shareOfHolding, sharesForPercent } from "../screens/exit";
import { NO_WALLET } from "../wallet";
import type { Reading } from "../lens";
import { DEPLOYED, NOT_DEPLOYED, draw } from "./helpers";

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
    const amounts = html.slice(html.indexOf("3. Exactly what you get"), html.indexOf("4. Exit"));
    expect(amounts.length).toBeGreaterThan(0);
    expect(amounts).not.toMatch(/Token0|Token1|smallest units/);
    expect(html).not.toMatch(/Token0|Token1/);
  });
});
