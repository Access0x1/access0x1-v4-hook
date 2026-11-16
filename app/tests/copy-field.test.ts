import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it } from "vitest";

import { CopyField } from "../components/kit/copy-field";

// react-dom comes with no types here and no types package may be added, so the server renderer is loaded by name and typed by the one thing this file uses of it.
const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };

// THE BOX FOR A VALUE TO CARRY AWAY: a label, a box that holds the whole value and cannot be typed into, and Copy. Read as markup, because that is what a screen reader and a browser are given.

type Props = Parameters<typeof CopyField>[0];
const draw = (over: Partial<Props> = {}): string => renderToStaticMarkup(createElement(CopyField, { id: "link", label: "Your link", value: "https://samplebarbers.example/?from=samplebarbers", ...over }));

describe("the box for a value to carry away", () => {
  it("is a label above a box that cannot be typed into, holding the whole value left to right, with Copy beside it", () => {
    const html = draw();
    expect(html).toContain('<label for="link">Your link</label>');
    const input = /<input [^>]*>/.exec(html)?.[0] ?? "";
    for (const attribute of ['id="link"', 'type="text"', 'readOnly=""', 'dir="ltr"', 'value="https://samplebarbers.example/?from=samplebarbers"']) expect(input, attribute).toContain(attribute);
    expect(html).toContain('class="copy-field-row"');
    expect(html).toMatch(/<button[^>]*class="ghost copy"[^>]*aria-label="Copy https:\/\/samplebarbers\.example\/\?from=samplebarbers"/);
    expect(html).not.toContain("<textarea");
  });

  it("takes the words of Copy and its answers from the page, so another language is another set of words", () => {
    const html = draw({ copyLabel: "Copiar enlace", done: "Copiado", error: "Selecciónalo y cópialo a mano" });
    expect(html).toContain("Copiar enlace");
    expect(html).not.toContain(">Copy<");
  });

  it("names itself on the page: two boxes with two ids never share the id their label hangs from", () => {
    const one = draw({ id: "one" });
    const two = draw({ id: "two", label: "Your code", value: "samplebarbers" });
    expect(one).toContain('for="one"');
    expect(one).toContain('id="one"');
    expect(two).toContain('for="two"');
    expect(two).not.toContain('id="one"');
    // and the hint of a box belongs to that box
    const hinted = draw({ id: "h", hint: "Anyone with this link can see your page." });
    expect(hinted).toContain('aria-describedby="h-hint"');
    expect(hinted).toContain('<p id="h-hint" class="hint">Anyone with this link can see your page.</p>');
    expect(draw()).not.toContain("aria-describedby");
  });

  it("shows text as text: markup in the value or the label is escaped, and a very long value is in the box whole", () => {
    const html = draw({ value: `"><script>alert(1)</script>`, label: "<b>Link</b>" });
    expect(html).not.toContain("<script");
    expect(html).not.toContain("<b>");
    expect(html).toContain("&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;");
    const long = "https://samplebarbers.example/" + "a".repeat(4000);
    expect(draw({ value: long })).toContain(`value="${long}"`);
    expect(draw({ value: "" })).toContain('value=""');
  });

  it("makes no request, keeps nothing and names no colour of its own", () => {
    const source = readFileSync("components/kit/copy-field.tsx", "utf8").replace(/\/\/.*$/gm, "");
    expect(source).not.toMatch(/\bfetch\s*\(|XMLHttpRequest|sendBeacon|localStorage|sessionStorage|document\.cookie|style=|#[0-9a-fA-F]{3,8}\b/);
    expect(source).not.toContain("use client");
  });
});
