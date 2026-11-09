import type { NextConfig } from "next";

const isDev = process.env.NODE_ENV === "development";

// Content-Security-Policy without nonces (the template's choice). Reads go through Anon-RPC (lib/anon.ts), so the page
// itself talks to: the mainnet RPC for the ONE bootstrap read of the anon-rpc specifier (not anonymized, it reveals only that a
// browser read a specifier), and cdn.jsdelivr.net where the specifier says the Tor client bundle lives (the harness checks its
// hash before running a byte). The two read RPCs are named here for the Tor exit's sake and for the visitor's explicit "read directly" choice.
// The wallet is the browser extension's injected provider, which needs no connection from the page.
const csp = [
  "default-src 'self'",
  `script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ""}`,
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' blob: data:",
  "font-src 'self'",
  "connect-src 'self' https://ethereum-rpc.publicnode.com https://cdn.jsdelivr.net https://unichain-sepolia.drpc.org https://unichain-sepolia-rpc.publicnode.com",
  "frame-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join("; ");

// The anon-rpc sandbox iframe (public/anon-rpc-iframe.html, the harness's own bootstrap) runs the Tor client in a Web Worker started from a
// blob: or data: URL, so ITS policy allows those, and nothing else; the page's policy does not. It is framed only by this origin.
const iframeCsp = ["default-src 'none'", "script-src 'self' 'wasm-unsafe-eval' blob: data:", "worker-src blob: data:", "frame-ancestors 'self'"].join("; ");

const nextConfig: NextConfig = {
  poweredByHeader: false,
  typedRoutes: true,
  reactCompiler: true,
  // Trace from this folder: the hook repo above has no lockfile of its own, and this app is not part of it.
  outputFileTracingRoot: __dirname,
  turbopack: { root: __dirname },
  async headers() {
    return [
      {
        source: "/anon-rpc-iframe.html",
        headers: [
          { key: "Content-Security-Policy", value: iframeCsp },
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "Referrer-Policy", value: "no-referrer" },
          { key: "X-Frame-Options", value: "SAMEORIGIN" },
        ],
      },
      {
        source: "/:path((?!anon-rpc-iframe\\.html$).*)",
        headers: [
          { key: "Content-Security-Policy", value: csp },
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
          { key: "X-Frame-Options", value: "DENY" },
        ],
      },
    ];
  },
};

export default nextConfig;
