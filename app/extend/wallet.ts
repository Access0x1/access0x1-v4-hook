// OUR WALLET DOOR: the person's own injected wallet (EIP-1193) sends what extend/calls.ts built, and nothing else. The only file of ours that
// may ask a wallet to send a transaction (extend/tests/gates.test.ts). The network is checked AGAIN at the moment of sending: a wallet moved
// to another chain since it connected sends nothing.

import { decodeFunctionResult, encodeFunctionData, getAddress, parseAbi, toHex, type Address, type Hex } from "viem";
import { chainOf, injected, type Eip1193 } from "../lib/kit/wallet";
import { assertBorrowCall, assertClaimCall, assertDrawCall, assertLendCall, assertOurCall, assertStockCall, drawNotOpen, type BorrowContext, type Built, type Context, type DrawContext, type LendContext, type StockContext } from "./calls";
import { DRAW_NETWORK, NETWORK, STOCK_NETWORK, type BorrowRecord, type DrawRecord, type LendRecord, type MandateRecord, type Network, type StockRecord } from "./deployment";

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

/** What wallet_addEthereumChain receives (EIP-3085): only the fixed public values of deployment.ts NETWORK (or STOCK_NETWORK). */
export function addChainParams(net: Network = NETWORK) {
  return {
    chainId: toHex(net.chainId),
    chainName: net.chainName,
    nativeCurrency: net.nativeCurrency,
    rpcUrls: [...net.rpcUrls],
    blockExplorerUrls: [net.explorer],
  };
}

/** Asks the wallet for an account and moves it to the record's network. Returns the account only after the wallet answered. The Stock Token
 *  step passes Robinhood Chain's record and STOCK_NETWORK. */
export async function connectTo(provider: Eip1193, rec: { chainId: number; chainName: string }, net: Network = NETWORK): Promise<Address> {
  const accounts = (await provider.request({ method: "eth_requestAccounts" })) as string[];
  if (!accounts?.[0]) throw new Error("The wallet gave no account.");
  if ((await chainOf(provider)) !== rec.chainId) {
    try {
      await provider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(rec.chainId) }] });
    } catch (e) {
      // 4902: the wallet does not know the network. Ask it to add it, with the fixed public values in deployment.ts, then it switches.
      // Ethereum is never added: every wallet knows it, and a wallet that says otherwise is asked nothing more.
      if (!unknownChain(e) || net.chainId === DRAW_NETWORK.chainId) throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
      try {
        await provider.request({ method: "wallet_addEthereumChain", params: [addChainParams(net)] });
      } catch {
        throw new Error(
          `Your wallet does not have ${rec.chainName} yet. Add it by hand: chain ${net.chainId}, address ${net.rpcUrls[0]}, explorer ${net.explorer}. Then try again.`,
        );
      }
    }
    if ((await chainOf(provider)) !== rec.chainId) throw new Error(`Switch your wallet to ${rec.chainName} (chain ${rec.chainId}) and try again.`);
  }
  return getAddress(accounts[0]);
}

// EASY SIGN (EIP-5792): several of our calls go to the wallet as ONE all-or-nothing batch, so a person confirms once, and if any call
// fails none is kept (an approval never stays behind a failed join). Asked only when the wallet says it can on this chain; extend/tests/
// easy-sign.test.ts holds the rules.

/** Can the wallet send several calls on this chain as one all-or-nothing batch? "ready": it can now. "supported": it can after it asks the
 *  person once to use its smart account (the wallet's own feature). Asks nothing and never throws: a wallet that cannot say, cannot. */
export async function batchSupport(provider: Eip1193, from: Address, chainId: number): Promise<"ready" | "supported" | null> {
  try {
    const caps = (await provider.request({ method: "wallet_getCapabilities", params: [from, [toHex(chainId)]] })) as Record<
      string,
      { atomic?: { status?: string } } | undefined
    > | null;
    const status = caps?.[toHex(chainId)]?.atomic?.status;
    return status === "ready" || status === "supported" ? status : null;
  } catch {
    return null;
  }
}

/** The wallet cannot batch here (EIP-1193 4200, method not found, or EIP-5792's 57xx: capability, chain, size, upgrade declined, no
 *  atomicity). Nothing was sent; the page goes back to one call at a time. A person's own "no" (4001) is not this: it stops. */
export function batchRefused(e: unknown): boolean {
  const code = (e as { code?: unknown } | null)?.code;
  return typeof code === "number" && (code === 4200 || code === -32601 || (code >= 5700 && code <= 5799));
}

/** Sends our calls as one all-or-nothing batch. Every call passes the same check one call does, and the network is checked again, before
 *  the wallet is asked to send anything. Returns the wallet's batch id. */
export async function sendOurBatch(provider: Eip1193, rec: MandateRecord, from: Address, items: readonly { call: Built; ctx?: Context }[]): Promise<string> {
  if (items.length < 2) throw new Error("A batch is two calls or more: one call is sent on its own.");
  for (const { call, ctx } of items) assertOurCall(rec, call, ctx);
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${rec.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
  const sent = await provider.request({
    method: "wallet_sendCalls",
    params: [
      {
        version: "2.0.0",
        from,
        chainId: toHex(rec.chainId),
        atomicRequired: true,
        calls: items.map(({ call }) => ({ to: call.to, data: call.data, value: toHex(call.value) })),
      },
    ],
  });
  const id = typeof sent === "string" ? sent : (sent as { id?: unknown } | null)?.id;
  if (typeof id !== "string" || !id) throw new Error("The wallet gave no batch id. Check your wallet's activity before trying again.");
  return id;
}

/** How a batch ended, as the wallet says; null while it is pending. The hash is the last receipt's, which the page then reads from the
 *  chain itself: the wallet's word is not the number shown. */
export async function batchOutcome(provider: Eip1193, id: string): Promise<{ ok: boolean; hash: Hex | null } | null> {
  const s = (await provider.request({ method: "wallet_getCallsStatus", params: [id] }).catch(() => null)) as {
    status?: number | string;
    receipts?: { transactionHash?: string; status?: string }[];
  } | null;
  const code = s?.status;
  const confirmed = code === 200 || code === "CONFIRMED";
  const failed = (typeof code === "number" && code >= 400) || code === "FAILED";
  if (!confirmed && !failed) return null;
  const receipts = s?.receipts ?? [];
  const last = receipts.at(-1)?.transactionHash;
  const hash = typeof last === "string" && /^0x[0-9a-fA-F]{64}$/.test(last) ? (last as Hex) : null;
  return { ok: confirmed && !receipts.some((r) => r.status === "0x0"), hash };
}

// THE CHAIN PIN (tenth review of G-D4, 2026-11-25): every eth_sendTransaction of the app goes through `pinnedSend`. The wallet's
// eth_chainId is read and must be the record's network (a 1301 page whose wallet the draw page, same origin, moved to Ethereum sends
// nothing, and says which network the wallet is on), and the transaction carries that chainId.
// THE LAST GATE IS THE LAST STEP, WITH NO AWAIT AFTER IT (sixteenth review): the hooks are split. `prepare` (the account pin: eth_accounts)
// is a wallet round trip, so the chain is read AGAIN after it (fifteenth review); only then runs `gate` (the ledger's last gate, which writes
// the ask), SYNCHRONOUSLY, and eth_sendTransaction is called in the same step, with no await between them. So an unlock, or a second send
// of the same wallet and kind (a jar send, or a badge claim), made during ANY wallet round trip (the switch, the jar's reads, eth_accounts, the chain reads) is seen by the gate,
// and nothing goes out; and the ask is never written for a send that a later read stops.

/** Options of a send: `prepare`, awaited after the network and jar reads (the account pin; it may throw: then nothing is sent), after
 *  which the chain is read again; `gate`, SYNCHRONOUS, the very last step before eth_sendTransaction (the ledger's last gate; it may
 *  throw: then nothing is sent); `onSwitch`, called when the wallet is about to be asked to switch to Ethereum (no send is asked yet:
 *  eleventh review of G-D4). */
export type SendHooks = { prepare?: () => Promise<void>; gate?: () => void; onSwitch?: () => void };

async function pinnedSend(provider: Eip1193, net: { chainId: number; chainName: string }, tx: Record<string, unknown>, o: SendHooks = {}): Promise<Hex> {
  const onNet = async () => {
    const current = await chainOf(provider);
    if (current !== net.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${net.chainName} (chain ${net.chainId}) first: nothing was sent.`);
  };
  await onNet();
  if (o.prepare) {
    await o.prepare();
    // the chain read again after the account pin (fifteenth review): the last wallet read before the gate
    await onNet();
  }
  // the last gate, then the ask, in one synchronous step (sixteenth review): nothing awaited between them
  o.gate?.();
  const asked = provider.request({ method: "eth_sendTransaction", params: [{ ...tx, chainId: toHex(net.chainId) }] });
  return (await asked) as Hex;
}

/** Sends one of our calls. It is checked against extend/calls.json and the network first; anything else never reaches the wallet. The value
 *  is the one the check passed: 0, or a JOIN's ETH maximum. `gas`, when given, is the limit the page worked out (the floor sale's panel:
 *  the node's estimate plus stocks.ts gasWithRoom); without it the wallet sets its own. */
export async function sendOurCall(provider: Eip1193, rec: MandateRecord, from: Address, call: Built, ctx: Context = {}, gas?: bigint): Promise<Hex> {
  assertOurCall(rec, call, ctx);
  return pinnedSend(provider, rec, { from, to: call.to, data: call.data, value: toHex(call.value), ...(gas ? { gas: toHex(gas) } : {}) });
}

/** The World badge claim the site's server answered with: checked by extend/calls.ts assertClaimCall (the record's badges, this wallet, the
 *  human type, no value), the network checked again, then the wallet asked. The person's wallet pays the gas; nothing else is sent. */
export async function sendClaim(provider: Eip1193, rec: MandateRecord, from: Address, call: { to: string; data: Hex }, o: SendHooks = {}): Promise<Hex> {
  assertClaimCall(rec, call, from);
  return pinnedSend(provider, rec, { from, to: getAddress(call.to), data: call.data, value: "0x0" }, o);
}

// ROBINHOOD CHAIN, JOIN WITH A STOCK TOKEN: the same two ways to send, each call passing extend/calls.ts assertStockCall (and the network
// checked again) before the wallet is asked. Easy sign sends the approval and the join as ONE all-or-nothing batch: one confirmation.

async function onStockChain(provider: Eip1193, rec: StockRecord): Promise<void> {
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${rec.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
}

export const connectToStocks = (provider: Eip1193, rec: StockRecord): Promise<Address> => connectTo(provider, rec, STOCK_NETWORK);

/** `gas`, when given, is the limit the page worked out (stocks.ts gasWithRoom): a join nests calls through Uniswap v4 (gate, door, pool,
 *  hook), where an estimate a wallet takes as it is can fall short (measured 2026-11-22 on a fork: a permit join failed out of gas at
 *  anvil's estimate, 1,366,213 for 1,338,758 used). Gas a transaction does not use is not paid. */
export async function sendStockCall(provider: Eip1193, rec: StockRecord, from: Address, call: Built, ctx: StockContext = {}, gas?: bigint): Promise<Hex> {
  assertStockCall(rec, call, ctx);
  return pinnedSend(provider, rec, { from, to: call.to, data: call.data, value: toHex(call.value), ...(gas ? { gas: toHex(gas) } : {}) });
}

export async function sendStockBatch(provider: Eip1193, rec: StockRecord, from: Address, items: readonly { call: Built; ctx?: StockContext }[]): Promise<string> {
  if (items.length < 2) throw new Error("A batch is two calls or more: one call is sent on its own.");
  for (const { call, ctx } of items) assertStockCall(rec, call, ctx);
  await onStockChain(provider, rec);
  const sent = await provider.request({
    method: "wallet_sendCalls",
    params: [
      {
        version: "2.0.0",
        from,
        chainId: toHex(rec.chainId),
        atomicRequired: true,
        calls: items.map(({ call }) => ({ to: call.to, data: call.data, value: toHex(call.value) })),
      },
    ],
  });
  const id = typeof sent === "string" ? sent : (sent as { id?: unknown } | null)?.id;
  if (typeof id !== "string" || !id) throw new Error("The wallet gave no batch id. Check your wallet's activity before trying again.");
  return id;
}

// ROBINHOOD CHAIN, BORROW AGAINST A STOCK: each call passes extend/calls.ts assertBorrowCall for the person's own account BEFORE the wallet
// is asked anything, and goes out pinned to Robinhood Chain (a wallet moved to another chain since it connected sends nothing).

export const connectToBorrow = (provider: Eip1193): Promise<Address> => connectTo(provider, { chainId: STOCK_NETWORK.chainId, chainName: STOCK_NETWORK.chainName }, STOCK_NETWORK);

export async function sendBorrowCall(provider: Eip1193, rec: BorrowRecord, from: Address, call: Built, ctx: Omit<BorrowContext, "from"> = {}): Promise<Hex> {
  assertBorrowCall(rec, call, { ...ctx, from });
  return pinnedSend(provider, { chainId: rec.chainId, chainName: STOCK_NETWORK.chainName }, { from, to: call.to, data: call.data, value: toHex(call.value) });
}

export async function sendBorrowBatch(provider: Eip1193, rec: BorrowRecord, from: Address, items: readonly { call: Built; ctx?: Omit<BorrowContext, "from"> }[]): Promise<string> {
  if (items.length < 2) throw new Error("A batch is two calls or more: one call is sent on its own.");
  for (const { call, ctx } of items) assertBorrowCall(rec, call, { ...ctx, from });
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${STOCK_NETWORK.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
  const sent = await provider.request({
    method: "wallet_sendCalls",
    params: [{ version: "2.0.0", from, chainId: toHex(rec.chainId), atomicRequired: true, calls: items.map(({ call }) => ({ to: call.to, data: call.data, value: toHex(call.value) })) }],
  });
  const id = typeof sent === "string" ? sent : (sent as { id?: unknown } | null)?.id;
  if (typeof id !== "string" || !id) throw new Error("The wallet gave no batch id. Check your wallet's activity before trying again.");
  return id;
}

// ETHEREUM, THE DAILY DRAW (plan 08 R4, gate G-D4): each call passes extend/calls.ts assertDrawCall (or, for the badge, assertClaimCall
// against the draw record) BEFORE the wallet is asked anything; then the wallet is asked to switch to Ethereum (wallet_switchEthereumChain
// 0x1, never added), the network is read again, and only then is the call sent (the network read once more right before it: pinnedSend),
// with chainId 0x1 in it, so a wallet that moved to another chain in between refuses it (and the network is read once more after
// the account pin, `prepare`; then the last gate, `gate`, with no await before the send). Before a jar call is sent, the jar's human() and subId() are read once more through the WALLET'S OWN network
// (eth_call): the page's "ready" came from the page's reader, which in a fork build is not the chain the wallet sends on.

/** Moves the wallet to Ethereum, or throws having sent nothing. `onSwitch` is told right before the switch is asked. */
async function onEthereum(provider: Eip1193, o: SendHooks = {}): Promise<void> {
  const refuse = () => new Error(`Switch your wallet to ${DRAW_NETWORK.chainName} (chain ${DRAW_NETWORK.chainId}) and try again: nothing was sent.`);
  if ((await chainOf(provider)) === DRAW_NETWORK.chainId) return;
  o.onSwitch?.();
  try {
    await provider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(DRAW_NETWORK.chainId) }] });
  } catch {
    throw refuse();
  }
  if ((await chainOf(provider)) !== DRAW_NETWORK.chainId) throw refuse();
}

const JAR_SET_ABI = parseAbi(["function human() view returns (address)", "function subId() view returns (uint256)"]);

/** The jar's human check and VRF subscription, as the wallet's own network has them; either one 0, or no answer, and nothing is sent. */
async function jarSetOnWallet(provider: Eip1193, rec: DrawRecord): Promise<void> {
  const jar = rec.tipJar?.address;
  if (!jar) throw new Error(`${drawNotOpen(rec.chainName)} The draw record names no tip jar: nothing was sent.`);
  const ask = async (functionName: "human" | "subId"): Promise<unknown> => {
    const data = (await provider.request({ method: "eth_call", params: [{ to: jar, data: encodeFunctionData({ abi: JAR_SET_ABI, functionName }) }, "latest"] })) as Hex;
    return decodeFunctionResult({ abi: JAR_SET_ABI, functionName, data } as never);
  };
  let human: bigint;
  let subId: bigint;
  try {
    human = BigInt((await ask("human")) as string);
    subId = BigInt((await ask("subId")) as bigint);
  } catch {
    throw new Error(`Your wallet could not read the jar on ${rec.chainName}: nothing was sent.`);
  }
  if (human === 0n || subId === 0n) {
    throw new Error(`${drawNotOpen(rec.chainName)} Your wallet's own network says the jar's human check or VRF subscription is not set: nothing was sent.`);
  }
}

export const connectToDraw = (provider: Eip1193, rec: DrawRecord): Promise<Address> => connectTo(provider, rec, DRAW_NETWORK);

/** A send on Ethereum, as the wallet answered it: the hash, returned the moment eth_sendTransaction gives it, with no lookup after it (fifth
 *  review of G-D4, 2026-11-24): a wallet that sends through a private relay has no answer by hash and no honest "pending" count, so the
 *  page guesses nothing from either. Only a final receipt for the hash, or the person's own unlock, resolves it. */
async function sendGiving(provider: Eip1193, tx: Record<string, unknown>, o: SendHooks): Promise<Hex> {
  return pinnedSend(provider, DRAW_NETWORK, tx, o);
}

export async function sendDrawCall(provider: Eip1193, rec: DrawRecord, from: Address, call: Built, ctx: DrawContext = {}, o: SendHooks = {}): Promise<Hex> {
  assertDrawCall(rec, call, ctx);
  await onEthereum(provider, o);
  await jarSetOnWallet(provider, rec);
  return sendGiving(provider, { from, to: call.to, data: call.data, value: toHex(call.value) }, o);
}

/** The World badge claim for the draw: to Ethereum's badges in the draw record, from this wallet, no value; then Ethereum, then the wallet. */
export async function sendDrawClaim(provider: Eip1193, rec: DrawRecord, from: Address, call: { to: string; data: Hex }, o: SendHooks = {}): Promise<Hex> {
  assertClaimCall(rec, call, from);
  await onEthereum(provider, o);
  return sendGiving(provider, { from, to: getAddress(call.to), data: call.data, value: "0x0" }, o);
}

// THE PAGES' LEDGER OF SENDS (extend/sends.ts, ninth review of G-D4, 2026-11-24) needs to know whether a wallet was ever asked to send:
// an error before that sent nothing, and only the person's own refusal after it is a refusal.
/** A wallet whose eth_sendTransaction (or wallet_sendCalls) request is noted: an error before it was asked is "nothing sent". */
export function tracked<P extends { request(r: { method: string; params?: unknown }): Promise<unknown> }>(p: P): { provider: P; asked: () => boolean } {
  let asked = false;
  const provider = new Proxy(p, {
    get(target, key) {
      if (key === "request")
        return (r: { method: string; params?: unknown }) => {
          if (r?.method === "eth_sendTransaction" || r?.method === "wallet_sendCalls") asked = true;
          return target.request(r);
        };
      const v = Reflect.get(target, key, target) as unknown;
      return typeof v === "function" ? (v as (...a: unknown[]) => unknown).bind(target) : v;
    },
  });
  return { provider, asked: () => asked };
}

// THE TESTNETS, LEND (Sepolia, Robinhood Chain testnet): each call passes extend/calls.ts assertLendCall for the person's own account BEFORE
// the wallet is asked anything, and goes out pinned to the record's network (a wallet moved to another chain since it connected sends nothing).

export const connectToLend = (provider: Eip1193, rec: LendRecord): Promise<Address> => connectTo(provider, { chainId: rec.chainId, chainName: rec.chainName }, rec);

export async function sendLendCall(provider: Eip1193, rec: LendRecord, from: Address, call: Built, ctx: Omit<LendContext, "from"> = {}): Promise<Hex> {
  assertLendCall(rec, call, { ...ctx, from });
  return pinnedSend(provider, { chainId: rec.chainId, chainName: rec.chainName }, { from, to: call.to, data: call.data, value: toHex(call.value) });
}

export async function sendLendBatch(provider: Eip1193, rec: LendRecord, from: Address, items: readonly { call: Built; ctx?: Omit<LendContext, "from"> }[]): Promise<string> {
  if (items.length < 2) throw new Error("A batch is two calls or more: one call is sent on its own.");
  for (const { call, ctx } of items) assertLendCall(rec, call, { ...ctx, from });
  const current = await chainOf(provider);
  if (current !== rec.chainId) throw new Error(`Your wallet is on chain ${current}. Switch it to ${rec.chainName} (chain ${rec.chainId}) first: nothing was sent.`);
  const sent = await provider.request({
    method: "wallet_sendCalls",
    params: [{ version: "2.0.0", from, chainId: toHex(rec.chainId), atomicRequired: true, calls: items.map(({ call }) => ({ to: call.to, data: call.data, value: toHex(call.value) })) }],
  });
  const id = typeof sent === "string" ? sent : (sent as { id?: unknown } | null)?.id;
  if (typeof id !== "string" || !id) throw new Error("The wallet gave no batch id. Check your wallet's activity before trying again.");
  return id;
}
