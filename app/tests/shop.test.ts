// THE CART: adding, taking away, the lines, and the total in whole cents; and the sample catalogue keeps the rules the page is built on.

import { describe, expect, it } from "vitest";

import { LIMITS } from "../lib/design";
import { SAMPLE_PRODUCTS, SAMPLE_SERVICES } from "../lib/sample";
import { MAX_QTY, add, centsText, countWords, itemCount, lines, remove, totalCents, type Cart } from "../lib/shop";

describe("add and remove", () => {
  it("adds one at a time, and stops at the most a person can take", () => {
    let cart: Cart = {};
    for (let i = 0; i < MAX_QTY + 3; i++) cart = add(cart, "gift");
    expect(cart).toEqual({ gift: MAX_QTY });
    expect(MAX_QTY).toBe(9);
  });

  it("takes one away at a time, and the last one takes the product out of the cart", () => {
    expect(remove({ gift: 3 }, "gift")).toEqual({ gift: 2 });
    expect(remove({ gift: 1, oil: 2 }, "gift")).toEqual({ oil: 2 });
    expect(remove({}, "gift")).toEqual({});
    expect(remove({ oil: 2 }, "gift")).toEqual({ oil: 2 });
  });

  it("never changes the cart it was given", () => {
    const cart: Cart = Object.freeze({ gift: 1 });
    add(cart, "gift");
    remove(cart, "gift");
    expect(cart).toEqual({ gift: 1 });
  });
});

describe("lines and the total", () => {
  it("lists the lines in the order of the catalogue, each with what it comes to", () => {
    const list = lines({ pass: 1, gift: 2 }, SAMPLE_PRODUCTS);
    expect(list.map((l) => [l.product.id, l.qty, l.cents])).toEqual([["gift", 2, 5000], ["pass", 1, 6000]]);
    expect(totalCents(list)).toBe(11_000);
    expect(itemCount(list)).toBe(3);
  });

  it("ignores a product that is not in the catalogue and a quantity that is not 1 to 9", () => {
    expect(lines({ nothing: 2, gift: 0, oil: 10, kit: 1.5, tote: -1 }, SAMPLE_PRODUCTS)).toEqual([]);
  });

  it("is exact in whole cents, with no float error to show", () => {
    const list = lines({ gift: 3, oil: 3, tote: 3 }, SAMPLE_PRODUCTS);
    expect(totalCents(list)).toBe(3 * 2500 + 3 * 1800 + 3 * 1500);
    expect(centsText(totalCents(list))).toBe("$174.00");
    expect(centsText(2500)).toBe("$25.00");
    expect(centsText(5)).toBe("$0.05");
    expect(centsText(0)).toBe("$0.00");
  });

  it("says how many in words", () => {
    expect([0, 1, 2, 9].map(countWords)).toEqual(["Nothing yet", "1 item", "2 items", "9 items"]);
  });
});

describe("the sample catalogue keeps the page's rules", () => {
  it("offers three services at most (Hick) and five products at most (Miller), each with whole-cent prices and its own id", () => {
    expect(SAMPLE_SERVICES.length).toBeLessThanOrEqual(LIMITS.choices);
    expect(SAMPLE_PRODUCTS.length).toBeLessThanOrEqual(LIMITS.group);
    for (const item of [...SAMPLE_SERVICES, ...SAMPLE_PRODUCTS]) {
      expect(Number.isInteger(item.cents), item.id).toBe(true);
      expect(item.cents, item.id).toBeGreaterThan(0);
    }
    expect(new Set(SAMPLE_PRODUCTS.map((p) => p.id)).size).toBe(SAMPLE_PRODUCTS.length);
    expect(new Set(SAMPLE_SERVICES.map((s) => s.id)).size).toBe(SAMPLE_SERVICES.length);
  });

  it("describes every product's picture in words", () => {
    for (const p of SAMPLE_PRODUCTS) expect(p.alt.length, p.id).toBeGreaterThan(10);
  });
});
