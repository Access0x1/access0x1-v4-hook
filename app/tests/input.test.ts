import { getAddress } from "viem";
import { describe, expect, it } from "vitest";

import { merchantId } from "../lib/chain";
import { idText, parseAddress, parseMerchantId } from "../lib/input";

const LOWER = "0x3c44cdddb6a900fa2b585dd299e03d12fa4293bc";
const SUM = getAddress(LOWER);

describe("Postel's law: an address is accepted the way people paste it, and only the checksummed form comes out", () => {
  const accepted: [string, string][] = [
    ["lower case", LOWER],
    ["UPPER case", `0x${LOWER.slice(2).toUpperCase()}`],
    ["the checksummed form", SUM],
    ["an upper-case 0X", `0X${LOWER.slice(2)}`],
    ["spaces and line breaks around it", `  \n ${LOWER}\n`],
    ["a no-break space and a zero-width space (copied from a page)", `\u00A0${LOWER}\u200B`],
    ["quotes around it", `"${LOWER}"`],
    ["a full stop after it", `${LOWER}.`],
    ["inside a sentence", `my payout: ${LOWER}, thanks`],
    ["the same address twice", `${LOWER} ${SUM}`],
    ["no 0x at all", LOWER.slice(2)],
  ];
  for (const [what, text] of accepted) {
    it(`takes ${what}`, () => {
      const parsed = parseAddress(text);
      expect(parsed).toEqual({ ok: true, value: SUM });
    });
  }

  it("refuses, with a hint, what it cannot be sure of: nothing, not an address, two addresses, a wrong letter", () => {
    expect(parseAddress("   ")).toMatchObject({ ok: false, reason: "empty" });
    expect(parseAddress("hello")).toMatchObject({ ok: false, reason: "not-an-address" });
    expect(parseAddress(LOWER.slice(0, -1))).toMatchObject({ ok: false, reason: "not-an-address" }); // 39 characters
    expect(parseAddress(`${LOWER}0`)).toMatchObject({ ok: false, reason: "not-an-address" }); // 41 characters
    expect(parseAddress(`${LOWER} 0x1111111111111111111111111111111111111111`)).toMatchObject({ ok: false, reason: "several" });
    // A mixed-case address claims a checksum; one capital flipped is a typo, and it is not sent.
    const wrong = SUM.replace(/[a-f]/i, (c) => (c === c.toLowerCase() ? c.toUpperCase() : c.toLowerCase()));
    expect(wrong).not.toBe(SUM);
    expect(parseAddress(wrong)).toMatchObject({ ok: false, reason: "bad-checksum" });
    for (const text of ["", "hello", `${LOWER} ${"0x1111111111111111111111111111111111111111"}`, wrong]) {
      const parsed = parseAddress(text);
      expect(parsed.ok).toBe(false);
      if (!parsed.ok) expect(parsed.hint.length).toBeGreaterThan(10);
    }
  });
});

describe("Postel's law: a merchant id is accepted as typed, and a whole number comes out", () => {
  it("takes 6 in the ways people write it", () => {
    for (const text of ["6", " 6 ", "#6", "merchant 6", "id: 6", "6.", "ID 6\n", "0006", "6 (mine)", "6 6"]) {
      expect(parseMerchantId(text), text).toEqual({ ok: true, value: BigInt(6) });
    }
    expect(parseMerchantId("1,234")).toEqual({ ok: true, value: BigInt(1234) });
    expect(parseMerchantId("1_000")).toEqual({ ok: true, value: BigInt(1000) });
  });

  it("refuses what is not one: nothing, no number, two numbers, zero, a number too big for the router", () => {
    expect(parseMerchantId("")).toMatchObject({ ok: false, reason: "empty" });
    expect(parseMerchantId("abc")).toMatchObject({ ok: false, reason: "not-a-number" });
    expect(parseMerchantId("6 and 7")).toMatchObject({ ok: false, reason: "several" });
    expect(parseMerchantId("6,7")).toMatchObject({ ok: false, reason: "several" }); // not 67: a comma groups digits only in threes
    expect(parseMerchantId("0")).toMatchObject({ ok: false, reason: "out-of-range" });
    expect(parseMerchantId("18446744073709551616")).toMatchObject({ ok: false, reason: "out-of-range" }); // 2^64
    expect(parseMerchantId("18446744073709551615")).toMatchObject({ ok: true }); // 2^64 - 1
  });

  it("refills a box from what was remembered, or leaves it empty", () => {
    expect(idText("#6")).toBe("6");
    expect(idText("junk")).toBe("");
    expect(idText(null)).toBe("");
  });
});

describe("Postel's law reaches the configuration too: the merchant id of the environment", () => {
  it("is read the way a person writes it, and is still one whole number or none", () => {
    expect(merchantId("6")).toBe(BigInt(6));
    expect(merchantId(" #6 ")).toBe(BigInt(6));
    expect(merchantId("merchant 6")).toBe(BigInt(6));
    expect(merchantId(6)).toBe(BigInt(6));
    expect(merchantId("6 and 7")).toBeNull();
    expect(merchantId("0")).toBeNull();
    expect(merchantId("")).toBeNull();
    expect(merchantId(null)).toBeNull();
  });
});
