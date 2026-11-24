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
import { resolve } from "node:path";
import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  output: "export",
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
