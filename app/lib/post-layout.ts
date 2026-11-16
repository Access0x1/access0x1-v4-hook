// WHERE EVERYTHING GOES ON A POST'S PICTURE (components/kit/promote.tsx draws it on a canvas in the visitor's own browser). A port of ClickReserv's lib/promo-layout.ts, with its arithmetic kept as it is.
// All of it is here with no canvas in it: given how wide a piece of text is (`measure`, which the browser answers with the real font and a test answers with a rule), it decides the lines, the
// sizes and the boxes, so the same words fit in every language and every shape, and a test can hold every box to the page. A word with no spaces to break at (Chinese, Japanese, Thai) is
// broken by its characters; text that still does not fit at the smallest size is cut with an ellipsis on its last line, never run off the picture. tests/post-layout.test.ts.

import { POST_FORMATS, type PostFormat } from "./share";

/** How wide `text` is, in pixels, at `px` in a regular (400) or bold (700) face. */
export type Measure = (text: string, px: number, weight: 400 | 700) => number;

export type PostText = {
  headline: string;
  sub: string | null;
  cta: string;
  /** The booking address as shown ("example.com/book/northside"). */
  linkText: string;
  hasQr: boolean;
  /** Right to left (Arabic): the footer mirrors and the text hangs from the right. */
  rtl: boolean;
};

export type TextBlock = { lines: string[]; px: number; lineHeight: number; y: number };

export type PostLayout = {
  format: PostFormat;
  width: number;
  height: number;
  /** The height of the band across the top and the bottom. */
  bandH: number;
  /** Nothing but the bands is drawn outside these: a phone's own buttons cover the top and bottom of a story. */
  safe: { top: number; bottom: number };
  /** The logo's square, and the round plate behind it. */
  logo: { x: number; y: number; size: number; plate: number };
  headline: TextBlock;
  sub: TextBlock | null;
  cta: { x: number; y: number; w: number; h: number; px: number; text: string };
  footer: { y: number; h: number; text: string; textPx: number; textX: number; textAnchor: "left" | "right"; textMaxW: number; qr: { x: number; y: number; size: number } | null };
};

const MARGIN = 72;

/** The pieces text can be broken at: words where the language has them, else each character (Chinese, Japanese, Thai have no spaces to break at). */
function pieces(text: string): string[] {
  const Seg = (Intl as { Segmenter?: new (locale?: string, options?: { granularity: "word" }) => { segment(s: string): Iterable<{ segment: string }> } }).Segmenter;
  if (Seg) return [...new Seg(undefined, { granularity: "word" }).segment(text)].map((s) => s.segment);
  return text.split(/(\s+)/).filter((s) => s.length > 0);
}

/** `text` broken into lines no wider than `maxW`: at word breaks, and inside a word only when the word alone is wider than a line. */
export function wrapLines(measure: Measure, text: string, px: number, weight: 400 | 700, maxW: number): string[] {
  const lines: string[] = [];
  let line = "";
  const flush = () => {
    if (line.trim()) lines.push(line.trim());
    line = "";
  };
  for (const piece of pieces(text.replace(/\s+/g, " ").trim())) {
    if (measure(line + piece, px, weight) <= maxW) {
      line += piece;
      continue;
    }
    flush();
    if (measure(piece.trim(), px, weight) <= maxW) {
      line = piece.trimStart();
      continue;
    }
    // One word wider than a line: by its characters.
    for (const ch of [...piece]) {
      if (measure(line + ch, px, weight) > maxW && line) flush();
      line += ch;
    }
  }
  flush();
  return lines;
}

/**
 * The biggest size from `startPx` down to `minPx` at which `text` fits in `maxLines` lines. At the smallest size, text that still does not
 * fit is cut with an ellipsis on its last line, so a long name or a long sentence in any language never runs off the picture.
 */
export function fitText(measure: Measure, text: string, weight: 400 | 700, maxW: number, startPx: number, minPx: number, maxLines: number): { lines: string[]; px: number } {
  for (let px = startPx; px >= minPx; px -= 2) {
    const lines = wrapLines(measure, text, px, weight, maxW);
    if (lines.length <= maxLines) return { lines, px };
  }
  const lines = wrapLines(measure, text, minPx, weight, maxW).slice(0, maxLines);
  if (lines.length > 0) {
    let last = lines[lines.length - 1];
    while ([...last].length > 1 && measure(`${last}…`, minPx, weight) > maxW) last = [...last].slice(0, -1).join("");
    lines[lines.length - 1] = `${last.trimEnd()}…`;
  }
  return { lines, px: minPx };
}

export function layoutPost(format: PostFormat, text: PostText, measure: Measure): PostLayout {
  const { width, height } = POST_FORMATS[format];
  const story = format === "story";
  const k = story ? 1.15 : 1;
  const bandH = story ? 56 : 44;
  // A story's own controls sit over its top and bottom 250 pixels: the words stay between them.
  const safe = story ? { top: 250, bottom: height - 250 } : { top: bandH + 32, bottom: height - bandH - 32 };
  const maxW = width - MARGIN * 2;

  // The footer: the address, and the QR code beside it (on the other side for a language written right to left).
  const qr = text.hasQr ? Math.round(150 * (story ? 1.1 : 1)) : 0;
  const footerH = Math.max(qr, 56);
  const footerY = safe.bottom - footerH;
  const footerPx = 30;
  const footer: PostLayout["footer"] = {
    y: footerY,
    h: footerH,
    text: text.linkText,
    textPx: footerPx,
    textX: text.rtl ? width - MARGIN : MARGIN,
    textAnchor: text.rtl ? "right" : "left",
    textMaxW: maxW - (qr ? qr + 28 : 0),
    qr: qr ? { x: text.rtl ? MARGIN : width - MARGIN - qr, y: footerY + (footerH - qr) / 2, size: qr } : null,
  };

  // The stack in the middle: the logo, the headline, the line under it, the button. At its natural size it may not fit between the top and the
  // footer (a long name that takes three lines at the biggest size, under two lines of words): then all of it shrinks together, a tenth at a
  // time, until it does, so the button is never drawn over the footer. Half size always fits (tests/post-layout.test.ts holds every shape to it).
  const region = footerY - 40 - safe.top;
  const stack = (s: number) => {
    const head = fitText(measure, text.headline, 700, maxW, Math.round(96 * k * s), Math.round(48 * s), 3);
    const sub = text.sub ? fitText(measure, text.sub, 400, maxW, Math.round(42 * k * s), Math.round(26 * s), 2) : null;
    const ctaMin = Math.round(28 * s);
    let ctaPx = Math.max(ctaMin, Math.round(46 * k * s));
    let ctaText = text.cta;
    while (measure(ctaText, ctaPx, 700) + 128 > maxW && ctaPx > ctaMin) ctaPx -= 2;
    if (measure(ctaText, ctaPx, 700) + 128 > maxW) {
      while ([...ctaText].length > 1 && measure(`${ctaText}…`, ctaPx, 700) + 128 > maxW) ctaText = [...ctaText].slice(0, -1).join("");
      ctaText = `${ctaText.trimEnd()}…`;
    }
    const ctaW = Math.min(maxW, Math.round(measure(ctaText, ctaPx, 700) + 128));
    const ctaH = Math.round(ctaPx * 2.2);
    const headLH = Math.round(head.px * 1.12);
    const subLH = sub ? Math.round(sub.px * 1.3) : 0;
    const gap = { logo: Math.round(48 * k * s), sub: Math.round(24 * k * s), cta: Math.round(60 * k * s) };
    const headH = head.lines.length * headLH;
    const subH = sub ? sub.lines.length * subLH : 0;
    const rest = gap.logo + headH + (sub ? gap.sub + subH : 0) + gap.cta + ctaH;
    // The biggest logo, down to a small one, that fits above the rest.
    const logoMin = Math.round(96 * s);
    let logoSize = Math.round(360 * k * s);
    while (logoSize + rest > region && logoSize > logoMin) logoSize = Math.max(logoMin, logoSize - 20);
    return { head, sub, ctaPx, ctaText, ctaW, ctaH, headLH, subLH, gap, headH, subH, logoSize, total: logoSize + rest };
  };
  let st = stack(1);
  for (const s of [0.9, 0.8, 0.7, 0.6, 0.5]) {
    if (st.total <= region) break;
    st = stack(s);
  }

  let y = safe.top + Math.max(0, (region - st.total) / 2);
  const logo = { x: Math.round((width - st.logoSize) / 2), y: Math.round(y), size: st.logoSize, plate: Math.round(st.logoSize * 1.12) };
  y += st.logoSize + st.gap.logo;
  const headline: TextBlock = { lines: st.head.lines, px: st.head.px, lineHeight: st.headLH, y: Math.round(y) };
  y += st.headH;
  let subBlock: TextBlock | null = null;
  if (st.sub) {
    y += st.gap.sub;
    subBlock = { lines: st.sub.lines, px: st.sub.px, lineHeight: st.subLH, y: Math.round(y) };
    y += st.subH;
  }
  y += st.gap.cta;
  const cta = { x: Math.round((width - st.ctaW) / 2), y: Math.round(y), w: st.ctaW, h: st.ctaH, px: st.ctaPx, text: st.ctaText };

  return { format, width, height, bandH, safe, logo, headline, sub: subBlock, cta, footer };
}
