// MONEY IS EXACT: integers of the smallest unit, one rounding rule (half up) and only where a person asks for fewer digits; and a change is
// said the way it is read, never as a percentage of nothing.

import { describe, expect, it } from "vitest";

import { change, changeWords, formatUnits, formatUsd } from "../lib/money";

describe("formatUnits", () => {
  it("groups thousands and shows two digits by default", () => {
    expect(formatUnits(1_240_500_000n, 6)).toBe("1,240.50");
    expect(formatUnits(0n, 6)).toBe("0.00");
    expect(formatUnits(999n, 6)).toBe("0.00");
    expect(formatUnits(1_000_000_000_000n, 6)).toBe("1,000,000.00");
  });

  it("rounds half up, only when digits are dropped", () => {
    expect(formatUnits(5_000n, 6)).toBe("0.01"); // 0.005
    expect(formatUnits(4_999n, 6)).toBe("0.00"); // 0.004999
    expect(formatUnits(1_994_999n, 6)).toBe("1.99");
    expect(formatUnits(1_995_000n, 6)).toBe("2.00");
    expect(formatUnits(999_999_999n, 6)).toBe("1,000.00"); // a rounding that carries into the thousands
  });

  it("can show every digit, exactly, as a receipt does", () => {
    expect(formatUnits(1_000_301n, 6, 6)).toBe("1.000301");
    expect(formatUnits(990_298n, 6, 6)).toBe("0.990298");
    expect(formatUnits(1_000_301n, 6, 8)).toBe("1.00030100"); // more digits than the token has: zeros, not invention
  });

  it("works for tokens of any size, and for amounts no floating-point number can hold", () => {
    expect(formatUnits(1_500_000_000_000_000_000n, 18)).toBe("1.50");
    expect(formatUnits(123_456_789_012_345_678_901_234_567_890n, 6, 6)).toBe("123,456,789,012,345,678,901,234.567890");
    expect(formatUnits(150n, 2)).toBe("1.50");
    expect(formatUnits(7n, 0)).toBe("7.00");
    expect(formatUnits(7n, 0, 0)).toBe("7");
  });

  it("writes a negative amount with its sign, and never a negative zero", () => {
    expect(formatUnits(-1_240_500_000n, 6)).toBe("-1,240.50");
    expect(formatUnits(-1_000n, 6)).toBe("0.00");
  });

  it("refuses a digit count that is not a whole number", () => {
    expect(() => formatUnits(1n, -1)).toThrow(RangeError);
    expect(() => formatUnits(1n, 6, 1.5)).toThrow(RangeError);
  });

  it("dollars carry the sign before the dollar mark", () => {
    expect(formatUsd(1_240_500_000n, 6)).toBe("$1,240.50");
    expect(formatUsd(-5_000_000n, 6)).toBe("-$5.00");
  });
});

describe("change", () => {
  it("is the percentage of the earlier amount, to one place, with a direction", () => {
    expect(change(112_500n, 100_000n)).toEqual({ direction: "up", percent: 12.5 });
    expect(change(80_000n, 100_000n)).toEqual({ direction: "down", percent: 20 });
    expect(change(100_000n, 100_000n)).toEqual({ direction: "flat", percent: 0 });
  });

  it("truncates toward zero rather than rounding up a claim", () => {
    expect(change(100_099n, 100_000n)).toEqual({ direction: "flat", percent: 0 }); // 0.099% is under a tenth of a percent
    expect(change(100_100n, 100_000n)).toEqual({ direction: "up", percent: 0.1 });
    expect(change(99_901n, 100_000n)).toEqual({ direction: "flat", percent: 0 });
  });

  it("is new when there was nothing before, and flat when there is still nothing", () => {
    expect(change(5n, 0n)).toEqual({ direction: "new", percent: null });
    expect(change(0n, 0n)).toEqual({ direction: "flat", percent: 0 });
    expect(change(0n, 5n)).toEqual({ direction: "down", percent: 100 });
  });

  it("is said in words a person reads", () => {
    expect(changeWords(change(112_500n, 100_000n), "the 7 days before")).toBe("Up 12.5% on the 7 days before");
    expect(changeWords(change(80_000n, 100_000n), "the 7 days before")).toBe("Down 20% on the 7 days before");
    expect(changeWords(change(5n, 0n), "the 7 days before")).toBe("New: nothing the 7 days before");
    expect(changeWords(change(0n, 0n), "the 7 days before")).toBe("No change on the 7 days before");
  });
});
