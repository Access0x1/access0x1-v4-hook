// OUR WALLET DOOR: the person's own injected wallet (EIP-1193) sends what extend/calls.ts built, and nothing else. The only file of ours that
// may ask a wallet to send a transaction (extend/tests/gates.test.ts). The network is checked AGAIN at the moment of sending: a wallet moved
// to another chain since it connected sends nothing.

import { getAddress, toHex, type Address, type Hex } from "viem";
import { chainOf, injected, type Eip1193 } from "../lib/kit/wallet";
import { assertOurCall, type Built, type Context } from "./calls";
import { NETWORK, type MandateRecord } from "./deployment";

export { injected, type Eip1193 };

/** A phone's browser holds no wallet: a wallet app opens pages in its own browser, and that one does. */
export const NO_WALLET =
  "No wallet in this browser. On a computer, add a wallet that works in the browser; on a phone, open this page in your wallet app's own browser. Then try again.";

export function walletOrError(): Eip1193 {
  const found = injected();
  if (!found) throw new Error(NO_WALLET);
  return found;
}

/** True when a wallet's error says it does not know the chain (EIP-3326 code 4902; some wallets wrap it). */
export function unknownChain(e: unknown): boolean {
  const err = e as { code?: number; data?: { originalError?: { code?: number } }; message?: string };
  return err?.code === 4902 || err?.data?.originalError?.code === 4902 || /unrecognized chain|unknown chain/i.test(err?.message ?? "");
}

/** What wallet_addEthereumChain receives (EIP-3085): only the fixed public values of deployment.ts NETWORK. */
export function addChainParams() {
  return {
    chainId: toHex(NETWORK.chainId),
    chainName: NETWORK.chainName,
    nativeCurrency: NETWORK.nativeCurrency,
    rpcUrls: [...NETWORK.rpcUrls],
    blockExplorerUrls: [NETWORK.explorer],
  };
}

/** Asks the wallet for an account and moves it to the record's network. Returns the account only after the wallet answered. */
export async function connectTo(provider: Eip1193, rec: MandateRecord): Promise<Address> {
  const accounts = (await provider.request({ method: "eth_requestAccounts" })) as string[];
  if (!accounts?.[0]) throw new Error("The wallet gave no account.");
  if ((await chainOf(provider)) !== rec.chainId) {
    try {
      await provider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(rec.chainId) }] });
    } catch (e) {
      // 4902: the wallet does not know the network. Ask it to add it, with the fixed public values in deployment.ts, then it switches.
      if (!unknownChain(e)) throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
      try {
        await provider.request({ method: "wallet_addEthereumChain", params: [addChainParams()] });
      } catch {
        throw new Error(
          `Your wallet does not have ${rec.chainName} yet. Add it by hand: chain ${NETWORK.chainId}, address ${NETWORK.rpcUrls[0]}, explorer ${NETWORK.explorer}. Then try again.`,
        );
      }
    }
    if ((await chainOf(provider)) !== rec.chainId) throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
  }
  return getAddress(accounts[0]);
}

/** Sends one of our calls. It is checked against extend/calls.json and the network first; anything else never reaches the wallet. The value
 *  is the one the check passed: 0, or a JOIN's ETH maximum. */
export async function sendOurCall(provider: Eip1193, rec: MandateRecord, from: Address, call: Built, ctx: Context = {}): Promise<Hex> {
  assertOurCall(rec, call, ctx);
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${rec.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
  return (await provider.request({ method: "eth_sendTransaction", params: [{ from, to: call.to, data: call.data, value: toHex(call.value) }] })) as Hex;
}
