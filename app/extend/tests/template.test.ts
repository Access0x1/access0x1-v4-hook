// THE TEMPLATE IS UNCHANGED (A2 in from-scratch/13 part D): every file of app/ outside extend/ and deployment.json hashes, with the
// template's own lib/tree-hash.mjs, to the tree hash of the GitHat `immutable` template at fleet commit f445642bf1af3333ce274146400e4da3c5bb917d.
// If this fails, a template file was edited or a stray file was added next to them (Next.js 16.4 writes an AGENTS.md here when it runs:
// move it out, never commit it).

import { describe, expect, it } from "vitest";
import { diffManifest, treeHash } from "../../lib/tree-hash.mjs";

const PINNED = { commit: "f445642bf1af3333ce274146400e4da3c5bb917d", treeHash: "9432e5c43248956e91bc4659435f9db4086b87e46bf04b2bc0224833a4a0774d", files: 269 };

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
