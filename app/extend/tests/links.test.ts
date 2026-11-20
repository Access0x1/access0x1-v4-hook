// EVERY LINK KEEPS THE FOLDER: the pages are served under a folder of another site (access0x1.com/hook/), so a link written as
// href="/..." leaves the site. Every link of ours goes through at() (components/site.ts). Found by a hard-user review 2026-11-20:
// the Sign page linked to "/curators/", which on the live site is access0x1.com/curators/.

import { readdirSync, readFileSync, statSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const ROOT = path.resolve(__dirname, "..");
const tsx = (dir: string): string[] =>
  readdirSync(dir).flatMap((f) => {
    const p = path.join(dir, f);
    return statSync(p).isDirectory() ? tsx(p) : p.endsWith(".tsx") ? [p] : [];
  });

describe("links", () => {
  it('no page writes a bare href="/" link', () => {
    const files = [...tsx(path.join(ROOT, "app")), ...tsx(path.join(ROOT, "screens")), ...tsx(path.join(ROOT, "components"))];
    const hits = files.flatMap((f) =>
      readFileSync(f, "utf8")
        .split("\n")
        .map((line, i) => (/href="\//.test(line) ? `${path.relative(ROOT, f)}:${i + 1}` : null))
        .filter((x): x is string => x !== null),
    );
    expect(hits).toEqual([]);
  });
});
