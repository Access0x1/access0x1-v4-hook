// What this running copy can say about itself: its own tree hash against the release it claims to be, the kit record
// against the chain, and the review list. The pages show it; nothing here changes anything.
//
// The self-check is a convenience, not the proof: a copy that was altered could alter this check too. The proof is
// `npm run verify` on a clean copy (the same hash, from the same file list), and the review list's signed entry.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createPublicClient, http } from "viem";
import { chain, record, rpcUrl, uniswapHere } from "./chain";
import { checkRecord, type ReadClient, type RecordResult } from "./record";
import { reviewStatus } from "./review";
import type { ReviewState } from "./review-core.mjs";
import { diffManifest, treeHash } from "./tree-hash.mjs";

export type TreeStatus = {
  state: "match" | "differs" | "draft" | "unreadable";
  detail: string;
  computed?: string;
  pinned?: string;
  files?: number;
  changed?: string[];
  missing?: string[];
  added?: string[];
};
export type SelfStatus = { at: string; block: string | null; tree: TreeStatus; record: RecordResult; review: ReviewState };

/** The tree hash of the files on disk against PINNED.json. */
export function checkTree(root = process.cwd()): TreeStatus {
  try {
    const now = treeHash(root);
    let pin: { status?: string; treeHash?: string; files?: Record<string, string> } = {};
    try {
      pin = JSON.parse(readFileSync(join(root, "PINNED.json"), "utf8"));
    } catch {
      return { state: "unreadable", detail: "PINNED.json could not be read, so there is nothing to compare with.", computed: now.treeHash, files: now.files };
    }
    if (pin.status !== "pinned" || !pin.treeHash) return { state: "draft", detail: "This copy is a draft: no release is pinned yet.", computed: now.treeHash, files: now.files };
    if (pin.treeHash === now.treeHash) return { state: "match", detail: "The files on disk are the pinned release.", computed: now.treeHash, pinned: pin.treeHash, files: now.files };
    const diff = diffManifest(pin.files ?? {}, now.manifest);
    return { state: "differs", detail: "The files on disk are NOT the pinned release.", computed: now.treeHash, pinned: pin.treeHash, files: now.files, ...diff };
  } catch (e) {
    return { state: "unreadable", detail: `The files could not be hashed here: ${e instanceof Error ? e.message : "unknown error"}.` };
  }
}

async function compute(): Promise<SelfStatus> {
  const client = createPublicClient({ chain, transport: http(rpcUrl) });
  const tree = checkTree();
  const [rec, block, review] = await Promise.all([
    checkRecord(client as unknown as ReadClient, record, { uniswap: uniswapHere }),
    client.getBlockNumber().then((n) => n.toString(), () => null),
    reviewStatus(tree.computed ?? ""),
  ]);
  return { at: new Date().toISOString(), block, tree, record: rec, review };
}

let memo: { at: number; value: Promise<SelfStatus> } | null = null;

/** The status, computed at most once a minute per server process. */
export function selfStatus(): Promise<SelfStatus> {
  if (memo && Date.now() - memo.at < 60_000) return memo.value;
  const value = compute();
  memo = { at: Date.now(), value };
  return value;
}
