// THE PUBLIC WORDS: no page or the frame around them says a word the site never uses in public (2026-11-19: the footer said
// "Nothing here is advice"). Reads every .tsx a page is drawn from, so a new sentence with one of these words fails here first.

import { readdirSync, readFileSync, statSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const BANNED = /\b(advice|invest\w*|crypto\w*|nfts?|lottery|guarantee\w*|profit\w*|yields?)\b/i;
const ROOT = path.resolve(__dirname, "..");

const tsx = (dir: string): string[] =>
  readdirSync(dir).flatMap((f) => {
    const p = path.join(dir, f);
    return statSync(p).isDirectory() ? tsx(p) : p.endsWith(".tsx") ? [p] : [];
  });

describe("public words", () => {
  const files = [...tsx(path.join(ROOT, "app")), ...tsx(path.join(ROOT, "screens")), ...tsx(path.join(ROOT, "components"))];

  it("reads the files the pages are drawn from", () => {
    expect(files.some((f) => f.endsWith(path.join("app", "layout.tsx")))).toBe(true);
  });

  it("no page, and not the footer, uses a banned word", () => {
    const hits = files.flatMap((f) =>
      readFileSync(f, "utf8")
        .split("\n")
        .map((line, i) => (BANNED.test(line) ? `${path.relative(ROOT, f)}:${i + 1}: ${line.trim()}` : null))
        .filter((x): x is string => x !== null),
    );
    expect(hits).toEqual([]);
  });
});
