// Writes public/claim.html from kit.record.json (the static page where a merchant claims what it is owed).
//
//   node scripts/build-claim.mjs           write the file
//   node scripts/build-claim.mjs --check   exit 1 if the file on disk is not what the record produces

import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { claimPage } from "../lib/claim-page.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const kit = JSON.parse(readFileSync(join(root, "kit.record.json"), "utf8"));
const html = claimPage(kit.chains["84532"]);
const file = join(root, "public", "claim.html");

if (process.argv.includes("--check")) {
  let onDisk = "";
  try {
    onDisk = readFileSync(file, "utf8");
  } catch {}
  if (onDisk !== html) {
    console.error("public/claim.html is not what kit.record.json produces. Run: node scripts/build-claim.mjs");
    process.exit(1);
  }
  console.log("public/claim.html matches kit.record.json");
} else {
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, html);
  console.log("wrote public/claim.html");
}
