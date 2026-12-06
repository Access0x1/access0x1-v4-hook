// Writes extend/main-networks.json: the Mandate record of each main network (Base 8453, Unichain 130, Ethereum 1), built from the repository's own
// deployments/<id>.mandate.json, never typed. Every address is checksummed with viem's getAddress; the poolManager is the Mandate
// constructor's first argument as the deploy record holds it. Main networks get no swapRouter (the page never swaps there: a pool too far
// from Chainlink's price waits) and no lens, tipJar or floor pools until a read of the chain backs them; badgesTest is false (World ID).
// The floor sale is named (floorToDollars, the record's deployed FloorToDollars) only on a network whose floor pools were read from NFTX's own
// hook into extend/floor-pools.json (extend/scripts/read-floor-pools.mjs), and each pool listed has the helper's flETH (its constructor's
// second argument) on exactly one side, as FloorToDollars._check takes it.
//
//   node extend/scripts/build-networks.mjs            (writes extend/main-networks.json)
//   node extend/scripts/build-networks.mjs --check    (exits 1 when extend/main-networks.json differs from what the deploy records give)

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { getAddress } from "viem";

const app = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const repo = join(app, "..");

export const MAINS = [
  { key: "base", chainId: 8453, chainName: "Base", usd: "USDC" },
  { key: "unichain", chainId: 130, chainName: "Unichain", usd: "USDC" },
  { key: "ethereum", chainId: 1, chainName: "Ethereum", usd: "USDC" },
  { key: "ink", chainId: 57073, chainName: "Ink", usd: "USDC" },
];

const addr = (v) => (v && !/^0x0{40}$/i.test(v) ? getAddress(v) : null);

/** The floor sale of a network: its FloorToDollars and the floor pools read from NFTX's hook, or none when no pool was read there. */
export function floorOf(dep, read) {
  const pools = read?.pools ?? [];
  if (pools.length === 0) return { floorToDollars: null, floorPools: [] };
  const helper = dep.contracts.find((c) => c.name === "FloorToDollars");
  if (!helper || !dep.floor || getAddress(helper.address) !== getAddress(dep.floor)) throw new Error(`chain ${dep.chainId}: floor pools were read but the record's floor is not its FloorToDollars`);
  const [hook, flEth] = [0, 1].map((i) => getAddress(`0x${helper.args.slice(2 + 64 * i + 24, 2 + 64 * (i + 1))}`));
  if (hook !== getAddress(dep.hook)) throw new Error(`chain ${dep.chainId}: FloorToDollars was built for hook ${hook}, not the record's`);
  const floorPools = pools.map((p) => {
    const k = p.key;
    if ((getAddress(k.currency0) === flEth) === (getAddress(k.currency1) === flEth)) throw new Error(`chain ${dep.chainId}: ${p.label} does not have the helper's flETH on exactly one side`);
    return { label: p.label, key: { currency0: getAddress(k.currency0), currency1: getAddress(k.currency1), fee: Number(k.fee), tickSpacing: Number(k.tickSpacing), hooks: getAddress(k.hooks) } };
  });
  return { floorToDollars: getAddress(dep.floor), floorPools };
}

export function recordOf(dep, m, floorRead = null) {
  if (dep.chainId !== m.chainId) throw new Error(`deployments/${m.chainId}.mandate.json says chain ${dep.chainId}`);
  const mandate = dep.contracts.find((c) => c.name === "Mandate");
  if (!mandate || getAddress(mandate.address) !== getAddress(dep.hook)) throw new Error(`${m.key}: the Mandate contract is not the hook`);
  const poolManager = getAddress(`0x${mandate.args.slice(2 + 24, 2 + 64)}`);
  const p = dep.pool;
  return {
    about: `Mandate on ${m.chainName} (${m.chainId}), REAL MONEY. Written by app/extend/scripts/build-networks.mjs from deployments/${m.chainId}.mandate.json (commit ${dep.commit}); never typed. A page claims a live number only after its own read of the chain returned.`,
    chainId: m.chainId,
    chainName: m.chainName,
    deployed: true,
    poolManager,
    hook: getAddress(dep.hook),
    lens: null,
    priceSource: getAddress(dep.source),
    swapRouter: addr(dep.swapRouter),
    mask: "0x28C8",
    pools: [
      {
        id: p.poolId,
        label: "ETH / USDC, changing fee",
        note: `Native ETH and ${m.usd} on ${m.chainName}: real money. A join waits while the pool's price is too far from Chainlink's.`,
        key: { currency0: getAddress(p.currency0), currency1: getAddress(p.currency1), fee: Number(p.fee), tickSpacing: Number(p.tickSpacing) },
      },
    ],
    humanCheck: addr(dep.human?.humanCheck),
    badges: addr(dep.human?.badges),
    badgesTest: false,
    // the pot is named to the pages only with its human check: Verified humans is a page only where it can work (Ink has no check)
    pot: dep.human ? addr(dep.pot) : null,
    tipJar: null,
    ...floorOf(dep, floorRead),
    privateSwap: addr(dep.privateSwap),
  };
}

export function build() {
  const floors = JSON.parse(readFileSync(join(app, "extend", "floor-pools.json"), "utf8")).chains;
  const out = {};
  for (const m of MAINS) out[m.key] = recordOf(JSON.parse(readFileSync(join(repo, "deployments", `${m.chainId}.mandate.json`), "utf8")), m, floors[String(m.chainId)] ?? null);
  return out;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const text = `${JSON.stringify(build(), null, 1)}\n`;
  const file = join(app, "extend", "main-networks.json");
  if (process.argv.includes("--check")) {
    if (readFileSync(file, "utf8") !== text) {
      console.error("extend/main-networks.json differs from the deploy records: run node extend/scripts/build-networks.mjs");
      process.exit(1);
    }
    console.log("extend/main-networks.json matches deployments/*.mandate.json");
  } else {
    writeFileSync(file, text);
    console.log(`wrote ${file}`);
  }
}
