// Pins this copy as a release: writes PINNED.json with the tree hash and the list of files it came from.
//
//   node scripts/pin.mjs
//
// Run it once, at the freeze, when everything else is final; then commit the result and note the commit. PINNED.json is not
// part of the hash (it holds the answer), so pinning does not change the hash it records. After this, `npm run verify` says
// PASS for exactly these files and FAIL, naming the file, for any other.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { sha256Hex, treeHash } from "../lib/tree-hash.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const pkg = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
const now = treeHash(root);
const pin = {
  status: "pinned",
  release: pkg.version,
  treeHash: now.treeHash,
  lockfileSha256: sha256Hex(readFileSync(join(root, "package-lock.json"))),
  fileCount: now.files,
  files: now.manifest,
};
writeFileSync(join(root, "PINNED.json"), `${JSON.stringify(pin, null, 2)}\n`);
console.log(`pinned ${pkg.version}: tree hash ${now.treeHash} (${now.files} files)`);
console.log("Next: commit PINNED.json, note the commit, and add the commit and this tree hash to the review list entry.");
