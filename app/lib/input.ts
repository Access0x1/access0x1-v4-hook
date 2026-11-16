// POSTEL'S LAW: be liberal in what you accept, conservative in what you send.
//
// A person pastes an address with spaces around it, in capitals, with an upper-case 0X, in a sentence ("payout: 0x…"), between quotes or
// with a full stop after it, and types a merchant id as "6", "#6" or "merchant 6". All of that is accepted. What leaves this file is
// one thing only: a checksummed address, or a whole number. Whatever is ambiguous is refused with a plain hint instead of guessed at:
//   - two different addresses (or two numbers) in one box;
//   - an address of mixed case whose checksum is wrong (that is a typo, not a style);
//   - a number that is zero, or does not fit the router's id.
// The calls table (lib/calls.ts) still decides what a transaction may be: this file only makes the boxes forgiving.

import { getAddress, isAddress, type Address } from "viem";

export type Parsed<T> = { ok: true; value: T } | { ok: false; reason: "empty" | "not-an-address" | "several" | "bad-checksum" | "not-a-number" | "out-of-range"; hint: string };

// Spaces that are not spaces: no-break, zero-width and the byte-order mark (they ride along when text is copied from a web page).
const INVISIBLE = /[\u00A0\u200B-\u200D\u2060\uFEFF]/g;
const ADDRESS = /(?<![0-9a-zA-Z])0[xX][0-9a-fA-F]{40}(?![0-9a-zA-Z])/g;

/** An address as people paste it. Only the checksummed form comes out. */
export function parseAddress(text: string): Parsed<Address> {
  const cleaned = text.replace(INVISIBLE, " ").trim();
  if (!cleaned) return { ok: false, reason: "empty", hint: "Paste the address." };
  let found = [...cleaned.matchAll(ADDRESS)].map((m) => m[0]);
  // 40 hex characters with no 0x at all, on their own: a wallet's "copy" sometimes drops it.
  if (found.length === 0 && /^[0-9a-fA-F]{40}$/.test(cleaned)) found = [`0x${cleaned}`];
  const distinct = [...new Set(found.map((a) => a.toLowerCase()))];
  if (distinct.length === 0) return { ok: false, reason: "not-an-address", hint: "That is not an address: it is 0x and 40 letters and digits." };
  if (distinct.length > 1) return { ok: false, reason: "several", hint: "There is more than one address in that box. Paste one." };
  const typed = `0x${(found[0] as string).slice(2)}`;
  const body = typed.slice(2);
  const mixed = /[a-f]/.test(body) && /[A-F]/.test(body);
  // Upper or lower case alone carries no checksum, so it is taken as it is; mixed case claims a checksum, so it must hold.
  if (mixed && !isAddress(typed, { strict: true })) return { ok: false, reason: "bad-checksum", hint: "A letter in that address is wrong (its capitals do not check out). Copy it again." };
  return { ok: true, value: getAddress(typed.toLowerCase()) };
}

const MAX_ID = (BigInt(1) << BigInt(64)) - BigInt(1);

/** A merchant id as people type it: "6", " 6 ", "#6", "merchant 6", "id: 6", "6.". A whole number above zero. */
export function parseMerchantId(text: string): Parsed<bigint> {
  const cleaned = text.replace(INVISIBLE, " ").trim();
  if (!cleaned) return { ok: false, reason: "empty", hint: "Type the merchant id." };
  // A number is digits, optionally grouped by commas in threes ("1,234") or joined by underscores ("1_000"). "6,7" is two numbers.
  const numbers = [...cleaned.matchAll(/\d{1,3}(?:,\d{3})+(?!\d)|\d+(?:_\d+)*/g)].map((m) => m[0].replace(/[_,]/g, ""));
  if (numbers.length === 0) return { ok: false, reason: "not-a-number", hint: "A merchant id is a number, like 6." };
  if (new Set(numbers).size > 1) return { ok: false, reason: "several", hint: "There is more than one number in that box. Type the merchant id only." };
  const id = BigInt(numbers[0] as string);
  if (id === BigInt(0) || id > MAX_ID) return { ok: false, reason: "out-of-range", hint: "That is not a merchant id: they start at 1." };
  return { ok: true, value: id };
}

/** The remembered or typed text of a merchant id, when it parses, else "". Used to refill the box. */
export const idText = (text: string | null | undefined): string => {
  const parsed = parseMerchantId(text ?? "");
  return parsed.ok ? parsed.value.toString() : "";
};
