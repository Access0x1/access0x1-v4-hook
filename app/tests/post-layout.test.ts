import { describe, expect, it } from "vitest";
import { fitText, layoutPost, wrapLines, type Measure, type PostText } from "../lib/post-layout";
import { POST_FORMATS, type PostFormat } from "../lib/share";


// Where everything goes on a post's picture (a port of ClickReserv's promo-layout tests, with every case kept). The browser measures the real font; here a rule stands in (a character is about
// half its size wide, bold a little more), so the arithmetic is held to the page without a canvas.

const measure: Measure = (text, px, weight) => [...text].length * px * (weight === 700 ? 0.58 : 0.52);
const text = (over: Partial<PostText> = {}): PostText => ({ headline: "Northside Barbers", sub: "Reserva en línea", cta: "Reserva tu silla", linkText: "example.com/book/northside", hasQr: true, rtl: false, ...over });
const MARGIN = 72;

const CASES: [string, PostText][] = [
  ["a short name", text()],
  ["a long name and a long line", text({ headline: "Barbería y Peluquería Hermanos Rodríguez de la Santísima Trinidad", sub: "Cortes clásicos, afeitado con navaja y arreglo de barba en el corazón del barrio" })],
  // Three lines at the biggest size, under two lines of words: the case that pushed the button 25 pixels into the footer of a square, before the stack shrank to fit.
  ["three long words, each as big as a line allows, under two lines of words", text({ headline: "Peluqueriaaaaaa Barberiaaaaaaa Santisimaaaaaaa", sub: "Cortes clásicos, afeitado con navaja y arreglo de barba en el corazón del barrio" })],
  ["words with no spaces to break at (Chinese)", text({ headline: "北街理发店传统剃须和理发专家二十年经验", sub: "在线预订您的座位", cta: "立即预订" })],
  ["a language written right to left", text({ headline: "حلاقة الحي الشمالي التقليدية", sub: "احجز مقعدك على الإنترنت", cta: "احجز الآن", rtl: true })],
  ["no sub line and no QR code", text({ sub: null, hasQr: false })],
  ["a button label wider than a line", text({ cta: "Reserva ahora tu silla en nuestra barbería tradicional favorita" })],
];

describe("every picture holds together", () => {
  for (const format of Object.keys(POST_FORMATS) as PostFormat[]) {
    for (const [name, t] of CASES) {
      it(`${format}, ${name}: everything is inside the margins and the safe zone, in order from the top, and no line is wider than its room`, () => {
        const L = layoutPost(format, t, measure);
        const { width } = POST_FORMATS[format];
        const maxW = width - MARGIN * 2;
        // Horizontally, inside the margins.
        expect(L.logo.x).toBeGreaterThanOrEqual(MARGIN);
        expect(L.logo.x + L.logo.size).toBeLessThanOrEqual(width - MARGIN);
        expect(L.cta.x).toBeGreaterThanOrEqual(MARGIN);
        expect(L.cta.x + L.cta.w).toBeLessThanOrEqual(width - MARGIN);
        for (const line of L.headline.lines) expect(measure(line, L.headline.px, 700), `headline "${line}"`).toBeLessThanOrEqual(maxW);
        for (const line of L.sub?.lines ?? []) expect(measure(line, L.sub!.px, 400), `sub "${line}"`).toBeLessThanOrEqual(maxW);
        expect(measure(L.cta.text, L.cta.px, 700) + 128, "the button's words").toBeLessThanOrEqual(maxW);
        expect(measure(L.footer.text, L.footer.textPx, 400)).toBeLessThanOrEqual(maxW + 1e6); // the address is clipped by the painter at textMaxW
        if (L.footer.qr) {
          expect(L.footer.qr.x).toBeGreaterThanOrEqual(MARGIN);
          expect(L.footer.qr.x + L.footer.qr.size).toBeLessThanOrEqual(width - MARGIN);
        }
        // Vertically: inside the safe zone, each piece below the one before it, the stack above the footer.
        const headBottom = L.headline.y + L.headline.lines.length * L.headline.lineHeight;
        const subBottom = L.sub ? L.sub.y + L.sub.lines.length * L.sub.lineHeight : headBottom;
        expect(L.logo.y).toBeGreaterThanOrEqual(L.safe.top);
        expect(L.logo.y + L.logo.size).toBeLessThanOrEqual(L.headline.y);
        if (L.sub) expect(headBottom).toBeLessThanOrEqual(L.sub.y);
        expect(subBottom).toBeLessThanOrEqual(L.cta.y);
        expect(L.cta.y + L.cta.h).toBeLessThanOrEqual(L.footer.y);
        expect(L.footer.y + L.footer.h).toBeLessThanOrEqual(L.safe.bottom);
        expect(L.safe.bottom).toBeLessThanOrEqual(L.height);
      });
    }
  }
});

describe("the shapes", () => {
  it("a story keeps its words between its top and bottom 250 pixels, where a phone's own controls sit; a square keeps clear of its bands", () => {
    const story = layoutPost("story", text(), measure);
    expect(story.safe).toEqual({ top: 250, bottom: 1920 - 250 });
    expect(story.logo.y).toBeGreaterThanOrEqual(250);
    expect(story.footer.y + story.footer.h).toBeLessThanOrEqual(1670);
    const square = layoutPost("square", text(), measure);
    expect(square.safe.top).toBeGreaterThanOrEqual(square.bandH);
    expect(square.safe.bottom).toBeLessThanOrEqual(1080 - square.bandH);
  });

  it("a language written right to left mirrors the footer: the code on the left, the address hanging from the right", () => {
    const rtl = layoutPost("square", text({ rtl: true }), measure);
    const ltr = layoutPost("square", text({ rtl: false }), measure);
    expect(rtl.footer.textAnchor).toBe("right");
    expect(rtl.footer.textX).toBe(1080 - MARGIN);
    expect(rtl.footer.qr!.x).toBe(MARGIN);
    expect(ltr.footer.textAnchor).toBe("left");
    expect(ltr.footer.qr!.x).toBeGreaterThan(540);
  });

  it("with no QR code the address has the whole row", () => {
    const L = layoutPost("square", text({ hasQr: false }), measure);
    expect(L.footer.qr).toBeNull();
    expect(L.footer.textMaxW).toBe(1080 - MARGIN * 2);
    expect(layoutPost("square", text(), measure).footer.textMaxW).toBeLessThan(L.footer.textMaxW);
  });
});

describe("fitting words", () => {
  it("shrinks a long headline until it fits three lines, and cuts one that still does not, with an ellipsis, rather than run off", () => {
    const long = "Una frase larga ".repeat(40);
    const fit = fitText(measure, long, 700, 936, 96, 48, 3);
    expect(fit.lines.length).toBeLessThanOrEqual(3);
    expect(fit.px).toBe(48);
    expect(fit.lines.at(-1)!.endsWith("…")).toBe(true);
    for (const line of fit.lines) expect(measure(line, fit.px, 700)).toBeLessThanOrEqual(936);
    // Words that fit keep the biggest size.
    expect(fitText(measure, "Hola", 700, 936, 96, 48, 3)).toEqual({ lines: ["Hola"], px: 96 });
  });

  it("breaks Chinese by its characters when there is no space to break at, and a word wider than a line by its letters", () => {
    const lines = wrapLines(measure, "北街理发店传统剃须和理发专家二十年经验北街理发店传统剃须和理发专家二十年经验", 96, 700, 936);
    expect(lines.length).toBeGreaterThan(1);
    for (const line of lines) expect(measure(line, 96, 700)).toBeLessThanOrEqual(936);
    expect(lines.join("")).toBe("北街理发店传统剃须和理发专家二十年经验北街理发店传统剃须和理发专家二十年经验");
    const word = wrapLines(measure, "x".repeat(60), 96, 700, 936);
    expect(word.length).toBeGreaterThan(1);
    expect(word.join("")).toBe("x".repeat(60));
  });

  it("empty words make no lines", () => {
    expect(wrapLines(measure, "   ", 40, 400, 900)).toEqual([]);
    expect(fitText(measure, "", 400, 900, 42, 26, 2).lines).toEqual([]);
  });
});
