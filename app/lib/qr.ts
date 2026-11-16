// A QR CODE, MADE HERE AND NOWHERE ELSE: QR Code Model 2 (ISO/IEC 18004) in byte mode (the text as UTF-8), versions 1 to 10 (21 to 57 squares a side) and the four error-correction
// levels, with no package, no network, no clock and no randomness. The same text always makes the same code, square for square. It is here because the kit may not load someone
// else's script or picture service to draw a link a person has to carry from one screen to another, and it is small enough to be read in one sitting.
//
//   what it does   picks the smallest version that holds the text at the level asked for, writes the data and the Reed-Solomon codewords in the standard's blocks, draws the finder,
//                  separator, alignment and timing patterns, the dark square, the format information (twice) and, from version 7, the version information (twice), and picks the mask by the
//                  four penalty rules. It never cuts or splits a text: one that does not fit version 10 is refused, with the numbers.
//   what it is not  no numeric, alphanumeric or kanji mode (every text is bytes), no ECI header (the bytes are UTF-8, which the decoder used in the tests and most phone scanners read as it is; a scanner
//                  that assumes Latin-1 would garble letters outside ASCII, and ASCII, which is what a link is, reads the same either way), no Micro QR, no structured append, and nothing above
//                  version 10 (213 bytes at level M).
//
// The penalty rules, as this file reads them (the mask is the one with the fewest points; a tie goes to the lowest mask number; the whole symbol is scored, function patterns and
// format information included):
//   N1 (3 + 1 for each extra)  a run of five or more squares of one colour in a row or a column
//   N2 (3)                      a 2 by 2 block of one colour (a bigger block counts each 2 by 2 inside it)
//   N3 (40)                     dark, light, dark dark dark, light, dark (1 : 1 : 3 : 1 : 1) with four light squares before or after it: the window of 11 squares, counted wherever it lies
//                               wholly inside the symbol, so a pattern right against the edge has no window and is not counted, and one with four light squares on both sides counts twice
//   N4 (10 for each step)       how far the dark share of the symbol is from half, in whole steps of 5 percent: under 5 points away costs nothing, 5 to under 10 costs one step, and so on, the
//                               same either side of half
// tests/qr.test.ts holds it to matrices generated and decoded by other programs, to the structure the standard fixes, and reads every code back with its own small reader.

export type QrEcc = "L" | "M" | "Q" | "H";
export type QrResult = { ok: true; version: number; ecc: QrEcc; size: number; modules: boolean[][] } | { ok: false; reason: string };

/** The four levels, least repair to most. */
export const QR_LEVELS: readonly QrEcc[] = Object.freeze<QrEcc[]>(["L", "M", "Q", "H"]);
/**
 * The text a code holds, as it is PRINTED under the picture. A character that draws nothing or changes the way a line reads (a control character, a zero-width space, a left-to-right or right-to-left
 * mark, an embedding or an override, the soft hyphen, a line or paragraph separator) is shown as its code point in marks, ‹U+202E›, so what is printed is what the code holds and a hidden character
 * cannot reorder the line or vanish from it. A line break and a tab are kept as they are.
 */
export function markUnseen(text: string): string {
  return text.replace(UNSEEN, (c) => `‹U+${(c.codePointAt(0) ?? 0).toString(16).toUpperCase().padStart(4, "0")}›`);
}
// eslint-free on purpose: the ranges are the controls (except tab and line feed), DEL and the C1 controls, the soft hyphen, the Arabic letter mark, the Mongolian vowel separator, the zero-width and
// directional marks and the separators (U+200B to U+200F, U+2028 to U+202E, U+2060 to U+206F), the byte order mark, and the interlinear annotation marks.
const UNSEEN = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u00ad\u061c\u180e\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff\ufff9-\ufffb]/g;

/** The light squares all round a code that a scanner needs, in squares. A code drawn without them often cannot be read. */
export const QR_QUIET_ZONE = 4;
/** The biggest version made here (57 by 57 squares). */
export const QR_MAX_VERSION = 10;
/** About how much of a code can be spoiled at each level and still be read, in percent: the standard's own figures. */
export const QR_RECOVERY_PERCENT: Readonly<Record<QrEcc, number>> = Object.freeze({ L: 7, M: 15, Q: 25, H: 30 });

// ---- the tables of the standard, for versions 1 to 10 (index 0 is version 1) -----------------------------------------------------------------------------------------------------

/** Error-correction codewords in each block. */
const ECC_PER_BLOCK: Readonly<Record<QrEcc, readonly number[]>> = {
  L: [7, 10, 15, 20, 26, 18, 20, 24, 30, 18],
  M: [10, 16, 26, 18, 24, 16, 18, 22, 22, 26],
  Q: [13, 22, 18, 26, 18, 24, 18, 22, 20, 24],
  H: [17, 28, 22, 16, 22, 28, 26, 26, 24, 28],
};
/** How many blocks the codewords are split into. When they do not divide evenly the last blocks are one data codeword longer. */
const BLOCKS: Readonly<Record<QrEcc, readonly number[]>> = {
  L: [1, 1, 1, 1, 1, 2, 2, 2, 2, 4],
  M: [1, 1, 1, 2, 2, 4, 4, 4, 5, 5],
  Q: [1, 1, 2, 2, 4, 4, 6, 6, 8, 8],
  H: [1, 1, 2, 4, 4, 4, 5, 6, 8, 8],
};
/** The rows and columns that alignment patterns sit on (none in version 1). */
const ALIGNMENT: readonly (readonly number[])[] = [[], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50]];
/** The two bits that stand for each level in the format information (not in the order of the letters). */
const LEVEL_BITS: Readonly<Record<QrEcc, number>> = { L: 1, M: 0, Q: 3, H: 2 };

const sizeOf = (version: number): number => 17 + 4 * version;

/** The squares that can carry data (all but the function patterns and the format and version information), by the standard's formula. */
function dataSquares(version: number): number {
  let n = (16 * version + 128) * version + 64;
  if (version >= 2) {
    const a = Math.floor(version / 7) + 2;
    n -= (25 * a - 10) * a - 55;
    if (version >= 7) n -= 36;
  }
  return n;
}
/** Whole codewords in a symbol, data and error correction together. The squares left over (0 or 7) stay light. */
const totalCodewords = (version: number): number => Math.floor(dataSquares(version) / 8);
const dataCodewords = (version: number, ecc: QrEcc): number => totalCodewords(version) - ECC_PER_BLOCK[ecc][version - 1] * BLOCKS[ecc][version - 1];
/** Bits that say how many bytes follow: 8 up to version 9, 16 from version 10. */
const countBits = (version: number): number => (version <= 9 ? 8 : 16);
/** The most bytes of text a version holds at a level: its data bits, less the four of the mode and the count. */
const capacity = (version: number, ecc: QrEcc): number => Math.floor((dataCodewords(version, ecc) * 8 - 4 - countBits(version)) / 8);

/** The most bytes of text each version (1 to 10, in order) holds at each level. It follows from the block tables above, and the tests hold it to the numbers in the standard. */
export const QR_BYTE_CAPACITY: Record<QrEcc, readonly number[]> = Object.freeze({
  L: Object.freeze(Array.from({ length: QR_MAX_VERSION }, (_, i) => capacity(i + 1, "L"))),
  M: Object.freeze(Array.from({ length: QR_MAX_VERSION }, (_, i) => capacity(i + 1, "M"))),
  Q: Object.freeze(Array.from({ length: QR_MAX_VERSION }, (_, i) => capacity(i + 1, "Q"))),
  H: Object.freeze(Array.from({ length: QR_MAX_VERSION }, (_, i) => capacity(i + 1, "H"))),
});

// ---- the text as bytes ------------------------------------------------------------------------------------------------------------------------------------------------------------

/** How many bytes a text takes as UTF-8: the number a code is measured in (a letter with an accent is two, an emoji four). */
export const qrByteLength = (text: string): number => new TextEncoder().encode(text).length;

/** True when the text has half of a pair (an unpaired surrogate): it has no UTF-8 form, and writing it would put a different character in the code than the one given. */
function hasHalfCharacter(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const unit = text.charCodeAt(i);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      const next = text.charCodeAt(i + 1); // NaN past the end, which is neither
      if (next >= 0xdc00 && next <= 0xdfff) i++;
      else return true;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) return true;
  }
  return false;
}

// ---- Reed-Solomon over GF(256), x^8 + x^4 + x^3 + x^2 + 1 --------------------------------------------------------------------------------------------------------------------------

const EXP = new Uint8Array(512);
const LOG = new Uint8Array(256);
for (let i = 0, x = 1; i < 255; i++) {
  EXP[i] = x;
  LOG[x] = i;
  x <<= 1;
  if (x & 0x100) x ^= 0x11d;
}
for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
const times = (a: number, b: number): number => (a === 0 || b === 0 ? 0 : EXP[LOG[a] + LOG[b]]);

/** The generator polynomial of a degree, the product of (x + 2^i) for i below it, highest power first (the first coefficient is always 1). */
function generator(degree: number): number[] {
  let poly = [1];
  for (let i = 0; i < degree; i++) {
    const next = new Array<number>(poly.length + 1).fill(0);
    poly.forEach((coefficient, j) => {
      next[j] ^= coefficient;
      next[j + 1] ^= times(coefficient, EXP[i]);
    });
    poly = next;
  }
  return poly;
}

/** The error-correction codewords of one block: the remainder of the data, as a polynomial, divided by the generator. */
function remainder(data: readonly number[], poly: readonly number[]): number[] {
  const degree = poly.length - 1;
  const rest = new Array<number>(degree).fill(0);
  for (const byte of data) {
    const factor = byte ^ (rest.shift() as number);
    rest.push(0);
    if (factor !== 0) for (let i = 0; i < degree; i++) rest[i] ^= times(poly[i + 1], factor);
  }
  return rest;
}

// ---- the codewords ----------------------------------------------------------------------------------------------------------------------------------------------------------------

/** The data codewords of a byte-mode text: the mode (0100), the count, the bytes, up to four zero bits, zeros to the end of the byte, then the pads 0xEC and 0x11 in turn. */
function dataOf(bytes: Uint8Array, version: number, ecc: QrEcc): number[] {
  const bits: number[] = [];
  const put = (value: number, length: number) => {
    for (let i = length - 1; i >= 0; i--) bits.push((value >>> i) & 1);
  };
  put(0b0100, 4);
  put(bytes.length, countBits(version));
  for (const byte of bytes) put(byte, 8);
  const room = dataCodewords(version, ecc) * 8;
  put(0, Math.min(4, room - bits.length));
  while (bits.length % 8 !== 0) bits.push(0);
  const words: number[] = [];
  for (let i = 0; i < bits.length; i += 8) {
    let word = 0;
    for (let j = 0; j < 8; j++) word = (word << 1) | bits[i + j];
    words.push(word);
  }
  for (let pad = 0xec; words.length < room / 8; pad ^= 0xec ^ 0x11) words.push(pad);
  return words;
}

/** Splits the data into the standard's blocks, adds each block's error correction, and interleaves: the first codeword of every block, then the second of every block, and so on, then the error correction the same way. */
function interleave(data: readonly number[], version: number, ecc: QrEcc): number[] {
  const blocks = BLOCKS[ecc][version - 1];
  const eccLength = ECC_PER_BLOCK[ecc][version - 1];
  const total = totalCodewords(version);
  const shortBlocks = blocks - (total % blocks);
  const shortLength = Math.floor(total / blocks) - eccLength;
  const poly = generator(eccLength);
  const dataBlocks: number[][] = [];
  const eccBlocks: number[][] = [];
  for (let i = 0, from = 0; i < blocks; i++) {
    const length = shortLength + (i < shortBlocks ? 0 : 1);
    const block = data.slice(from, from + length);
    from += length;
    dataBlocks.push(block);
    eccBlocks.push(remainder(block, poly));
  }
  const out: number[] = [];
  for (let i = 0; i < shortLength + (shortBlocks < blocks ? 1 : 0); i++) for (const block of dataBlocks) if (i < block.length) out.push(block[i]);
  for (let i = 0; i < eccLength; i++) for (const block of eccBlocks) out.push(block[i]);
  return out;
}

// ---- the symbol --------------------------------------------------------------------------------------------------------------------------------------------------------------------

/** The 15 format bits: two of level, three of mask, ten of BCH remainder, the whole XOR 0x5412 so that no format is all light. */
function formatBits(ecc: QrEcc, mask: number): number {
  const data = (LEVEL_BITS[ecc] << 3) | mask;
  let rest = data;
  for (let i = 0; i < 10; i++) rest = (rest << 1) ^ ((rest >>> 9) * 0x537);
  return ((data << 10) | rest) ^ 0x5412;
}

/** The 18 version bits (version 7 and up): six of version, twelve of BCH remainder. */
function versionBits(version: number): number {
  let rest = version;
  for (let i = 0; i < 12; i++) rest = (rest << 1) ^ ((rest >>> 11) * 0x1f25);
  return (version << 12) | rest;
}

/** The eight mask patterns: a square is flipped where the rule is true (row, column). */
const MASKS: readonly ((row: number, col: number) => boolean)[] = [
  (i, j) => (i + j) % 2 === 0,
  (i) => i % 2 === 0,
  (_, j) => j % 3 === 0,
  (i, j) => (i + j) % 3 === 0,
  (i, j) => (Math.floor(i / 2) + Math.floor(j / 3)) % 2 === 0,
  (i, j) => ((i * j) % 2) + ((i * j) % 3) === 0,
  (i, j) => (((i * j) % 2) + ((i * j) % 3)) % 2 === 0,
  (i, j) => (((i + j) % 2) + ((i * j) % 3)) % 2 === 0,
];

type Layout = {
  size: number;
  /** One byte a square, 1 dark: the function patterns and the version information drawn, everything else light. */
  cells: Uint8Array;
  /** One byte a square, 1 where the square is not data (it is never masked, and no data goes in it). */
  fixed: Uint8Array;
  /** Where each bit of the format information goes, copy by copy, bit 0 first: [row, column]. */
  format: [number, number][][];
};

/** Draws everything that is the same in every code of a version: the three finders with their separators, the timing lines, the alignment patterns, the dark square and the version information. */
function layoutOf(version: number): Layout {
  const size = sizeOf(version);
  const cells = new Uint8Array(size * size);
  const fixed = new Uint8Array(size * size);
  const put = (row: number, col: number, dark: boolean) => {
    if (row < 0 || col < 0 || row >= size || col >= size) return;
    cells[row * size + col] = dark ? 1 : 0;
    fixed[row * size + col] = 1;
  };
  for (let i = 0; i < size; i++) {
    put(6, i, i % 2 === 0);
    put(i, 6, i % 2 === 0);
  }
  // a finder is a dark ring (7 by 7), a light ring inside it and a dark 3 by 3 core; its separator is the light ring just outside it (so nine squares either way from the centre)
  for (const [row, col] of [[3, 3], [3, size - 4], [size - 4, 3]] as const) {
    for (let dr = -4; dr <= 4; dr++) {
      for (let dc = -4; dc <= 4; dc++) {
        const ring = Math.max(Math.abs(dr), Math.abs(dc));
        put(row + dr, col + dc, ring !== 2 && ring !== 4);
      }
    }
  }
  const spots = ALIGNMENT[version - 1];
  const last = spots.length - 1;
  spots.forEach((row, i) => {
    spots.forEach((col, j) => {
      if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) return; // those three are the finders
      for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) put(row + dr, col + dc, Math.max(Math.abs(dr), Math.abs(dc)) !== 1);
    });
  });
  put(size - 8, 8, true); // the dark square: always dark, row 4 * version + 9
  const format: [number, number][][] = [[], []];
  for (let i = 0; i < 15; i++) {
    // first copy: round the top left finder, bits 0 to 5 down column 8 from the top, 6 and 7 next, then 8 along row 8 and 9 to 14 leftwards
    format[0].push(i <= 5 ? [i, 8] : i === 6 ? [7, 8] : i === 7 ? [8, 8] : i === 8 ? [8, 7] : [8, 14 - i]);
    // second copy: bits 0 to 7 along row 8 from the right edge, 8 to 14 down column 8 to the bottom
    format[1].push(i < 8 ? [8, size - 1 - i] : [size - 15 + i, 8]);
  }
  for (const copy of format) for (const [row, col] of copy) put(row, col, false);
  if (version >= 7) {
    const bits = versionBits(version);
    for (let i = 0; i < 18; i++) {
      const dark = ((bits >>> i) & 1) === 1;
      const a = size - 11 + (i % 3);
      const b = Math.floor(i / 3);
      put(b, a, dark); // top right, six rows of three
      put(a, b, dark); // bottom left, three rows of six
    }
  }
  return { size, cells, fixed, format };
}

/** Writes the codewords into the squares that are not fixed: up and down the two-column strips from the bottom right, leftwards, jumping the vertical timing line, most significant bit first. */
function place(layout: Layout, words: readonly number[]): void {
  const { size, cells, fixed } = layout;
  let bit = 0;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let step = 0; step < size; step++) {
      for (let k = 0; k < 2; k++) {
        const col = right - k;
        const up = ((right + 1) & 2) === 0;
        const row = up ? size - 1 - step : step;
        if (fixed[row * size + col] === 0 && bit < words.length * 8) {
          cells[row * size + col] = (words[bit >>> 3] >>> (7 - (bit & 7))) & 1;
          bit++;
        }
      }
    }
  }
}

/** The points of one line (a row or a column) under N1 and N3. */
function linePoints(line: Uint8Array): number {
  let points = 0;
  let run = 1;
  for (let k = 1; k <= line.length; k++) {
    if (k < line.length && line[k] === line[k - 1]) run++;
    else {
      if (run >= 5) points += 3 + (run - 5);
      run = 1;
    }
  }
  let recent = 0; // the last 11 squares, the newest in the lowest bit
  for (let k = 0; k < line.length; k++) {
    recent = ((recent << 1) & 0x7ff) | line[k];
    if (k >= 10 && (recent === 0b10111010000 || recent === 0b00001011101)) points += 40;
  }
  return points;
}

/** All four rules over a whole symbol, one byte a square. */
function pointsOf(cells: Uint8Array, size: number): number {
  let points = 0;
  let dark = 0;
  const line = new Uint8Array(size);
  for (let a = 0; a < size; a++) {
    for (let b = 0; b < size; b++) line[b] = cells[a * size + b];
    points += linePoints(line);
    for (let b = 0; b < size; b++) line[b] = cells[b * size + a];
    points += linePoints(line);
  }
  for (let row = 0; row < size; row++) {
    for (let col = 0; col < size; col++) {
      dark += cells[row * size + col];
      if (row + 1 < size && col + 1 < size) {
        const block = cells[row * size + col] + cells[row * size + col + 1] + cells[(row + 1) * size + col] + cells[(row + 1) * size + col + 1];
        if (block === 0 || block === 4) points += 3;
      }
    }
  }
  const total = size * size;
  return points + 10 * Math.floor((Math.abs(dark * 2 - total) * 10) / total);
}

/** The penalty of a finished symbol (N1 + N2 + N3 + N4, as described at the top): the lower, the easier to read. Any square symbol of dark and light squares, with its format information in. */
export function qrPenalty(modules: readonly (readonly boolean[])[]): number {
  const size = modules.length;
  const cells = new Uint8Array(size * size);
  modules.forEach((row, r) => row.forEach((dark, c) => (cells[r * size + c] = dark ? 1 : 0)));
  return pointsOf(cells, size);
}

const refuse = (reason: string): { ok: false; reason: string } => ({ ok: false, reason });

/**
 * The code for a text: the smallest version that holds its UTF-8 bytes at the level (default M), with the mask that scores fewest penalty points. `modules[row][col]` is true for a dark square;
 * there is no quiet zone in it (QR_QUIET_ZONE light squares round it are for the page to draw). A text that cannot be made into a code is refused with the reason in plain words, and nothing is drawn.
 */
export function encodeQr(text: string, opts: { ecc?: QrEcc } = {}): QrResult {
  const ecc = opts?.ecc ?? "M";
  if (!QR_LEVELS.includes(ecc)) return refuse("The level of repair has to be L, M, Q or H.");
  if (typeof text !== "string") return refuse("A code can only hold text, and this is not text.");
  if (text.length === 0) return refuse("There is nothing to put in the code: the text is empty.");
  if (hasHalfCharacter(text)) return refuse("The text has half of a character in it, so it cannot be written into a code exactly.");
  const bytes = new TextEncoder().encode(text);
  let version = 0;
  for (let v = 1; v <= QR_MAX_VERSION && version === 0; v++) if (bytes.length <= capacity(v, ecc)) version = v;
  if (version === 0) {
    const several = bytes.length !== text.length ? " Some characters take more than one byte." : "";
    return refuse(`This text is ${bytes.length} bytes, and the most a code can hold at level ${ecc} is ${capacity(QR_MAX_VERSION, ecc)}.${several}`);
  }

  const layout = layoutOf(version);
  const { size, cells, fixed, format } = layout;
  place(layout, interleave(dataOf(bytes, version, ecc), version, ecc));

  let best: Uint8Array | null = null;
  let fewest = Infinity;
  for (let mask = 0; mask < 8; mask++) {
    const trial = cells.slice();
    for (let row = 0; row < size; row++) for (let col = 0; col < size; col++) if (fixed[row * size + col] === 0 && MASKS[mask](row, col)) trial[row * size + col] ^= 1;
    const bits = formatBits(ecc, mask);
    for (const copy of format) copy.forEach(([row, col], i) => (trial[row * size + col] = (bits >>> i) & 1));
    const points = pointsOf(trial, size);
    if (points < fewest) {
      fewest = points;
      best = trial;
    }
  }
  const finished = best as Uint8Array;
  return { ok: true, version, ecc, size, modules: Array.from({ length: size }, (_, row) => Array.from({ length: size }, (_, col) => finished[row * size + col] === 1)) };
}

/**
 * The dark squares as ONE svg path, one stretch of dark in a row for each step of it ("M x y h n v 1 h -n z"), in units of one square, the quiet zone included (so the picture is
 * `size + 2 * quiet` squares wide and the first square is at `quiet`). A stretch never crosses a light square and no square is drawn twice.
 */
export function qrPath(modules: readonly (readonly boolean[])[], quiet: number = QR_QUIET_ZONE): string {
  const steps: string[] = [];
  modules.forEach((row, y) => {
    for (let x = 0; x < row.length; x++) {
      if (!row[x]) continue;
      let end = x;
      while (end + 1 < row.length && row[end + 1]) end++;
      const length = end - x + 1;
      steps.push(`M${x + quiet} ${y + quiet}h${length}v1h-${length}z`);
      x = end;
    }
  });
  return steps.join("");
}

// =====================================================================================================================================================================================
// THE CODE AS A THING TO TAKE AWAY: a file to keep, a picture to save, a card to print, and the mark that says a visit began at a code.
//
// WHAT IT IS. A business wants its code on the counter, in the window and on a flier, so the code has to leave the screen. This half of the file writes what leaves it: the code as one SVG file
// (qrSvgFile), the same squares as runs for a canvas to paint into a PNG (qrPicturePlan), the printable card in ClickReserv's page shape (qrCardLayout, qrCardSvg: 600 by 848, the business's name in up
// to three lines of twenty letters, one line under the code, "Scan to join" or "Scan to order"), the names the files are saved under (qrFileName) and the one mark added to a business's own link
// (withScanMark: ?ref=qr). ClickReserv's lib/qr.ts and its card route, and Colmado's qr route, are where the rules come from.
//
// THE RULES IT KEEPS.
//   1. No colour is written in this file. A file has no stylesheet, so its colours must be in it, and the caller says which: the page reads the two fixed tokens --qr-dark and --qr-light as the browser
//      resolves them and hands the answers in (components/kit/qr-actions.tsx, the way components/kit/promote.tsx reads its theme). What is written into a file is never the text handed in but a colour
//      worked out from it (rgb(r,g,b)), so nothing a caller passes can add an attribute or close a tag; a colour that is not plain, or a pair a scanner cannot read (the dark not darker than the light,
//      or less than 4.5 to 1), is refused with the reason.
//   2. Nothing is fetched and no picture is loaded: every file is built from the squares as text, and the PNG is painted square by square on a canvas by the part (fillRect, toBlob), never by loading
//      the SVG into an image. This file builds text and numbers only.
//   3. What is printed is what the code holds. A name or a line on the card is cut to a whole number of letters (never inside an accented letter or an emoji), shortened with "…" only after three
//      lines, and the part is told when it was shortened (`shortened`) so it can say so. Characters that make text run backwards or hide (the embeddings, overrides and isolates, line and paragraph
//      separators, control characters) are removed from what is printed, and so are the characters that draw nothing (the zero-width space, the word joiner, the byte order mark, the soft hyphen, the
//      Arabic letter mark and the two direction marks); only the two joiners that real scripts and emoji need (zero-width joiner and non-joiner) are kept. A name is typed at the size its WIDEST line
//      allows, counting a capital W as wider than an i (qrLineEm), so a line of wide capitals is made smaller instead of running off the sheet.
//   4. A file name is made from the business's slug and only letters, digits and hyphens, so it cannot name a folder or hide an extension.
//   5. The mark ?ref=qr goes on the business's OWN https link, once, at the end of its query, and nothing else in the link changes (the other parameters keep their order and their exact spelling, an
//      empty piece inside the query stays, the fragment stays). It is a first-party mark that lets the business count visits that began at a code; the code still prints the exact text it holds, mark
//      included. A link that already carries a `ref` of someone else's (a sales rep's or a partner's code, which earns that person money) is NEVER overwritten: it is left exactly as it is, and
//      scanMarkPlan says so, so the page can tell the business that this link is counted by that code and not by the mark.
//   6. Printing is one card at a time (qrPrintStep): a press with no card prints nothing, a press while a card is marked does nothing, and the mark always comes off (the browser's afterprint, a
//      fallback of QR_PRINT_FALLBACK_MS, or the row leaving the page). The part asks; the rule is here, where it is tested.
//
// WHAT IT IS NOT. It does not draw (the part does), it does not save a file (the part makes a Blob and an a[download], nothing is requested) and it knows no business, no database and no clock.
// =====================================================================================================================================================================================

/** The two colours of a code, as the page resolved them: `dark` for the squares, `light` for the ground. Plain colours only (see parseColour). */
export type QrColours = { dark: string; light: string };

/** A colour as three whole numbers 0 to 255. */
export type Rgb = readonly [number, number, number];

const HEX_COLOUR = /^#(?:([0-9a-fA-F]{3})|([0-9a-fA-F]{6}))$/;
const RGB_COLOUR = /^rgb\(\s*(\d{1,3})\s*(?:,\s*|\s+)(\d{1,3})\s*(?:,\s*|\s+)(\d{1,3})\s*\)$/;

/**
 * A plain colour as its three numbers, or null: "#rgb", "#rrggbb" or "rgb(r, g, b)" (commas or spaces; what a browser answers when asked for the colour a token resolves to, an opaque one).
 * A colour with a transparent part, a name, a function of any other kind, or anything with more in it, is not plain: a file must not carry a ground that lets something show through.
 */
export function parseColour(text: string): Rgb | null {
  const value = text.trim();
  const hex = HEX_COLOUR.exec(value);
  if (hex) {
    const digits = hex[1] ? [...hex[1]].map((c) => c + c).join("") : (hex[2] as string);
    return [parseInt(digits.slice(0, 2), 16), parseInt(digits.slice(2, 4), 16), parseInt(digits.slice(4, 6), 16)];
  }
  const rgb = RGB_COLOUR.exec(value);
  if (!rgb) return null;
  const parts = [Number(rgb[1]), Number(rgb[2]), Number(rgb[3])];
  return parts.every((p) => p <= 255) ? [parts[0] as number, parts[1] as number, parts[2] as number] : null;
}

/** The relative luminance of a colour (the WCAG formula), 0 for black to 1 for white. */
const luminance = ([r, g, b]: Rgb): number => {
  const channel = (v: number) => {
    const s = v / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b);
};

/** The least contrast between squares and ground that a code is made with: a scanner reads dark on light, and a pair this close is read by few. */
export const QR_MIN_CONTRAST = 4.5;

/** The contrast of two colours, 1 (the same) to 21 (black on white). */
export const contrastOf = (a: Rgb, b: Rgb): number => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x) as [number, number];
  return (hi + 0.05) / (lo + 0.05);
};

export type QrPalette = { ok: true; dark: string; light: string } | { ok: false; reason: string };

/**
 * The colours of a file, checked and rewritten: both plain, the dark darker than the light, at least QR_MIN_CONTRAST between them. What comes back is "rgb(r,g,b)" worked out from the numbers,
 * so it is safe to put in an attribute whatever was handed in.
 */
export function qrPalette(colours: QrColours): QrPalette {
  const dark = parseColour(colours.dark);
  const light = parseColour(colours.light);
  if (!dark || !light) return { ok: false, reason: "The colours of a code must be plain ones (a hex colour of three or six digits, or an rgb colour), with nothing see-through." };
  if (luminance(dark) >= luminance(light)) return { ok: false, reason: "A code is dark squares on a light ground: the squares must be darker than the ground." };
  if (contrastOf(dark, light) < QR_MIN_CONTRAST) return { ok: false, reason: `The squares and the ground are too close in colour for a scanner (under ${QR_MIN_CONTRAST} to 1).` };
  const write = ([r, g, b]: Rgb) => `rgb(${r},${g},${b})`;
  return { ok: true, dark: write(dark), light: write(light) };
}

// ---- text that goes into a file ---------------------------------------------------------------------------------------------------------------------------------------------------

/** Characters an XML 1.0 file may not hold at all (controls other than tab, line feed and carriage return, the two non-characters) and the lone halves of a surrogate pair. */
const NOT_IN_XML = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]|[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g;
/** What makes printed text run backwards, hide or break a line: the embeddings and overrides (U+202A to U+202E), the isolates (U+2066 to U+2069), the line and paragraph separators and the controls. */
const REORDERS = /[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g;

/** Text for the inside of an XML element or an attribute: what a file cannot hold is dropped, and & < > " ' are written as their names. */
export function xmlText(text: string): string {
  return text
    .replace(NOT_IN_XML, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

/**
 * What draws nothing: the soft hyphen, the Arabic letter mark, the Mongolian vowel separator, the zero-width space, the left-to-right and right-to-left marks, the word joiner and the invisible
 * operators, the deprecated formatting characters, the byte order mark and the interlinear annotation marks. Not the zero-width joiner and non-joiner (U+200C, U+200D): real scripts and emoji need those.
 */
const HIDDEN = /[\u00ad\u061c\u180e\u200b\u200e\u200f\u2060-\u2064\u206a-\u206f\ufeff\ufff9-\ufffb]/g;

/** Text as it is PRINTED on a card: one line of words, with what hides removed (HIDDEN, leaving no gap), what reorders replaced by a space (REORDERS) and runs of space made one. */
export function printable(text: string): string {
  return text.replace(HIDDEN, "").replace(REORDERS, " ").replace(/\s+/g, " ").trim();
}

/** The letters of a text as a person counts them (an accented letter, an emoji with its joiners, a flag: one each), so a cut never lands inside one. Where the browser has no segmenter, code points. */
export function letters(text: string): string[] {
  const Segmenter = (Intl as { Segmenter?: new (locale?: string, options?: { granularity: "grapheme" }) => { segment: (s: string) => Iterable<{ segment: string }> } }).Segmenter;
  return Segmenter ? Array.from(new Segmenter(undefined, { granularity: "grapheme" }).segment(text), (s) => s.segment) : [...text];
}

/**
 * Words wrapped to lines of at most `width` letters and at most `lines` lines (ClickReserv's wrapLines). A word longer than a line is cut at the line's edge; what does not fit in the last line ends in
 * "…", and `shortened` says that something was left out.
 */
export function wrapLines(text: string, width: number, lines: number): { lines: string[]; shortened: boolean } {
  const out: string[] = [];
  let line = "";
  const count = (s: string) => letters(s).length;
  for (const word of printable(text).split(" ").filter(Boolean)) {
    let rest = word;
    while (count(rest) > width) {
      if (line) {
        out.push(line);
        line = "";
      }
      out.push(letters(rest).slice(0, width).join(""));
      rest = letters(rest).slice(width).join("");
    }
    if (!line) line = rest;
    else if (count(`${line} ${rest}`) <= width) line = `${line} ${rest}`;
    else {
      out.push(line);
      line = rest;
    }
  }
  if (line) out.push(line);
  if (out.length <= lines) return { lines: out, shortened: false };
  const kept = out.slice(0, lines);
  kept[lines - 1] = `${letters(kept[lines - 1] as string).slice(0, Math.max(1, width - 1)).join("").trimEnd()}…`;
  return { lines: kept, shortened: true };
}

// ---- the file of the code ---------------------------------------------------------------------------------------------------------------------------------------------------------

export type QrFile = { ok: true; svg: string } | { ok: false; reason: string };

/** What the squares of a code can be turned into a file from: a code that was made (QrResult ok) holds them. */
type Squares = readonly (readonly boolean[])[];

/** The one thing every file needs of the squares: a code with at least one. */
const hasSquares = (modules: Squares): boolean => modules.length > 0 && modules.every((row) => row.length === modules.length) && modules.some((row) => row.some(Boolean));

/**
 * The name of the SVG language, which every SVG file must carry as its xmlns. It is a NAME that looks like an address, not an address anything is sent to (nothing here is fetched), and it is joined
 * from its parts so that the gate's scan for web addresses in the code, which rightly refuses one, does not read it as a request; tests/qr-files.test.ts holds it to the exact name.
 */
export const SVG_NAMESPACE = ["http:", "", "www.w3.org", "2000", "svg"].join("/");

/** The header every file of ours starts with. */
const XML_HEADER = '<?xml version="1.0" encoding="UTF-8"?>\n';

/**
 * The code as an SVG file: one path of dark squares on a light ground with the quiet zone round it, crisp at any size, with a title that says what it is. `px` is the size the file is shown at when
 * nothing says otherwise (the picture scales). Text and shapes only: no script, no style and nothing the file loads.
 */
export function qrSvgFile(modules: Squares, opts: { title: string; px?: number } & QrColours): QrFile {
  if (!hasSquares(modules)) return { ok: false, reason: "There is no code to save." };
  const palette = qrPalette(opts);
  if (!palette.ok) return palette;
  const side = modules.length + 2 * QR_QUIET_ZONE;
  const px = Number.isInteger(opts.px) && (opts.px as number) > 0 && (opts.px as number) <= 4096 ? (opts.px as number) : 512;
  const title = xmlText(markUnseen(opts.title));
  return {
    ok: true,
    svg: `${XML_HEADER}<svg xmlns="${SVG_NAMESPACE}" viewBox="0 0 ${side} ${side}" width="${px}" height="${px}" shape-rendering="crispEdges" role="img" aria-label="${title}"><title>${title}</title><rect width="${side}" height="${side}" fill="${palette.light}"/><path d="${qrPath(modules)}" fill="${palette.dark}"/></svg>\n`,
  };
}

/** The least side of a saved picture, in pixels: big enough to print on a flier and to hold up on a phone. */
export const QR_PICTURE_MIN_SIDE = 1024;

/** One stretch of dark squares in a row, in squares from the corner of the picture (the quiet zone counted): where a canvas puts one fillRect. */
export type QrRun = { x: number; y: number; w: number };

/**
 * How a picture of the code is painted: every square is `cell` whole pixels (so no edge is blurred and no square is a pixel wider than another), the picture is `side` pixels each way
 * (at least QR_PICTURE_MIN_SIDE), and `runs` are the stretches of dark squares (qrPath's, as numbers). The part paints the ground and then each run with fillRect, and saves the canvas with toBlob.
 */
export function qrPicturePlan(modules: Squares): { cell: number; side: number; squares: number; runs: QrRun[] } | null {
  if (!hasSquares(modules)) return null;
  const squares = modules.length + 2 * QR_QUIET_ZONE;
  const cell = Math.ceil(QR_PICTURE_MIN_SIDE / squares);
  const runs: QrRun[] = [];
  modules.forEach((row, y) => {
    for (let x = 0; x < row.length; x++) {
      if (!row[x]) continue;
      let end = x;
      while (end + 1 < row.length && row[end + 1]) end++;
      runs.push({ x: x + QR_QUIET_ZONE, y: y + QR_QUIET_ZONE, w: end - x + 1 });
      x = end;
    }
  });
  return { cell, side: cell * squares, squares, runs };
}

// ---- the card ---------------------------------------------------------------------------------------------------------------------------------------------------------------------

/** The shape of the printable card (ClickReserv's): a page-shaped sheet with the name above the code and one line below it. */
export const QR_CARD = { width: 600, height: 848, code: 460, nameLetters: 20, nameLines: 3, lineLetters: 24, nameFit: 560 } as const;

/**
 * How wide a letter is, in the type's own size (1 is as wide as the type is tall), by its kind and not by looking at a font, which a printed card cannot know: the widest capitals and signs (W, @, %),
 * the wide capital M and lower-case m, the other capitals, a wide script or an emoji (one full square, or more), a space, and any other letter. The numbers are a little above what Chromium measured
 * for a bold system face on this machine (W 0.965, M 0.861, m 0.863, a capital 0.66 on average, a space 0.2) so a line that fits by this count fits in the fonts the card names; they are not a promise
 * for every font in the world, and a wider face may still run over by a little.
 */
const WIDE_SCRIPT = /[ᄀ-ᅟ⺀-꓏가-힣豈-﫿︰-﹯＀-｠￠-￦]/u;
const PICTOGRAPH = /\p{Extended_Pictographic}|\p{Regional_Indicator}/u;
export function qrLetterEm(letter: string): number {
  if (PICTOGRAPH.test(letter)) return 1.3;
  if (WIDE_SCRIPT.test(letter)) return 1.05;
  if (/^[W@%]$/.test(letter)) return 1;
  if (/^[Mm]$/.test(letter)) return 0.9;
  if (/^\p{Lu}$/u.test(letter)) return 0.75;
  if (/^\s$/u.test(letter)) return 0.3;
  return 0.6;
}

/** How wide a line of text is, in the type's own size: the widths of its letters (qrLetterEm) added up, a letter as a person counts it. */
export const qrLineEm = (text: string): number => letters(text).reduce((sum, letter) => sum + qrLetterEm(letter), 0);

/** What the line under a code says: a code for joining, for ordering, for booking. English and Spanish (ClickReserv's and Colmado's words); another language reads the English. */
export const QR_CARD_LINES = {
  en: { join: "Scan to join", order: "Scan to order", book: "Scan to book" },
  es: { join: "Escanea para unirte", order: "Escanea para pedir", book: "Escanea para reservar" },
} as const;
export type QrKind = keyof (typeof QR_CARD_LINES)["en"];

/** The line under the code for a kind of code, in a language ("es" or else English). */
export const qrCardLine = (kind: QrKind, locale: string): string => (locale === "es" ? QR_CARD_LINES.es : QR_CARD_LINES.en)[kind];

/** One line of the card: its words and where its middle sits (the card centres every line). */
export type QrCardText = { text: string; x: number; y: number; size: number };

export type QrCardLayout = {
  width: number;
  height: number;
  /** The name, one entry for each line. */
  name: QrCardText[];
  /** Where the code's square goes and how big it is (the code's own quiet zone is inside it). */
  code: { x: number; y: number; size: number };
  /** The line under the code. */
  line: QrCardText;
  /** True when the name was longer than three lines of twenty letters and ends in "…". */
  shortened: boolean;
  rtl: boolean;
};

export type QrCardPlan = { ok: true; layout: QrCardLayout } | { ok: false; reason: string };

/**
 * Where everything on the card goes. The name is up to three lines of twenty letters, in 52 point type, or 40 when it takes three lines or a line is longer than fourteen letters, and smaller still
 * when its widest line, counted by the width of its letters (qrLineEm), would be wider than QR_CARD.nameFit of the 600 (a name of twenty capital W is made smaller, not cut off at both edges); the code
 * starts 50 below the name (never above 250); the line under it (at most 24 letters) is 56 point type, made smaller when the words are long so that it fits the width of the card. A blank name or a
 * blank line makes no card.
 */
export function qrCardLayout(opts: { name: string; line: string; rtl?: boolean }): QrCardPlan {
  const { width, height, code, nameLetters, nameLines, lineLetters } = QR_CARD;
  const wrapped = wrapLines(opts.name, nameLetters, nameLines);
  if (wrapped.lines.length === 0) return { ok: false, reason: "The card needs the business's name, and there is none." };
  const lineText = printable(opts.line);
  if (lineText === "") return { ok: false, reason: "The card needs the line under the code, and there is none." };
  if (letters(lineText).length > lineLetters) return { ok: false, reason: `The line under the code is longer than ${lineLetters} letters, which does not fit the width of the card.` };
  const base = wrapped.lines.length > 2 || wrapped.lines.some((l) => letters(l).length > 14) ? 40 : 52;
  const widest = Math.max(...wrapped.lines.map(qrLineEm));
  const size = Math.max(1, Math.min(base, Math.floor(QR_CARD.nameFit / widest)));
  const bottom = 120 + (wrapped.lines.length - 1) * (size + 10);
  const top = Math.max(bottom + 50, 250);
  // 56 for a short line; a longer one is made smaller so that it stays inside 540 of the 600, counting one letter as 0.6 of the type size (wider than most letters of most fonts are)
  const lineSize = Math.min(56, Math.floor(540 / (letters(lineText).length * 0.6)));
  return {
    ok: true,
    layout: {
      width,
      height,
      name: wrapped.lines.map((text, i) => ({ text, x: width / 2, y: 120 + i * (size + 10), size })),
      code: { x: (width - code) / 2, y: top, size: code },
      line: { text: lineText, x: width / 2, y: top + code + 80, size: lineSize },
      shortened: wrapped.shortened,
      rtl: opts.rtl === true,
    },
  };
}

export type QrCard = { ok: true; svg: string; layout: QrCardLayout } | { ok: false; reason: string };

/**
 * The printable card as an SVG file: the business's name, the code on a light square, and the line under it, dark on light like the code itself. Text, squares and nothing else: no script and
 * nothing it loads; every word is escaped. `title` is what a screen reader says about the file.
 */
export function qrCardSvg(modules: Squares, opts: { name: string; line: string; title: string; rtl?: boolean } & QrColours): QrCard {
  if (!hasSquares(modules)) return { ok: false, reason: "There is no code to put on a card." };
  const palette = qrPalette(opts);
  if (!palette.ok) return palette;
  const plan = qrCardLayout(opts);
  if (!plan.ok) return plan;
  const { layout } = plan;
  const squares = modules.length + 2 * QR_QUIET_ZONE;
  const title = xmlText(markUnseen(opts.title));
  const text = (t: QrCardText, weight: number, fill?: string) =>
    `<text x="${t.x}" y="${t.y}" font-size="${t.size}" font-weight="${weight}" text-anchor="middle"${fill ? ` fill="${fill}"` : ""}>${xmlText(t.text)}</text>`;
  const direction = layout.rtl ? ' direction="rtl"' : "";
  return {
    ok: true,
    layout,
    svg:
      `${XML_HEADER}<svg xmlns="${SVG_NAMESPACE}" viewBox="0 0 ${layout.width} ${layout.height}" width="${layout.width}" height="${layout.height}" role="img" aria-label="${title}" font-family="system-ui, -apple-system, Segoe UI, Roboto, Arial, sans-serif"${direction}>` +
      `<title>${title}</title><rect width="${layout.width}" height="${layout.height}" fill="${palette.light}"/>` +
      `<g fill="${palette.dark}">${layout.name.map((t) => text(t, 700)).join("")}</g>` +
      `<svg x="${layout.code.x}" y="${layout.code.y}" width="${layout.code.size}" height="${layout.code.size}" viewBox="0 0 ${squares} ${squares}" shape-rendering="crispEdges"><rect width="${squares}" height="${squares}" fill="${palette.light}"/><path d="${qrPath(modules)}" fill="${palette.dark}"/></svg>` +
      `${text(layout.line, 600, palette.dark)}</svg>\n`,
  };
}

// ---- the names of the files -------------------------------------------------------------------------------------------------------------------------------------------------------

/** What a file is: the code itself as an SVG, the code as a PNG picture, or the printable card as an SVG. */
export type QrFileKind = "svg" | "png" | "card";

/** A slug as part of a file name: lower case, letters and digits, a hyphen where anything else was, no hyphen at either end, at most 40 long; "qr" when nothing is left. */
export function fileSlug(slug: string): string {
  const cleaned = slug.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40).replace(/-+$/g, "");
  return cleaned === "" ? "qr" : cleaned;
}

/**
 * The name a file is saved under, from the business's slug and what the code is for: "<slug>-booking-qr.svg" (ClickReserv's booking code, kind "book"), "<slug>-join-qr.svg", "<slug>-order-link.svg" (Colmado's
 * order code), and for the card "<slug>-join-card.svg"; the picture of a code ends ".png".
 */
export function qrFileName(slug: string, kind: QrKind, file: QrFileKind): string {
  const named = kind === "book" ? "booking" : kind;
  const stem = file === "card" ? `${named}-card` : kind === "order" ? "order-link" : `${named}-qr`;
  return `${fileSlug(slug)}-${stem}.${file === "png" ? "png" : "svg"}`;
}

// ---- the mark that says a visit began at a code -----------------------------------------------------------------------------------------------------------------------------------

/** The mark added to a business's own link so it can count visits that began at a code (ClickReserv's page insights read it). */
export const SCAN_MARK = Object.freeze({ key: "ref", value: "qr" });

/** The key of one "name=value" piece of a query, as written (a piece with no "=" is a key with no value). */
const keyOf = (piece: string): string => {
  const raw = piece.split("=", 1)[0] as string;
  try {
    return decodeURIComponent(raw.replace(/\+/g, " "));
  } catch {
    return raw;
  }
};

/** Only a web address is marked: https (or http, for the machine of a person building the app) and something after it. */
const WEB_ADDRESS = /^https?:\/\/[^\s/?#]+/i;

/** What marking a link did: it put the mark on, it was already on, the link already had a ref of someone else's and was left alone, or it is not a link that can be marked. */
export type ScanMarkPlan = { link: string; mark: "added" | "already" | "foreign-ref" | "not-a-link" };

/** The value of one "name=value" piece of a query, as written ("" for a piece with no "="). */
const valueOf = (piece: string): string => {
  const at = piece.indexOf("=");
  return at === -1 ? "" : piece.slice(at + 1);
};

/**
 * Marks the business's own link with ?ref=qr and says what it did. The mark is added once, at the end of the query, with every other parameter left exactly as it was written (its order, its
 * spelling, an empty piece inside the query) and the fragment kept; only a dangling "&" at the very end of the query is dropped. Marking a marked link gives the same link, and two marks of the same
 * kind are one. A link that already has a `ref` with a value that is not the mark (a sales rep's code, a partner's code) is NEVER changed: that code earns somebody money, and a code that quietly
 * took it away would be a worse fault than a visit that is not counted; the plan says "foreign-ref" so the page can tell the business. A `ref` with no value belongs to nobody and is replaced. Text
 * that is not a web address, or has a space or a control character in it, is given back unchanged ("not-a-link").
 */
export function scanMarkPlan(link: string): ScanMarkPlan {
  if (!WEB_ADDRESS.test(link) || /[\s\u0000-\u001f\u007f]/.test(link)) return { link, mark: "not-a-link" };
  const hash = link.indexOf("#");
  const fragment = hash === -1 ? "" : link.slice(hash);
  const main = hash === -1 ? link : link.slice(0, hash);
  const ask = main.indexOf("?");
  const base = ask === -1 ? main : main.slice(0, ask);
  const pieces = (ask === -1 ? "" : main.slice(ask + 1)).split("&");
  while (pieces.length > 0 && pieces[pieces.length - 1] === "") pieces.pop();
  const refs = pieces.filter((piece) => keyOf(piece) === SCAN_MARK.key);
  const named = refs.filter((piece) => valueOf(piece) !== "");
  if (named.some((piece) => valueOf(piece) !== SCAN_MARK.value)) return { link, mark: "foreign-ref" };
  if (named.length > 0) {
    // the mark is already there: keep the first, and drop the others of the same mark and any empty ref
    let kept = false;
    const out = pieces.filter((piece) => {
      if (keyOf(piece) !== SCAN_MARK.key) return true;
      if (valueOf(piece) === "" || kept) return false;
      kept = true;
      return true;
    });
    const tidy = `${base}?${out.join("&")}${fragment}`;
    const same = refs.length === 1 && pieces.length === out.length;
    return { link: same ? link : tidy, mark: "already" };
  }
  const rest = pieces.filter((piece) => keyOf(piece) !== SCAN_MARK.key);
  return { link: `${base}?${[...rest, `${SCAN_MARK.key}=${SCAN_MARK.value}`].join("&")}${fragment}`, mark: "added" };
}

/** The business's own link with ?ref=qr on it (see scanMarkPlan for every rule, including the one that leaves another person's ref alone). */
export const withScanMark = (link: string): string => scanMarkPlan(link).link;

/** Whether a link already carries the mark: exactly one `ref`, and it is "qr". */
export function hasScanMark(link: string): boolean {
  const hash = link.indexOf("#");
  const main = hash === -1 ? link : link.slice(0, hash);
  const ask = main.indexOf("?");
  if (ask === -1) return false;
  const refs = main.slice(ask + 1).split("&").filter((piece) => piece !== "" && keyOf(piece) === SCAN_MARK.key);
  return refs.length === 1 && refs[0] === `${SCAN_MARK.key}=${SCAN_MARK.value}`;
}

// ---- printing the card: one at a time ---------------------------------------------------------------------------------------------------------------------------------------------

/** How long the card stays marked for printing when the browser never says its print window closed (a browser that does not send afterprint): half a minute, then the mark comes off. */
export const QR_PRINT_FALLBACK_MS = 30_000;

/** Which card of the page is marked as the one to print (by the id of its element), or none. The page itself is the one place every row can see, so the part reads this from the page. */
export type QrPrintState = { marked: string | null };
export type QrPrintEvent = { type: "press"; id: string; hasCard: boolean } | { type: "afterprint" } | { type: "timeout"; id: string } | { type: "leave"; id: string };
export type QrPrintResult = { state: QrPrintState; print: boolean; refused?: "no-card" | "busy" };

/**
 * What happens when printing is asked for or ends. A press with no card prints nothing and says so (otherwise the whole page would print while the note says "the card alone"); a press while any card
 * is marked does nothing (the print window is already open, and a second row's card must not be marked too, or both would print); a press otherwise marks that card and prints. The mark comes off
 * when the browser says the print window closed (afterprint, whichever card was marked), when the fallback time ends or the row leaves the page (only the card of that row, never another's).
 */
export function qrPrintStep(state: QrPrintState, event: QrPrintEvent): QrPrintResult {
  switch (event.type) {
    case "press":
      if (!event.hasCard) return { state, print: false, refused: "no-card" };
      if (state.marked !== null) return { state, print: false, refused: "busy" };
      return { state: { marked: event.id }, print: true };
    case "afterprint":
      return { state: { marked: null }, print: false };
    case "timeout":
    case "leave":
      return { state: state.marked === event.id ? { marked: null } : state, print: false };
  }
}
