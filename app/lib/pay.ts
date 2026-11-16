// THE TWO SIDES OF A PAYMENT, said the way a swap card says its two legs: what the person pays, and what the merchant receives once the router has taken
// its fee first. Pure arithmetic on whole token units (bigint), so a number on the card can be checked by hand and by a test; nothing here reads a chain.
//
//   pay      the router's quote for the price (router.quote(merchant, USDC, dollars)), read when the page was made
//   fee      pay x the platform fee in basis points / 10,000, rounded DOWN (the way the router rounds: measured 2026-11-15 on the recorded test router,
//            where $1.00 quoted 1.000301 USDC and the payment took 0.010003 of it and left 0.990298)
//   receive  pay minus fee
//
// The fee is the router's DEFAULT platform fee. A merchant or an app can have a rule of its own on top of it (lib/copy.ts says so under the button), so the
// receiving side is "what the default fee leaves", and the receipt (lib/receipt.ts), which reads the payment event, is what says what really happened.

import { amountText } from "./receipt";

export type Legs = { pay: bigint; fee: bigint; receive: bigint };

/** The three amounts of a payment of `gross` token units under a platform fee of `feeBps` basis points. Throws on a negative amount or a fee outside 0 to 10,000. */
export function payLegs(gross: bigint, feeBps: number): Legs {
  if (gross < 0n) throw new RangeError("An amount cannot be negative.");
  if (!Number.isInteger(feeBps) || feeBps < 0 || feeBps > 10_000) throw new RangeError("A fee is a whole number of basis points, from 0 to 10,000.");
  const fee = (gross * BigInt(feeBps)) / 10_000n;
  return { pay: gross, fee, receive: gross - fee };
}

export type LegsText = { pay: string; fee: string; receive: string };

/** The three amounts as the digits a person reads: every decimal the token has, trailing zeros past the cents trimmed (1000301 is "1.000301", 1000000 is "1.00"). */
export function legsText(legs: Legs, decimals: number): LegsText {
  return { pay: amountText(legs.pay, decimals), fee: amountText(legs.fee, decimals), receive: amountText(legs.receive, decimals) };
}

/**
 * What one whole token is worth in dollars at the router's quote for `usdAmount8` (a dollar amount with 8 decimals, the router's unit), as a decimal with `places`
 * digits, rounded half up: 1000301 USDC units quoted for $1.00 is "0.9997". Null when nothing was quoted (zero), so a page never divides by it.
 */
export function unitPrice(usdAmount8: bigint, gross: bigint, decimals: number, places = 4): string | null {
  if (gross <= 0n || usdAmount8 < 0n) return null;
  if (!Number.isInteger(decimals) || decimals < 0 || !Number.isInteger(places) || places < 0) throw new RangeError("Decimals and places are whole numbers, zero or more.");
  const scale = 10n ** BigInt(places);
  const numerator = usdAmount8 * 10n ** BigInt(decimals) * scale;
  const denominator = gross * 10n ** 8n;
  const scaled = (2n * numerator + denominator) / (2n * denominator);
  const digits = scaled.toString().padStart(places + 1, "0");
  return places === 0 ? digits : `${digits.slice(0, -places)}.${digits.slice(-places)}`;
}
