// The network switch: the pick (URL, then memory, else test), and each main network's record equal to the repository's deploy record.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { getAddress } from "viem";
import { describe, expect, it } from "vitest";
import { pickNet, hrefFor, withNet } from "../net";
import { NETWORKS, NET, NETWORK, borrow, draw as drawRecord, isTestChain, recordFor, parseRecord, stocks } from "../deployment";
import { coinWords } from "../coins";
import { OfferCard } from "../components/offer-card";
import { SHARE_LINKS, contentPolicy, footerWords } from "../components/site";
import { offerOf } from "../screens/home";
import { PageFrame } from "../components/frame";
import { zeroNote } from "../screens/exit";
import { postOf, testNote } from "../screens/share";
import { draw, readOurs, stripComments } from "./helpers";
import { build, MAINS } from "../../scripts/build-networks.mjs";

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
  it("hrefFor keeps the path and the rest of the query", () => {
    expect(hrefFor("base", { pathname: "/hook/join/", search: "?pool=1" })).toBe("/hook/join/?pool=1&net=base");
  });
});

describe("each main network's record", () => {
  const generated = JSON.parse(readFileSync(join(__dirname, "..", "..", "networks.json"), "utf8"));
  it("networks.json is what the script builds from deployments/*.mandate.json", () => {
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

  it("withNet adds ?net= for a main network, leaves the test network's link alone, and keeps the query and the #part", () => {
    expect(withNet("https://access0x1.com/hook/money/", "test")).toBe("https://access0x1.com/hook/money/");
    expect(withNet("https://access0x1.com/hook/money/", "base")).toBe("https://access0x1.com/hook/money/?net=base");
    expect(withNet("https://access0x1.com/hook/?pool=1#coins", "ethereum")).toBe("https://access0x1.com/hook/?pool=1&net=ethereum#coins");
    expect(withNet("https://access0x1.com/hook/?net=test", "unichain")).toBe("https://access0x1.com/hook/?net=unichain");
    // while the pages are built the load is the test network: the share links stay the plain addresses
    expect(SHARE_LINKS.map((l) => l.link)).toEqual(["https://access0x1.com/hook/money/", "https://access0x1.com/hook/exit/", "https://access0x1.com/hook/"]);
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
    expect(testNote(SHARE_LINKS[0], "Base", false)).toBe(" Real money, on Base.");
    expect(postOf(SHARE_LINKS[1], "Base", false).sub).toContain("Real money, on Base.");
    expect(testNote(SHARE_LINKS[0], "Unichain Sepolia", true)).toBe(" Test coins only, on Unichain Sepolia.");
    expect(testNote(SHARE_LINKS[2], "Base", false)).toBe("");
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

describe("real money is never a surprise", () => {
  it("the pick lasts for the tab's session, never longer: a new visit starts on test coins", () => {
    const src = stripComments(readOurs("net.ts"));
    expect(src).toContain("window.sessionStorage.getItem(STORE)");
    expect(src).toContain("window.sessionStorage.setItem(STORE, net)");
    expect(src).not.toContain("localStorage");
  });

  it("the withdraw page's terminal command says, on a main network, to replace the zeros", () => {
    expect(zeroNote(true, "Unichain Sepolia")).toBe("");
    expect(zeroNote(false, "Base")).toContain("On Base the coins are real money");
    expect(zeroNote(false, "Ethereum")).toContain("in place of the two zeros");
  });

  it("a page on its own networks shows no switch; every other page does", () => {
    const withSwitch = draw(PageFrame, { title: "A page", lead: "words", children: null });
    const without = draw(PageFrame, { title: "A page", lead: "words", netSwitch: false, children: null });
    expect(withSwitch).toContain('aria-label="Network"');
    expect(without).not.toContain('aria-label="Network"');
    for (const page of ["screens/lend.tsx", "screens/borrow.tsx"]) expect(stripComments(readOurs(page))).toContain("netSwitch={false}");
  });
});
