// OUR WALLET DOOR: the person's own injected wallet (EIP-1193) sends what extend/calls.ts built, and nothing else. The only file of ours that
// may ask a wallet to send a transaction (extend/tests/gates.test.ts). The network is checked AGAIN at the moment of sending: a wallet moved
// to another chain since it connected sends nothing.

import { getAddress, toHex, type Address, type Hex } from "viem";
import { chainOf, injected, type Eip1193 } from "../lib/kit/wallet";
import { assertOurCall, type Built, type Context } from "./calls";
import type { MandateRecord } from "./deployment";

export { injected, type Eip1193 };

export function walletOrError(): Eip1193 {
  const found = injected();
  if (!found) throw new Error("No wallet in this browser. Add one (any wallet that works in the browser) and try again.");
  return found;
}

/** Asks the wallet for an account and moves it to the record's network. Returns the account only after the wallet answered. */
export async function connectTo(provider: Eip1193, rec: MandateRecord): Promise<Address> {
  const accounts = (await provider.request({ method: "eth_requestAccounts" })) as string[];
  if (!accounts?.[0]) throw new Error("The wallet gave no account.");
  if ((await chainOf(provider)) !== rec.chainId) {
    try {
      await provider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(rec.chainId) }] });
    } catch {
      throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
    }
    if ((await chainOf(provider)) !== rec.chainId) throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
  }
  return getAddress(accounts[0]);
}

/** Sends one of our calls. It is checked against extend/calls.json and the network first; anything else never reaches the wallet. */
export async function sendOurCall(provider: Eip1193, rec: MandateRecord, from: Address, call: Built, ctx: Context = {}): Promise<Hex> {
  assertOurCall(rec, call, ctx);
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${rec.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
  return (await provider.request({ method: "eth_sendTransaction", params: [{ from, to: call.to, data: call.data, value: "0x0" }] })) as Hex;
}
