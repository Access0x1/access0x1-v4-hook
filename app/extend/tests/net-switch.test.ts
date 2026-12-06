// The network switch: the pick (the address alone, else test), each main network's record equal to the repository's deploy record, every
// link naming its network, and the words of each surface for a main network and for test, all from the outside.
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { join } from "node:path";
import { createElement } from "react";
import { getAddress, type Hex } from "viem";
import { afterEach, describe, expect, it, vi } from "vitest";
import { NETS, NET_MAIN_ID, NET_MAIN_SCRIPT, NET_WAIT_ATTR, NET_WAIT_SCRIPT, NET_WAIT_WORDS, currentNet, hrefFor, netWaits, pickNet, withNet } from "../net";
import { LEND_REAL, NETWORKS, NET, NETWORK, borrow, draw as drawRecord, isTestChain, lend, recordFor, parseRecord, stocks } from "../deployment";
import { CIRCLE_TEST_USDC, coinWords } from "../coins";
import { OfferCard } from "../components/offer-card";
import { NAV_BY_NET, contentPolicy, footerWords, humanNets, ownNetPage, pageFooterWords, privateNets, shareLinks } from "../components/site";
import { WhereAndProof, offerOf } from "../screens/home";
import { HumanPage } from "../screens/human";
import { PrivatePage } from "../screens/private";
import { elsewhereWords } from "../components/part-elsewhere";
import { FirstActions, PageFrame, TEST_WORDS, netWords } from "../components/frame";
import { NetSwitch, NetSwitchView, onAddressMove } from "../components/net-switch";
import { NetA } from "../components/net-link";
import { SiteMenu } from "../components/site-menu";
import { freeCoinLinks } from "../components/step-tracker";
import { HeldSends, ONE_WALLET_WORDS, claimNeedsLedger, heldNetwork, heldPage, humanNetOf, potChain, startPotVerify, testWalletWords, walletWordsFor } from "../components/world-verify";
import { forkFor } from "../lens";
import { joinedLink, shortWords } from "../screens/money";
import { zeroNote } from "../screens/exit";
import { postOf, testNote } from "../screens/share";
import { draw, readOurs, renderToStaticMarkup, stripComments } from "./helpers";
import { build, floorOf, MAINS } from "../scripts/build-networks.mjs";
import { keyOf } from "../scripts/read-floor-pools.mjs";

const repo = join(__dirname, "..", "..", "..");
const dep = (id: number) => JSON.parse(readFileSync(join(repo, "deployments", `${id}.mandate.json`), "utf8"));

describe("the pick", () => {
  it("is test by default (no ?net= in the address), and while the pages are built", () => {
    expect(pickNet("")).toBe("test");
    expect(pickNet(null)).toBe("test");
    expect(NET).toBe("test");
    expect(NETWORK.chainId).toBe(1301);
  });
  it("?net=base picks Base 8453", () => {
    expect(pickNet("?net=base")).toBe("base");
    expect(NETWORKS[pickNet("?net=base")].chainId).toBe(8453);
    expect(NETWORKS[pickNet("?net=unichain")].chainId).toBe(130);
    expect(NETWORKS[pickNet("?net=ethereum")].chainId).toBe(1);
    expect(pickNet("?net=ETHEREUM")).toBe("ethereum");
  });
  it("an unknown value picks test", () => {
    expect(pickNet("?net=mainnet")).toBe("test");
    expect(pickNet("?net=")).toBe("test");
    expect(pickNet("?x=1")).toBe("test");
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
  for (const m of MAINS as { key: "base" | "unichain" | "ethereum" | "ink"; chainId: number }[]) {
    it(`${m.key}: addresses equal deployments/${m.chainId}.mandate.json`, () => {
      const d = dep(m.chainId);
      const r = recordFor(m.key);
      expect(r.chainId).toBe(m.chainId);
      expect(r.hook).toBe(getAddress(d.hook));
      expect(r.priceSource).toBe(getAddress(d.source));
      // a network with no human check (Ink) names neither the check, the badges nor the pot to the pages
      expect(r.pot).toBe(d.human ? getAddress(d.pot) : null);
      expect(r.humanCheck).toBe(d.human ? getAddress(d.human.humanCheck) : null);
      expect(r.badges).toBe(d.human ? getAddress(d.human.badges) : null);
      expect(r.privateSwap).toBe(d.privateSwap ? getAddress(d.privateSwap) : null);
      expect(r.pools[0].id).toBe(d.pool.poolId);
      expect(r.pools[0].key.currency1).toBe(getAddress(d.pool.currency1));
      expect(r.pools[0].key.fee).toBe(Number(d.pool.fee));
      expect(r.pools[0].key.tickSpacing).toBe(Number(d.pool.tickSpacing));
      const mandate = d.contracts.find((c: { name: string }) => c.name === "Mandate");
      expect(r.poolManager).toBe(getAddress(`0x${mandate.args.slice(26, 66)}`));
      expect(r.swapRouter).toBe(d.swapRouter ? getAddress(d.swapRouter) : null);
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
  it("the floor sale is named only where floor pools were read from NFTX's hook: Ethereum, its FloorToDollars, the PUNK pool decoded from the raw answer", () => {
    const floors = JSON.parse(readFileSync(join(__dirname, "..", "floor-pools.json"), "utf8")).chains;
    expect(Object.keys(floors)).toEqual(["1"]);
    const eth = recordFor("ethereum");
    expect(eth.floorToDollars).toBe(getAddress(dep(1).floor));
    // the key listed is NFTX's own answer, decoded again here from the raw bytes recorded at its block (not the decoded copy beside them)
    expect(eth.floorPools.map((p) => p.key)).toEqual(floors["1"].pools.map((p: { raw: Hex }) => keyOf(p.raw)));
    expect(eth.floorPools[0]!.key).toEqual({
      currency0: getAddress("0x000000000bB1f9944965c64066D10038a84F9af2"),
      currency1: getAddress("0x188B1eDa9982384a9E3Acc7A729415825618900B"),
      fee: 8388608,
      tickSpacing: 60,
      hooks: getAddress("0xaa49ADaDD33c5E953b645567AFb10CBbba63afC4"),
    });
    // flETH is the FloorToDollars constructor's second argument in the deploy record
    const helper = dep(1).contracts.find((c: { name: string }) => c.name === "FloorToDollars");
    expect(getAddress(`0x${helper.args.slice(2 + 64 + 24, 2 + 128)}`)).toBe(eth.floorPools[0]!.key.currency0);
    for (const k of ["base", "unichain", "ink"] as const) {
      expect(recordFor(k).floorToDollars, k).toBeNull();
      expect(recordFor(k).floorPools, k).toEqual([]);
    }
  });
  it("sabotage: a floor pool without the helper's flETH, a helper of another hook, or no helper at all is refused when the records are built", () => {
    const d = dep(1);
    const read = JSON.parse(readFileSync(join(__dirname, "..", "floor-pools.json"), "utf8")).chains["1"];
    expect(floorOf(d, read).floorPools.length).toBe(1);
    expect(floorOf(d, null)).toEqual({ floorToDollars: null, floorPools: [] });
    const noFlEth = { pools: [{ ...read.pools[0], key: { ...read.pools[0].key, currency0: "0x0000000000000000000000000000000000000bad" } }] };
    expect(() => floorOf(d, noFlEth)).toThrow(/flETH on exactly one side/);
    const otherHook = { ...d, contracts: d.contracts.map((c: { name: string; args: string }) => (c.name === "FloorToDollars" ? { ...c, args: `0x${"0".repeat(24)}${"ab".repeat(20)}${c.args.slice(66)}` } : c)) };
    expect(() => floorOf(otherHook, read)).toThrow(/built for hook/);
    expect(() => floorOf({ ...d, floor: undefined }, read)).toThrow(/not its FloorToDollars/);
  });
  it("the test record is unchanged: Unichain Sepolia with its swap router", () => {
    const r = recordFor("test");
    expect(r.chainId).toBe(1301);
    expect(r.swapRouter).not.toBeNull();
  });
});

// Real money says real money: on Ethereum, Unichain and Base no page calls its coins test coins, no link sends a person back to the test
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

  it("the footer names the hook's pool on the main network with real money, never a test pool", () => {
    for (const key of ["base", "unichain", "ethereum"] as const) {
      const r = recordFor(key);
      const words = footerWords(r, drawRecord, stocks, borrow);
      expect(words).toContain(`the hook's pool on ${r.chainName}, with real money.`);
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

describe("currentNet against a window: the address is the only source", () => {
  afterEach(() => vi.unstubAllGlobals());
  /** A window whose storage says `stored` and records every touch: the pick must never read or write it. */
  const stub = (search: string, stored: string | null) => {
    const session = { getItem: vi.fn(() => stored), setItem: vi.fn() };
    const local = { getItem: vi.fn(() => stored), setItem: vi.fn() };
    vi.stubGlobal("window", { location: { search }, sessionStorage: session, localStorage: local });
    return { session, local };
  };

  it("?net= picks the network, and nothing is read from or written to any storage", () => {
    const { session, local } = stub("?net=base", "ethereum");
    expect(currentNet()).toBe("base");
    for (const s of [session, local]) {
      expect(s.getItem).not.toHaveBeenCalled();
      expect(s.setItem).not.toHaveBeenCalled();
    }
  });

  it("an address with no ?net= is the test network, whatever a storage holds (a typed address, a canonical, an old card)", () => {
    stub("", "unichain");
    expect(currentNet()).toBe("test");
    vi.unstubAllGlobals();
    stub("?x=1", "ethereum");
    expect(currentNet()).toBe("test");
  });

  it("?net=test opens on test coins", () => {
    stub("?net=test", "ethereum");
    expect(currentNet()).toBe("test");
  });

  it("net.ts reads no storage at all", () => {
    expect(stripComments(readOurs("net.ts"))).not.toMatch(/sessionStorage|localStorage/);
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
    for (const l of lend) expect(isTestChain(l.chainId)).toBe(!LEND_REAL.includes(l.chainId)); // Robinhood Chain 4663 is real money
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

  it("the lend page: Robinhood Chain with real money and the test networks with test coins, never Base", () => {
    const words = pageFooterWords("/lend/", base, drawRecord, stocks, borrow, lend);
    expect(words).toContain("Robinhood Chain, with real money");
    expect(words).toContain("with test coins of no value");
    for (const l of lend) expect(words).toContain(l.chainName);
    expect(words).not.toMatch(/the hook's pool|Base/);
  });

  it("the borrow page: Robinhood Chain, never the hook's pool on Base", () => {
    const words = pageFooterWords("/hook/borrow/", base, drawRecord, stocks, borrow, lend);
    expect(words).toContain("Robinhood Chain");
    expect(words).not.toMatch(/the hook's pool|on Base|test pool/);
  });

  it("the draw page: real ETH on Ethereum, never a test pool", () => {
    for (const rec of [base, recordFor("test")]) {
      const words = pageFooterWords("/draw/", rec, drawRecord, stocks, borrow, lend);
      expect(words).toContain("Ethereum and send real ETH");
      expect(words).not.toMatch(/test pool|test coins/);
    }
  });

  it("a page that follows the switch: the picked network's pool", () => {
    expect(pageFooterWords("/money/", base, drawRecord, stocks, borrow, lend)).toContain("the hook's pool on Base, with real money.");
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

// SECOND REVIEW OF THE SWITCH (2026-12-01): before the page's script has run, an address naming a main network shows nothing (the HTML is
// built as the test network); the head script's rule is netWaits, run as text in the page, and it agrees with the pick.
describe("before the page runs: the wait on a main network", () => {
  const searches = ["", "?net=test", "?net=base", "?net=unichain", "?net=ethereum", "?net=BASE", "?net=mainnet", "?net=", "?x=1", "?x=1&net=ethereum#a", "?net=base&net=test", "?net=%62ase"];

  it("netWaits says wait exactly when the pick is a main network: each pick, no pick, and an unknown pick", () => {
    expect(netWaits("?net=base")).toBe(true);
    expect(netWaits("?net=unichain")).toBe(true);
    expect(netWaits("?net=ethereum")).toBe(true);
    expect(netWaits("?net=test")).toBe(false);
    expect(netWaits("")).toBe(false);
    expect(netWaits("?net=solana")).toBe(false);
    for (const q of searches) expect(netWaits(q), q).toBe(pickNet(q) !== "test");
  });

  /** The head script as the browser runs it: only `location` and `document` from the page, nothing else from these modules. */
  const runHead = (search: string): string[] => {
    const set: string[] = [];
    runInNewContext(NET_WAIT_SCRIPT, { location: { search }, URLSearchParams, document: { documentElement: { setAttribute: (name: string) => set.push(name) } } });
    return set;
  };

  it("the head script (its own text, run alone) sets data-net-wait for each main network and never on a test load", () => {
    for (const q of searches) expect(runHead(q), q).toEqual(pickNet(q) === "test" ? [] : [NET_WAIT_ATTR]);
    expect(NET_WAIT_ATTR).toBe("data-net-wait");
  });

  it("the layout puts the script in the head and the one plain line in the body; nothing in the HTML sets the wait itself", async () => {
    const Layout = (await import("../app/layout")).default as unknown as (p: { children: unknown }) => unknown;
    const html = renderToStaticMarkup(createElement(Layout as never, null, createElement("p", null, "x")));
    const head = html.slice(html.indexOf("<head>"), html.indexOf("</head>"));
    expect(head).toContain("<script>");
    expect(head).toContain("data-net-wait");
    expect(html).toContain(`<p class="net-wait-note" role="status">${NET_WAIT_WORDS}</p>`);
    expect(NET_WAIT_WORDS).toBe("Loading this network is taking long. Reload the page.");
    expect(html).not.toMatch(/<html[^>]*data-net-wait/);
  });

  /** The script after </main> as the browser runs it: only `document` from the page. */
  const runMain = (waiting: boolean, hasMain = true): string => {
    const main = { textContent: "the page as built" };
    runInNewContext(NET_MAIN_SCRIPT, {
      document: { documentElement: { hasAttribute: (name: string) => waiting && name === NET_WAIT_ATTR }, getElementById: (id: string) => (hasMain && id === NET_MAIN_ID ? main : null) },
    });
    return main.textContent;
  };

  it("the script after </main> (its own text, run alone) takes the built page out of <main> only while the wait is set", () => {
    expect(runMain(true)).toBe("");
    expect(runMain(false)).toBe("the page as built");
    expect(() => runMain(true, false)).not.toThrow();
    expect(NET_MAIN_ID).toBe("main");
  });

  it("the layout draws <main> through NetMain, the page inside it, and puts that script right after </main>", async () => {
    const Layout = (await import("../app/layout")).default as unknown as (p: { children: unknown }) => unknown;
    const html = renderToStaticMarkup(createElement(Layout as never, null, createElement("p", null, "x")));
    expect(html).toContain(`<main id="main" tabindex="-1"><p>x</p></main><script>${NET_MAIN_SCRIPT}</script>`);
    // the script is plain text in the page: nothing in it that React or the HTML would have to escape
    expect(NET_MAIN_SCRIPT).not.toMatch(/[<>&']/);
  });

  it("look.css hides the whole body while waiting (nothing read, nothing pressed) and shows the one line after 6 s; the line is hidden otherwise", () => {
    const css = readOurs("look.css").replace(/\/\*[\s\S]*?\*\//g, "");
    expect(css).toMatch(/html\[data-net-wait\] body \{\s*visibility: hidden;\s*\}/);
    expect(css).toMatch(/\.net-wait-note \{\s*display: none;\s*\}/);
    expect(css).toMatch(/html\[data-net-wait\] \.net-wait-note \{[^}]*animation: net-wait-late 0s linear 6s forwards;/);
    expect(css).toMatch(/@keyframes net-wait-late \{\s*to \{\s*visibility: visible;\s*\}\s*\}/);
  });
});

/** The pages' parts as drawn in the browser on an address: window's location is set before the modules load (deployment.ts reads the pick
 *  once, then), and React's useSyncExternalStore answers with the CLIENT's snapshot, as the draw after hydration does. `path` is what
 *  Next.js's usePathname says. */
async function onClient(search: string, path = "/money/") {
  vi.resetModules();
  vi.stubGlobal("window", { location: { search, pathname: path, hash: "", href: `https://access0x1.com${path}${search}` }, addEventListener: () => {}, removeEventListener: () => {} });
  vi.doMock("react", async (orig) => {
    const real = (await orig()) as typeof import("react");
    return { ...real, useSyncExternalStore: (_subscribe: unknown, client: () => unknown) => client() };
  });
  vi.doMock("next/navigation", async (orig) => ({ ...((await orig()) as object), usePathname: () => path }));
  return {
    link: await import("../components/net-link"),
    menu: await import("../components/site-menu"),
    frame: await import("../components/frame"),
    site: await import("../components/site"),
    footer: await import("../components/footer-words"),
    human: await import("../screens/human"),
    priv: await import("../screens/private"),
    dep: await import("../deployment"),
  };
}
const hrefsOf = (html: string): string[] => [...html.matchAll(/href="([^"]*)"/g)].map((m) => m[1].replace(/&amp;/g, "&"));

describe("on the client, with a main pick (?net=base): every link names it", () => {
  afterEach(() => {
    vi.doUnmock("react");
    vi.doUnmock("next/navigation");
    vi.resetModules();
    vi.unstubAllGlobals();
  });

  it("NetA, the menu, ExitLink and FirstActions: every href carries net=base; FirstActions says real money on Base", async () => {
    const c = await onClient("?net=base");
    expect(c.dep.NET).toBe("base");
    const parts = [
      renderToStaticMarkup(createElement(c.link.NetA, { href: "/hook/share/" }, "Send it")),
      renderToStaticMarkup(createElement(c.menu.SiteMenu, { links: [{ href: "/hook/pool/", label: "The pool" }, { href: "/hook/exit/", label: "Withdraw my money", exit: true }] })),
      renderToStaticMarkup(createElement(c.frame.ExitLink)),
      renderToStaticMarkup(createElement(c.frame.FirstActions, { primary: { href: "/hook/money/", label: "Put money in" } })),
    ];
    for (const html of parts) {
      const hrefs = hrefsOf(html);
      expect(hrefs.length, html).toBeGreaterThan(0);
      for (const h of hrefs) expect(h, html).toMatch(/[?&]net=base(#|$)/);
    }
    expect(parts[3]).toContain("Here: real money on Base.");
    expect(parts[3]).not.toContain(TEST_WORDS);
  });

  it("the menu follows the load's network: Verified humans on Ethereum, Unichain and Base, Pay privately on Ethereum, neither on test", async () => {
    for (const [q, human, priv] of [
      ["?net=base", true, false],
      ["?net=unichain", true, false],
      ["?net=ethereum", true, true],
      ["", false, false],
      ["?net=test", false, false],
    ] as const) {
      const c = await onClient(q);
      // links is the list the server drew (the test network's): only byNet can bring the main network's parts in.
      const html = renderToStaticMarkup(createElement(c.menu.SiteMenu, { links: c.site.NAV_BY_NET.test, byNet: c.site.NAV_BY_NET }));
      expect(html.includes(">Verified humans<"), q).toBe(human);
      expect(html.includes(">Pay privately<"), q).toBe(priv);
      const net = pickNet(q);
      for (const h of hrefsOf(html)) expect(h, q).toMatch(new RegExp(`[?&]net=${net}$`));
      vi.doUnmock("react");
      vi.doUnmock("next/navigation");
      vi.unstubAllGlobals();
    }
  });

  it("FooterWords on the client (usePathname mocked): lend, borrow and draw say their own network; a switch page says Base's pool with real money", async () => {
    const words = async (path: string) => {
      const c = await onClient("?net=base", path);
      return renderToStaticMarkup(createElement(c.footer.FooterWords));
    };
    const lendWords = await words("/lend/");
    expect(lendWords).toContain("Robinhood Chain, with real money");
    expect(lendWords).toContain("with test coins of no value");
    expect(lendWords).not.toMatch(/Base/);
    const borrowWords = await words("/hook/borrow/");
    expect(borrowWords).toContain("Robinhood Chain");
    expect(borrowWords).not.toMatch(/the hook&#x27;s pool|test pool/);
    const drawWords = await words("/draw/");
    expect(drawWords).toContain("Ethereum and send real ETH");
    expect(drawWords).not.toMatch(/test pool|test coins/);
    const money = await words("/money/");
    expect(money).toContain("the hook&#x27;s pool on Base, with real money.");
    expect(money).not.toMatch(/test pool|test coins/);
  });

  it("the Verified humans page on Base draws the pot of Base's record (no 'runs on' sentence); the private page on Ethereum draws the desk, reading first", async () => {
    const c = await onClient("?net=base", "/human/");
    const human = renderToStaticMarkup(createElement(c.human.HumanPage, {}));
    expect(human).not.toContain('data-part-elsewhere="true"');
    expect(human).toContain("<h1>Verified humans</h1>");
    vi.doUnmock("react");
    vi.unstubAllGlobals();
    const e = await onClient("?net=ethereum", "/private/");
    const priv = renderToStaticMarkup(createElement(e.priv.PrivatePage, {}));
    expect(priv).not.toContain('data-part-elsewhere="true"');
    expect(priv).toContain("Reading the private-swap contract on Ethereum.");
    expect(priv).not.toMatch(/not open yet/i);
  });
});

describe("the home page's 'These pages' sentence for a main record", () => {
  it("Base: its pool with real money, Base's explorer, no test words", () => {
    const html = draw(WhereAndProof, { rec: recordFor("base") });
    expect(html).toContain("their buttons use the hook&#x27;s pool on Base, with real money.");
    expect(html).toContain(`https://basescan.org/address/${recordFor("base").hook}#code`);
    const these = html.slice(html.indexOf("These pages:"));
    expect(these.slice(0, these.indexOf("</p>"))).not.toMatch(/test coins|test pool|no value|uniscan/i);
  });
});

describe("Verified humans and Pay privately: built for every network that has them, and where they run said on the others", () => {
  it("the networks: Verified humans on Ethereum, Unichain and Base (each names pot 0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9), Pay privately on Ethereum", () => {
    expect(humanNets()).toEqual(["ethereum", "unichain", "base"]);
    expect(privateNets()).toEqual(["ethereum"]);
    for (const k of humanNets()) expect(recordFor(k).pot).toBe(getAddress("0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9"));
    expect(recordFor("test").pot).toBeNull();
    expect(NAV_BY_NET.test.map((l) => l.label)).not.toContain("Verified humans");
    expect(NAV_BY_NET.base.map((l) => l.label)).toContain("Verified humans");
    expect(NAV_BY_NET.ethereum.map((l) => l.label)).toContain("Pay privately");
    expect(NAV_BY_NET.unichain.map((l) => l.label)).not.toContain("Pay privately");
  });

  it("next.config exports both pages because a main network names a pot and a privateSwap (the test record names neither)", async () => {
    const cfg = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] }; onAnyNetwork: (part: string, t: unknown, m: unknown) => unknown };
    expect(cfg.default.pageExtensions).toContain("pot.tsx");
    expect(cfg.default.pageExtensions).toContain("open.tsx");
    expect(cfg.onAnyNetwork("pot", { pot: null }, { base: { pot: null }, ethereum: { pot: "0x01" } })).toBe("0x01");
    expect(cfg.onAnyNetwork("privateSwap", { privateSwap: null }, { base: { privateSwap: null } })).toBeNull();
    expect(cfg.onAnyNetwork("pot", { pot: "0x02" }, {})).toBe("0x02");
  });

  const SAYS_MISSING = /missing|broken|coming|soon|not yet|not open|not built|unavailable/i;

  it("the human page on the test network (as built): one sentence of where it runs and a link to each network, each naming it", () => {
    const html = draw(HumanPage, {});
    expect(html).toContain("Verified humans runs on Ethereum, Unichain and Base, with real money, not on test coins on Unichain Sepolia.");
    expect(hrefsOf(html)).toEqual(expect.arrayContaining(["/human/?net=base", "/human/?net=unichain", "/human/?net=ethereum"]));
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).not.toMatch(SAYS_MISSING);
    expect(html).not.toContain("<button");
  });

  it("the private page anywhere but Ethereum says it runs on Ethereum, with a link naming it", () => {
    for (const [rec, here] of [[undefined, "test coins on Unichain Sepolia"], [recordFor("base"), "Base"], [recordFor("unichain"), "Unichain"]] as const) {
      const html = draw(PrivatePage, rec ? { rec } : {});
      expect(html, here).toContain(`Pay privately runs on Ethereum, with real money, not on ${here}.`);
      expect(hrefsOf(html), here).toContain("/private/?net=ethereum");
      expect(html, here).not.toMatch(SAYS_MISSING);
    }
    expect(elsewhereWords("Pay privately", "base", ["ethereum"])).toBe("Pay privately runs on Ethereum, with real money, not on Base.");
  });

  it("B3: on a main network the pot's site bodies name that network's chain id and its answer must name it and its badges; the test network sends as before", async () => {
    expect(potChain(recordFor("base"))).toBe(8453);
    expect(potChain(recordFor("unichain"))).toBe(130);
    expect(potChain(recordFor("ethereum"))).toBe(1);
    expect(potChain(recordFor("test"))).toBeUndefined();
    const base = recordFor("base");
    const sent: unknown[] = [];
    const answer = (body: unknown) => (async (_url: string, init: RequestInit) => {
      sent.push(JSON.parse(String(init.body)));
      return new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
    }) as never;
    const claim = { to: base.badges, data: "0x" };
    // an answer for the test network (no chain id) is refused on Base: never a claim to the wrong network's badges
    expect(await startPotVerify("0x00000000000000000000000000000000000000e1", base, answer({ ok: true, step: claim }))).toMatchObject({ kind: "problem" });
    expect(sent[0]).toEqual({ wallet: "0x00000000000000000000000000000000000000e1", chainId: 8453 });
    expect(await startPotVerify("0x00000000000000000000000000000000000000e1", base, answer({ ok: true, chainId: 8453, badges: base.badges, step: claim }))).toMatchObject({ kind: "voucher" });
  });

  it("a held badge claim links to Verified humans on ITS network (?net= of the claim's chain), never this load's; on the test network (no pot) to no page", () => {
    const claim = (chainId: number) => ({ id: `c${chainId}`, chainId, account: "0x00000000000000000000000000000000000000e1", hash: null, at: 1, askedAt: 1, status: "pending", kind: "claim", voucher: {} }) as const;
    expect(heldPage(claim(8453), false)).toBe("human");
    expect(heldPage(claim(130), false)).toBe("human");
    expect(heldPage(claim(1), false)).toBe("human");
    expect(heldPage(claim(1), true)).toBe("draw");
    expect(heldPage(claim(1301), true)).toBeNull();
    expect(humanNetOf(8453)).toBe("base");
    expect(humanNetOf(1301)).toBeNull();
    const html = draw(HeldSends as never, { sends: [claim(8453), claim(1)], live: () => false, drawPage: false } as never);
    expect(hrefsOf(html)).toEqual(["/human/?net=base", "/human/?net=ethereum"]);
    // on the human page of the test network a Base claim is not "on this page": it links to Base's
    const here = draw(HeldSends as never, { sends: [claim(8453)], live: () => false, drawPage: false, here: "human" } as never);
    expect(here).not.toContain("on this page");
    expect(hrefsOf(here)).toEqual(["/human/?net=base"]);
  });
});

describe("the switch re-reads the address", () => {
  it("on an in-page jump (hashchange) and on back and forward (popstate), and stops listening when it goes", () => {
    const added: string[] = [];
    const removed: string[] = [];
    const w = { addEventListener: (t: string) => added.push(t), removeEventListener: (t: string) => removed.push(t) };
    const stop = onAddressMove(() => {}, w as never);
    expect(added.sort()).toEqual(["hashchange", "popstate"]);
    stop();
    expect(removed.sort()).toEqual(["hashchange", "popstate"]);
    expect(NETS).toEqual(["test", "ethereum", "unichain", "base", "ink"]);
  });
});


// 2026-12-01, FOUND BY THE LIVE PAGES CHECK ON BASE: six pages reported React's hydration error 418 on an address naming a main network.
// The HTML's <main> holds the page as built (the test network) and the browser's first draw held the picked network's page. Now, on such
// an address, the script after </main> takes the built page out before the page's own script runs, and the first draw (the one React
// compares with the document) leaves <main> empty; the draw after it puts the picked network's page in.
describe("<main> on an address naming a main network: the first draw agrees with the document", () => {
  afterEach(() => {
    vi.doUnmock("react");
    vi.resetModules();
    vi.unstubAllGlobals();
  });

  /** NetMain as drawn on an address. `pass` is which answer React's useSyncExternalStore gives: "hydrating" is the draw React compares
   *  with the document (the server's snapshot), "after" is every draw after it (the client's). */
  async function mainOn(search: string | null, pass: "hydrating" | "after") {
    vi.resetModules();
    if (search !== null) vi.stubGlobal("window", { location: { search, pathname: "/money/", hash: "" }, addEventListener: () => {}, removeEventListener: () => {} });
    vi.doMock("react", async (orig) => {
      const real = (await orig()) as typeof import("react");
      return { ...real, useSyncExternalStore: (_subscribe: unknown, client: () => unknown, server: () => unknown) => (pass === "hydrating" ? server() : client()) };
    });
    const { NetMain } = await import("../components/net-link");
    return renderToStaticMarkup(createElement(NetMain, null, createElement("p", null, "the page")));
  }
  const FULL = '<main id="main" tabindex="-1"><p>the page</p></main>';
  const EMPTY = '<main id="main" tabindex="-1"></main>';

  it("while the pages are built, and on a test address, <main> holds the page in the first draw and after", async () => {
    expect(await mainOn(null, "hydrating")).toBe(FULL);
    for (const q of ["", "?net=test", "?net=solana", "?x=1"]) {
      expect(await mainOn(q, "hydrating"), q).toBe(FULL);
      expect(await mainOn(q, "after"), q).toBe(FULL);
    }
  });

  it("on Ethereum, Unichain and Base the first draw leaves <main> empty, as the script left the document, and the next draw holds the page", async () => {
    for (const q of ["?net=base", "?net=unichain", "?net=ethereum", "?net=BASE", "?x=1&net=ethereum"]) {
      expect(await mainOn(q, "hydrating"), q).toBe(EMPTY);
      expect(await mainOn(q, "after"), q).toBe(FULL);
    }
  });

  it("the first draw is empty exactly when the head script waits, so the two scripts and the draw never disagree", async () => {
    for (const q of ["", "?net=test", "?net=base", "?net=unichain", "?net=ethereum", "?net=BASE", "?net=mainnet", "?net=", "?x=1", "?net=base&net=test", "?net=%62ase"]) {
      expect((await mainOn(q, "hydrating")) === EMPTY, q).toBe(netWaits(q));
    }
  });
});
