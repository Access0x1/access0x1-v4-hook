// WHO SOMEONE IS: the short address a person reads, the picture drawn from an address (the same every time, different for addresses that begin alike),
// and the cleaned name.

import { describe, expect, it } from "vitest";

import { avatarBackground, avatarSeed, cleanName, isAddress, shortAddress } from "../lib/identity";
import { shortAddress as fromReceipt } from "../lib/receipt";

const PAYERS = Array.from({ length: 12 }, (_, i) => `0x${(0x1000 + i).toString(16).padStart(40, "0")}`);

describe("shortAddress", () => {
  it("keeps the first six and the last four, and leaves anything else as it is", () => {
    expect(shortAddress("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")).toBe("0x7099…79C8");
    expect(shortAddress("0x1234")).toBe("0x1234");
    expect(shortAddress("merchant.eth")).toBe("merchant.eth");
    expect(shortAddress("Order A-1042")).toBe("Order A-1042");
  });

  it("is the same function the receipt uses (one place for it)", () => {
    expect(fromReceipt).toBe(shortAddress);
  });
});

describe("isAddress", () => {
  it("is 0x and forty hexadecimal digits, of either case, and nothing else", () => {
    expect(isAddress("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")).toBe(true);
    expect(isAddress("0x70997970c51812dc3a010c7d01b50e0d17dc79c8")).toBe(true);
    expect(isAddress("0x7099")).toBe(false);
    expect(isAddress("70997970C51812dc3A010C7d01b50e0d17dc79C8")).toBe(false);
    expect(isAddress("0xZ0997970C51812dc3A010C7d01b50e0d17dc79C8")).toBe(false);
  });
});

describe("the picture drawn from an address", () => {
  it("is the same every time, whatever the case of the address", () => {
    const a = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
    expect(avatarSeed(a)).toEqual(avatarSeed(a));
    expect(avatarSeed(a)).toEqual(avatarSeed(a.toLowerCase()));
    expect(avatarBackground(a)).toBe(avatarBackground(a.toLowerCase()));
  });

  it("keeps every number inside a colour wheel", () => {
    for (const a of PAYERS) {
      const { a: h1, b: h2, turn } = avatarSeed(a);
      for (const n of [h1, h2, turn]) {
        expect(Number.isInteger(n)).toBe(true);
        expect(n).toBeGreaterThanOrEqual(0);
        expect(n).toBeLessThan(360);
      }
    }
  });

  it("differs between addresses that begin with the same digits (twelve sample payers, almost all different)", () => {
    expect(new Set(PAYERS.map((a) => avatarBackground(a))).size).toBeGreaterThanOrEqual(11);
    expect(new Set(PAYERS.map((a) => avatarSeed(a).a)).size).toBeGreaterThanOrEqual(8);
  });

  it("is a two-colour blend at an angle", () => {
    expect(avatarBackground(PAYERS[0] as string)).toMatch(/^linear-gradient\(\d+deg, hsl\(\d+ 72% 56%\), hsl\(\d+ 78% 62%\)\)$/);
  });
});

describe("cleanName", () => {
  it("is lowercase with no spaces, as a name service writes it", () => {
    expect(cleanName("  Merchant .ETH ")).toBe("merchant.eth");
    expect(cleanName("a b c")).toBe("abc");
  });
});
