// MONEY, AS EXACT INTEGERS. An amount of a token is a whole number of its smallest unit (USDC has 6 decimals, so 1.5 USDC is 1500000n) and is never
// held as a floating-point number: 0.1 + 0.2 is not 0.3 there, and a total that is a cent out is a wrong total. The only rounding is the one a
// person asks for by choosing how many digits to show, and it is half up (0.005 shows as 0.01), the way every bank statement does it.

const group = (digits: string): string => digits.replace(/\B(?=(\d{3})+(?!\d))/g, ",");

/**
 * An amount for a person to read: grouped in thousands, `fraction` digits after the point (default 2), rounded half up.
 * formatUnits(1240500000n, 6) is "1,240.50"; formatUnits(1000301n, 6, 6) is "1.000301" (the full exact amount, as a receipt shows it).
 */
export function formatUnits(units: bigint, decimals: number, fraction = 2): string {
  if (!Number.isInteger(decimals) || decimals < 0) throw new RangeError("decimals must be a whole number, zero or more");
  if (!Number.isInteger(fraction) || fraction < 0) throw new RangeError("fraction must be a whole number, zero or more");
  const negative = units < 0n;
  const abs = negative ? -units : units;
  let scaled: bigint;
  if (fraction >= decimals) scaled = abs * 10n ** BigInt(fraction - decimals);
  else {
    const factor = 10n ** BigInt(decimals - fraction);
    scaled = (abs + factor / 2n) / factor;
  }
  const one = 10n ** BigInt(fraction);
  const whole = group((scaled / one).toString());
  const rest = fraction === 0 ? "" : `.${(scaled % one).toString().padStart(fraction, "0")}`;
  return `${negative && scaled !== 0n ? "-" : ""}${whole}${rest}`;
}

/** Dollars, for a token that is worth a dollar each (USDC): "$1,240.50". */
export const formatUsd = (units: bigint, decimals: number, fraction = 2): string => {
  const text = formatUnits(units, decimals, fraction);
  return text.startsWith("-") ? `-$${text.slice(1)}` : `$${text}`;
};

export type Change = { direction: "up" | "down" | "flat" | "new"; percent: number | null };

/**
 * How much more or less than before, as the words a person reads: "up 12.5%". A rise from nothing is "new" (there is no percentage of zero),
 * and no change at all is "flat". The percentage is rounded to one place.
 */
export function change(current: bigint, previous: bigint): Change {
  if (previous === 0n) return current === 0n ? { direction: "flat", percent: 0 } : { direction: "new", percent: null };
  const tenths = ((current - previous) * 1000n) / previous; // tenths of a percent, truncated toward zero
  const percent = Number(tenths) / 10;
  return { direction: percent > 0 ? "up" : percent < 0 ? "down" : "flat", percent: Math.abs(percent) };
}

/** The words for a change: "Up 12.5% on the 7 days before", "New: nothing in the 7 days before", "No change on the 7 days before". */
export function changeWords(value: Change, versus: string): string {
  if (value.direction === "new") return `New: nothing ${versus}`;
  if (value.direction === "flat") return `No change on ${versus}`;
  return `${value.direction === "up" ? "Up" : "Down"} ${value.percent}% on ${versus}`;
}
