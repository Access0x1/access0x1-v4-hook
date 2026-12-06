#!/usr/bin/env bash
# THE SITE BUILD (access0x1.com/hook): the static export of app/extend, served under the folder /hook of another site, checked before it
# is copied anywhere.
#
#   bash script/build-site.sh                    build app/extend/out under /hook and check it
#   bash script/build-site.sh <fleet repo>       also copy it to <fleet repo>/apps/access-com/public/hook/ (rsync --delete), then check the copy
#   bash script/build-site.sh --check <dir>      only check an export already on disk
#
# The folder is read from NEXT_BASE_PATH (app/extend/next.config.ts). On 2026-11-21 a build given another variable's name wrote pages
# whose scripts were asked for at the site's root (/_next/...), where the site has none: every page stayed on "Reading the chain" and
# nothing on it worked. The check refuses such an export: every page must load its scripts and styles from /hook/_next/, none from the
# root, and every file a page asks for must be in the export.
#
# BUILDER_CODE and MANDATE_RPC_URL are passed through when set (public values, written into the pages); the build says which it used.
# One heavy job at a time on this Mac: it refuses to start while next build, forge, anvil or vitest is running.
set -euo pipefail

self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$self_dir/.." && pwd)"
FOLDER="/hook"

# THE NETWORK RECORDS (second review of the switch, 2026-12-01): the export carries app/extend/main-networks.json at its root, byte for byte,
# so the site's server reads the same generated file the pages were built from (Base, Unichain, Ethereum: hook, badges, check, pot).
NETWORKS_FILE="$repo/app/extend/main-networks.json"

check() {
  python3 - "$1" "$FOLDER" "$NETWORKS_FILE" <<'EOF'
import os, re, sys
out, folder, networks = sys.argv[1], sys.argv[2], sys.argv[3]
pages = [os.path.join(d, f) for d, _, fs in os.walk(out) for f in fs if f.endswith(".html")]
if not pages:
    sys.exit(f"STOP: no pages in {out}")
asked = re.compile(r'(?:src|href)="(/[^"]*)"')
problems, loads = [], 0
for p in sorted(pages):
    for url in asked.findall(open(p, encoding="utf-8").read()):
        path = url.split("?")[0].split("#")[0]
        if path.startswith("/_next/"):
            problems.append(f"{os.path.relpath(p, out)} asks for {path} at the site's root, not under {folder}")
        elif path.startswith(folder + "/_next/"):
            loads += 1
            if not os.path.isfile(os.path.join(out, path[len(folder) + 1:])):
                problems.append(f"{os.path.relpath(p, out)} asks for {path}, which the export does not hold")
if loads == 0:
    problems.append(f"no page loads anything from {folder}/_next/")
# Private reads (app/extend/anon.ts): the sandbox page and its script must be in the export, the page asking for the script by a relative path
sandbox = os.path.join(out, "anon-rpc-iframe.html")
if not os.path.isfile(sandbox) or not os.path.isfile(os.path.join(out, "anon-rpc-iframe.js")):
    problems.append("the private-reads sandbox (anon-rpc-iframe.html and .js) is not in the export")
elif '<script src="anon-rpc-iframe.js"></script>' not in open(sandbox, encoding="utf-8").read():
    problems.append("anon-rpc-iframe.html does not load anon-rpc-iframe.js by a relative path")
# What a search engine reads (app/extend/components/page-meta.tsx): every page carries one description of its own and one canonical, its own
# address on access0x1.com. Until 2026-11-23 all ten shared one description and had no canonical.
desc_re = re.compile(r'<meta name="description" content="([^"]*)"')
canon_re = re.compile(r'<link rel="canonical" href="([^"]*)"')
seen = {}
for p in sorted(pages):
    rel = os.path.relpath(p, out)
    page = os.path.dirname(rel)
    if os.path.basename(rel) != "index.html" or page.startswith("_") or page == "404":
        continue
    html = open(p, encoding="utf-8").read()
    descs, canons = desc_re.findall(html), canon_re.findall(html)
    want = "https://access0x1.com" + folder + ("/" + page if page else "")
    if len(descs) != 1:
        problems.append(f"{rel} has {len(descs)} descriptions, not one")
    elif descs[0] in seen:
        problems.append(f"{rel} shares its description with {seen[descs[0]]}")
    else:
        seen[descs[0]] = rel
    if canons != [want]:
        problems.append(f"{rel} names {canons or 'no'} canonical, not {want}")
# THE WAIT SCRIPT (fix round of the switch, 2026-12-01; app/extend/net.ts NET_WAIT_SCRIPT, the same test as app/extend/export-check.mjs):
# every index.html carries, inside <head>, an inline <script> whose text sets data-net-wait from location.search. Without it an address
# naming Base, Unichain or Ethereum shows the page built as the test network before the page's own script runs.
head_re = re.compile(r'<head\b[^>]*>(.*?)</head>', re.S | re.I)
inline_re = re.compile(r'<script\b(?![^>]*\bsrc=)[^>]*>(.*?)</script>', re.S | re.I)
waits = 0
for p in sorted(pages):
    if os.path.basename(p) != "index.html" or os.path.relpath(p, out).startswith("slides-uhi11/"):  # the talk's static deck is no network page
        continue
    head = head_re.search(open(p, encoding="utf-8").read())
    if head and any("data-net-wait" in s and "location.search" in s for s in inline_re.findall(head.group(1))):
        waits += 1
    else:
        problems.append(f"{os.path.relpath(p, out)} has no wait script (an inline <script> in <head> that sets data-net-wait)")
# THE SCRIPT AFTER </main> (2026-12-01; app/extend/net.ts NET_MAIN_SCRIPT, the same test as app/extend/export-check.mjs): every index.html
# carries, right after </main>, an inline <script> that takes the built page out of <main> while data-net-wait is set. Without it a main
# network's page draws an empty <main> over a full one and React reports a hydration error (418) before it draws again.
after_main_re = re.compile(r'</main>\s*<script\b(?![^>]*\bsrc=)[^>]*>(.*?)</script>', re.S | re.I)
empties = 0
for p in sorted(pages):
    if os.path.basename(p) != "index.html" or os.path.relpath(p, out).startswith("slides-uhi11/"):  # the talk's static deck is no network page
        continue
    m = after_main_re.search(open(p, encoding="utf-8").read())
    if m and "data-net-wait" in m.group(1) and 'getElementById("main")' in m.group(1) and 'textContent=""' in m.group(1):
        empties += 1
    else:
        problems.append(f"{os.path.relpath(p, out)} has no script after </main> that empties <main> while data-net-wait is set")
# The network records the site's server reads: at the export's root, the same bytes as app/extend/main-networks.json
copied = os.path.join(out, "main-networks.json")
if not os.path.isfile(copied):
    problems.append(f"main-networks.json is not at the export's root ({copied})")
elif open(copied, "rb").read() != open(networks, "rb").read():
    problems.append(f"{copied} differs from {networks}")
if problems:
    print("\n".join(problems[:20]), file=sys.stderr)
    sys.exit(f"STOP: {len(problems)} problem(s) in {out}: this export would not work at access0x1.com{folder}/")
print(f"site check PASS: {len(pages)} pages, {loads} script and style addresses, all under {folder}/_next/ and all in the export, the wait script in the head of {waits} index.html pages, the script that empties <main> after </main> in {empties}, and main-networks.json as built ({out})")
EOF
}

if [ "${1:-}" = "--check" ]; then
  check "${2:?usage: build-site.sh --check <dir>}"
  exit 0
fi

# A job WAITING for the machine's lock (lockf -k <lock> <command>) only names the tool in its command line; it is not running it, and it
# cannot start while this job holds the lock. Counting it made this build refuse whenever anything was queued behind it (2026-11-27).
# Nor is a shell whose command line merely names one of them (script/heavy-jobs.sh says how a job is told from its mention).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/heavy-jobs.sh"
running="$(heavy_jobs "next build|forge (test|build|script)|anvil|vitest")"
if [ -n "$running" ]; then
  echo "STOP: a heavy job is already running (one at a time):" >&2
  echo "$running" >&2
  exit 1
fi

base="${NEXT_BASE_PATH:-$FOLDER}"
echo "building app/extend under ${base}; builder code: ${BUILDER_CODE:-(none)}; RPC: ${MANDATE_RPC_URL:-(the public list in the record)}"
cd "$repo/app"
# Mandate's own packages (World's widget) live in extend/package.json, outside the template's hash; installed from its lockfile, peers
# (react) left to the app's own copy (extend/.npmrc legacy-peer-deps), so the pages carry one React.
npm ci --prefix extend --no-audit --no-fund >/dev/null
if [ -d extend/node_modules/react ]; then echo "STOP: extend/node_modules holds its own react: the widget would run on a second copy" >&2; exit 1; fi
# TWENTY-SIXTH REVIEW: the draw record's jarSetAt turns the draw page on only once the chain agrees (the jar's human() and subId() at that
# block): read back first, or nothing is built (it passes, reading nothing, while the draw cannot run)
node extend/draw-readback.mjs || { echo "STOP: the draw record's jarSetAt does not read back from the chain (extend/draw-readback.mjs)" >&2; exit 1; }
# PRIVATE READS: the sandbox page the Tor worker runs in (extend/anon.ts), copied from the harness's own package, not typed
node extend/copy-anon-iframe.mjs
NEXT_BASE_PATH="$base" nice npx next build extend --webpack
cp "$NETWORKS_FILE" "$repo/app/extend/out/main-networks.json"
check "$repo/app/extend/out"
echo "next, with the network: (cd app && node extend/live-pages-check.mjs) loads every page of this export against the live chain (extend/PROVE.md G1b)"

if [ -n "${1:-}" ]; then
  dest="$1/apps/access-com/public/hook"
  [ -d "$dest" ] || { echo "STOP: $dest is not a folder (give the fleet repository's path)" >&2; exit 1; }
  rsync -a --delete "$repo/app/extend/out/" "$dest/"
  check "$dest"
  echo "copied to $dest"
fi
