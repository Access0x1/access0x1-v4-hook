// Checks this copy of the template against the release it claims to be.
//
//   node scripts/verify.mjs            the tree hash of this copy, compared with PINNED.json
//   node scripts/verify.mjs --json     the same as JSON
//   node scripts/verify.mjs --files    the files in the hash, as `shasum -a 256` prints them (the hash is sha256 of this text)
//   node scripts/verify.mjs --review   also reads the review list named in review.config.json and says what it says
//
// Exit code: 0 this copy is the pinned release; 2 it differs (the files that differ are printed); 3 this copy is a draft
// with no pinned release; 4 the release was revoked on the review list; 1 an error.
// The plain check needs nothing but Node (no `npm ci`); only --review loads viem, to check the list's signature.
// It reads this folder; it changes nothing.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { loadReviewStatus } from "../lib/review-core.mjs";
import { diffManifest, manifest, manifestText, treeHash } from "../lib/tree-hash.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const json = args.includes("--json");

if (args.includes("--files")) {
  process.stdout.write(manifestText(manifest(root)));
  process.exit(0);
}

const out = { state: "", treeHash: "", files: 0, pinned: null, changed: [], missing: [], added: [], review: null };
let code = 0;
try {
  const now = treeHash(root);
  out.treeHash = now.treeHash;
  out.files = now.files;
  let pin = null;
  try {
    pin = JSON.parse(readFileSync(join(root, "PINNED.json"), "utf8"));
  } catch {
    throw new Error("PINNED.json could not be read");
  }
  if (pin.status !== "pinned" || !pin.treeHash) {
    out.state = "draft";
    code = 3;
  } else {
    out.pinned = pin.treeHash;
    if (pin.treeHash === now.treeHash) {
      out.state = "match";
    } else {
      out.state = "differs";
      Object.assign(out, diffManifest(pin.files ?? {}, now.manifest));
      code = 2;
    }
  }
  if (args.includes("--review")) {
    const config = JSON.parse(readFileSync(join(root, "review.config.json"), "utf8"));
    const { createPublicClient, http } = await import("viem"); // only this option needs viem; the plain check needs nothing installed
    out.review = await loadReviewStatus({
      treeHash: now.treeHash,
      config,
      verify: ({ signer, message, signature, rpc }) => createPublicClient({ transport: http(rpc ?? undefined) }).verifyMessage({ address: signer, message, signature }),
    });
    if (out.review.status === "revoked") code = 4;
  }
} catch (e) {
  out.state = "error";
  out.error = e instanceof Error ? e.message : String(e);
  code = 1;
}

if (json) {
  console.log(JSON.stringify(out));
} else {
  console.log(`tree hash  ${out.treeHash}  (${out.files} files)`);
  if (out.state === "match") console.log(`PASS  this copy is the pinned release (${out.pinned})`);
  else if (out.state === "draft") console.log("DRAFT  no release is pinned in this copy, so there is nothing to compare with");
  else if (out.state === "differs") {
    console.log(`FAIL  this copy is NOT the pinned release (${out.pinned})`);
    for (const p of out.changed) console.log(`  changed  ${p}`);
    for (const p of out.missing) console.log(`  missing  ${p}`);
    for (const p of out.added) console.log(`  added    ${p}`);
  } else console.log(`ERROR  ${out.error}`);
  if (out.review) console.log(`review: ${out.review.status.toUpperCase()}  ${out.review.detail}`);
}
process.exit(code);
