// A BUSINESS'S OWN COLOUR ON THE PAGE. BrandAccent wraps the part of a page that should wear the colour, and writes the four accent roles lib/accent.ts measured (--color-accent, --color-accent-text,
// --color-accent-soft, --color-accent-edge) as INLINE custom properties on one element. Everything inside reads them the way it reads the stylesheet's own, so every button, link, chip and ring takes the
// colour with no part knowing about it. AccentPreview draws a small sample of those four roles on a panel, in one mode or both, so a person can see what they will get.
//
// What it keeps to. There is no style element and no raw HTML: a colour a person typed is never put into a stylesheet, only a #rrggbb that lib/accent.ts computed goes into a style attribute, inside
// light-dark(...) (the stylesheet's own way of writing a colour for both modes). The wrapper is `display: contents`, so it adds no box and moves nothing. With no colour (null, or something that is not
// a colour) it renders its children and nothing else, so the look is exactly the look. It re-points four tokens and nothing more: the six looks, their corners, type and light are untouched, and the
// preview draws itself from the same tokens, so it follows the look the visitor chose.
//
// Where it goes: the best place is the style of the themed root, <html style={accentStyle(BRAND.accent)}> in app/layout.tsx, so the page's background and native controls follow too; failing that, around the page's
// content with BRAND.accent (lib/brand.ts) as the colour (the wrapper also re-points accent-color, so native controls inside follow; the glow painted on <body> stays the look's). A server component: no state, no script. It is NOT the picker (accent-picker.tsx) and
// it does not choose a colour or save one: the app does that and hands the colour in.

import type { CSSProperties, ReactNode } from "react";
import { ACCENT_WORDS_EN, accentStyle, type AccentWords, type Side } from "../../lib/accent";

/** Wears a business's colour: `accent` is a `#rgb` or `#rrggbb` (anything else is ignored and the look shows as it is). */
export function BrandAccent({ accent, children }: { accent: string | null | undefined; children: ReactNode }) {
  const style = accentStyle(accent);
  if (Object.keys(style).length === 0) return <>{children}</>;
  return (
    // accent-color is set here too: the page's own rule sets it once on <body> with the look's colour and it inherits as that computed colour, so without this a native checkbox or range inside the wrapper keeps the look's
    <div data-brand-accent="true" style={{ display: "contents", accentColor: "var(--color-accent)", ...style } as CSSProperties}>
      {children}
    </div>
  );
}

export type AccentPreviewProps = {
  /** The colour to show, or null for the look as it is. */
  accent: string | null | undefined;
  /** Which mode to draw: light or dark whatever the visitor's own mode is. Left out, it follows the page. */
  side?: Side;
  words?: AccentWords;
};

/**
 * A sample of the four roles on a panel: a button (the accent as a face, its words, its edge), a link (the accent as text), a label on its tint, and a ring (the accent as an outline). Nothing in it
 * can be pressed: it is a picture of the roles, and the real controls of the page wear the same colours. Not a copy of the colour: it reads the tokens the wrapper above it wrote.
 */
export function AccentPreview({ accent, side, words = ACCENT_WORDS_EN }: AccentPreviewProps) {
  const style: CSSProperties = { ...(side ? { colorScheme: side } : {}), ...accentStyle(accent) };
  return (
    <div className="accent-preview" role="group" aria-label={side ? words.previewLabels[side] : words.previewTitle} style={style}>
      <p className="accent-preview-label">{side ? words.previewLabels[side] : words.previewTitle}</p>
      <div className="accent-preview-panel">
        <span className="accent-preview-button">{words.previewButton}</span>
        <span className="accent-preview-link">{words.previewLink}</span>
        <span className="chip" data-state="neutral">
          {words.previewChip}
        </span>
        <span className="accent-preview-ring" aria-hidden="true" />
      </div>
    </div>
  );
}
