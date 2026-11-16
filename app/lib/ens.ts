// NAMES FOR ADDRESSES, ONLY WHEN THEY CAN BE TRUSTED. A name is a label someone chose for an address, so it is shown beside the address and never instead of
// it, and it is shown only when it passes three checks: the registry says the address has that name (the reverse lookup), the name points back at the same
// address (the forward lookup: anyone can claim any name in a reverse record, but only the name's owner can make it point back), and the name is written the
// way names must be written (normalised: a name with look-alike or invisible characters is a trick, not a name).
//
// The reads go to the registry's network, which is not this kit's network (Base Sepolia has no ENS registry of its own), so they need KIT_ENS_RPC: an
// Ethereum or Sepolia read address, set on the server. With none, nothing here runs and a page shows addresses. Off-chain (CCIP-Read) lookups are switched
// off: they would make the server fetch an address the name's owner chose, which no page of this kit does.

import { createPublicClient, http, isAddressEqual, type Address } from "viem";
import { mainnet, sepolia } from "viem/chains";
import { normalize } from "viem/ens";

export type EnsReader = {
  getEnsName(args: { address: Address }): Promise<string | null>;
  getEnsAddress(args: { name: string }): Promise<Address | null>;
};

/** The name of an address if it passes all three checks, else null. Any failure of a read is "no name": a name is a nicety, never a reason to fail a page. */
export async function verifiedName(reader: EnsReader, address: Address): Promise<string | null> {
  try {
    const name = await reader.getEnsName({ address });
    if (!name) return null;
    if (normalize(name) !== name) return null;
    const back = await reader.getEnsAddress({ name });
    return back !== null && isAddressEqual(back, address) ? name : null;
  } catch {
    return null;
  }
}

/** The most addresses one page asks about: a page lists its newest, not everyone. */
export const MAX_NAMES = 20;

/** The names of up to `MAX_NAMES` distinct addresses, keyed by lower-case address; an address with no (trusted) name is left out. */
export async function namesFor(reader: EnsReader, addresses: readonly string[]): Promise<Record<string, string>> {
  const unique = [...new Set(addresses.map((a) => a.toLowerCase()))].filter((a) => /^0x[0-9a-f]{40}$/.test(a)).slice(0, MAX_NAMES) as Address[];
  const found = await Promise.all(unique.map(async (address) => [address, await verifiedName(reader, address)] as const));
  return Object.fromEntries(found.filter((entry): entry is readonly [Address, string] => entry[1] !== null));
}

const CHAINS = { [mainnet.id]: mainnet, [sepolia.id]: sepolia } as const;

export type EnsStatus = { ok: true; chainId: number; reader: EnsReader } | { ok: false; reason: string };

/** A reader for the registry's network at `rpc`, or why there is none. Checks the network first: a read address on another network is refused, not guessed at. */
export async function ensReader(rpc: string | undefined): Promise<EnsStatus> {
  if (!rpc) return { ok: false, reason: "KIT_ENS_RPC is not set on the server." };
  try {
    const probe = createPublicClient({ transport: http(rpc, { timeout: 4000, retryCount: 1 }) });
    const chainId = await probe.getChainId();
    const chain = CHAINS[chainId as keyof typeof CHAINS];
    if (!chain) return { ok: false, reason: `KIT_ENS_RPC is on network ${chainId}, which has no ENS registry this kit reads (Ethereum or Sepolia).` };
    const client = createPublicClient({ chain, transport: http(rpc, { timeout: 4000, retryCount: 1 }), ccipRead: false });
    return { ok: true, chainId, reader: client as unknown as EnsReader };
  } catch {
    return { ok: false, reason: "KIT_ENS_RPC could not be reached." };
  }
}
