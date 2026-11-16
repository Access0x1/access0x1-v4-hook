// THE QR CODE: lib/qr.ts (the encoder), components/kit/qr.tsx (the picture and the words under it) and its demo, held to other programs' output, to the structure the standard fixes, and to a reader written
// again in this file that shares none of the encoder's code.
//
// WHERE THE GOLDEN MATRICES COME FROM. They were generated and decoded on 2026-11-15, on Node 22.22.2, in a scratch directory outside this repository (nothing from it is added here), with
//   qrcode 1.5.4   (node-qrcode; every text given as one segment forced to byte mode; all eight masks built with qrcode.create({ maskPattern }) and the one taken that has the fewest penalty points, a tie to the
//                   lowest, scored with qrcode's own N1, N2 and N3 and the symmetric N4 below),
//   jsqr 1.4.0     (every golden is decoded back to its exact text from a bitmap with a quiet zone of 4 squares and 8 pixels a square), and
//   pngjs 7.0.0    (the same bitmaps read back through a PNG).
// The same run compared encodeQr with qrcode square for square on 3,120 texts (120 at the edges of every version and level, 3,000 at random): all 3,120 are identical to qrcode's matrix at its fewest-points mask;
// 200 random texts and the 120 edge texts were decoded by jsqr, through the raw bitmap and through a PNG, and every one came back as the exact text and the exact bytes; and a code with a block of squares flipped
// beyond repair was NOT decoded, so a decode means something.
//
// WHERE qrcode AS IT COMES DIFFERS, AND WHY. qrcode's own choice of mask differed from the one above in 80 of those 3,120 texts, and in every one of the 80 the whole difference is its rule N4: it charges
// |ceil(dark share / 5%) - 10| steps, which is not symmetric about half (a code 50 to 55 percent dark costs it a step, one 45 to 50 percent dark costs it nothing), where the standard's 50 +/- 5k% is. The test
// "N4 is symmetric about half" holds that, and one golden is a text where qrcode as it comes picks mask 7 and the standard's rule mask 2. What the standard's wording leaves open about N3 (a pattern against
// the edge of the symbol) is read here as qrcode reads it; counting such a pattern would pick another mask for about three texts in ten (896 of the 3,120), and a scanner reads every mask.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it } from "vitest";

import { QrDemo } from "../components/kit/demos/qr";
import { Qr } from "../components/kit/qr";
import { QR_BYTE_CAPACITY, QR_LEVELS, QR_MAX_VERSION, QR_QUIET_ZONE, QR_RECOVERY_PERCENT, encodeQr, markUnseen, qrByteLength, qrPath, qrPenalty, type QrEcc } from "../lib/qr";

// react-dom comes with no types here and no types package may be added, so the server renderer is loaded by name and typed by the one thing this file uses of it.
const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };

// ---- the standard's numbers, typed again here (from the reference's tables, not read from lib/qr.ts) ------------------------------------------------------------------------------------------

/** The most bytes of text each version 1 to 10 holds, by level. */
const CAPACITY: Record<QrEcc, number[]> = {
  L: [17, 32, 53, 78, 106, 134, 154, 192, 230, 271],
  M: [14, 26, 42, 62, 84, 106, 122, 152, 180, 213],
  Q: [11, 20, 32, 46, 60, 74, 86, 108, 130, 151],
  H: [7, 14, 24, 34, 44, 58, 64, 84, 98, 119],
};
const TOTAL_CODEWORDS = [26, 44, 70, 100, 134, 172, 196, 242, 292, 346];
const REMAINDER_BITS = [0, 7, 7, 7, 7, 7, 0, 0, 0, 0];
/** Error-correction codewords in all, and the number of blocks, by level and version. */
const EC_TOTAL: Record<QrEcc, number[]> = {
  L: [7, 10, 15, 20, 26, 36, 40, 48, 60, 72],
  M: [10, 16, 26, 36, 48, 64, 72, 88, 110, 130],
  Q: [13, 22, 36, 52, 72, 96, 108, 132, 160, 192],
  H: [17, 28, 44, 64, 88, 112, 130, 156, 192, 224],
};
const EC_BLOCKS: Record<QrEcc, number[]> = {
  L: [1, 1, 1, 1, 1, 2, 2, 2, 2, 4],
  M: [1, 1, 1, 2, 2, 4, 4, 4, 5, 5],
  Q: [1, 1, 2, 2, 4, 4, 6, 6, 8, 8],
  H: [1, 1, 2, 4, 4, 4, 5, 6, 8, 8],
};
const LEVEL_BITS: Record<QrEcc, number> = { L: 1, M: 0, Q: 3, H: 2 };
const LEVEL_OF_BITS: Record<number, QrEcc> = { 1: "L", 0: "M", 3: "Q", 2: "H" };
/** The format information of every level and mask 0 to 7, as the standard prints it (before nothing is hidden: these are the 15 bits as drawn). */
const FORMAT_WORDS: Record<QrEcc, string[]> = {
  L: ["111011111000100", "111001011110011", "111110110101010", "111100010011101", "110011000101111", "110001100011000", "110110001000001", "110100101110110"],
  M: ["101010000010010", "101000100100101", "101111001111100", "101101101001011", "100010111111001", "100000011001110", "100111110010111", "100101010100000"],
  Q: ["011010101011111", "011000001101000", "011111100110001", "011101000000110", "010010010110100", "010000110000011", "010111011011010", "010101111101101"],
  H: ["001011010001001", "001001110111110", "001110011100111", "001100111010000", "000011101100010", "000001001010101", "000110100001100", "000100000111011"],
};
/** The version information of versions 7 to 10: six bits of version and twelve of remainder. */
const VERSION_WORDS: Record<number, number> = { 7: 0x07c94, 8: 0x085bc, 9: 0x09a99, 10: 0x0a4d3 };

const MASKS: ((row: number, col: number) => boolean)[] = [
  (i, j) => (i + j) % 2 === 0,
  (i) => i % 2 === 0,
  (_, j) => j % 3 === 0,
  (i, j) => (i + j) % 3 === 0,
  (i, j) => (Math.floor(i / 2) + Math.floor(j / 3)) % 2 === 0,
  (i, j) => ((i * j) % 2) + ((i * j) % 3) === 0,
  (i, j) => (((i * j) % 2) + ((i * j) % 3)) % 2 === 0,
  (i, j) => (((i + j) % 2) + ((i * j) % 3)) % 2 === 0,
];

const sizeOf = (version: number): number => 17 + 4 * version;

// ---- texts of an exact size ---------------------------------------------------------------------------------------------------------------------------------------------------------------

const rep = (base: string, n: number): string => base.repeat(Math.ceil(n / base.length)).slice(0, n);
const FOX = "The quick brown fox jumps over the lazy dog. ";
const DIG = "0123456789";
const WEB = "go.example/q7?pay=42&t=12&ref=table-";
const LOR = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ";
const bytes = (text: string): number[] => Array.from(new TextEncoder().encode(text));

/** A text of exactly `n` bytes made of characters that take one, two, three and four bytes in turn. */
function mixed(n: number): string {
  const cycle = ["a", "é", "€", "😀"];
  let text = "";
  let used = 0;
  for (let i = 0; used < n; i++) {
    let next = cycle[i % cycle.length] as string;
    if (bytes(next).length > n - used) next = "z";
    text += next;
    used += bytes(next).length;
  }
  return text;
}

function make(text: string, ecc?: QrEcc) {
  const result = encodeQr(text, ecc ? { ecc } : undefined);
  if (!result.ok) throw new Error(`refused: ${result.reason}`);
  return result;
}

// ---- a reader written again, sharing nothing with the encoder: it only looks at the finished squares -----------------------------------------------------------------------------------

/** The centres of a version's alignment patterns, from the standard's formula (the encoder keeps a table instead). */
function alignmentCentres(version: number): number[] {
  if (version === 1) return [];
  const count = Math.floor(version / 7) + 2;
  const step = Math.ceil((version * 4 + 4) / (count * 2 - 2)) * 2;
  const centres = [6];
  for (let at = sizeOf(version) - 7; centres.length < count; at -= step) centres.splice(1, 0, at);
  return centres;
}

/** True where a square is part of a function pattern or of the format or version information, so it carries no data and is never masked. */
function isFunction(version: number, row: number, col: number): boolean {
  const size = sizeOf(version);
  if ((row < 9 && col < 9) || (row < 9 && col >= size - 8) || (row >= size - 8 && col < 9)) return true; // the finders, their separators and the format information
  if (row === 6 || col === 6) return true; // the timing lines
  const at = alignmentCentres(version);
  for (let i = 0; i < at.length; i++) {
    for (let j = 0; j < at.length; j++) {
      const finderCorner = (i === 0 && j === 0) || (i === 0 && j === at.length - 1) || (i === at.length - 1 && j === 0);
      if (!finderCorner && Math.abs(row - (at[i] as number)) <= 2 && Math.abs(col - (at[j] as number)) <= 2) return true;
    }
  }
  if (version >= 7 && ((row < 6 && col >= size - 11 && col < size - 8) || (col < 6 && row >= size - 11 && row < size - 8))) return true;
  return false;
}

/** Where the 15 bits of format information sit, most significant first: the copy round the top left finder, and the copy split between the other two. */
const formatCopies = (size: number): [number, number][][] => [
  [[8, 0], [8, 1], [8, 2], [8, 3], [8, 4], [8, 5], [8, 7], [8, 8], [7, 8], [5, 8], [4, 8], [3, 8], [2, 8], [1, 8], [0, 8]],
  [...Array.from({ length: 7 }, (_, i): [number, number] => [size - 1 - i, 8]), ...Array.from({ length: 8 }, (_, i): [number, number] => [8, size - 8 + i])],
];

/** The remainder of a bit string, read as a polynomial over GF(2), divided by a generator polynomial. A valid BCH word leaves none. */
function gf2Remainder(value: number, generator: number): number {
  const top = 31 - Math.clz32(generator);
  for (let bit = 31 - Math.clz32(value); bit >= top; bit--) if ((value >>> bit) & 1) value ^= generator << (bit - top);
  return value;
}

/** The 15 format bits of a level and a mask, worked out (the encoder works them out another way). */
function formatWord(ecc: QrEcc, mask: number): number {
  const data = (LEVEL_BITS[ecc] << 3) | mask;
  return ((data << 10) | gf2Remainder(data << 10, 0x537)) ^ 0x5412;
}

/** Multiplication in GF(256) by shifting and adding, x^8 + x^4 + x^3 + x^2 + 1 (the encoder uses log tables). */
function gmul(a: number, b: number): number {
  let product = 0;
  for (let i = 0; i < 8; i++) {
    if (b & 1) product ^= a;
    const carry = a & 0x80;
    a = (a << 1) & 0xff;
    if (carry) a ^= 0x1d;
    b >>= 1;
  }
  return product;
}

/** The Reed-Solomon codewords of a block, by long division of the data by the generator polynomial. */
function rsCodewords(data: number[], degree: number): number[] {
  let generator = [1];
  let root = 1;
  for (let i = 0; i < degree; i++) {
    const next = new Array<number>(generator.length + 1).fill(0);
    generator.forEach((coefficient, j) => {
      next[j] ^= coefficient;
      next[j + 1] ^= gmul(coefficient, root);
    });
    generator = next;
    root = gmul(root, 2);
  }
  const rest = [...data, ...new Array<number>(degree).fill(0)];
  for (let i = 0; i < data.length; i++) {
    const factor = rest[i] as number;
    if (factor !== 0) for (let j = 1; j < generator.length; j++) rest[i + j] ^= gmul(generator[j] as number, factor);
  }
  return rest.slice(data.length);
}

type Read = { version: number; ecc: QrEcc; mask: number; text: string; textBytes: number[]; free: number; blocks: number };

/** Reads a finished symbol back: format information (both copies), the data squares unmasked, the blocks, every block's Reed-Solomon codewords, the padding, and the bytes. */
function read(modules: boolean[][]): Read {
  const size = modules.length;
  const version = (size - 17) / 4;
  expect(Number.isInteger(version) && version >= 1 && version <= QR_MAX_VERSION, `size ${size}`).toBe(true);
  const copies = formatCopies(size).map((spots) => spots.reduce((word, [r, c]) => (word << 1) | (modules[r]?.[c] ? 1 : 0), 0));
  expect(copies[0], "the two copies of the format information").toBe(copies[1]);
  expect(gf2Remainder((copies[0] as number) ^ 0x5412, 0x537), "the format information is a valid word").toBe(0);
  const info = ((copies[0] as number) ^ 0x5412) >> 10;
  const ecc = LEVEL_OF_BITS[info >> 3] as QrEcc;
  const mask = info & 7;

  const bits: number[] = [];
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let step = 0; step < size; step++) {
      for (let k = 0; k < 2; k++) {
        const col = right - k;
        const row = ((right + 1) & 2) === 0 ? size - 1 - step : step;
        if (!isFunction(version, row, col)) bits.push((modules[row]?.[col] ? 1 : 0) ^ ((MASKS[mask] as (r: number, c: number) => boolean)(row, col) ? 1 : 0));
      }
    }
  }
  const total = TOTAL_CODEWORDS[version - 1] as number;
  const words = Array.from({ length: total }, (_, i) => bits.slice(i * 8, i * 8 + 8).reduce((w, b) => (w << 1) | b, 0));
  expect(
    bits.slice(total * 8).every((b) => b === 0),
    "the squares left over after the codewords are light",
  ).toBe(true);

  const blocks = EC_BLOCKS[ecc][version - 1] as number;
  const eccLength = (EC_TOTAL[ecc][version - 1] as number) / blocks;
  const shortBlocks = blocks - (total % blocks);
  const shortData = Math.floor(total / blocks) - eccLength;
  const lengths = Array.from({ length: blocks }, (_, i) => shortData + (i < shortBlocks ? 0 : 1));
  const dataBlocks: number[][] = lengths.map(() => []);
  const eccBlocks: number[][] = lengths.map(() => []);
  let at = 0;
  for (let i = 0; i <= shortData; i++) for (let b = 0; b < blocks; b++) if (i < (lengths[b] as number)) (dataBlocks[b] as number[]).push(words[at++] as number);
  for (let i = 0; i < eccLength; i++) for (let b = 0; b < blocks; b++) (eccBlocks[b] as number[]).push(words[at++] as number);
  expect(at, "every codeword was dealt to a block").toBe(total);
  for (let b = 0; b < blocks; b++) expect(rsCodewords(dataBlocks[b] as number[], eccLength), `error correction of block ${b + 1} of ${blocks}`).toEqual(eccBlocks[b]);

  const data = dataBlocks.flat();
  const stream = data.flatMap((w) => Array.from({ length: 8 }, (_, i) => (w >> (7 - i)) & 1));
  let pos = 0;
  const take = (n: number): number => {
    let value = 0;
    for (let i = 0; i < n; i++) value = (value << 1) | (stream[pos++] as number);
    return value;
  };
  expect(take(4), "the mode is byte").toBe(0b0100);
  const count = take(version < 10 ? 8 : 16);
  const textBytes = Array.from({ length: count }, () => take(8));
  // after the bytes: up to four zero bits, zeros to the end of the byte, then the pads 0xEC and 0x11 in turn
  const tail: number[] = new Array<number>(Math.min(4, stream.length - pos)).fill(0);
  while ((pos + tail.length) % 8 !== 0) tail.push(0);
  for (let pad = 0xec; pos + tail.length < stream.length; pad ^= 0xec ^ 0x11) for (let i = 7; i >= 0; i--) tail.push((pad >> i) & 1);
  expect(stream.slice(pos), "the terminator and the padding").toEqual(tail);
  return { version, ecc, mask, text: new TextDecoder("utf-8", { fatal: true }).decode(Uint8Array.from(textBytes)), textBytes, free: bits.length, blocks };
}

// ---- scoring written again: strings and regular expressions, the rules as the header of lib/qr.ts states them ------------------------------------------------------------------------

function naivePenalty(m: boolean[][]): number {
  const n = m.length;
  const rows = m.map((row) => row.map((d) => (d ? "1" : "0")).join(""));
  const cols = Array.from({ length: n }, (_, c) => m.map((row) => (row[c] ? "1" : "0")).join(""));
  let points = 0;
  for (const line of [...rows, ...cols]) {
    for (const run of line.match(/0{5,}|1{5,}/g) ?? []) points += 3 + (run.length - 5); // N1
    points += 40 * ((line.match(/(?=10111010000)/g) ?? []).length + (line.match(/(?=00001011101)/g) ?? []).length); // N3, every window, overlapping ones too
  }
  for (let r = 0; r + 1 < n; r++) for (let c = 0; c + 1 < n; c++) if (m[r]?.[c] === m[r]?.[c + 1] && m[r]?.[c] === m[r + 1]?.[c] && m[r]?.[c] === m[r + 1]?.[c + 1]) points += 3; // N2
  const dark = m.flat().filter(Boolean).length;
  return points + 10 * Math.floor((Math.abs(2 * dark - n * n) * 10) / (n * n)); // N4: whole steps of 5 percent from half
}

/** The eight symbols that the same data can be drawn as: the mask in use is taken off, each mask is put on, and its own format information is written. */
function candidates(modules: boolean[][], seen: Read): boolean[][][] {
  const size = modules.length;
  const spots = formatCopies(size);
  const used = MASKS[seen.mask] as (r: number, c: number) => boolean;
  return MASKS.map((mask, m) => {
    // a data square is the square as the data has it (taken from the symbol by undoing the mask in use) flipped where this mask says
    const out = modules.map((row, r) => row.map((dark, c) => (isFunction(seen.version, r, c) ? dark : (Number(dark) ^ Number(used(r, c)) ^ Number(mask(r, c))) === 1)));
    const word = formatWord(seen.ecc, m);
    for (const copy of spots) copy.forEach(([r, c], k) => ((out[r] as boolean[])[c] = ((word >> (14 - k)) & 1) === 1));
    return out;
  });
}

/** Hex of each row, the first square in the top bit of the first byte and the last byte filled with light squares on the right: the form the golden matrices are kept in. */
const hexRows = (modules: boolean[][]): string[] =>
  modules.map((row) => {
    let out = "";
    for (let i = 0; i < row.length; i += 8) {
      let b = 0;
      for (let j = 0; j < 8; j++) b = (b << 1) | (row[i + j] ? 1 : 0);
      out += b.toString(16).padStart(2, "0");
    }
    return out;
  });

// ---- the golden matrices -----------------------------------------------------------------------------------------------------------------------------------------------------------------

type Golden = { name: string; text: string; ecc: QrEcc; version: number; mask: number; rows: string };

const GOLDENS: Golden[] = [
  {
    name: "v1 L",
    text: "hello",
    ecc: "L",
    version: 1,
    mask: 7,
    rows: `
      fe5bf8 82d208 bacae8 ba52e8 ba8ae8 829a08 feabf8 00f800 d363b0 7dc218 37ac68 149058 0b6a80 00f1a8 fee570 827d80 ba5388
      bab178 ba68a8 82e600 feb950
    `,
  },
  {
    name: "v1 M",
    text: "Hello, World!",
    ecc: "M",
    version: 1,
    mask: 6,
    rows: `
      fea3f8 82da08 ba9ae8 ba32e8 babae8 824208 feabf8 004000 9f94b8 152fe0 5a3c38 65eca0 db9dd0 00a0d8 feaba0 828ef8 baacd0
      ba9000 ba2df8 822bf8 fef600
    `,
  },
  {
    name: "v1 Q (the most it holds)",
    text: "pay table 1",
    ecc: "Q",
    version: 1,
    mask: 0,
    rows: `
      fe93f8 828208 bae2e8 bab2e8 baaae8 823a08 feabf8 00c800 6b3af8 ac73d8 97c3f8 c54990 c670c8 0081e8 feaff8 827448 baf080
      ba35d0 ba8ba8 828510 fe2dd8
    `,
  },
  {
    name: "v1 H (the most it holds)",
    text: "QR-CODE",
    ecc: "H",
    version: 1,
    mask: 1,
    rows: `
      fe3bf8 82fa08 bab2e8 baf2e8 baeae8 82aa08 feabf8 007000 27ddf0 ec9a10 ab4dc8 347d10 dbead8 009e70 fec4a8 82f058 ba4ce8
      ba6e00 ba8a98 8235c0 fe5c68
    `,
  },
  {
    name: "v2 M",
    text: "go.example/q7?pay=42&t=12",
    ecc: "M",
    version: 2,
    mask: 4,
    rows: `
      fe813f80 8264a080 ba2bae80 bab42e80 baa5ae80 82cca080 feaabf80 00898000 8bca7c80 24658e00 9bd58500 b5319a80 fedab300
      a4678c00 27272200 35482280 e3d9ff80 008d8a00 fe92ae00 82218a00 baa2fa00 ba79e180 ba5ab300 82125300 fe826380
    `,
  },
  {
    name: "v2 Q (the most it holds)",
    text: "Order A-1040 / 2 pcs",
    ecc: "Q",
    version: 2,
    mask: 6,
    rows: `
      fe243f80 82de2080 ba6dae80 badcae80 bab22e80 823ca080 feaabf80 00cd0000 5ebb6d00 09f1ce00 475f7c80 e112e700 070fe580
      e8f35d00 fbc36380 85713700 a3e2fa00 00888b80 fe64ac80 82ae8880 ba8dfd80 baa8a380 ba3b0d80 82d87780 fe1ffe80
    `,
  },
  {
    name: "v2 H",
    text: "0123456789AB",
    ecc: "H",
    version: 2,
    mask: 7,
    rows: `
      feec3f80 8297a080 ba422e80 bac3ae80 baa52e80 8287a080 feaabf80 00778000 12009d80 08bd3480 9ec49a80 39a55500 abeb7480
      19cfc680 962a7d80 49e90500 ee1cfe80 00998980 fe0caa80 824c8f00 ba25fc00 ba898900 ba6bbc80 82411400 fe009d80
    `,
  },
  {
    name: "v3 M, UTF-8: two, three and four byte characters",
    text: "Café ☕ 日本語 🚀 €5",
    ecc: "M",
    version: 3,
    mask: 6,
    rows: `
      fe9f1bf8 82df6208 ba9e6ae8 ba5332e8 bac56ae8 826e7208 feaaabf8 000a3800 9f9ffcb8 c1e23028 ca1a7848 2dc326a0 2f4618c8
      c0102a48 76eb7208 24b6f1b8 13297710 f9a86600 e69ea9e8 d12de898 eecc6ff8 00f4e8a8 feddda80 82dce8b8 bafdafa0 bac69a50
      ba629cd8 82550588 fea274e0
    `,
  },
  {
    name: "v1 M, a text where qrcode as it comes picks mask 7 and the standard's rule picks mask 2",
    text: rep(FOX, 5),
    ecc: "M",
    version: 1,
    mask: 2,
    rows: `
      fe03f8 821a08 bac2e8 babae8 ba8ae8 829208 feabf8 00c000 be53e0 6d3e08 3a6b30 cd7e60 23e910 00a970 fe54f0 82e1b0 ba9490
      badf20 bacb20 827e60 fe8950
    `,
  },
  {
    name: "v5 L",
    text: rep(FOX, 100),
    ecc: "L",
    version: 5,
    mask: 4,
    rows: `
      feeb833bf8 82e0326208 bab34d12e8 bad7b1f2e8 ba07857ae8 829870c208 feaaaaabf8 004bed3800 ce1276a178 342b21f4d0
      7edf439fa0 8011d58da0 42cbce8b28 7467e538b0 b221a334a0 2488e51530 b3fddd8728 1c2d897880 bbb3271e10 c5f1c7a620
      d6e8460f38 9dbba01da0 4399eb5080 d1017f01f0 ffb94e9720 8d77839880 2b3b831be0 09e3deb930 ffaa7fafb8 00b725e898
      fe59418ac0 82914498b0 bad85e8ff8 ba158b7e00 ba39e1bb40 829bdc85b0 fec14f9238
    `,
  },
  {
    name: "v5 M",
    text: rep(WEB, 80),
    ecc: "M",
    version: 5,
    mask: 2,
    rows: `
      fe5f5d23f8 8205889208 baf8ac3ae8 bae1c072e8 baeffdeae8 8285a43208 feaaaaabf8 00dc36b000 be1dc25be0 b08b3d6920
      5f8f821448 2da31c2a10 9ad9735ef0 603cbfa920 9e57281a78 9c7d042e08 ef844347e8 78ebf5e500 9a0e08b798 e4949d27d0
      bb20d25bf8 e966f9a110 627186d918 2dff8c0f98 13dbc2dbb0 c5b31d0420 96a5ce35b8 81551e1d08 a21b4a5fa8 00a4bd28e0
      fe712eead8 829aaf1898 baf230ffe8 baddfd26d8 ba844ad518 824a8d8d48 febe78d638
    `,
  },
  {
    name: "v5 Q, blocks of two lengths",
    text: rep(LOR, 55),
    ecc: "Q",
    version: 5,
    mask: 4,
    rows: `
      fe1162fbf8 8264804208 baa4071ae8 ba4c1172e8 bacaa51ae8 82c11a4a08 feaaaaabf8 0025c71800 4ae62495a0 d16039f880
      e7d2c51080 7c59e791a8 12b66e8f30 9937c5d8e0 e29eb19560 59ca1bb330 a7a39b8630 557ad070e8 17777c3c00 f8584eb228
      3a08f78778 00e7311cf0 3b72d718c0 048f173a20 9761260360 d5dabd5880 2eb297db00 1130c5b8a8 c255368fa8 00d90308e0
      fe6267aa80 821af5a8a8 ba83088ff0 ba64b2e310 ba7d374f50 82b4ff87f0 fe3d8eb7b8
    `,
  },
  {
    name: "v5 H (the most it holds), blocks of two lengths",
    text: rep(DIG, 44),
    ecc: "H",
    version: 5,
    mask: 2,
    rows: `
      feff5c63f8 8280969a08 bae8948ae8 ba7178dae8 ba199122e8 82abc69208 feaaaaabf8 00f1c38800 3acb22df38 1c3c862450
      8a3b95faa8 cd08efb558 87970e4ba8 94dd076450 47eeb79e48 d192038b48 2b6c635ba8 80190e6450 3bcfc11788 9004f92e48
      877d175bb0 dd6eaea450 c311259ee8 2d7e52bc40 433f00dba8 9435bee410 a28a5a1748 94f9f39348 b619644fa8 00ceb9e8d0
      fe27fa0a88 8200d2b8d8 ba97d05fa0 ba87f5bbc0 bad03e8468 825a7d8fc8 fe21265638
    `,
  },
  {
    name: "v7 L, version information",
    text: rep(FOX, 150),
    ecc: "L",
    version: 7,
    mask: 1,
    rows: `
      fea8ae3acbf8 82c8e5275208 ba379ba352e8 ba4dce335ae8 bab08fa3bae8 82a948ba0208 feaaaaaaabf8 00f388c8b000 e6bb2ffce798
      6d7b20d094e8 32bfb2d4c1f8 e916644ebed0 6b9f3029a5c8 14bb3ac4d188 6e28c5984ce8 c4df157980c0 a7cb308ef498 891624cdd408
      737e12d055a8 b4e8a40a90c0 4fda6fde8f90 38c33899d888 6ac32adccab8 18d6c8dca8d0 7fab7f8edf88 a5033a144128 ffe87d5d9a48
      3d060519bdc0 ffa33fee9908 7dd73ac58648 aef9f51c5a28 d8a21c6ad6c0 8a7f2acfb350 d0d97305c930 0bd2b745dba8 781ab15a9308
      9b532fecffc8 008228d4c8a8 fe11eac1caa8 82e2d88df8c0 ba493feaafc8 ba2164404c90 baaa8cbd88f0 82a568ad85c0 fec228ead5c8
    `,
  },
  {
    name: "v7 Q, six blocks of two lengths, version information",
    text: rep(WEB, 80),
    ecc: "Q",
    version: 7,
    mask: 6,
    rows: `
      fe0832bbcbf8 82bd4e585208 ba2ba8a552e8 bac4358f1ae8 babfefd63ae8 827ac899c208 feaaaaaaabf8 00b3e8de0800 5ef92fcc46d0
      f1599b7ffe40 a78bf90570b8 95fb3c96ba30 d7aff04aa288 7834eb6fcee0 0260aaed4a20 a96176763f30 9f39c0f79310 9d6acb9b6da8
      db31355c5d88 616990f202f8 7fbe3f9f4f90 f8a658bab8e0 5ae35af3ea98 68f7a8a2d8b0 6f822f8affc0 ddc04c4bcb20 9fed04f955a0
      ec99b432f160 ae6ad152bad8 d0b9c53e23a8 3b6b546196c8 a090bf6c55a8 f7eeb5ed2050 dc209e8277a0 0b1848edee78 798cc325c6a8
      9bd1fffabfd8 00f0988a58c0 fe389abc8af0 82b248b248b0 bac90fc29f98 ba9cca736410 ba5970249b88 82eeeae45bb8 fe7f44805200
    `,
  },
  {
    name: "v10 L (the most it holds)",
    text: rep(LOR, 271),
    ecc: "L",
    version: 10,
    mask: 2,
    rows: `
      fe6617cb9c7f3f80 82f122f126012080 ba7738dee0bf2e80 ba95fc161e312e80 ba1216be94612e80 82b63aa22a062080 feaaaaaaaaaabf80
      001f6362d7ef8000 fbede83f3e705500 e8fa13b60d619d80 47e4e4c1ae82b300 1821255c85ac9f80 8eace86518440000 959207f688e8d280
      dbd751b47307b300 04f3598ac5cd1e00 9e34e02358501000 741e56c68d61da80 02226559fe06b600 a145a5cb93acbf00 e711e8235c625180
      599016974469d600 1287549172836b00 441377cc914c8f80 8e93ec271a220180 d4d207839d78cc80 cfdf657fe316fd00 989d7363c6988f00
      7ad9e82b3875ad00 88d557e398708e80 dfd3b27fbbd6fa00 104b1498e4cb6e00 5a43e80b1c001900 a15a07811ce07480 3b934e22af5e4700
      7db35959a7f92f00 bed1e93b7a340900 a47d13a65478c600 1317fdcf731f4600 94ab6590a58d2700 baa7f80f1d729c00 f53953a64de91280
      3a4572e76adf5100 81eaab9881fb6780 c62cf95b58321800 49f457a20d20e580 a6f4ff77eb175500 f804e148c1a92f00 0293e87f3a40f880
      00f903a388618f80 fe8045aa6a13af00 8224b423c5888f80 bad2f87f5e70fc00 bace13bb11607e00 ba8c6d834b5be200 82e43b16c7eec600
      fec5a8454d31a500
    `,
  },
  {
    name: "v10 M (the most it holds), 16-bit count",
    text: rep(FOX, 213),
    ecc: "M",
    version: 10,
    mask: 1,
    rows: `
      fe9a7cbbb3373f80 823df42e6e212080 ba9b2a7346772e80 ba7a099511152e80 ba617cfeea252e80 82a70ce33bb62080 feaaaaaaaaaabf80
      007ca8e3ce9a0000 a3090b3ed9891280 342083445cd11c80 d6f835b9d85dcf80 107d484e88cad580 2af6b608eeaa6c80 6c07d16444d54300
      a36bc199dcd5da80 08880a489ce80900 46f71b08e9db2c80 8d1ea968dc1d4080 532fdfec85509280 3d5888cec8fd5c00 ce196d5bac8b2800
      5c2e154cc4490580 df693db9dd9c5e80 b4d4760d8a9c4c80 e3bc724eeccf6d00 4da1b544d4dc4680 7fec40ff4985fc80 78c37223fab98800
      4a8fa56a8e8ead80 f8c93c6341858e80 3fa64cbe1cddf880 ecde4492eca9a580 3e533f379ca99400 01926a03cc54b100 c6fd7f2f85cde600
      00a66e138f8d3c00 1f78db128ceb1580 bde26f0389dce280 763f4f824c5d3480 28c5bd03eec9bc00 b6c0c766b98f3180 4d71303145c45380
      6a1658829159be80 f863173abd8bb500 9fdf1366cacf7580 75b72d104ccc0080 a73c4b8b95dcaf80 f90899d6b9897500 0356627eeefdfb00
      00aa7d2315d58c80 fec6fb6ac448a880 824f18a3ce9b8800 ba3a163ec989fc80 ba49d93a5cd12c00 bab2faefc85cff80 821bef0488ca5400
      fede7e3ceecbd480
    `,
  },
  {
    name: "v10 H (the most it holds), blocks of two lengths",
    text: rep(WEB, 119),
    ecc: "H",
    version: 10,
    mask: 2,
    rows: `
      feaad0762cb73f80 82e9cc17a6dd2080 bab404112dcf2e80 ba5195b62b552e80 ba4b8abe38212e80 82e389e3ce022080 feaaaaaaaaaabf80
      00ae77e34f8b8000 3aba79fef1737380 69ae6ea015a58480 0668d0359b4fff00 5c404ab551af1a00 7fd263715c645400 9ce9c3636169cd80
      972f30a5c787ac00 b130333798cdfa80 6f4667cb8a477100 f464b801b5f4c180 4e49bc26ba576700 b5a7a000f0e9cb80 f7008dd9ec103580
      75c21c3f24e5d380 8a377d44fad6e100 358ea131a5bb2e00 e2c5be30a2730000 d9105cdbf570c680 5fa460be8f02fd00 988c52e25fc88f00
      8a899e6b4437a800 98d13f22647c8b80 cfba64feea13fb00 745b925e70bd2700 f33c7602d1641800 4c0a410a24a03480 5b1b210442569f00
      74c1158387db3780 032230e1cc107d00 84768b337d755580 ab63598ac69a4200 70b837dbe4db2600 ce4d5df9a576f900 5de2274179312380
      e21688465256d700 d5401e8d7cbd2300 0b3428f2a0006d80 d89563a27470c480 a7d9196b22068100 f8ab5666bfa97700 03542e7f0f76f900
      00e5dd22a9a08d80 fe61c12b615bae00 8213cce231ba8b80 ba935dfec910fd00 ba9a843404711c00 bacbd59c7c1ea200 82552cbd36cdce00
      fe19e5b7b074a100
    `,
  },
];

describe("golden matrices: the squares of known texts, made by another program and decoded by a third", () => {
  it("has the cases the task asks for: versions 1, 2, 5, 7 and 10, every level, a multi-byte text and a text where the N4 rule decides", () => {
    expect(GOLDENS.length).toBeGreaterThanOrEqual(8);
    for (const v of [1, 2, 5, 7, 10]) expect(GOLDENS.some((g) => g.version === v), `version ${v}`).toBe(true);
    for (const level of QR_LEVELS) expect(GOLDENS.some((g) => g.ecc === level), `level ${level}`).toBe(true);
    expect(GOLDENS.some((g) => bytes(g.text).length !== g.text.length)).toBe(true);
    expect(GOLDENS.some((g) => /standard's rule picks/.test(g.name))).toBe(true);
  });

  for (const golden of GOLDENS) {
    it(`${golden.name}: every square, and the version, level and mask it was made with`, () => {
      const code = make(golden.text, golden.ecc);
      expect(code.version).toBe(golden.version);
      expect(code.ecc).toBe(golden.ecc);
      expect(code.size).toBe(sizeOf(golden.version));
      expect(hexRows(code.modules)).toEqual(golden.rows.trim().split(/\s+/));
      const seen = read(code.modules);
      expect(seen.mask).toBe(golden.mask);
      expect(seen.text).toBe(golden.text);
    });
  }
});

describe("the structure the standard fixes, in every version and level", () => {
  const dark = (m: boolean[][], r: number, c: number): boolean => Boolean(m[r]?.[c]);

  for (const level of QR_LEVELS) {
    for (let version = 1; version <= QR_MAX_VERSION; version++) {
      it(`version ${version}, level ${level}: finders, separators, timing, alignment, the dark square, both format copies${version >= 7 ? " and both version copies" : ""}`, () => {
        const code = make(rep(FOX, CAPACITY[level][version - 1] as number), level);
        const m = code.modules;
        const size = sizeOf(version);
        expect(code.version).toBe(version);
        expect(m).toHaveLength(size);
        for (const row of m) expect(row).toHaveLength(size);

        // the three finders (a 7 by 7 pattern: dark ring, light ring, dark 3 by 3 core) and the light separators on their inner sides
        for (const [r0, c0] of [[0, 0], [0, size - 7], [size - 7, 0]] as const) {
          for (let r = 0; r < 7; r++) for (let c = 0; c < 7; c++) expect(dark(m, r0 + r, c0 + c), `finder at ${r0},${c0}: ${r},${c}`).toBe(r === 0 || r === 6 || c === 0 || c === 6 || (r >= 2 && r <= 4 && c >= 2 && c <= 4));
        }
        for (let i = 0; i < 8; i++) {
          expect([dark(m, 7, i), dark(m, i, 7)], "top left separator").toEqual([false, false]);
          expect([dark(m, 7, size - 1 - i), dark(m, i, size - 8)], "top right separator").toEqual([false, false]);
          expect([dark(m, size - 8, i), dark(m, size - 1 - i, 7)], "bottom left separator").toEqual([false, false]);
        }
        // the timing lines between the finders: dark on the even squares, light on the odd
        for (let i = 8; i < size - 8; i++) expect([dark(m, 6, i), dark(m, i, 6)], `timing ${i}`).toEqual([i % 2 === 0, i % 2 === 0]);
        // the dark square at row 4 * version + 9, column 8
        expect(dark(m, 4 * version + 9, 8)).toBe(true);
        // the alignment patterns: dark ring, light ring, dark centre
        const at = alignmentCentres(version);
        for (let i = 0; i < at.length; i++) {
          for (let j = 0; j < at.length; j++) {
            if ((i === 0 && j === 0) || (i === 0 && j === at.length - 1) || (i === at.length - 1 && j === 0)) continue;
            for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) expect(dark(m, (at[i] as number) + dr, (at[j] as number) + dc), `alignment ${at[i]},${at[j]}`).toBe(Math.max(Math.abs(dr), Math.abs(dc)) !== 1);
          }
        }
        // both copies of the format information are the same valid word, and it is the word of this level and mask
        const [first, second] = formatCopies(size).map((spots) => spots.reduce((word, [r, c]) => (word << 1) | (dark(m, r, c) ? 1 : 0), 0)) as [number, number];
        expect(first).toBe(second);
        expect(gf2Remainder(first ^ 0x5412, 0x537)).toBe(0);
        const mask = ((first ^ 0x5412) >> 10) & 7;
        expect(first.toString(2).padStart(15, "0")).toBe(FORMAT_WORDS[level][mask]);
        expect(first).toBe(formatWord(level, mask));
        // the version information (version 7 and up), both copies: six bits of version and twelve of remainder
        if (version >= 7) {
          const top = Array.from({ length: 18 }, (_, i) => (dark(m, Math.floor(i / 3), size - 11 + (i % 3)) ? 1 : 0));
          const left = Array.from({ length: 18 }, (_, i) => (dark(m, size - 11 + (i % 3), Math.floor(i / 3)) ? 1 : 0));
          const word = top.reduce<number>((w, b, i) => w | (b << i), 0);
          expect(left.reduce<number>((w, b, i) => w | (b << i), 0)).toBe(word);
          expect(word).toBe(VERSION_WORDS[version]);
          expect(word >> 12).toBe(version);
          expect(gf2Remainder(word, 0x1f25)).toBe(0);
        }
        // the squares that carry data are exactly the codewords and the left-over squares
        const seen = read(m);
        expect(seen.free).toBe((TOTAL_CODEWORDS[version - 1] as number) * 8 + (REMAINDER_BITS[version - 1] as number));
      });
    }
  }

  it("the format information of every level and mask is the 15 bits the standard prints, and the version information of 7 to 10 its six-plus-twelve", () => {
    for (const level of QR_LEVELS) for (let mask = 0; mask < 8; mask++) expect(formatWord(level, mask).toString(2).padStart(15, "0"), `${level}${mask}`).toBe(FORMAT_WORDS[level][mask]);
    for (const [version, word] of Object.entries(VERSION_WORDS)) expect(gf2Remainder(word, 0x1f25), `version ${version}`).toBe(0);
  });
});

describe("what a code holds: every version and level read back, byte for byte", () => {
  for (const level of QR_LEVELS) {
    for (let version = 1; version <= QR_MAX_VERSION; version++) {
      it(`version ${version}, level ${level}: the smallest, a middle and the largest text it takes, in plain and in multi-byte letters`, () => {
        const most = CAPACITY[level][version - 1] as number;
        const least = version === 1 ? 1 : (CAPACITY[level][version - 2] as number) + 1;
        for (const n of new Set([least, Math.floor((least + most) / 2), most])) {
          for (const text of [rep(FOX, n), mixed(n)]) {
            const code = make(text, level);
            expect(code.version, `${n} bytes at ${level}`).toBe(version);
            const seen = read(code.modules);
            expect(seen.version).toBe(version);
            expect(seen.ecc).toBe(level);
            expect(seen.textBytes).toEqual(bytes(text));
            expect(seen.text).toBe(text);
            expect(seen.blocks).toBe(EC_BLOCKS[level][version - 1]);
          }
        }
      });
    }
  }
});

describe("capacity", () => {
  it("the table in lib/qr.ts is the standard's: bytes of text by version 1 to 10 and level", () => {
    expect(QR_BYTE_CAPACITY).toEqual(CAPACITY);
    expect(Object.isFrozen(QR_BYTE_CAPACITY) && QR_LEVELS.every((l) => Object.isFrozen(QR_BYTE_CAPACITY[l]))).toBe(true);
  });

  it("follows from the block tables: the data bits, less four for the mode and 8 (versions 1 to 9) or 16 (version 10) for the count", () => {
    for (const level of QR_LEVELS) {
      for (let v = 1; v <= QR_MAX_VERSION; v++) {
        const dataBits = ((TOTAL_CODEWORDS[v - 1] as number) - (EC_TOTAL[level][v - 1] as number)) * 8;
        expect(Math.floor((dataBits - 4 - (v < 10 ? 8 : 16)) / 8), `${level}${v}`).toBe(CAPACITY[level][v - 1]);
      }
    }
  });

  it("at every edge: the exact byte count fits its version and one more byte takes the next version, or, from the largest, is refused", () => {
    for (const level of QR_LEVELS) {
      for (let v = 1; v <= QR_MAX_VERSION; v++) {
        const most = CAPACITY[level][v - 1] as number;
        const fits = encodeQr(rep(FOX, most), { ecc: level });
        expect(fits.ok && fits.version, `${most} bytes at ${level}`).toBe(v);
        const over = encodeQr(rep(FOX, most + 1), { ecc: level });
        if (v < QR_MAX_VERSION) expect(over.ok && over.version, `${most + 1} bytes at ${level}`).toBe(v + 1);
        else {
          expect(over.ok).toBe(false);
          if (!over.ok) expect(over.reason).toBe(`This text is ${most + 1} bytes, and the most a code can hold at level ${level} is ${most}.`);
        }
      }
    }
  });

  it("counts bytes, not letters: 12 euro signs (36 bytes) are 36, 4 emoji are 16, and a letter with an accent is two", () => {
    expect(qrByteLength("€".repeat(12))).toBe(36);
    expect(qrByteLength("😀".repeat(4))).toBe(16);
    expect(qrByteLength("é")).toBe(2);
    expect(qrByteLength("abc")).toBe(3);
    expect(make("€".repeat(4), "M").version).toBe(1); // 12 bytes: version 1 at level M holds 14
    expect(make("€".repeat(5), "M").version).toBe(2); // 15 bytes
    expect(make("😀".repeat(3), "M").version).toBe(1); // 12 bytes
    expect(make("😀".repeat(4), "M").version).toBe(2); // 16 bytes
    expect(make("é".repeat(106), "M").version).toBe(10); // 212 bytes in 106 letters: more than version 9 holds (180), less than version 10 (213)
    expect(encodeQr("é".repeat(107), { ecc: "M" }).ok).toBe(false); // 214 bytes in 107 letters
  });
});

describe("what it refuses, and says so in words", () => {
  const show = (value: unknown): string => {
    try {
      return JSON.stringify(value) ?? String(value);
    } catch {
      return String(value); // a BigInt has no JSON form
    }
  };
  /** The reason a value is refused with, given as the text (and, if any, the options exactly as they are). */
  const refusal = (value: unknown, options?: unknown): string => {
    const result = encodeQr(value as string, options as { ecc?: QrEcc });
    expect(result.ok, show(value)).toBe(false);
    expect("modules" in result, "a refusal draws nothing").toBe(false);
    return result.ok ? "" : result.reason;
  };

  it("empty text", () => {
    expect(refusal("")).toBe("There is nothing to put in the code: the text is empty.");
  });

  it("anything that is not a string", () => {
    for (const value of [undefined, null, 42, 0, true, {}, ["a"], new String("a"), Symbol("a"), () => "a", 10n]) expect(refusal(value), typeof value).toBe("A code can only hold text, and this is not text.");
  });

  it("text that does not fit version 10 at the level: the number of bytes it has and the most it can hold", () => {
    expect(refusal("x".repeat(214))).toBe("This text is 214 bytes, and the most a code can hold at level M is 213.");
    expect(refusal("x".repeat(272), { ecc: "L" })).toBe("This text is 272 bytes, and the most a code can hold at level L is 271.");
    expect(refusal("x".repeat(152), { ecc: "Q" })).toBe("This text is 152 bytes, and the most a code can hold at level Q is 151.");
    expect(refusal("x".repeat(120), { ecc: "H" })).toBe("This text is 120 bytes, and the most a code can hold at level H is 119.");
    expect(refusal("x".repeat(10_000))).toBe("This text is 10000 bytes, and the most a code can hold at level M is 213.");
  });

  it("counts the bytes of a text of other scripts, and says some characters take more than one", () => {
    expect(refusal("é".repeat(120))).toBe("This text is 240 bytes, and the most a code can hold at level M is 213. Some characters take more than one byte.");
    expect(refusal("😀".repeat(60))).toBe("This text is 240 bytes, and the most a code can hold at level M is 213. Some characters take more than one byte.");
  });

  it("half of a character (an unpaired surrogate), which has no UTF-8 form and would put another character in the code", () => {
    for (const value of ["\ud800", "a\udc00b", "\ud83d", "ok \ud83d!", "\ude00\ud83d"]) expect(refusal(value), show(value)).toBe("The text has half of a character in it, so it cannot be written into a code exactly.");
    expect(encodeQr("😀").ok, "a whole pair is fine").toBe(true);
  });

  it("a level that is not L, M, Q or H", () => {
    for (const level of ["X", "l", "", "LM", 1, 0, false, {}]) expect(refusal("ok", { ecc: level }), show(level)).toBe("The level of repair has to be L, M, Q or H.");
  });

  it("makes the same code for the same text every time, and level M when none is asked for", () => {
    expect(make("go.example/q7").modules).toEqual(make("go.example/q7").modules);
    const plain = make("go.example/q7");
    expect(plain.ecc).toBe("M");
    expect(plain.modules).toEqual(make("go.example/q7", "M").modules);
    expect(encodeQr("go.example/q7", {}).ok).toBe(true);
    expect(encodeQr("go.example/q7", null as unknown as { ecc?: QrEcc }).ok, "no options at all").toBe(true);
    expect(make("go.example/q7", "L").modules).not.toEqual(plain.modules);
  });
});

describe("the mask: the one with the fewest penalty points, a tie to the lowest number", () => {
  it("is the least of the eight, in every golden and in a text of every version and level", () => {
    const cases: { text: string; ecc: QrEcc }[] = [...GOLDENS.map((g) => ({ text: g.text, ecc: g.ecc }))];
    for (const level of QR_LEVELS) for (let v = 1; v <= QR_MAX_VERSION; v++) cases.push({ text: rep(LOR, CAPACITY[level][v - 1] as number), ecc: level });
    for (const { text, ecc } of cases) {
      const code = make(text, ecc);
      const seen = read(code.modules);
      const all = candidates(code.modules, seen);
      expect(all[seen.mask], "the candidate for the mask in use is the symbol itself").toEqual(code.modules);
      const scores = all.map(naivePenalty);
      expect(scores[seen.mask], `${text.slice(0, 20)} at ${ecc}: ${scores.join(" ")}`).toBe(Math.min(...scores));
      expect(seen.mask, "a tie goes to the lowest mask number").toBe(scores.indexOf(Math.min(...scores)));
    }
  });

  it("a real tie: sixteen letters a at level L score the same, 321 points, with masks 2 and 5, and mask 2 is drawn", () => {
    const code = make("a".repeat(16), "L");
    const seen = read(code.modules);
    const scores = candidates(code.modules, seen).map(naivePenalty);
    expect(scores[2]).toBe(321);
    expect(scores[5]).toBe(321);
    expect(Math.min(...scores)).toBe(321);
    expect(seen.mask).toBe(2);
  });

  it("every one of the eight masks is chosen by some text (so no mask is dead code)", () => {
    const chosen = new Set<number>();
    for (let n = 1; n <= 100 && chosen.size < 8; n++) for (const base of [FOX, DIG, WEB, LOR]) for (const level of QR_LEVELS) chosen.add(read(make(rep(base, n), level).modules).mask);
    expect([...chosen].sort()).toEqual([0, 1, 2, 3, 4, 5, 6, 7]);
  });
});

describe("the four penalty rules (qrPenalty)", () => {
  const grid = (n: number, dark: (r: number, c: number) => boolean): boolean[][] => Array.from({ length: n }, (_, r) => Array.from({ length: n }, (_, c) => dark(r, c)));

  it("an empty and a full 21 by 21 symbol: each row and column is one run of 21 (3 + 16 = 19, 42 times), 400 blocks of 3, and the share is a whole half away (10 steps of 10)", () => {
    expect(qrPenalty(grid(21, () => false))).toBe(42 * 19 + 400 * 3 + 10 * 10);
    expect(qrPenalty(grid(21, () => true))).toBe(42 * 19 + 400 * 3 + 10 * 10);
    expect(qrPenalty(grid(21, () => false))).toBe(2098);
  });

  it("a chessboard has no run, no block and no pattern, and 221 of 441 dark is within a step of half: no points", () => {
    expect(qrPenalty(grid(21, (r, c) => (r + c) % 2 === 0))).toBe(0);
    expect(qrPenalty(grid(25, (r, c) => (r + c) % 2 === 1))).toBe(0);
  });

  it("N1 is 3 for a run of five and one more for each square after it, across and down", () => {
    // a chessboard (no points) with one row, or one column, made into a run of exactly `len` dark squares, its two ends light: nothing else changes (no block of four, no run of five, no pattern, the share stays within a step of half)
    const withRun = (len: number, down: boolean) =>
      grid(21, (r, c) => {
        const [along, across] = down ? [r, c] : [c, r];
        if (across === 3 && along >= 4 && along < 4 + len) return true;
        if (across === 3 && (along === 3 || along === 4 + len)) return false;
        return (r + c) % 2 === 0;
      });
    for (const down of [false, true]) {
      expect(qrPenalty(withRun(4, down)), `4 ${down ? "down" : "across"}`).toBe(0);
      for (const len of [5, 6, 9]) expect(qrPenalty(withRun(len, down)), `${len} ${down ? "down" : "across"}`).toBe(3 + (len - 5));
    }
  });

  it("N4 is symmetric about half: 5 percent or more away costs a step of 10 whichever side of half it is on, and under 5 percent away costs nothing", () => {
    // a 25 by 25 chessboard has 313 dark. Darkening isolated light squares (three apart, so no run of five, no block of four, no pattern) raises the share, and lightening isolated dark squares lowers it.
    const board = (r: number, c: number) => (r + c) % 2 === 0;
    const moved = (parity: 0 | 1, count: number) => {
      let left = count;
      return grid(25, (r, c) => {
        if (left > 0 && r % 3 === 0 && c % 3 === 0 && (r + c) % 2 === parity) {
          left--;
          return !board(r, c);
        }
        return board(r, c);
      });
    };
    const cost = (dark: number) => 10 * Math.floor((Math.abs(2 * dark - 625) * 10) / 625);
    expect(qrPenalty(moved(1, 0))).toBe(0); // 313 dark: 50.08%
    expect(qrPenalty(moved(1, 20))).toBe(0); // 333 dark: 53.28%, under 5 points from half
    expect(qrPenalty(moved(0, 20))).toBe(0); // 293 dark: 46.88%
    expect(qrPenalty(moved(1, 32))).toBe(10); // 345 dark: 55.20%, one step
    expect(qrPenalty(moved(0, 32))).toBe(10); // 281 dark: 44.96%, one step the other way
    expect(qrPenalty(moved(1, 40))).toBe(cost(353));
    expect(qrPenalty(moved(0, 40))).toBe(cost(273));
    for (const count of [0, 8, 20, 32, 40]) for (const parity of [0, 1] as const) expect(qrPenalty(moved(parity, count)), `${count} ${parity ? "darkened" : "lightened"}`).toBe(naivePenalty(moved(parity, count)));
  });

  it("agrees with a plain string-and-regular-expression scorer on 240 random symbols of three sizes and every density, and on stripes, crosses and patterns", () => {
    let seed = 20261115;
    const rand = () => {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      return seed / 4294967296;
    };
    for (const n of [21, 25, 57]) {
      for (let k = 0; k < 80; k++) {
        const density = 0.15 + 0.7 * rand();
        const m = grid(n, () => rand() < density);
        expect(qrPenalty(m), `${n} by ${n} at ${density.toFixed(2)}`).toBe(naivePenalty(m));
      }
    }
    const shapes: ((r: number, c: number) => boolean)[] = [
      (r) => r % 2 === 0,
      (_, c) => c % 3 === 0,
      (r, c) => r === c || r + c === 20,
      (r, c) => (r % 8 === 0 || c % 8 === 0) && (r + c) % 7 !== 0,
      (r, c) => [0, 2, 3, 4, 6].includes((c + r * 3) % 11), // runs of the 1:1:3:1:1 pattern, four lights, across and down
      (r, c) => [1, 3, 4, 5, 7].includes((c + r * 5) % 11),
    ];
    for (const shape of shapes) for (const n of [21, 25, 29]) expect(qrPenalty(grid(n, shape))).toBe(naivePenalty(grid(n, shape)));
  });

  it("scores the symbol a code is made with: the penalty of the drawn code is the least of its eight", () => {
    const code = make("go.example/q7", "M");
    const seen = read(code.modules);
    const scores = candidates(code.modules, seen).map((m) => qrPenalty(m));
    expect(scores[seen.mask]).toBe(Math.min(...scores));
    expect(qrPenalty(code.modules)).toBe(scores[seen.mask]);
  });
});

describe("the dark squares as one path (qrPath)", () => {
  /** Parses a path back into a matrix: every "M x y h n v 1 h -n z" is a stretch of dark squares. */
  function paint(path: string, size: number, quiet: number): boolean[][] {
    const m = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
    for (const step of path.match(/M\d+ \d+h\d+v1h-\d+z/g) ?? []) {
      const [x, y, n, down, back] = step.match(/\d+/g)!.map(Number) as [number, number, number, number, number]; // M x y h n v 1 h -n z
      expect(down, "a stretch is one square tall").toBe(1);
      expect(back, "the stretch goes back the way it came").toBe(n);
      for (let i = 0; i < n; i++) {
        expect((m[y - quiet] as boolean[])[x - quiet + i], "no square is drawn twice").toBe(false);
        (m[y - quiet] as boolean[])[x - quiet + i] = true;
      }
    }
    return m;
  }

  it("draws exactly the dark squares, each once, with the quiet zone added to every coordinate", () => {
    for (const text of ["hello", "go.example/q7", rep(FOX, 100), rep(LOR, 213)]) {
      const code = make(text);
      const path = qrPath(code.modules);
      expect(path).toMatch(/^(M\d+ \d+h\d+v1h-\d+z)+$/);
      expect(paint(path, code.size, QR_QUIET_ZONE)).toEqual(code.modules);
      expect(paint(qrPath(code.modules, 0), code.size, 0)).toEqual(code.modules);
      expect(QR_QUIET_ZONE).toBe(4);
    }
  });

  it("is one stretch for each run of dark squares in a row, never joined across a light square or split inside one", () => {
    const m = [
      [true, true, false, true],
      [false, false, false, false],
      [true, true, true, true],
    ];
    expect(qrPath(m, 0)).toBe("M0 0h2v1h-2zM3 0h1v1h-1zM0 2h4v1h-4z");
    expect(qrPath(m)).toBe("M4 4h2v1h-2zM7 4h1v1h-1zM4 6h4v1h-4z");
    expect(qrPath([], 4)).toBe("");
    expect(qrPath([[false, false]], 4)).toBe("");
    const code = make(rep(FOX, 60));
    const runs = code.modules.reduce((count, row) => count + row.filter((d, i) => d && !row[i - 1]).length, 0);
    expect((qrPath(code.modules).match(/M/g) ?? []).length).toBe(runs);
  });
});

describe("the part: the picture, and the words under it", () => {
  const draw = (props: { value: string; label: string; ecc?: QrEcc }): string => renderToStaticMarkup(createElement(Qr, props));
  const unescape = (html: string): string => html.replace(/&quot;/g, '"').replace(/&#x27;/g, "'").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");

  it("is one svg that says what it is, with one path for the dark squares, inside a figure whose caption prints the label and the exact text", () => {
    const html = draw({ value: "go.example/q7", label: "Menu for table 12" });
    expect(html.match(/<svg\b/g)).toHaveLength(1);
    expect(html.match(/<path\b/g)).toHaveLength(1);
    expect(html).toContain('role="img"');
    expect(html).toContain('aria-label="QR code: Menu for table 12"');
    expect(html).toMatch(/^<figure class="qr-figure">/);
    expect(html).toContain("</figcaption></figure>");
    expect(html).toMatch(/<figcaption[^>]*>.*Menu for table 12.*The code holds exactly this:.*<code class="qr-text" dir="ltr">go\.example\/q7<\/code>/s);
    const code = make("go.example/q7");
    expect(html).toContain(`viewBox="0 0 ${code.size + 2 * QR_QUIET_ZONE} ${code.size + 2 * QR_QUIET_ZONE}"`);
    expect(html).toContain(`d="${qrPath(code.modules)}"`);
    expect(html).toContain(`${code.size} by ${code.size} squares. Repair level M: up to about 15% of what the code holds can be spoiled and it is rebuilt. That does not cover the three big squares in the corners.`);
  });

  it("takes its colours from the tokens: classes, no colour and no style in the markup", () => {
    const html = draw({ value: "go.example/q7", label: "Menu" });
    expect(html).toContain('class="qr-light"');
    expect(html).toContain('class="qr-dark"');
    expect(html).not.toMatch(/style=|fill=|stroke=|#[0-9a-fA-F]{3,8}\b|rgb\(|hsl\(/);
    expect(html).not.toMatch(/<(script|img|image|foreignObject|use|a|button|input)\b|href=|src=/i);
  });

  it("says the level and how much of the code can be spoiled and still read", () => {
    for (const level of QR_LEVELS) expect(draw({ value: "go.example/q7", label: "x", ecc: level })).toContain(`Repair level ${level}: up to about ${QR_RECOVERY_PERCENT[level]}% of what the code holds can be spoiled and it is rebuilt.`);
    expect(QR_RECOVERY_PERCENT).toEqual({ L: 7, M: 15, Q: 25, H: 30 });
    expect(QR_LEVELS).toEqual(["L", "M", "Q", "H"]);
    expect(Object.isFrozen(QR_LEVELS) && Object.isFrozen(QR_RECOVERY_PERCENT)).toBe(true);
  });

  it("prints the text as text: escaped, with its spaces and line breaks, and the label the same", () => {
    const html = draw({ value: `<b onclick="x()">&'</b>\n  two  spaces`, label: `A "quoted" <label>` });
    expect(html).not.toContain("<b onclick");
    expect(html).toContain("&lt;b onclick=&quot;x()&quot;&gt;&amp;&#x27;&lt;/b&gt;\n  two  spaces");
    expect(html).toContain('aria-label="QR code: A &quot;quoted&quot; &lt;label&gt;"');
    expect(html).toContain("A &quot;quoted&quot; &lt;label&gt;</strong>");
  });

  it("draws nothing and says why when the text cannot be made into a code", () => {
    for (const [value, words] of [["", "the text is empty"], ["x".repeat(214), "This text is 214 bytes, and the most a code can hold at level M is 213."], ["\ud800", "half of a character"]] as const) {
      const html = draw({ value, label: "A made-up text" });
      expect(html).not.toMatch(/<figure|<figcaption|<code|role="img"|qr-dark|qr-light|qr-code/); // no picture, and no words of a code that does not exist
      expect(html.match(/<svg/g)?.length ?? 0, "the only svg is the notice's own mark").toBe(1);
      expect(html).toMatch(/<svg class="icon"[^>]*aria-hidden="true"/);
      expect(html).toContain("No code was made");
      expect(html).toContain("A made-up text: ");
      expect(html).toContain(words);
      expect(html).toContain('role="status"');
    }
    expect(draw({ value: "", label: "" })).toContain("There is nothing to put in the code: the text is empty.");
    expect(draw({ value: "x".repeat(152), label: "L", ecc: "Q" })).toContain("the most a code can hold at level Q is 151");
  });

  it("with no label, the picture still has a name", () => {
    const html = draw({ value: "go.example/q7", label: "" });
    expect(html).toContain('aria-label="QR code"');
    expect(html).not.toContain("<strong");
  });

  it("prints the words left to right whatever the page's direction, and shows what draws nothing as a mark, so what is printed is what the code holds", () => {
    expect(draw({ value: "go.example/q7?", label: "x" })).toContain('<code class="qr-text" dir="ltr">go.example/q7?</code>');
    expect(draw({ value: "go.example/\u202etxet.php", label: "x" })).toContain("go.example/‹U+202E›txet.php");
    expect(draw({ value: "a\u200bb", label: "x" })).toContain("a‹U+200B›b");
    expect(draw({ value: "line one\n\ttwo", label: "x" })).toContain("line one\n\ttwo");
  });

  it("says what each of the characters that draw nothing is, and leaves everything else exactly as it is", () => {
    expect(markUnseen("\u202e\u202d\u202a\u202b\u202c\u200e\u200f\u061c\u2066\u2069")).toBe("‹U+202E›‹U+202D›‹U+202A›‹U+202B›‹U+202C›‹U+200E›‹U+200F›‹U+061C›‹U+2066›‹U+2069›");
    expect(markUnseen("\u0000\u0001\u0008\u000b\u001f\u007f\u0085\u009f\u00ad\u200b\u200c\u200d\u2028\u2029\u2060\ufeff\u180e\ufff9")).toBe(
      "‹U+0000›‹U+0001›‹U+0008›‹U+000B›‹U+001F›‹U+007F›‹U+0085›‹U+009F›‹U+00AD›‹U+200B›‹U+200C›‹U+200D›‹U+2028›‹U+2029›‹U+2060›‹U+FEFF›‹U+180E›‹U+FFF9›",
    );
    // kept: a line break, a tab, a space, a no-break space, accents, other scripts, emoji, a combining mark and a variation selector
    const kept = "a b\n\tc\u00a0é日本語 العربية 😀 e\u0301 \u2764\ufe0f \u2013 \u00a1";
    expect(markUnseen(kept)).toBe(kept);
    expect(markUnseen("")).toBe("");
    // the characters on either side of each range are not marked
    for (const edge of ["\u0009", "\u000a", "\u0020", "\u00a0", "\u00ac", "\u00ae", "\u061b", "\u061d", "\u1800", "\u180f", "\u2000", "\u200a", "\u2027", "\u202f", "\u205f", "\u2070", "\ufefe", "\uff00", "\ufff8", "\ufffc"]) {
      expect(markUnseen(edge), edge.codePointAt(0)?.toString(16)).toBe(edge);
    }
  });

  it("can leave out the line about repair, and says the same sentence at every level otherwise, with the share as the standard gives it", () => {
    expect(draw({ value: "go.example/q7", label: "x" })).toContain("qr-meta");
    const quiet = renderToStaticMarkup(createElement(Qr, { value: "go.example/q7", label: "x", detail: false }));
    expect(quiet).not.toContain("qr-meta");
    expect(quiet).not.toContain("Repair level");
    expect(quiet).toContain("The code holds exactly this:");
    // the claim is a ceiling, not a promise: it says up to about, and it says what it does not cover
    expect(draw({ value: "go.example/q7", label: "x" })).toMatch(/up to about 15% .* rebuilt\. That does not cover the three big squares in the corners\./);
  });

  it("marks the picture so no page can make it blurry or a tab stop: crisp edges, not focusable, and its refusal is a warning, not an error and not a quiet note", () => {
    const html = draw({ value: "go.example/q7", label: "x" });
    expect(html).toContain('shape-rendering="crispEdges"');
    expect(html).toContain('focusable="false"');
    const refusal = draw({ value: "", label: "x" });
    expect(refusal).toContain('data-tone="warn"');
    expect(refusal).not.toContain('data-tone="info"');
    expect(refusal).not.toContain('data-tone="bad"');
  });

  it("refuses half of a character at both ends of the surrogate ranges, and takes a whole pair at the very top", () => {
    for (const half of ["\ud800", "\udbff", "\udc00", "\udfff", "a\udbffb", "\udfffa"]) {
      const code = encodeQr(half);
      expect(code.ok, JSON.stringify(half)).toBe(false);
      if (!code.ok) expect(code.reason).toContain("half of a character");
    }
    for (const whole of ["\ud800\udc00", "\udbff\udfff", "\ud83d\ude00"]) expect(encodeQr(whole).ok, JSON.stringify(whole)).toBe(true);
  });

  /** Every figure in some markup, read back: its path painted into squares, those read by the reader above, and the text its caption prints. */
  function figures(html: string): { drawn: string; printed: string }[] {
    return [...html.matchAll(/<figure class="qr-figure">([\s\S]*?)<\/figure>/g)].map((figure) => {
      const body = figure[1] as string;
      const width = Number(/viewBox="0 0 (\d+) \d+"/.exec(body)?.[1]);
      const size = width - 2 * QR_QUIET_ZONE;
      const m = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
      for (const step of /d="([^"]*)"/.exec(body)?.[1]?.match(/M\d+ \d+h\d+v1h-\d+z/g) ?? []) {
        const [x, y, n] = step.match(/\d+/g)!.map(Number) as [number, number, number];
        for (let i = 0; i < n; i++) (m[y - QR_QUIET_ZONE] as boolean[])[x - QR_QUIET_ZONE + i] = true;
      }
      return { drawn: read(m).text, printed: unescape(/<code class="qr-text" dir="ltr">([\s\S]*?)<\/code>/.exec(body)?.[1] ?? "") };
    });
  }

  it("what the picture holds is what the caption prints: the markup is read back square by square", () => {
    for (const [value, ecc] of [["go.example/q7", "M"], ["Café ☕ 日本語 🚀", "H"], [rep(FOX, 150), "L"], ['quote " amp & lt < gt >', "Q"], ["line one\nline two", "M"]] as const) {
      const [one] = figures(draw({ value, label: "x", ecc }));
      expect(one?.drawn).toBe(value);
      expect(one?.printed).toBe(value);
    }
  });

  it("the demo: a code in every state, each one drawn from the words printed under it, and nothing in its first five sections is pressed or fetched", () => {
    const page = renderToStaticMarkup(createElement(QrDemo));
    // The first five sections show the code itself, as this test has always held them. The sixth ("Taking a code away", tests/qr-files.test.ts) is where the buttons are, and is held apart below.
    const html = page.slice(0, page.indexOf('<section class="panel" aria-labelledby="qr-away">'));
    const all = figures(html);
    expect(page.indexOf('aria-labelledby="qr-away"')).toBeGreaterThan(0);
    expect(html.match(/role="img"/g)).toHaveLength(7); // a short link, four levels of it, a long text and a text in other scripts
    expect(all).toHaveLength(7);
    for (const f of all) {
      expect(f.drawn).toBe(f.printed);
      expect(f.printed.length).toBeGreaterThan(0);
    }
    expect(all.filter((f) => f.printed === "go.example/q7")).toHaveLength(5);
    expect(all.map((f) => qrByteLength(f.printed)).sort((a, b) => b - a)[0]).toBeGreaterThan(CAPACITY.M[8] as number); // the long one needs version 10
    expect(all.map((f) => qrByteLength(f.printed)).sort((a, b) => b - a)[0]).toBeLessThanOrEqual(CAPACITY.M[9] as number);
    expect(html.match(/No code was made/g)).toHaveLength(2); // too long, and empty
    expect(html).toContain("This text is 214 bytes, and the most a code can hold at level M is 213.");
    expect(html).toContain("There is nothing to put in the code: the text is empty.");
    for (const level of QR_LEVELS) expect(html).toContain(`Repair level ${level}`);
    expect(html).toContain("made up");
    expect(html).toContain(".example");
    expect(html).not.toMatch(/https?:|<button|<a\b|<form|<input|<script|<img|href=|src=/);
    expect(html.match(/class="panel"/g)?.length).toBeLessThanOrEqual(5); // a group is at most five things
    expect(html.match(/<figure class="qr-figure">/g)).toHaveLength(7);
    expect(html.match(/<h2/g)).toHaveLength(5);
    expect(html.match(/<div class="qr-row">(<figure class="qr-figure">[\s\S]*?<\/figure>){4}<\/div>/g), "the four levels in one row").toHaveLength(1);
    expect(html.match(/<div class="qr-notes">(<div class="demo-cell">[\s\S]*?<\/div>){2}<\/div>/g), "the two refusals in one row of notes").toHaveLength(1);
  });

  it("the sixth section, taking a code away, is the only place with buttons, and every address in it is made up", () => {
    const page = renderToStaticMarkup(createElement(QrDemo));
    const away = page.slice(page.indexOf('<section class="panel" aria-labelledby="qr-away">'));
    expect(away).toContain("Download SVG");
    expect(away.match(/<h2 id="qr-/g)).toHaveLength(1); // (each closed dialog holds its own title, which is not a section of the page)
    expect(page.match(/<h2 id="qr-/g)).toHaveLength(6);
    expect(page.match(/class="panel"/g)?.length).toBeLessThanOrEqual(6);
    // an address in it ends in .example (a name nobody can own): nothing here goes anywhere
    for (const [, host] of page.matchAll(/https?:\/\/([^\s/?#"'<&]+)/g)) expect(host as string).toMatch(/\.example$/);
    expect(page).not.toMatch(/<script|<iframe|<img|src=/);
  });
});

describe("the source keeps the kit's laws", () => {
  const code = (text: string): string => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
  const files = ["lib/qr.ts", "components/kit/qr.tsx", "components/kit/demos/qr.tsx"];
  const parts = files.slice(1);

  it("loads nothing, fetches nothing, evaluates nothing, injects nothing, names no host and reads no clock or randomness", () => {
    for (const file of files) {
      const text = code(readFileSync(file, "utf8"));
      expect(text, file).not.toMatch(/dangerouslySetInnerHTML|\beval\s*\(|new Function\s*\(|\bfetch\s*\(|XMLHttpRequest|WebSocket|sendBeacon|\bimport\s*\(|require\s*\(/);
      // a made-up address (one ending in .example, a name nobody can own) is not a host a part names: the demo's sample links are on it
      expect(text.replace(/https?:\/\/[a-z0-9.-]+\.example\b/g, ""), file).not.toMatch(/https?:\/\/|<script|<iframe|<img|<link/);
      expect(text, file).not.toMatch(/Date\.now|new Date|Math\.random|performance\.now|localStorage|sessionStorage|document\.|window\.|process\./);
    }
  });

  it("the parts are server components: no hooks, no client directive, no events", () => {
    for (const file of parts) {
      const raw = readFileSync(file, "utf8");
      const text = code(raw);
      expect(raw, file).not.toMatch(/^\s*["']use client["']/m);
      expect(text, file).not.toMatch(/\buse(State|Effect|Ref|Memo|Callback|Context|Id|Reducer|LayoutEffect|Transition|Optimistic|Action)\b/);
      expect(text, file).not.toMatch(/\bon[A-Z][A-Za-z]*=/);
    }
  });

  it("the parts name no colour and no size of their own: no hex, no rgb, no pixels, no inline style", () => {
    for (const file of parts) {
      const text = code(readFileSync(file, "utf8"));
      expect(text, file).not.toMatch(/#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(|\b\d+(\.\d+)?px\b|style=\{/);
    }
  });

  it("the picture says what it is and the words are printed", () => {
    const text = readFileSync("components/kit/qr.tsx", "utf8");
    expect(text).toContain('role="img"');
    expect(text).toContain("aria-label=");
    expect(text).toContain("<figcaption");
    expect(text).toContain("{markUnseen(value)}"); // the words are printed, with what draws nothing shown as a mark
  });
});
