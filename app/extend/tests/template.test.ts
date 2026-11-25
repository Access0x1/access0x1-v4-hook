// THE TEMPLATE IS UNCHANGED (check A2 of extend/PROVE.md): every file of app/ outside extend/ and deployment.json hashes, with the
// template's own lib/tree-hash.mjs, to the tree hash of the GitHat `immutable` template at fleet commit 42564bf3c3cf59598e8d5144e939255d566c4b58.
// If this fails, a template file was edited or a stray file was added next to them (Next.js 16.4 writes an AGENTS.md here when it runs:
// move it out, never commit it).

import { describe, expect, it } from "vitest";
import { diffManifest, treeHash } from "../../lib/tree-hash.mjs";

const PINNED = { commit: "42564bf3c3cf59598e8d5144e939255d566c4b58", treeHash: "9c29a94be41354c2033b090418bcaee5bbb9ee3ee57bf9cb63ebdddedf62ebc1", files: 270 };

describe("the template's files are byte for byte the template", () => {
  it("the tree hash of app/ (extend/ and deployment.json left out, as the template defines) is the pinned one", () => {
    const now = treeHash(process.cwd());
    expect({ treeHash: now.treeHash, files: now.files }).toEqual({ treeHash: PINNED.treeHash, files: PINNED.files });
  });

  it("the check can fail: one byte changed in one file is named", () => {
    const now = treeHash(process.cwd());
    const changed = { ...now.manifest, "lib/calls.ts": "0".repeat(64) };
    const d = diffManifest(changed, now.manifest);
    expect(d.changed).toEqual(["lib/calls.ts"]);
  });
});
