// Shared by our tests: the server renderer (loaded by name, as the template's tests do: no types package may be added), the files of
// extend/ as text with comments removed, and two records, one not deployed and one with made-up addresses (nothing is ever read from them).

import { readdirSync, readFileSync, statSync } from "node:fs";
import { createRequire } from "node:module";
import { join, relative } from "node:path";
import { createElement, type FunctionComponent } from "react";
import { parseRecord, type MandateRecord } from "../deployment";

export const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };
export const draw = <P extends object>(component: FunctionComponent<P>, props: P): string => renderToStaticMarkup(createElement(component, props));

export const EXTEND = join(process.cwd(), "extend");
const SKIP = new Set(["tests", "node_modules", ".next", "out"]);
export function ourFiles(dir = EXTEND, exts = [".ts", ".tsx", ".css", ".json"]): string[] {
  const found: string[] = [];
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name)) continue;
    const full = join(dir, name);
    if (statSync(full).isDirectory()) found.push(...ourFiles(full, exts));
    // next-env.d.ts and package-lock.json are written by tools (Next.js, npm), not by us: package names in a lockfile are not our words
    else if (exts.some((e) => name.endsWith(e)) && name !== "next-env.d.ts" && name !== "package-lock.json") found.push(relative(EXTEND, full));
  }
  return found.sort();
}
export const readOurs = (path: string): string => readFileSync(join(EXTEND, path), "utf8");
export const stripComments = (text: string): string => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");

export const NOT_DEPLOYED: MandateRecord = parseRecord({ mandate: { chainId: 1301, chainName: "Unichain Sepolia", deployed: false, poolManager: null, hook: null, lens: null, priceSource: null, mask: "0x28C8", pools: [] } });

/** A made-up hook whose low 14 bits are 0x28C8, and a made-up pool. Nothing is read from these in the tests. */
export const MADE_UP_HOOK = "0x00000000000000000000000000000000000028c8";
export const DEPLOYED: MandateRecord = parseRecord({
  mandate: {
    chainId: 1301,
    chainName: "Unichain Sepolia",
    deployed: true,
    poolManager: "0x0000000000000000000000000000000000000004",
    hook: MADE_UP_HOOK,
    lens: null,
    priceSource: "0x0000000000000000000000000000000000000005",
    mask: "0x28C8",
    pools: [
      {
        id: "0x" + "11".repeat(32),
        label: "Made-up pool",
        key: { currency0: "0x000000000000000000000000000000000000000a", currency1: "0x000000000000000000000000000000000000000b", fee: 8388608, tickSpacing: 60 },
      },
    ],
  },
});
