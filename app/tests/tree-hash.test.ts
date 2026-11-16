import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { diffManifest, listFiles, manifestText, manifest, treeHash } from "../lib/tree-hash.mjs";

const made: string[] = [];
function tree(files: Record<string, string>): string {
  const root = mkdtempSync(join(tmpdir(), "immutable-tree-"));
  made.push(root);
  for (const [path, content] of Object.entries(files)) {
    const full = join(root, path);
    mkdirSync(dirname(full), { recursive: true });
    writeFileSync(full, content);
  }
  return root;
}
afterEach(() => {
  while (made.length) rmSync(made.pop() as string, { recursive: true, force: true });
});

const base = { "package.json": "{}", "app/page.tsx": "export default 1", "lib/a.ts": "export const a = 1" };

describe("the tree hash", () => {
  it("is the same for the same bytes, whatever order they were written in", () => {
    const a = tree(base);
    const b = tree({ "lib/a.ts": base["lib/a.ts"], "app/page.tsx": base["app/page.tsx"], "package.json": base["package.json"] });
    expect(treeHash(a).treeHash).toBe(treeHash(b).treeHash);
    expect(treeHash(a).files).toBe(3);
  });

  it("changes when one byte of one file changes, and names that file (the control)", () => {
    const a = tree(base);
    const b = tree({ ...base, "lib/a.ts": "export const a = 2" });
    expect(treeHash(a).treeHash).not.toBe(treeHash(b).treeHash);
    expect(diffManifest(treeHash(a).manifest, treeHash(b).manifest)).toEqual({ changed: ["lib/a.ts"], missing: [], added: [] });
  });

  it("changes when a file is added, removed or renamed", () => {
    const a = tree(base);
    const added = tree({ ...base, "lib/b.ts": "" });
    const renamed = tree({ "package.json": "{}", "app/page.tsx": "export default 1", "lib/c.ts": "export const a = 1" });
    expect(treeHash(added).treeHash).not.toBe(treeHash(a).treeHash);
    expect(treeHash(renamed).treeHash).not.toBe(treeHash(a).treeHash);
    expect(diffManifest(treeHash(a).manifest, treeHash(renamed).manifest)).toEqual({ changed: [], missing: ["lib/a.ts"], added: ["lib/c.ts"] });
  });

  it("leaves out what is not part of a release: dependencies, build output, extend/, the app's own record, the pin, secrets, clutter", () => {
    const plain = tree(base);
    const noisy = tree({
      ...base,
      "node_modules/x/index.js": "x",
      "app/node_modules/y.js": "y",
      ".next/build.json": "{}",
      "extend/README.md": "mine",
      "extend/pages/page.tsx": "mine",
      "deployment.json": "{}",
      "PINNED.json": "{}",
      ".env": "SECRET=1",
      ".env.local": "SECRET=2",
      ".env.production.local": "SECRET=3",
      ".DS_Store": "x",
      "lib/.DS_Store": "x",
      "tsconfig.tsbuildinfo": "{}",
      "next-env.d.ts": "",
    });
    expect(treeHash(noisy).treeHash).toBe(treeHash(plain).treeHash);
  });

  it("does count .env.example, the lockfile and the files that are not code (a template is all of its files)", () => {
    const plain = tree(base);
    expect(treeHash(tree({ ...base, ".env.example": "A=" })).treeHash).not.toBe(treeHash(plain).treeHash);
    expect(treeHash(tree({ ...base, "package-lock.json": "{}" })).treeHash).not.toBe(treeHash(plain).treeHash);
    expect(treeHash(tree({ ...base, "README.md": "hello" })).treeHash).not.toBe(treeHash(plain).treeHash);
  });

  it("refuses a symbolic link and a path that is not plain ASCII (both would make the answer depend on the machine)", () => {
    const withLink = tree(base);
    symlinkSync(join(withLink, "package.json"), join(withLink, "link.json"));
    expect(() => listFiles(withLink)).toThrow(/symbolic link/);
    expect(() => listFiles(tree({ ...base, "café.txt": "x" }))).toThrow(/ASCII/);
    expect(() => listFiles(tree({ ...base, "a b.txt": "x" }))).toThrow(/ASCII/);
  });

  it("is the documented number: sha256 of what `shasum -a 256` prints for the files, in byte order", () => {
    let haveShasum = true;
    try {
      execFileSync("shasum", ["--version"], { stdio: "ignore" });
    } catch {
      haveShasum = false;
    }
    const root = tree({ ...base, "Zeta.txt": "z", "alpha.txt": "a", "app/layout.tsx": "l" });
    const files = listFiles(root);
    expect(files).toEqual([...files].sort()); // plain ASCII: byte order is the default sort order
    expect(files.indexOf("Zeta.txt")).toBeLessThan(files.indexOf("alpha.txt")); // capitals sort before lower case, as LC_ALL=C does
    expect(manifestText(manifest(root)).split("\n").filter(Boolean).length).toBe(files.length);
    if (!haveShasum) return;
    const listing = execFileSync("shasum", ["-a", "256", ...files], { cwd: root, encoding: "utf8" });
    const second = execFileSync("shasum", ["-a", "256"], { input: listing, encoding: "utf8" }).split(" ")[0];
    expect(second).toBe(treeHash(root).treeHash);
  });

  it("hashes this very template, the same twice, with none of the excluded folders in it", () => {
    const a = treeHash(process.cwd());
    const b = treeHash(process.cwd());
    expect(a.treeHash).toBe(b.treeHash);
    expect(a.treeHash).toMatch(/^[0-9a-f]{64}$/);
    const files = Object.keys(a.manifest);
    expect(files).toContain("lib/calls.ts");
    expect(files).toContain("kit.record.json");
    expect(files).toContain("package-lock.json");
    expect(files.some((f) => f.startsWith("node_modules/") || f.startsWith(".next/") || f.startsWith("extend/"))).toBe(false);
    expect(files).not.toContain("PINNED.json");
    expect(files).not.toContain("deployment.json");
  });
});
