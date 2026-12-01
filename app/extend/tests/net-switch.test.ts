// The network switch: the pick (URL, then memory, else test), and each main network's record equal to the repository's deploy record.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { getAddress } from "viem";
import { describe, expect, it } from "vitest";
import { pickNet, hrefFor } from "../net";
import { NETWORKS, NET, NETWORK, recordFor, parseRecord } from "../deployment";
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
