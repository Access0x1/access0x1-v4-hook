// THE WALLET DOOR: the person's own wallet (any injected EIP-1193 wallet) sends the transaction.
//
// Everything that reaches a wallet goes through the calls table first (lib/calls.ts): `sendListed` for a call the
// pages build themselves, `guardedWallet` for the pay button (@access0x1/react), which builds its own approve and
// payToken. A call the table does not list never reaches the wallet.

import { encodeFunctionData, getAddress, toHex, type Address, type Hex } from "viem";
import { NotListed, assertListed, type Built, type Context, type Decoded } from "../calls";
import { errorCode } from "../errors";
import type { ChainRecord } from "../record";

export type Eip1193 = { request(args: { method: string; params?: unknown[] }): Promise<unknown> };
export const injected = (): Eip1193 | undefined => (globalThis as { ethereum?: Eip1193 }).ethereum;

/** The network the wallet is on now. */
export const chainOf = async (provider: Eip1193): Promise<number> => Number(await provider.request({ method: "eth_chainId" }));

/** Asks the wallet to switch to the recorded network if it is on another one, and checks that it did. */
export async function ensureChain(provider: Eip1193, rec: ChainRecord): Promise<void> {
  if ((await chainOf(provider)) === rec.chainId) return;
  try {
    await provider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(rec.chainId) }] });
  } catch (e) {
    const code = errorCode(e);
    if (code === 4902) throw new Error(`Your wallet does not have ${rec.name} yet. Add the network (chain ${rec.chainId}) in your wallet, then try again.`);
    if (code === 4001) throw new Error(`You declined switching to ${rec.name}. Switch your wallet to it (chain ${rec.chainId}) and try again.`);
    throw new Error(`Switch your wallet to ${rec.name} (chain ${rec.chainId}) and try again.`);
  }
  if ((await chainOf(provider)) !== rec.chainId) throw new Error(`Switch your wallet to ${rec.name} (chain ${rec.chainId}) and try again.`);
}

/**
 * The wallet must be on the recorded network AT THE MOMENT OF SENDING, not only when it connected. The router's address is the same on the live
 * networks, so a transaction sent from a wallet that has since been moved to one of them would be a real one, with real fees. Nothing is sent otherwise.
 */
export async function assertOnChain(provider: Eip1193, rec: ChainRecord): Promise<void> {
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on another network (chain ${current}). Switch it to ${rec.name} (chain ${rec.chainId}) first: nothing was sent.`);
}

/** Connects the wallet and puts it on the recorded network. Returns the account. */
export async function connect(provider: Eip1193, rec: ChainRecord): Promise<Address> {
  const accounts = (await provider.request({ method: "eth_requestAccounts" })) as string[];
  if (!accounts?.[0]) throw new Error("The wallet gave no account.");
  await ensureChain(provider, rec);
  return getAddress(accounts[0]);
}

/**
 * The account this wallet ALREADY lets this page use, asked without a prompt (eth_accounts answers only what the person allowed before). Null when this site
 * was never connected, or when the wallet will not say (locked, busy): the page then simply shows "Connect wallet". It never switches the network.
 */
export async function restoreAccount(provider: Eip1193): Promise<Address | null> {
  try {
    const accounts = (await provider.request({ method: "eth_accounts" })) as string[];
    return accounts?.[0] ? getAddress(accounts[0]) : null;
  } catch {
    return null;
  }
}

/** Sends one listed call from the person's wallet. The call is checked against the table first. */
export async function sendListed(provider: Eip1193, rec: ChainRecord, from: Address, call: Built, ctx: Context = {}): Promise<Hex> {
  assertListed(rec, call, ctx);
  await assertOnChain(provider, rec);
  return (await provider.request({ method: "eth_sendTransaction", params: [{ from, to: call.to, data: call.data, value: "0x0" }] })) as Hex;
}

export type WriteArgs = { address: string; abi: unknown; functionName: string; args?: readonly unknown[]; value?: bigint };

/** Checks a viem-style contract write against the table. Throws NotListed if it is not a listed call. */
export function guardWrite(rec: ChainRecord, write: WriteArgs, ctx: Context = {}): Decoded {
  let data: Hex;
  try {
    data = encodeFunctionData({ abi: write.abi, functionName: write.functionName, args: write.args } as never);
  } catch {
    throw new NotListed(`Could not encode ${write.functionName}: not a call this template can send.`);
  }
  return assertListed(rec, { to: write.address, data, value: write.value ?? 0n }, ctx);
}

/**
 * Wraps a viem wallet client so that `writeContract` is checked against the calls table before it goes to the wallet.
 * `context` is asked at the moment of each write (the pay button's approval is compared with a fresh quote).
 */
export function guardedWallet<W extends { writeContract(args: never): Promise<Hex> }>(wallet: W, rec: ChainRecord, context: () => Promise<Context> | Context): W {
  return {
    ...wallet,
    writeContract: async (args: never) => {
      guardWrite(rec, args as unknown as WriteArgs, await context());
      // A viem wallet client knows which network its wallet is on: the same rule as sendListed, at the same moment.
      const walletChain = await (wallet as unknown as { getChainId?: () => Promise<number> }).getChainId?.();
      if (walletChain !== undefined && walletChain !== rec.chainId) throw new Error(`Your wallet is on another network (chain ${walletChain}). Switch it to ${rec.name} (chain ${rec.chainId}) first: nothing was sent.`);
      return wallet.writeContract(args);
    },
  } as W;
}
