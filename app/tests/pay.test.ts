import { describe, expect, it } from "vitest";
import { legsText, payLegs, unitPrice } from "../lib/pay";

// Every expected number below was worked out by hand (and again in a second language) before it was written here; none is read back from the code under test.

describe("the two sides of a payment", () => {
  it("is the measured case: $1.00 quoted 1.000301 USDC, the router took 0.010003 and the merchant received 0.990298", () => {
    expect(payLegs(1_000_301n, 100)).toEqual({ pay: 1_000_301n, fee: 10_003n, receive: 990_298n });
    expect(legsText(payLegs(1_000_301n, 100), 6)).toEqual({ pay: "1.000301", fee: "0.010003", receive: "0.990298" });
  });

  it("says a whole-dollar amount in cents, and keeps every decimal when there are more", () => {
    expect(legsText(payLegs(1_000_000n, 100), 6)).toEqual({ pay: "1.00", fee: "0.01", receive: "0.99" });
    expect(legsText(payLegs(1_000_301n, 250), 6)).toEqual({ pay: "1.000301", fee: "0.025007", receive: "0.975294" });
  });

  it("rounds the fee down, as the router does, so a tiny payment can owe no fee at all", () => {
    expect(payLegs(99n, 100)).toEqual({ pay: 99n, fee: 0n, receive: 99n });
    expect(payLegs(100n, 100)).toEqual({ pay: 100n, fee: 1n, receive: 99n });
    expect(payLegs(7n, 250)).toEqual({ pay: 7n, fee: 0n, receive: 7n });
  });

  it("handles the ends of the range: no fee, all fee, nothing paid", () => {
    expect(payLegs(1_000_301n, 0)).toEqual({ pay: 1_000_301n, fee: 0n, receive: 1_000_301n });
    expect(payLegs(1_000_301n, 10_000)).toEqual({ pay: 1_000_301n, fee: 1_000_301n, receive: 0n });
    expect(payLegs(0n, 100)).toEqual({ pay: 0n, fee: 0n, receive: 0n });
  });

  it("refuses what is not an amount or not a fee, instead of showing a wrong number", () => {
    expect(() => payLegs(-1n, 100)).toThrow(RangeError);
    for (const bad of [-1, 10_001, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) expect(() => payLegs(1_000_000n, bad), `${bad}`).toThrow(RangeError);
  });

  it("never loses or invents a unit: fee plus receive is always what was paid, and the fee never passes it", () => {
    const grosses = [0n, 1n, 2n, 99n, 100n, 101n, 999_999n, 1_000_000n, 1_000_301n, 123_456_789n, 10n ** 18n + 7n];
    for (const gross of grosses) {
      let lastFee = -1n;
      for (const bps of [0, 1, 25, 99, 100, 250, 999, 5_000, 9_999, 10_000]) {
        const legs = payLegs(gross, bps);
        expect(legs.fee + legs.receive, `${gross} at ${bps}`).toBe(gross);
        expect(legs.fee <= gross && legs.receive >= 0n, `${gross} at ${bps}`).toBe(true);
        expect(legs.fee >= lastFee, `a higher fee never takes less (${gross} at ${bps})`).toBe(true);
        lastFee = legs.fee;
      }
    }
  });
});

describe("the price of one coin at the router's quote", () => {
  it("is 0.9997 dollars when $1.00 quoted 1.000301 USDC", () => {
    expect(unitPrice(100_000_000n, 1_000_301n, 6)).toBe("0.9997");
  });

  it("is exactly 1.0000 when the quote is exactly the price, and above 1 when the coin is cheaper than the dollar", () => {
    expect(unitPrice(100_000_000n, 1_000_000n, 6)).toBe("1.0000");
    expect(unitPrice(100_000_000n, 999_900n, 6)).toBe("1.0001");
  });

  it("rounds half up to the places asked for, and says every place it was asked for", () => {
    expect(unitPrice(100_000_000n, 1_000_050n, 6)).toBe("1.0000");
    expect(unitPrice(100_000_000n, 1_000_301n, 6, 6)).toBe("0.999699");
    expect(unitPrice(100_000_000n, 123_456_789n, 6)).toBe("0.0081");
    expect(unitPrice(100_000_000n, 1n, 6)).toBe("1000000.0000");
    expect(unitPrice(100_000_000n, 1_000_301n, 6, 0)).toBe("1");
  });

  it("is a tie rounded up, not down: 0.5 of the last place counts as one", () => {
    // 3 dollars at 8 decimals over 2 units of an 8-decimal coin is 1.5 dollars a coin exactly; at zero places the half goes up
    expect(unitPrice(300_000_000n, 200_000_000n, 8, 0)).toBe("2");
    expect(unitPrice(300_000_000n, 200_000_000n, 8, 1)).toBe("1.5");
  });

  it("says nothing when nothing was quoted, and refuses places that are not whole numbers", () => {
    expect(unitPrice(100_000_000n, 0n, 6)).toBeNull();
    expect(unitPrice(-1n, 1_000_000n, 6)).toBeNull();
    expect(() => unitPrice(100_000_000n, 1_000_000n, 6, -1)).toThrow(RangeError);
    expect(() => unitPrice(100_000_000n, 1_000_000n, 6, 1.5)).toThrow(RangeError);
    expect(() => unitPrice(100_000_000n, 1_000_000n, -6)).toThrow(RangeError);
  });

  it("agrees with the quote it came from: the price times what was paid comes back to the dollars, to the places it was given", () => {
    for (const gross of [999_000n, 999_900n, 1_000_000n, 1_000_301n, 1_002_000n]) {
      const price = Number(unitPrice(100_000_000n, gross, 6, 8));
      expect(Math.abs(price * (Number(gross) / 1e6) - 1), `${gross}`).toBeLessThan(1e-7);
    }
  });
});
