// The network switch: the pick (URL, then memory, else test), each main network's record equal to the repository's deploy record, every
// link naming its network, and the words of each surface for a main network and for test, all from the outside.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createElement } from "react";
import { getAddress } from "viem";
import { afterEach, describe, expect, it, vi } from "vitest";
import { currentNet, hrefFor, pickNet, withNet } from "../net";
import { NETWORKS, NET, NETWORK, borrow, draw as drawRecord, isTestChain, lend, recordFor, parseRecord, stocks } from "../deployment";
import { CIRCLE_TEST_USDC, coinWords } from "../coins";
import { OfferCard } from "../components/offer-card";
import { contentPolicy, footerWords, ownNetPage, pageFooterWords, shareLinks } from "../components/site";
import { offerOf } from "../screens/home";
import { FirstActions, PageFrame, TEST_WORDS, netWords } from "../components/frame";
import { NetSwitch, NetSwitchView } from "../components/net-switch";
import { NetA } from "../components/net-link";
import { SiteMenu } from "../components/site-menu";
import { freeCoinLinks } from "../components/step-tracker";
import { ONE_WALLET_WORDS, claimNeedsLedger, heldNetwork, testWalletWords, walletWordsFor } from "../components/world-verify";
import { forkFor } from "../lens";
import { joinedLink, shortWords } from "../screens/money";
import { zeroNote } from "../screens/exit";
import { postOf, testNote } from "../screens/share";
import { draw, readOurs, renderToStaticMarkup, stripComments } from "./helpers";
import { build, MAINS } from "../scripts/build-networks.mjs";

const repo = join(__dirname, "..", "..", "..");
const dep = (id: number) => JSON.parse(readFileSync(join(repo, "deployments", `${id}.mandate.json`), "utf8"));

describe("the pick", () => {
  it("is test by default (no URL, nothing remembered), and while the pages are built", () => {
    expect(pickNet("", null)).toBe("test");
    expect(NET).toBe("test");
    expect(NETWORK.chainId).toBe(1301);
  });
  it("?net=base picks Base 8453", () => {
    expect(pickNet("?net=base", null)).toBe("base");
    expect(NETWORKS[pickNet("?net=base", null)].chainId).toBe(8453);
    expect(NETWORKS[pickNet("?net=unichain", null)].chainId).toBe(130);
    expect(NETWORKS[pickNet("?net=ethereum", null)].chainId).toBe(1);
  });
  it("an unknown value picks test, in the URL and in memory", () => {
    expect(pickNet("?net=mainnet", "base")).toBe("test");
    expect(pickNet("?net=", "base")).toBe("test");
    expect(pickNet("", "solana")).toBe("test");
  });
  it("the URL wins over memory; memory is used when the URL says nothing", () => {
    expect(pickNet("?net=test", "base")).toBe("test");
    expect(pickNet("?x=1", "ethereum")).toBe("ethereum");
  });
  it("hrefFor keeps the path, the rest of the query and the #part", () => {
    expect(hrefFor("base", { pathname: "/hook/join/", search: "?pool=1" })).toBe("/hook/join/?pool=1&net=base");
    expect(hrefFor("test", { pathname: "/hook/money/", search: "?net=base&pool=1", hash: "#coins" })).toBe("/hook/money/?pool=1&net=test#coins");
  });
});

describe("each main network's record", () => {
  const generated = JSON.parse(readFileSync(join(__dirname, "..", "main-networks.json"), "utf8"));
  it("main-networks.json is what the script builds from deployments/*.mandate.json", () => {
    expect(generated).toEqual(build());
  });
  for (const m of MAINS as { key: "base" | "unichain" | "ethereum"; chainId: number }[]) {
    it(`${m.key}: addresses equal deployments/${m.chainId}.mandate.json`, () => {
      const d = dep(m.chainId);
      const r = recordFor(m.key);
      expect(r.chainId).toBe(m.chainId);
      expect(r.hook).toBe(getAddress(d.hook));
      expect(r.priceSource).toBe(getAddress(d.source));
      expect(r.pot).toBe(getAddress(d.pot));
      expect(r.humanCheck).toBe(getAddress(d.human.humanCheck));
      expect(r.badges).toBe(getAddress(d.human.badges));
      expect(r.privateSwap).toBe(d.privateSwap ? getAddress(d.privateSwap) : null);
      expect(r.pools[0].id).toBe(d.pool.poolId);
      expect(r.pools[0].key.currency1).toBe(getAddress(d.pool.currency1));
      expect(r.pools[0].key.fee).toBe(Number(d.pool.fee));
      expect(r.pools[0].key.tickSpacing).toBe(Number(d.pool.tickSpacing));
      const mandate = d.contracts.find((c: { name: string }) => c.name === "Mandate");
      expect(r.poolManager).toBe(getAddress(`0x${mandate.args.slice(26, 66)}`));
      expect(r.swapRouter).toBeNull();
      expect(r.badgesTest).toBe(false);
      expect(r.lens).toBeNull();
    });
  }
  it("sabotage: one address changed in a copy is caught", () => {
    const copy = structuredClone(generated);
    copy.base.hook = getAddress("0x0e35514B94E46FBd75Db57606173f72B3E0628c9");
    expect(() => expect(copy).toEqual(build())).toThrow();
    const r = parseRecord({ mandate: copy.base });
    expect(r.hook).not.toBe(getAddress(dep(8453).hook));
  });
  it("the test record is unchanged: Unichain Sepolia with its swap router", () => {
    const r = recordFor("test");
    expect(r.chainId).toBe(1301);
    expect(r.swapRouter).not.toBeNull();
  });
});

// Real money says real money: on Base, Unichain and Ethereum no page calls its coins test coins, no link sends a person back to the test
// network, and the content policy lets each network's reads through (the HTML is built once, as the test network, and serves all four).
describe("on a main network the words say real money", () => {
  const base = recordFor("base");

  it("the content policy names every network's reads, not only this load's", () => {
    const connect = contentPolicy("production").split(";").find((d) => d.trim().startsWith("connect-src")) ?? "";
    for (const n of Object.values(NETWORKS)) for (const u of n.rpcUrls) expect(connect).toContain(new URL(u).origin);
  });


  it("the coins on each main network are real money, with no faucet and no 'test'", () => {
    for (const key of ["base", "unichain", "ethereum"] as const) {
      const r = recordFor(key);
      const eth = coinWords("0x0000000000000000000000000000000000000000", "ETH", r);
      expect(eth.what).toContain(`ETH on ${r.chainName}: real money.`);
      expect(eth.get).toEqual([]);
      const usdc = coinWords(r.pools[0].key.currency1, "USDC", r);
      expect(usdc.what).toContain(`USDC on ${r.chainName}, real money`);
      expect(usdc.get).toEqual([]);
      for (const w of [eth.what, usdc.what]) expect(w).not.toMatch(/test|no value|free/i);
    }
    // the test network keeps its faucets
    expect(coinWords("0x0000000000000000000000000000000000000000", "ETH", recordFor("test")).get.length).toBeGreaterThan(0);
  });

  it("the offer card says Real money on Base, and Test pool only on the test network", () => {
    const real = draw(OfferCard, { offer: offerOf(null, base.chainName, isTestChain(base.chainId)) });
    expect(real).toContain("Real money · Base");
    expect(real).toContain("Real money on Base.");
    expect(real).not.toMatch(/test pool|test coins/i);
    const test = draw(OfferCard, { offer: offerOf(null, "Unichain Sepolia", true) });
    expect(test).toContain("Test pool · Unichain Sepolia");
  });

  it("a shared link and its picture say real money on Base, test coins on the test network", () => {
    const real = shareLinks("base");
    const test = shareLinks("test");
    expect(testNote(real[0], "Base", false)).toBe(" Real money, on Base.");
    expect(postOf(real[1], "Base", false).sub).toContain("Real money, on Base.");
    expect(postOf(real[1], "Base", false).link).toBe("https://access0x1.com/hook/exit/?net=base");
    expect(testNote(test[0], "Unichain Sepolia", true)).toBe(" Test coins only, on Unichain Sepolia.");
    expect(postOf(test[0], "Unichain Sepolia", true).link).toBe("https://access0x1.com/hook/money/?net=test");
    expect(testNote(real[2], "Base", false)).toBe("");
  });

  it("the footer names Mandate's pool on the main network with real money, never a test pool", () => {
    for (const key of ["base", "unichain", "ethereum"] as const) {
      const r = recordFor(key);
      const words = footerWords(r, drawRecord, stocks, borrow);
      expect(words).toContain(`Mandate's pool on ${r.chainName}, with real money.`);
      expect(words).not.toContain("test pool");
    }
    expect(footerWords(recordFor("test"), drawRecord, stocks, borrow)).toContain("a test pool on Unichain Sepolia.");
  });
});

describe("every link names its network", () => {
  it("withNet writes ?net= for every pick, test too, replacing a net already there", () => {
    expect(withNet("https://access0x1.com/hook/money/", "test")).toBe("https://access0x1.com/hook/money/?net=test");
    expect(withNet("https://access0x1.com/hook/money/", "base")).toBe("https://access0x1.com/hook/money/?net=base");
    expect(withNet("https://access0x1.com/hook/?net=base", "test")).toBe("https://access0x1.com/hook/?net=test");
    expect(withNet("https://access0x1.com/hook/?net=test", "unichain")).toBe("https://access0x1.com/hook/?net=unichain");
    expect(withNet("/hook/exit/?net=ethereum&pool=1&net=base", "test")).toBe("/hook/exit/?pool=1&net=test");
  });

  it("withNet keeps the rest of the query as written and everything after the first # or ?", () => {
    expect(withNet("https://access0x1.com/hook/?pool=1#coins", "ethereum")).toBe("https://access0x1.com/hook/?pool=1&net=ethereum#coins");
    expect(withNet("https://a/hook/money/?x#a#b", "base")).toBe("https://a/hook/money/?x&net=base#a#b");
    expect(withNet("https://a/hook/?a=1?b=2", "base")).toBe("https://a/hook/?a=1?b=2&net=base");
    expect(withNet("https://a/hook/?q=a%20b", "test")).toBe("https://a/hook/?q=a%20b&net=test");
    expect(withNet("/hook/money/#x?y", "unichain")).toBe("/hook/money/?net=unichain#x?y");
    // a link that only moves on this page stays on it
    expect(withNet("#get-coins", "base")).toBe("#get-coins");
  });

  it("the share links, the offer card and 'Share that you joined' name the network, test as well as Base", () => {
    expect(shareLinks("test").map((l) => l.link)).toEqual(["https://access0x1.com/hook/money/?net=test", "https://access0x1.com/hook/exit/?net=test", "https://access0x1.com/hook/?net=test"]);
    expect(shareLinks("base").map((l) => l.link)).toEqual(["https://access0x1.com/hook/money/?net=base", "https://access0x1.com/hook/exit/?net=base", "https://access0x1.com/hook/?net=base"]);
    expect(offerOf(null, "Base", false, "base").link).toBe("https://access0x1.com/hook/?net=base");
    expect(offerOf(null, "Unichain Sepolia", true, "test").link).toBe("https://access0x1.com/hook/?net=test");
    expect(draw(OfferCard, { offer: offerOf(null, "Base", false, "base") })).toContain('value="https://access0x1.com/hook/?net=base"');
    expect(joinedLink("ethereum")).toBe("https://access0x1.com/hook/?net=ethereum");
    expect(joinedLink("test")).toBe("https://access0x1.com/hook/?net=test");
  });

  it("the menu, the exit link, the first actions and the in-page links name the network: test while the page is built", () => {
    const menu = draw(SiteMenu, { links: [{ href: "/hook/pool/", label: "The pool" }, { href: "/hook/exit/", label: "Withdraw my money", exit: true }] });
    expect(menu).toContain('href="/hook/pool/?net=test"');
    expect(menu).toContain('href="/hook/exit/?net=test"');
    const actions = draw(FirstActions, { primary: { href: "/hook/money/", label: "Put money in" } });
    expect(actions).toContain('href="/hook/money/?net=test"');
    expect(actions).toContain('href="/exit/?net=test"');
    expect(renderToStaticMarkup(createElement(NetA, { href: "/hook/share/" }, "Send it"))).toBe('<a href="/hook/share/?net=test">Send it</a>');
  });
});

describe("the switch marks the pick", () => {
  const loc = { pathname: "/hook/money/", search: "?pool=1", hash: "#coins" };
  const marked = (html: string) => [...html.matchAll(/data-net="(\w+)" aria-current="true"/g)].map((m) => m[1]);

  it("on Base: Base is marked, nothing else, and each link keeps the rest of the query and the #part", () => {
    const html = renderToStaticMarkup(createElement(NetSwitchView, { net: "base", loc }));
    expect(marked(html)).toEqual(["base"]);
    expect(html).toContain('href="/hook/money/?pool=1&amp;net=test#coins"');
    expect(html).toContain('href="/hook/money/?pool=1&amp;net=ethereum#coins"');
  });

  it("on the test network: Test coins is marked", () => {
    expect(marked(renderToStaticMarkup(createElement(NetSwitchView, { net: "test", loc })))).toEqual(["test"]);
  });

  it("before the page runs nothing is marked, never a wrong one", () => {
    expect(marked(renderToStaticMarkup(createElement(NetSwitchView, { net: null, loc: null })))).toEqual([]);
    expect(renderToStaticMarkup(createElement(NetSwitch))).not.toContain("aria-current");
  });
});

describe("currentNet against a window", () => {
  afterEach(() => vi.unstubAllGlobals());
  const stub = (search: string, stored: string | null, opts: { throws?: boolean } = {}) => {
    const saved: Record<string, string> = {};
    const session = {
      getItem: vi.fn(() => {
        if (opts.throws) throw new Error("blocked");
        return stored;
      }),
      setItem: vi.fn((k: string, v: string) => {
        if (opts.throws) throw new Error("blocked");
        saved[k] = v;
      }),
    };
    const local = { getItem: vi.fn(() => null), setItem: vi.fn() };
    vi.stubGlobal("window", { location: { search }, sessionStorage: session, localStorage: local });
    return { session, local, saved };
  };

  it("the URL wins and is remembered for this tab only (sessionStorage, never localStorage)", () => {
    const { saved, local } = stub("?net=base", "ethereum");
    expect(currentNet()).toBe("base");
    expect(saved["mandate.net"]).toBe("base");
    expect(local.setItem).not.toHaveBeenCalled();
    expect(local.getItem).not.toHaveBeenCalled();
  });

  it("with no ?net= the tab's memory is the fallback, and nothing remembered is test", () => {
    stub("", "unichain");
    expect(currentNet()).toBe("unichain");
    vi.unstubAllGlobals();
    stub("?x=1", null);
    expect(currentNet()).toBe("test");
  });

  it("?net=test opens on test coins whatever the tab remembers", () => {
    stub("?net=test", "ethereum");
    expect(currentNet()).toBe("test");
  });

  it("storage that throws changes nothing but the default", () => {
    stub("?net=ethereum", null, { throws: true });
    expect(currentNet()).toBe("ethereum");
    vi.unstubAllGlobals();
    stub("", null, { throws: true });
    expect(currentNet()).toBe("test");
  });
});

describe("the words, for a main network and for test", () => {
  const base = recordFor("base");
  const test = recordFor("test");

  it("netWords says real money on the picked main network, test coins on test", () => {
    expect(netWords(false, "base")).toContain("Here: real money on Base.");
    expect(netWords(true, "ethereum")).toContain("Here: real money on Ethereum. Leaving is always open.");
    expect(netWords(false, "base")).not.toContain(TEST_WORDS);
    expect(netWords(false, "test")).toContain(`Here: ${TEST_WORDS}`);
  });

  it("the money page's short-balance line offers free coins only on the test network", () => {
    expect(shortWords("USDC", base)).toBe("Your wallet holds too little USDC for this amount. Type a smaller amount, or add some to your wallet first.");
    expect(shortWords("USDC", base)).not.toMatch(/free/i);
    expect(shortWords("USDC", test)).toContain("get some for free");
  });

  it("step 2's free coins: none on a main network, the faucets on test, by the record's own chain", () => {
    const view = { key: { currency0: "0x0000000000000000000000000000000000000000", currency1: CIRCLE_TEST_USDC }, token0: { value: { symbol: "ETH" } }, token1: { value: { symbol: "USDC" } } } as unknown as Parameters<typeof freeCoinLinks>[0];
    expect(freeCoinLinks(view, base)).toEqual([]);
    expect(freeCoinLinks(view, test).length).toBeGreaterThan(0);
  });

  it("the withdraw page's note about zeros: on a main network only while the command carries zeros", () => {
    expect(zeroNote(true, "Unichain Sepolia", true)).toBe("");
    expect(zeroNote(false, "Base", true)).toContain("On Base the coins are real money");
    expect(zeroNote(false, "Ethereum", true)).toContain("in place of the two zeros");
    // the read filled real minimums: no zeros left to replace
    expect(zeroNote(false, "Ethereum", false)).toBe("");
  });

  it("isTestChain names each test chain; any other chain, known or not, is real money", () => {
    for (const id of [1301, 11155111, 46630, 84532]) expect(isTestChain(id)).toBe(true);
    for (const id of [1, 8453, 130, 4663, 42161, 999999]) expect(isTestChain(id)).toBe(false);
    for (const l of lend) expect(isTestChain(l.chainId)).toBe(true);
  });

  it("World ID: a held send on Base is on Base, never 'the Base test network'; the claim rules and wallet words follow the chain", () => {
    expect(heldNetwork(8453)).toBe("Base");
    expect(heldNetwork(130)).toBe("Unichain");
    expect(heldNetwork(1)).toBe("Ethereum");
    expect(heldNetwork(1301)).toBe("the Unichain Sepolia test network");
    expect(heldNetwork(42161)).toBe("network 42161");
    expect(claimNeedsLedger(8453)).toBe(true);
    expect(claimNeedsLedger(1)).toBe(true);
    expect(claimNeedsLedger(1301)).toBe(false);
    expect(walletWordsFor(8453)).toBe(ONE_WALLET_WORDS);
    expect(walletWordsFor(1)).toBe(ONE_WALLET_WORDS);
    expect(walletWordsFor(1301)).toBe(testWalletWords(drawRecord));
  });

  it("the fork address is read only on the test network", () => {
    expect(forkFor("test", "http://127.0.0.1:8545")).toBe("http://127.0.0.1:8545");
    expect(forkFor("base", "http://127.0.0.1:8545")).toBeUndefined();
    expect(forkFor("test", undefined)).toBeUndefined();
  });
});

describe("the footer says the page's own network", () => {
  const base = recordFor("base");

  it("knows the pages that do not follow the switch, with or without the folder and the last slash", () => {
    expect(ownNetPage("/lend/")).toBe("lend");
    expect(ownNetPage("/hook/borrow")).toBe("borrow");
    expect(ownNetPage("/draw/")).toBe("draw");
    expect(ownNetPage("/money/")).toBeNull();
    expect(ownNetPage(null)).toBeNull();
  });

  it("the lend page: test networks, never real money on Base", () => {
    const words = pageFooterWords("/lend/", base, drawRecord, stocks, borrow, lend);
    expect(words).toContain("with test coins of no value");
    for (const l of lend) expect(words).toContain(l.chainName);
    expect(words).not.toMatch(/real money|Mandate's pool|Base/);
  });

  it("the borrow page: Robinhood Chain, never Mandate's pool on Base", () => {
    const words = pageFooterWords("/hook/borrow/", base, drawRecord, stocks, borrow, lend);
    expect(words).toContain("Robinhood Chain");
    expect(words).not.toMatch(/Mandate's pool|on Base|test pool/);
  });

  it("the draw page: real ETH on Ethereum, never a test pool", () => {
    for (const rec of [base, recordFor("test")]) {
      const words = pageFooterWords("/draw/", rec, drawRecord, stocks, borrow, lend);
      expect(words).toContain("Ethereum and send real ETH");
      expect(words).not.toMatch(/test pool|test coins/);
    }
  });

  it("a page that follows the switch: the picked network's pool", () => {
    expect(pageFooterWords("/money/", base, drawRecord, stocks, borrow, lend)).toContain("Mandate's pool on Base, with real money.");
    expect(pageFooterWords("/money/", recordFor("test"), drawRecord, stocks, borrow, lend)).toContain("a test pool on Unichain Sepolia.");
  });
});

describe("a page on its own networks shows no switch", () => {
  it("lend, borrow and the daily draw draw their frame without it; every other page has it", () => {
    const withSwitch = draw(PageFrame, { title: "A page", lead: "words", children: null });
    const without = draw(PageFrame, { title: "A page", lead: "words", netSwitch: false, children: null });
    expect(withSwitch).toContain('aria-label="Network"');
    expect(without).not.toContain('aria-label="Network"');
    for (const page of ["screens/lend.tsx", "screens/borrow.tsx", "screens/draw.tsx"]) expect(stripComments(readOurs(page))).toContain("netSwitch={false}");
  });
});
