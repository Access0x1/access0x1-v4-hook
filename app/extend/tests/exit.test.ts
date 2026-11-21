// THE EXIT PAGE, as markup: what a person (and a screen reader) is given before anything happens.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { ExitPage, castLine } from "../screens/exit";
import { DEPLOYED, NOT_DEPLOYED, draw, readOurs, stripComments } from "./helpers";
import { fullKey, mandate } from "../deployment";
import { poolIdOf } from "../math";

describe("the exit page while nothing is deployed", () => {
  const html = draw(ExitPage, { rec: NOT_DEPLOYED });

  it("says it sends nothing until Exit is pressed, says it is not deployed, and labels its numbers as a sample", () => {
    expect(html).toContain("This page sends nothing until you press Exit");
    expect(html).toContain("Not deployed yet");
    expect(html).toContain("Sample");
    expect(html).toContain("sample: not read from any chain");
  });

  it("has one h1, one primary action (Exit), and that action cannot be pressed", () => {
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    const primaries = html.match(/<button[^>]*data-primary="true"[^>]*>/g) ?? [];
    expect(primaries.length).toBe(1);
    expect(primaries[0]).toContain("disabled");
    expect(html).toMatch(/data-primary="true"[^>]*>Exit<\/button>/);
  });

  it("carries the exit link, and says leaving needs no price", () => {
    expect(html).toContain('data-exit-link="true"');
    expect(html).toContain("No price is read for this");
  });

  it("the record in this copy is the chain's read-back (deployments/1301.mandate.json), and its pool id is its key's", () => {
    const chain = JSON.parse(readFileSync(join(process.cwd(), "..", "deployments", "1301.mandate.json"), "utf8"));
    expect(mandate.deployed).toBe(true);
    expect(mandate.chainId).toBe(1301);
    expect(mandate.hook).toBe(chain.hook);
    expect(mandate.priceSource).toBe(chain.source);
    expect(mandate.poolManager).toBe("0x00B036B58a818B1BC34d502D3fE730Db729e62AC");
    expect(mandate.lens).toBeNull();
    expect(BigInt(mandate.hook as string) & 0x3fffn).toBe(0x28c8n);
    const pool = mandate.pools.find((p) => p.id === chain.ethUsdc.poolId);
    expect(pool).toBeDefined();
    expect([pool!.key.currency0, pool!.key.currency1]).toEqual([chain.ethUsdc.currency0, chain.ethUsdc.currency1]);
    expect(pool!.key.fee).toBe(Number(chain.ethUsdc.fee));
    expect(poolIdOf(fullKey(mandate, pool!.key))).toBe(chain.ethUsdc.poolId);
  });
});

describe("the exit page with a deployed record but no read yet", () => {
  const html = draw(ExitPage, { rec: DEPLOYED });

  it("claims nothing live: no sample, no number, 'not read yet' and no connected wallet", () => {
    expect(html).not.toContain("Not deployed yet");
    expect(html).not.toContain("sample: not read from any chain");
    expect(html).toContain("not read yet");
    expect(html).toContain("No wallet connected.");
    expect(html).not.toContain("Connected:");
  });

  it("Exit stays disabled until the amounts were shown", () => {
    expect(html).toMatch(/<button[^>]*data-primary="true"[^>]*disabled/);
  });
});

describe("leaving without the page", () => {
  it("the cast line is the hook's exit signature with the pool key, the minimums and a keystore, never a key", () => {
    const line = castLine(
      { currency0: "0x000000000000000000000000000000000000000A", currency1: "0x000000000000000000000000000000000000000B", fee: 3000, tickSpacing: 60, hooks: "0x00000000000000000000000000000000000028C8" },
      5n,
      1n,
      2n,
      "0x00000000000000000000000000000000000000e1",
      99n,
    );
    expect(line).toContain('"exit((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)"');
    expect(line).toContain('"(0x000000000000000000000000000000000000000A,0x000000000000000000000000000000000000000B,3000,60,0x00000000000000000000000000000000000028C8)" 5 1 2');
    expect(line).toContain("--account <your-keystore-name>");
    expect(line).toContain("--rpc-url https://sepolia.unichain.org --chain 1301");
    expect(line).not.toMatch(/<unichain-sepolia-rpc>/);
    expect(line).not.toMatch(/--private-key/);
  });

  it("with nothing deployed it prints the network facts and no terminal line, so no made-up pool key is ever shown", () => {
    const html = draw(ExitPage, { rec: NOT_DEPLOYED });
    expect(html).toContain("If this page fails: leave without it");
    expect(html).toContain("chain 1301");
    expect(html).toContain("https://unichain-sepolia-rpc.publicnode.com");
    expect(html).not.toContain("cast send");
    expect(html).toContain("never shown with a made-up pool key");
  });

  it("the page is part of the static export: a client page with no server route of its own", () => {
    const route = readFileSync(join(process.cwd(), "extend/app/exit/page.tsx"), "utf8");
    expect(route).not.toMatch(/"use server"|from "next\/headers"|export const dynamic/);
    expect(stripComments(readOurs("screens/exit.tsx")).startsWith('"use client"')).toBe(true);
    expect(readOurs("next.config.ts")).toContain('output: "export"');
  });
});
