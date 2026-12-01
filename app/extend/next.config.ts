// OUR PAGES, built as a STATIC EXPORT: `npx next build extend` (run in app/) writes plain files to extend/out/ that any static host or a
// local folder can serve. No API route, no server: the exit page in particular needs nobody. The template's own app (app/app/, with its
// server routes) is untouched and built on its own.
//
// BUILDER_CODE, MANDATE_RPC_URL and PUBLIC_URL are read at build time and written into the pages (both are public values; neither is a secret).
// For a fork of Robinhood Chain only: MANDATE_STOCKS_FILE names a stocks block (the shape of deployment.json mandate.stocks, addresses only)
// that replaces the record's, and MANDATE_STOCKS_RPC_URL the fork's address (script/stock-join-fork.sh writes both).
// For a fork of Ethereum only (the daily draw): MANDATE_DRAW_FILE names a draw record (the shape of deployment.json draw, addresses only) that
// replaces the record's, and MANDATE_DRAW_RPC_URL the fork's address.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { resolve } from "node:path";
import type { NextConfig } from "next";

// THE ONE RULE (draw-runs.mjs), loaded by its full path: Next evaluates this file compiled, from another folder, so a relative import of it
// is not found there (the reads below use __dirname for the same reason)
const { drawCanRun } = createRequire(resolve(__dirname, "next.config.ts"))(resolve(__dirname, "draw-runs.mjs")) as typeof import("./draw-runs.mjs");

// THE PRIVATE PAGE IS BUILT ONLY WHILE THE RECORD NAMES A privateSwap (twenty-second review of G-D4, 2026-11-26): its file is
// app/private/page.open.tsx, a page only when "open.tsx" is a page extension. notFound() in a page still makes the export write
// out/private/index.html (served 200), and an empty generateStaticParams is refused with output 'export' in this next (16.4.6), so the file
// is left out of the build instead. The record's privateSwap is read as deployment.ts reads it (null or missing: none).
// THE DRAW PAGE IS BUILT ONLY WHILE THE DRAW CAN RUN (twenty-fourth review, the same way): its file is app/draw/page.draw.tsx, a page only
// when "draw.tsx" is a page extension, which this ONE function adds only while the EFFECTIVE draw record can run (draw-runs.mjs: the jar
// named and deployed with the draw, its badges and human check named, and, twenty-fifth review, the jar set and read back: jarSetAt). The
// effective record is the fork's (MANDATE_DRAW_FILE) when set, else deployment.json's "draw", as deployment.ts reads it; a fork file that is
// to build /draw names jarSetAt too (extend/tests/deployed-words.test.ts holds the default below to drawCanRun(drawRecordFor(env))).
// THE VERIFIED HUMANS PAGE IS BUILT ONLY WHILE A RECORD NAMES A pot (2026-11-28, the fixed build's test kit has none: a part that is off
// is not rendered), the same way: its file is app/human/page.pot.tsx, a page only when "pot.tsx" is a page extension. Since the switch
// (2026-12-01) "the record" of the pot and of the privateSwap is any network's the switch offers (onAnyNetwork, below).
export const pageExtensionsFor = (privateSwap: unknown, drawRuns = false, pot: unknown = null): string[] => [
  "tsx",
  "ts",
  "jsx",
  "js",
  ...(privateSwap === null || privateSwap === undefined ? [] : ["open.tsx"]),
  ...(drawRuns ? ["draw.tsx"] : []),
  ...(pot === null || pot === undefined ? [] : ["pot.tsx"]),
];
const record = JSON.parse(readFileSync(resolve(__dirname, "../deployment.json"), "utf8")) as { mandate?: { privateSwap?: unknown; pot?: unknown }; draw?: unknown };
// THE PAGES OF EVERY NETWORK THE SWITCH OFFERS (second review of the switch, 2026-12-01): the export is built once and serves the test
// network and Base, Unichain and Ethereum (extend/net.ts), so the Verified humans page is built while ANY of their records names a pot, and
// the private page while any names a privateSwap: the test record (deployment.json) and each main network's (main-networks.json, written by
// extend/scripts/build-networks.mjs). A load on a network without that part says where it runs (screens/human.tsx, screens/private.tsx).
const mains = JSON.parse(readFileSync(resolve(__dirname, "main-networks.json"), "utf8")) as Record<string, { privateSwap?: unknown; pot?: unknown }>;
/** The first value of `part` that any network's record names (the test record first, then the main networks in the file's order), or null. */
export const onAnyNetwork = (part: "pot" | "privateSwap", test: { pot?: unknown; privateSwap?: unknown } | undefined, main: Record<string, { pot?: unknown; privateSwap?: unknown }>): unknown =>
  [test?.[part], ...Object.values(main).map((m) => m?.[part])].find((v) => v !== null && v !== undefined) ?? null;
/** The draw record the build uses: the fork's file (MANDATE_DRAW_FILE) when one is named, else deployment.json's "draw". */
export const drawRecordFor = (env: Record<string, string | undefined>): unknown => (env.MANDATE_DRAW_FILE ? JSON.parse(readFileSync(env.MANDATE_DRAW_FILE, "utf8")) : record.draw);

const nextConfig: NextConfig = {
  output: "export",
  pageExtensions: pageExtensionsFor(onAnyNetwork("privateSwap", record.mandate, mains), drawCanRun(drawRecordFor(process.env)), onAnyNetwork("pot", record.mandate, mains)),
  // Served under a folder of another site (access0x1.com/hook): the folder is read at build time and written into every link and asset address.
  basePath: process.env.NEXT_BASE_PATH ?? "",
  trailingSlash: true,
  images: { unoptimized: true },
  poweredByHeader: false,
  // The repository root, so the pages can use the template's parts (../components, ../lib) and the hook's sdk/attribution.ts.
  turbopack: { root: resolve(__dirname, "../..") },
  env: {
    BUILDER_CODE: process.env.BUILDER_CODE ?? "",
    MANDATE_RPC_URL: process.env.MANDATE_RPC_URL ?? "",
    MANDATE_STOCKS: process.env.MANDATE_STOCKS_FILE ? readFileSync(process.env.MANDATE_STOCKS_FILE, "utf8") : "",
    MANDATE_STOCKS_RPC_URL: process.env.MANDATE_STOCKS_RPC_URL ?? "",
    MANDATE_DRAW: process.env.MANDATE_DRAW_FILE ? readFileSync(process.env.MANDATE_DRAW_FILE, "utf8") : "",
    MANDATE_DRAW_RPC_URL: process.env.MANDATE_DRAW_RPC_URL ?? "",
    BASE_PATH: process.env.NEXT_BASE_PATH ?? "",
    // The address people are sent when they share a page (the live copy), not the address of whatever copy built it.
    PUBLIC_URL: process.env.PUBLIC_URL ?? "https://access0x1.com/hook/",
  },
};

export default nextConfig;
