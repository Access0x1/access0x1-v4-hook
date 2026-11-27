// THE PRIVATE-READS SANDBOX PAGE (anon.ts IFRAME_PATH): copies the harness's own iframe bootstrap, the exact file the package ships, next to
// the pages, so the sandbox is served from this origin under its own narrow policy (access0x1.com's next.config.ts gives
// /hook/anon-rpc-iframe.html that policy); the pages' own policy never needs script-src blob: or data:. Run by script/build-site.sh before
// the build; both files are written, never committed (app/.gitignore). The script tag is relative, so the page works under any folder.
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const from = join(here, "node_modules/@anon-rpc/browser-harness/dist/iframe-boot.js");
const pub = join(here, "public");
mkdirSync(pub, { recursive: true });
copyFileSync(from, join(pub, "anon-rpc-iframe.js"));
writeFileSync(join(pub, "anon-rpc-iframe.html"), '<!doctype html>\n<meta charset="utf-8">\n<title>Private reads</title>\n<script src="anon-rpc-iframe.js"></script>\n');
const { version } = JSON.parse(readFileSync(join(here, "node_modules/@anon-rpc/browser-harness/package.json"), "utf8"));
console.log(`anon-rpc sandbox page written to extend/public (harness ${version})`);
