// NAMES THAT CAN BE TRUSTED: a name is shown only when the registry gives it, it points back at the same address, and it is written the way names must be; any
// failure is "no name", and the reads need a server-side address on a network that has a registry.

import { describe, expect, it } from "vitest";
import type { Address } from "viem";

import { MAX_NAMES, ensReader, namesFor, verifiedName, type EnsReader } from "../lib/ens";

const A = "0x1111111111111111111111111111111111111111" as Address;
const B = "0x2222222222222222222222222222222222222222" as Address;

const reader = (forward: Record<string, Address | null>, reverse: Record<string, string | null>): EnsReader & { reads: number } => {
  const r = {
    reads: 0,
    async getEnsName({ address }: { address: Address }) { r.reads += 1; return reverse[address.toLowerCase()] ?? null; },
    async getEnsAddress({ name }: { name: string }) { r.reads += 1; return forward[name] ?? null; },
  };
  return r;
};

describe("verifiedName", () => {
  it("gives a name that the registry gives and that points back at the same address", async () => {
    expect(await verifiedName(reader({ "shop.eth": A }, { [A.toLowerCase()]: "shop.eth" }), A)).toBe("shop.eth");
  });

  it("refuses a name that points somewhere else (anyone can write any name in a reverse record)", async () => {
    expect(await verifiedName(reader({ "shop.eth": B }, { [A.toLowerCase()]: "shop.eth" }), A)).toBeNull();
    expect(await verifiedName(reader({}, { [A.toLowerCase()]: "shop.eth" }), A)).toBeNull();
  });

  it("refuses a name that is not written the way names must be (capitals, look-alike or invisible characters)", async () => {
    for (const trick of ["Shop.eth", "shop​.eth", "shоp.eth".replace("о", "о").toUpperCase()]) {
      expect(await verifiedName(reader({ [trick]: A }, { [A.toLowerCase()]: trick }), A), trick).toBeNull();
    }
  });

  it("gives no name when there is none, and no name (not an error) when a read fails", async () => {
    expect(await verifiedName(reader({}, {}), A)).toBeNull();
    const broken: EnsReader = { async getEnsName() { throw new Error("boom"); }, async getEnsAddress() { return null; } };
    expect(await verifiedName(broken, A)).toBeNull();
  });

  it("checks the address case-insensitively", async () => {
    const mixed = "0xAbCdEf0123456789aBcDeF0123456789AbCdEf01" as Address;
    expect(await verifiedName(reader({ "shop.eth": mixed.toLowerCase() as Address }, { [mixed.toLowerCase()]: "shop.eth" }), mixed)).toBe("shop.eth");
  });
});

describe("namesFor", () => {
  it("asks about each distinct address once, keyed by lower-case address, leaving out the ones with no trusted name", async () => {
    const r = reader({ "a.eth": A }, { [A.toLowerCase()]: "a.eth", [B.toLowerCase()]: "b.eth" });
    expect(await namesFor(r, [A, A.toUpperCase().replace("0X", "0x"), B])).toEqual({ [A.toLowerCase()]: "a.eth" });
    expect(r.reads).toBe(4); // two addresses: a reverse and a forward read for A, and a reverse and a forward read for B
  });

  it("takes only the first few addresses and ignores anything that is not an address", async () => {
    const many = Array.from({ length: MAX_NAMES + 10 }, (_, i) => `0x${(i + 1).toString(16).padStart(40, "0")}`);
    const r = reader({}, {});
    await namesFor(r, [...many, "not an address", "0x12"]);
    expect(r.reads).toBe(MAX_NAMES); // no name for any, so one reverse read each and no forward read
  });
});

describe("ensReader", () => {
  it("says the setting is missing when there is none, without reaching for anything", async () => {
    expect(await ensReader(undefined)).toEqual({ ok: false, reason: "KIT_ENS_RPC is not set on the server." });
    expect(await ensReader("")).toEqual({ ok: false, reason: "KIT_ENS_RPC is not set on the server." });
  });

  it("says it could not be reached, without printing the address", async () => {
    const status = await ensReader("http://127.0.0.1:1/never");
    expect(status).toEqual({ ok: false, reason: "KIT_ENS_RPC could not be reached." });
    expect(JSON.stringify(status)).not.toContain("127.0.0.1");
  });
});
