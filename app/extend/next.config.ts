// OUR PAGES, built as a STATIC EXPORT: `npx next build extend` (run in app/) writes plain files to extend/out/ that any static host or a
// local folder can serve. No API route, no server: the exit page in particular needs nobody. The template's own app (app/app/, with its
// server routes) is untouched and built on its own.
//
// BUILDER_CODE and MANDATE_RPC_URL are read at build time and written into the pages (both are public values; neither is a secret).

import { resolve } from "node:path";
import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  output: "export",
  trailingSlash: true,
  images: { unoptimized: true },
  poweredByHeader: false,
  // The repository root, so the pages can use the template's parts (../components, ../lib) and the hook's sdk/attribution.ts.
  turbopack: { root: resolve(__dirname, "../..") },
  env: {
    BUILDER_CODE: process.env.BUILDER_CODE ?? "",
    MANDATE_RPC_URL: process.env.MANDATE_RPC_URL ?? "",
  },
};

export default nextConfig;
