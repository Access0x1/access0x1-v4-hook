"use client";

// THE LOOK AND THE SCHEME, chosen in the footer (the least used thing on the page, so it is the last). Two small groups of toggle buttons
// drawn as a track with one raised piece; on a phone each track becomes a menu, so the two sit on one row and the footer stays small. The
// choice is applied to the page at once and remembered in a cookie, so the server renders the same look with the first byte on the next visit
// and the page never flashes the wrong one. The cookie holds a theme name and nothing else.

import { useState } from "react";
import { SCHEMES, SCHEME_COOKIE, THEMES, THEME_COOKIE, type Scheme, type ThemeId } from "../lib/design";

const remember = (name: string, value: string) => {
  try {
    document.cookie = `${name}=${value}; path=/; max-age=31536000; samesite=lax`;
  } catch {
    // The choice still applies to this page; it just is not kept.
  }
};

const SCHEME_NAME: Record<Scheme, string> = { auto: "Auto", light: "Light", dark: "Dark" };

export function ThemeSwitch({ theme, scheme }: { theme: ThemeId; scheme: Scheme }) {
  const [look, setLook] = useState<ThemeId>(theme);
  const [side, setSide] = useState<Scheme>(scheme);

  function pickLook(id: ThemeId) {
    setLook(id);
    document.documentElement.dataset.theme = id;
    remember(THEME_COOKIE, id);
  }
  function pickScheme(next: Scheme) {
    setSide(next);
    if (next === "auto") delete document.documentElement.dataset.scheme;
    else document.documentElement.dataset.scheme = next;
    remember(SCHEME_COOKIE, next);
  }

  return (
    <div className="looks">
      <div className="looks-group">
        <span className="looks-label" id="theme-label">
          Theme
        </span>
        <div className="seg" role="group" aria-labelledby="theme-label">
          {THEMES.map((t) => (
            <button key={t.id} type="button" aria-pressed={look === t.id} title={t.about} onClick={() => pickLook(t.id)}>
              {t.name}
            </button>
          ))}
        </div>
        <select className="looks-select" aria-labelledby="theme-label" value={look} onChange={(event) => pickLook(event.target.value as ThemeId)}>
          {THEMES.map((t) => (
            <option key={t.id} value={t.id}>
              {t.name}
            </option>
          ))}
        </select>
      </div>
      <div className="looks-group">
        <span className="looks-label" id="mode-label">
          Mode
        </span>
        <div className="seg" role="group" aria-labelledby="mode-label">
          {SCHEMES.map((s) => (
            <button key={s} type="button" aria-pressed={side === s} onClick={() => pickScheme(s)}>
              {SCHEME_NAME[s]}
            </button>
          ))}
        </div>
        <select className="looks-select" aria-labelledby="mode-label" value={side} onChange={(event) => pickScheme(event.target.value as Scheme)}>
          {SCHEMES.map((s) => (
            <option key={s} value={s}>
              {SCHEME_NAME[s]}
            </option>
          ))}
        </select>
      </div>
    </div>
  );
}
