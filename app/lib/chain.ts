// The chain this app runs on, and the kit record for it. Base Sepolia (a test network) in this release; the same chain
// id on a local anvil fork (`npm run chain`, then NEXT_PUBLIC_RPC_URL=http://127.0.0.1:8545). Public values only: they
// ship to every browser.
//
// The router, lanes and USDC addresses come from kit.record.json. That file is part of the release (the tree hash covers
// it) and is checked against the chain live (lib/record.ts). There is no environment override for those addresses on
// purpose: a router the record does not describe is a router these pages have never checked.

import { baseSepolia } from "viem/chains";
import deploymentJson from "../deployment.json";
import kitJson from "../kit.record.json";
import { parseMerchantId } from "./input";
import { chainRecord, uniswapRecord, type KitRecord } from "./record";

export const kit = kitJson as unknown as KitRecord;
export const chain = baseSepolia;
export const record = chainRecord(kit, chain.id);
/** The Uniswap contracts recorded for this network (read by the price check; nothing is sent to them), or null. */
export const uniswapHere = uniswapRecord(kit, chain.id);
export const rpcUrl = process.env.NEXT_PUBLIC_RPC_URL || record.rpc;
/** Circle's test USDC on Base Sepolia (also on a fork of it). */
export const USDC = record.usdc.address;
/** The Access0x1 router: anyone registers a merchant with one transaction. */
export const ROUTER = record.router.address;

/** This app's own record (deployment.json is not part of the release hash). */
export const deployment = deploymentJson as { merchantId: string | number | null; payout: string | null; displayName: string | null; /** Permissioned pools to describe (see lib/venue.ts `parseVenues`); each is checked before it is read. */ venues?: unknown };

/** Your Access0x1 merchant id (NEXT_PUBLIC_ACCESS0X1_MERCHANT, else deployment.json), or null until you set one. */
export function merchantId(value: string | number | null | undefined = process.env.NEXT_PUBLIC_ACCESS0X1_MERCHANT || deployment.merchantId): bigint | null {
  // Postel: "6", " 6 ", "#6" and "merchant 6" are all merchant 6; two numbers, zero, or no number is none (lib/input.ts).
  const parsed = parseMerchantId(value === null || value === undefined ? "" : String(value));
  return parsed.ok ? parsed.value : null;
}
