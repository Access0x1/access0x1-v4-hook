// The tree hash: the one number that names a release of this template.
//
// Every file of the template (except the few named below) is read as bytes and hashed with SHA-256. The lines
// "<sha256>  <path>", sorted by path, are hashed again. The result does not depend on a tarball, on file modes, on
// timestamps, on the folder's name or on the machine, and anyone can reproduce it with `shasum -a 256`:
//
//   node scripts/verify.mjs --files | cut -d' ' -f1-3 ... or, from the file list:  <files> | xargs shasum -a 256 | shasum -a 256
//
// NOT in the hash:
//   node_modules, .next and other build output   they are made from the lockfile, which IS in the hash
//   extend/                                       where an app adds its own files (README only in the template)
//   deployment.json                               the app's own record (its merchant, chain, payout)
//   PINNED.json                                   it holds the answer, so it cannot be part of the question
//   .env and .env.* (but .env.example IS)         secrets never belong in a release
//   *.tsbuildinfo, next-env.d.ts, .DS_Store       machine-made files
//
// Plain JavaScript with no dependency, so the same file runs in `node scripts/verify.mjs`, in the page that checks
// itself and in the tests. A symbolic link or a path with anything but plain ASCII is refused: both would make the
// result depend on the machine.

import { createHash } from "node:crypto";
import { lstatSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

/** Top-level folders that are never part of the hash. */
export const EXCLUDED_TOP = new Set(["node_modules", ".next", ".git", "out", ".open-next", ".wrangler", "extend"]);
/** Files at the root that are never part of the hash. */
export const EXCLUDED_ROOT_FILES = new Set(["deployment.json", "PINNED.json", "next-env.d.ts"]);

const byBytes = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

/** @param {string | Uint8Array} data */
export function sha256Hex(data) {
  return createHash("sha256").update(data).digest("hex");
}

/** @param {string} rel a path relative to the template root, with "/" separators */
function excluded(rel) {
  const parts = rel.split("/");
  const name = parts[parts.length - 1];
  if (EXCLUDED_TOP.has(parts[0])) return true;
  if (parts.includes("node_modules") || name === ".DS_Store") return true;
  if (parts.length === 1 && EXCLUDED_ROOT_FILES.has(name)) return true;
  if (name.endsWith(".tsbuildinfo")) return true;
  if (/^\.env(\.|$)/.test(name) && name !== ".env.example") return true;
  return false;
}

/**
 * The files of the template that are in the hash, as sorted paths relative to `root`.
 * @param {string} root
 * @returns {string[]}
 */
export function listFiles(root) {
  const out = [];
  const walk = (dir, prefix) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (excluded(rel)) continue;
      const full = join(dir, entry.name);
      const stat = lstatSync(full);
      if (stat.isSymbolicLink()) throw new Error(`a symbolic link is not allowed in the template: ${rel}`);
      if (stat.isDirectory()) walk(full, rel);
      else if (stat.isFile()) {
        if (!/^[\x21-\x7e]+$/.test(rel)) throw new Error(`a path must be plain ASCII without spaces: ${JSON.stringify(rel)}`);
        out.push(rel);
      }
    }
  };
  walk(root, "");
  return out.sort(byBytes);
}

/**
 * [path, sha256] for every file in the hash, sorted by path.
 * @param {string} root
 * @returns {[string, string][]}
 */
export function manifest(root) {
  return listFiles(root).map((rel) => [rel, sha256Hex(readFileSync(join(root, rel)))]);
}

/**
 * The manifest as `shasum -a 256` prints it: "<hash>  <path>" lines.
 * @param {[string, string][]} entries
 */
export function manifestText(entries) {
  return entries.map(([rel, hash]) => `${hash}  ${rel}\n`).join("");
}

/**
 * The tree hash of the template in `root`, with the manifest it came from.
 * @param {string} root
 */
export function treeHash(root) {
  const entries = manifest(root);
  return { treeHash: sha256Hex(manifestText(entries)), files: entries.length, manifest: Object.fromEntries(entries) };
}

/**
 * Which files differ between an expected manifest and the one found.
 * @param {Record<string, string>} expected
 * @param {Record<string, string>} actual
 */
export function diffManifest(expected, actual) {
  const changed = Object.keys(expected).filter((p) => p in actual && actual[p] !== expected[p]);
  const missing = Object.keys(expected).filter((p) => !(p in actual));
  const added = Object.keys(actual).filter((p) => !(p in expected));
  return { changed, missing, added };
}
