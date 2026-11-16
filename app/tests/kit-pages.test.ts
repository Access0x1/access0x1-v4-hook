// THE LAWS OF THE KIT'S PAGES AND PARTS, READ FROM THEIR SOURCE. A rule that is only a sentence in a README is a wish, so each one is a test
// that reads the files and fails the build when it is broken (and, like the stylesheet audit, each is run on a deliberately broken copy first,
// because a check that cannot fail proves nothing).
//
//   CROPS for media    no embed of someone else's player, nothing that starts by itself, no raw HTML injected, no remote host named in a part
//   words for pictures every image carries a description, and the Picture type refuses one without
//   nothing invented   a page that shows sample content says so with the Sample data tag

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { PictureProps } from "../components/kit/picture";

function walk(dir: string, out: string[] = []): string[] {
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) walk(path, out);
    else if (/\.(ts|tsx)$/.test(name)) out.push(path);
  }
  return out;
}

/** Source with its comments removed (a comment that explains a rule is not a break of it). A `//` counts only at a line start or after a space, so `https://` stays. */
export const code = (text: string): string => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");

const sources = ["app", "components", "lib"].flatMap((dir) => walk(dir)).map((path) => ({ path, text: readFileSync(path, "utf8") }));

export const embedsOrStartsBySelf = (text: string): string[] => {
  const found: string[] = [];
  if (/<iframe\b/i.test(text)) found.push("an iframe (someone else's player)");
  // Autoplay is an attribute of a media element, so it is looked for in the start of a <video> or <audio> tag, not in prose that says there is none.
  for (const m of text.matchAll(/<(video|audio)\b/g)) {
    if (/\bautoPlay\b|\bautoplay\b/.test(text.slice(m.index ?? 0, (m.index ?? 0) + 400).split(/<\/(video|audio)>/)[0] ?? "")) {
      found.push("autoplay");
      break;
    }
  }
  if (/dangerouslySetInnerHTML/.test(text)) found.push("raw HTML");
  return found;
};

export const imagesWithoutWords = (text: string): number => {
  let bad = 0;
  for (const m of text.matchAll(/<img\b/g)) if (!/alt=/.test(text.slice(m.index ?? 0, (m.index ?? 0) + 300))) bad++;
  return bad;
};

/** A made-up address ends in .example, a name that can never be a real one (RFC 2606): nothing sent to it goes anywhere, so it names no remote host (the sample business of the Share, Promote and Refer parts has one). */
export const madeUpAddress = (url: string): boolean => /^https?:\/\/[^/\s:?#]*\.example(?=[/:?#]|$)/.test(url);

export const remoteHosts = (text: string): string[] => [...text.matchAll(/https?:\/\/[^\s"'`)]+/g)].map((m) => m[0]).filter((url) => !madeUpAddress(url));

export const usesSampleWithoutTag = (text: string): boolean => /lib\/sample|kit\/demos|SampleArt|SAMPLE_/.test(text) && !/<SampleTag\b/.test(text);

describe("CROPS for media: nothing of someone else's, nothing that starts by itself", () => {
  it("no page, part or library embeds a player, autoplays, or injects raw HTML", () => {
    for (const { path, text } of sources) expect(embedsOrStartsBySelf(code(text)), path).toEqual([]);
  });

  it("no part of the kit names a remote host (a file is wherever the app put it)", () => {
    for (const { path, text } of sources.filter((s) => /components[\\/]kit|app[\\/]features|lib[\\/](sample|media)\.ts/.test(s.path))) expect(remoteHosts(code(text)), path).toEqual([]);
  });
});

describe("words for every picture", () => {
  it("every <img> in the pages and parts carries an alt", () => {
    for (const { path, text } of sources) expect(imagesWithoutWords(code(text)), path).toBe(0);
  });

  it("the Picture type refuses a picture that is neither described nor decorative", () => {
    const described: PictureProps = { alt: "A sun behind hills" };
    const decorative: PictureProps = { decorative: true };
    // @ts-expect-error a picture needs words (alt) or must say it is decorative
    const neither: PictureProps = { src: "/a.jpg" };
    // @ts-expect-error a picture cannot be both described and decorative
    const both: PictureProps = { alt: "x", decorative: true };
    expect([described, decorative, neither, both]).toHaveLength(4);
  });
});

describe("nothing invented is shown as real", () => {
  it("every page that uses the sample content renders the Sample data tag", () => {
    for (const { path, text } of sources.filter((s) => /[\\/]page\.tsx$/.test(s.path))) expect(usesSampleWithoutTag(code(text)), path).toBe(false);
  });
});

describe("the checks can fail (a gate that cannot fail proves nothing)", () => {
  it("finds an iframe, autoplay and raw HTML", () => {
    expect(embedsOrStartsBySelf('<iframe src="x"></iframe>')).toHaveLength(1);
    expect(embedsOrStartsBySelf("<video autoPlay />")).toHaveLength(1);
    expect(embedsOrStartsBySelf('<video controls autoplay src="x"></video>')).toHaveLength(1);
    expect(embedsOrStartsBySelf("<div dangerouslySetInnerHTML={{ __html: x }} />")).toHaveLength(1);
    expect(embedsOrStartsBySelf('<video controls preload="none" />')).toEqual([]);
    expect(embedsOrStartsBySelf("<li>Start by itself. There is no autoplay.</li>")).toEqual([]); // prose that says there is none is not a break
  });

  it("finds an image without words and passes one with", () => {
    expect(imagesWithoutWords('<img src="/a.jpg" />')).toBe(1);
    expect(imagesWithoutWords('<img src="/a.jpg" alt="A sun" />')).toBe(0);
  });

  it("finds a remote host and a sample page without the tag, and leaves a comment alone", () => {
    expect(remoteHosts('const u = "https://cdn.example.com/a.jpg";')).toEqual(["https://cdn.example.com/a.jpg"]);
    expect(remoteHosts(code("// see https://example.com\nconst x = 1;"))).toEqual([]);
    // CONTROL: a made-up .example address is not a host, but nothing that only looks like one is let through: example.com, a subdomain of it, and a name with example in it are all real hosts
    expect(remoteHosts('const u = "https://samplebarbers.example/book";')).toEqual([]);
    expect(remoteHosts('const u = "https://samplebarbers.example";')).toEqual([]);
    expect(remoteHosts('const u = "https://example.com/a";')).toEqual(["https://example.com/a"]);
    expect(remoteHosts('const u = "https://cdn.example.com/a";')).toEqual(["https://cdn.example.com/a"]);
    expect(remoteHosts('const u = "https://notexample/a";')).toEqual(["https://notexample/a"]);
    expect(remoteHosts('const u = "https://evil.example.attacker.net/a";')).toEqual(["https://evil.example.attacker.net/a"]);
    expect(remoteHosts('const u = "https://attacker.net/x.example";')).toEqual(["https://attacker.net/x.example"]);
    expect(usesSampleWithoutTag('import { SAMPLE_PICTURES } from "../lib/sample";')).toBe(true);
    expect(usesSampleWithoutTag('import { SAMPLE_PICTURES } from "../lib/sample"; <SampleTag />')).toBe(false);
  });
});
