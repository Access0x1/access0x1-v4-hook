// The dependency tree this app ships, held to GHSA-mrhx-c7xc-m3w5: zod through 4.6.5, and zod 3 alike, checks a `.max()` cap on an
// array only AFTER every element is parsed, so a large bad array collects one issue per element and exhausts memory; 4.6.6 checks the
// cap first. x402 2.32.0 is the first x402 on zod 4.6.6, and Coinbase's SDK runs on the 4.6.7 override, so no copy is left below it.
// Coinbase's `@coinbase/cdp-sdk/x402` imports `@x402/svm` as it loads, so the last test loads the same entry points lib/x402.ts does.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

type Lock = { packages: Record<string, { version?: string; name?: string }> };

const root = fileURLToPath(new URL("../", import.meta.url));
const lock = JSON.parse(readFileSync(root + "package-lock.json", "utf8")) as Lock;

const copiesOf = (name: string) =>
  Object.entries(lock.packages).filter(
    ([path, entry]) => (path === `node_modules/${name}` || path.endsWith(`/node_modules/${name}`)) && (!entry.name || entry.name === name),
  );

function atLeast(version: string, floor: string): boolean {
  const a = version.split(".").map(Number);
  const b = floor.split(".").map(Number);
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return (a[i] ?? 0) > (b[i] ?? 0);
  return true;
}

describe("the shipped dependency tree", () => {
  it("has every zod copy on 4.6.6 or later", () => {
    const copies = copiesOf("zod");
    expect(copies.length).toBeGreaterThan(0);
    for (const [path, entry] of copies) expect(atLeast(entry.version ?? "0.0.0", "4.6.6"), `${path} ${entry.version}`).toBe(true);
  });

  it("stops a capped array at its cap before reading 200000 bad elements, in every zod copy", () => {
    // Measured 2026-11-25: zod 3.25.76 and 4.6.5 report 200001 issues here (tens of MB of heap), 4.6.6 and later report 1.
    for (const [dir] of copiesOf("zod")) {
      const { z } = createRequire(root + "package.json")(root + dir) as typeof import("zod");
      const result = z.array(z.number()).max(10).safeParse(new Array(200000).fill("x"));
      expect(result.success, dir).toBe(false);
      expect(result.error?.issues.map((issue) => issue.code), dir).toEqual(["too_big"]);
    }
  });

  it("has every x402 package on 2.32.0 or later, and Coinbase's SDK at exactly 1.62.0", () => {
    for (const name of ["@x402/core", "@x402/evm", "@x402/svm", "@x402/fetch", "@x402/next", "@x402/extensions"]) {
      const copies = copiesOf(name);
      expect(copies.length, name).toBeGreaterThan(0);
      for (const [path, entry] of copies) expect(atLeast(entry.version ?? "0.0.0", "2.32.0"), `${path} ${entry.version}`).toBe(true);
    }
    const cdp = copiesOf("@coinbase/cdp-sdk");
    expect(cdp.length).toBeGreaterThan(0);
    for (const [path, entry] of cdp) expect(entry.version, path).toBe("1.62.0");
  });

  it("loads the facilitator, resource server and route wrapper lib/x402.ts and the x402 route use", async () => {
    const cdp = (await import("@coinbase/cdp-sdk/x402")) as Record<string, unknown>;
    expect(typeof cdp.createCdpFacilitatorClient).toBe("function");
    const server = (await import("@x402/core/server")) as Record<string, unknown>;
    expect(typeof server.x402ResourceServer).toBe("function");
    expect(typeof server.HTTPFacilitatorClient).toBe("function");
    const facilitator = (await import("@x402/core/facilitator")) as Record<string, unknown>;
    expect(typeof facilitator.x402Facilitator).toBe("function");
    const evm = (await import("@x402/evm")) as Record<string, unknown>;
    expect(typeof evm.toFacilitatorEvmSigner).toBe("function");
    // Its ESM build imports `next/server` without an extension, which only Next's bundler resolves; the CommonJS build is the same API.
    const next = createRequire(root + "package.json")("@x402/next") as Record<string, unknown>;
    expect(typeof next.withX402).toBe("function");
  });
});
