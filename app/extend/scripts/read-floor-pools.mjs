// Writes extend/floor-pools.json: the NFTX floor pools a main network's record may offer to the floor sale, each READ from NFTX's own hook
// (NFTXV4Hook.getCollectionPoolKey(collection), whose answer is the abi-encoded v4 PoolKey of that collection's floor pool), never typed.
// The file keeps the raw answer and the block it was read at beside the decoded key, so a test can decode it again without the network.
// extend/scripts/build-networks.mjs lists these pools, and names the network's FloorToDollars, only for a network this file holds.
//
// The two inputs per network are NFTX's: its hook (the same address on every chain, CREATE3) and the collection, both as script/nftx-check.sh
// and test/fork/FloorToDollars.fork.t.sol name them (NFTX's address book, https://docs.nftx.io/contracts/addresses.md, read 2026-11-21).
//
//   node extend/scripts/read-floor-pools.mjs           (reads Ethereum, writes extend/floor-pools.json; ETH_RPC overrides the endpoint)

import { writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, decodeAbiParameters, getAddress, http, parseAbi } from "viem";

const app = join(dirname(fileURLToPath(import.meta.url)), "..", "..");

export const NFTX_HOOK = "0xaa49ADaDD33c5E953b645567AFb10CBbba63afC4";
export const READS = [{ chainId: 1, rpc: process.env.ETH_RPC ?? "https://ethereum-rpc.publicnode.com", collections: [{ label: "PUNK floor (NFTX's PUNK / flETH pool)", collection: "0xb47e3cd837dDF8e4c57F05d70Ab865de6e193BBB" }] }];
const ABI = parseAbi(["function getCollectionPoolKey(address collection) view returns (bytes)"]);
export const KEY_TYPES = [{ type: "tuple", components: [{ name: "currency0", type: "address" }, { name: "currency1", type: "address" }, { name: "fee", type: "uint24" }, { name: "tickSpacing", type: "int24" }, { name: "hooks", type: "address" }] }];

/** The v4 key NFTX's answer encodes, every address checksummed, fee and spacing as numbers. */
export function keyOf(raw) {
  const [k] = decodeAbiParameters(KEY_TYPES, raw);
  return { currency0: getAddress(k.currency0), currency1: getAddress(k.currency1), fee: Number(k.fee), tickSpacing: Number(k.tickSpacing), hooks: getAddress(k.hooks) };
}

async function read() {
  const out = {
    about: "The NFTX floor pools a main network's record offers to the floor sale, each read from NFTX's hook by extend/scripts/read-floor-pools.mjs: raw is NFTXV4Hook.getCollectionPoolKey(collection) at block, key is raw decoded. Never typed.",
    chains: {},
  };
  for (const r of READS) {
    const c = createPublicClient({ transport: http(r.rpc) });
    const id = await c.getChainId();
    if (id !== r.chainId) throw new Error(`${r.rpc} is chain ${id}, not ${r.chainId}`);
    const block = await c.getBlockNumber();
    const pools = [];
    for (const x of r.collections) {
      const raw = await c.readContract({ address: NFTX_HOOK, abi: ABI, functionName: "getCollectionPoolKey", args: [x.collection], blockNumber: block });
      const key = keyOf(raw);
      if (key.hooks !== getAddress(NFTX_HOOK)) throw new Error(`${x.label}: the key NFTX answered names hook ${key.hooks}, not NFTX's own`);
      pools.push({ label: x.label, collection: getAddress(x.collection), raw, key });
    }
    out.chains[String(r.chainId)] = { nftxHook: getAddress(NFTX_HOOK), block: Number(block), call: "NFTXV4Hook.getCollectionPoolKey(collection) as eth_call", pools };
  }
  return out;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const file = join(app, "extend", "floor-pools.json");
  writeFileSync(file, `${JSON.stringify(await read(), null, 1)}\n`);
  console.log(`wrote ${file}`);
}
