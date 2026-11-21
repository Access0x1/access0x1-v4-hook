import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // This folder is the app's root, even when it sits inside another project that has its own lockfile.
  turbopack: { root: process.cwd() },
  poweredByHeader: false,
  // The development server checks npm's published advisories for the installed Next.js and shows one as an insight (16.4.6's default, made explicit).
  experimental: { agentUpgrade: "security" },
  // /claim is a plain static page (public/claim.html) that needs no server; this only gives it a clean address.
  async rewrites() {
    return [{ source: "/claim", destination: "/claim.html" }];
  },
  async headers() {
    return [
      {
        source: "/:path*",
        headers: [
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "Referrer-Policy", value: "no-referrer" },
          { key: "X-Frame-Options", value: "DENY" },
        ],
      },
    ];
  },
};

export default nextConfig;
