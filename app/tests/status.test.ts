import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { checkTree } from "../lib/status";
import { treeHash } from "../lib/tree-hash.mjs";

const made: string[] = [];
function tree(files: Record<string, string>): string {
  const root = mkdtempSync(join(tmpdir(), "immutable-status-"));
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
const pin = (root: string) => {
  const now = treeHash(root);
  writeFileSync(join(root, "PINNED.json"), JSON.stringify({ status: "pinned", treeHash: now.treeHash, files: now.manifest }));
  return now;
};

describe("what a running copy says about its own files", () => {
  const base = { "package.json": "{}", "lib/a.ts": "export const a = 1" };

  it("says draft when no release is pinned, and unreadable when there is no PINNED.json at all", () => {
    expect(checkTree(tree({ ...base, "PINNED.json": JSON.stringify({ status: "draft" }) })).state).toBe("draft");
    expect(checkTree(tree(base)).state).toBe("unreadable");
  });

  it("says match for the pinned release, and differs, naming the file, after one byte changes", () => {
    const root = tree(base);
    const now = pin(root);
    expect(checkTree(root)).toMatchObject({ state: "match", computed: now.treeHash, pinned: now.treeHash });
    writeFileSync(join(root, "lib/a.ts"), "export const a = 2");
    const after = checkTree(root);
    expect(after.state).toBe("differs");
    expect(after.changed).toEqual(["lib/a.ts"]);
    expect(after.pinned).toBe(now.treeHash);
    expect(after.computed).not.toBe(now.treeHash);
  });

  it("a file added or removed after pinning is a difference too, and files in extend/ are not", () => {
    const root = tree({ ...base, "extend/README.md": "mine" });
    pin(root);
    writeFileSync(join(root, "extend/more.ts"), "mine too");
    expect(checkTree(root).state).toBe("match");
    writeFileSync(join(root, "lib/b.ts"), "");
    expect(checkTree(root)).toMatchObject({ state: "differs", added: ["lib/b.ts"] });
  });
});
