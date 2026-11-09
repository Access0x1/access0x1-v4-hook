// Copies the harness's own iframe bootstrap (the exact file the package ships) next to the page, so the sandbox iframe can be served from
// THIS origin with its own, narrow policy (the harness's `iframeUrl`). The page's policy then never needs script-src data:/blob:.
import { copyFileSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
const root = join(dirname(fileURLToPath(import.meta.url)), "..");
mkdirSync(join(root, "public"), { recursive: true });
copyFileSync(join(root, "node_modules/@anon-rpc/browser-harness/dist/iframe-boot.js"), join(root, "public/anon-rpc-iframe.js"));
writeFileSync(join(root, "public/anon-rpc-iframe.html"), '<!doctype html><meta charset="utf-8"><script src="/anon-rpc-iframe.js"></script>\n');
console.log("anon-rpc iframe page written to public/");
