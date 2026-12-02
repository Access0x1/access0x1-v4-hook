// JOIN WITH A STOCK TOKEN, from the outside (owner, 2026-11-22: "needs so people dont go not want to continue signing"). Every test here
// counts what a person is asked: a wallet prompt is an eth_sendTransaction or a wallet_sendCalls, nothing else. The rules:
//   - a wallet that sends calls together (EIP-5792): ONE prompt, the approval and the join as one all-or-nothing batch;
//   - any other wallet: TWO prompts, approval then join, said up front as "Step 1 of 2 … Step 2 of 2", one press for both;
//   - an approval that already covers the amount: ONE prompt, the join alone, even in a wallet that batches;
//   - nothing reaches a wallet that the chain would refuse (rehearsed first, with the minimum shown), or that is not exactly the table's.
// The mock wallet and the mock chain below answer like MetaMask and a node would; they never decide anything for the code under test.

import { readFileSync } from "node:fs";
import path from "node:path";
import { decodeFunctionData, getAddress, keccak256, parseSignature, recoverTypedDataAddress, toBytes, type Address, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { describe, expect, it } from "vitest";
import { assertOurCall, assertStockCall, buildStockApprove, buildStockEnter, buildStockEnterWithPermit, ERC20_ABI, NotOurCall, STOCK_GATE_ABI } from "../calls";
import { parseStocks, stocks, stocksReadable, stockKey, type StockRecord } from "../deployment";
import { permitDomainOf, type Reader, type StockRehearsal } from "../lens";
import { gasWithRoom, joinWithStock, minSharesOf, stockButton, stockWay, stockWayWords, transactionsOf, type StockDeps } from "../stocks";
import { PERMIT_TYPES, permitDomainSeparator, type PermitDomain } from "../sign";
import { MoneyPage } from "../screens/money";
import { heldFirst, StockJoinPanel } from "../components/stock-join-panel";
import { DEPLOYED, NOT_DEPLOYED, draw } from "./helpers";

const TSLA = getAddress("0x322F0929c4625eD5bAd873c95208D54E1c003b2d");
const USDG = getAddress("0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168");
const NVDA = getAddress("0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC");
const GATE = getAddress("0x1001dc04da8706D53b24389c3348Ca512A5bA6b7");
const HOOK = getAddress("0xcAAE3A0d8528626FB5DAE0281C90ba23678bE8c8");
/** A throwaway key made from a label for this test only: it holds nothing anywhere. */
const SIGNER = privateKeyToAccount(keccak256(toBytes("mandate.stock-join.test-signer")));
const ME = SIGNER.address;
/** The Tesla token's permit domain as the page reads it (name and version as the token answers them on the fork). */
const DOMAIN: PermitDomain = { name: "Tesla", version: "1", chainId: 4663, verifyingContract: TSLA };
const OTHER = getAddress("0x00000000000000000000000000000000000000e2");
const ETH = "0x0000000000000000000000000000000000000000" as Address;

/** A record shaped as the fork's: the predicted Robinhood Chain hook and gate (script/robinhood.sh EXPECT_*), the USDG/NVDA pool. */
const REC: StockRecord = parseStocks({
  chainId: 4663,
  chainName: "Robinhood Chain",
  deployed: true,
  hook: HOOK,
  gate: GATE,
  pools: [{ id: "0x" + "22".repeat(32), label: "USDG / NVIDIA", key: { currency0: USDG, currency1: NVDA, fee: 8388608, tickSpacing: 60 } }],
  coins: [TSLA, NVDA, USDG, ETH],
});
const KEY = stockKey(REC, REC.pools[0]!.key);
const AMOUNT = 10_000_000_000_000_000n; // 0.01 TSLA
const SHARES = 1_234_567_890n;
const ENTER = { key: KEY, payIn0: true, tokenIn: TSLA, amountIn: AMOUNT, minShares: minSharesOf(SHARES), deadline: 2_000_000_600n };

type Asked = { method: string; params?: unknown[] };
const PROMPTS = new Set(["eth_sendTransaction", "wallet_sendCalls", "eth_signTypedData_v4"]);
const TRANSACTIONS = new Set(["eth_sendTransaction", "wallet_sendCalls"]);
const hashOf = (n: number) => `0x${n.toString(16).padStart(64, "0")}` as Hex;

/** A wallet and a chain. `batch`: it says atomic "ready" on 4663 and sends calls together. `allowance`: what the gate may already take. */
function world(o: { batch?: boolean; allowance?: bigint; balance?: bigint; refuse?: Hex | null; refuseBatch?: number; permit?: boolean } = {}) {
  const asked: Asked[] = [];
  const rehearsals: { to: Address; data: Hex }[][] = [];
  let allowance = o.allowance ?? 0n;
  let sent = 0;
  const provider = {
    request: async ({ method, params }: Asked) => {
      asked.push({ method, params });
      if (method === "eth_chainId") return "0x1237";
      if (method === "wallet_getCapabilities") return o.batch ? { "0x1237": { atomic: { status: "ready" } } } : {};
      if (method === "eth_sendTransaction") {
        const tx = (params as { to: Address; data: Hex }[])[0]!;
        if (tx.data.startsWith("0x095ea7b3")) allowance = (decodeFunctionData({ abi: ERC20_ABI, data: tx.data }).args as [Address, bigint])[1];
        return hashOf(++sent);
      }
      if (method === "wallet_sendCalls") {
        if (!o.batch) throw { code: 4200, message: "method not supported" };
        if (o.refuseBatch) throw { code: o.refuseBatch, message: "no" };
        sent++;
        return { id: "batch-1" };
      }
      if (method === "wallet_getCallsStatus") return { status: 200, receipts: [{ transactionHash: hashOf(sent), status: "0x1" }] };
      if (method === "eth_signTypedData_v4") {
        const [owner, json] = params as [Address, string];
        const t = JSON.parse(json);
        if (getAddress(owner) !== ME) throw new Error("not this wallet's account");
        const { EIP712Domain: _, ...types } = t.types;
        return SIGNER.signTypedData({ domain: t.domain, types, primaryType: t.primaryType, message: t.message });
      }
      throw new Error(`unexpected ${method}`);
    },
  };
  const deps: StockDeps = {
    provider: provider as never,
    rec: REC,
    account: ME,
    canBatch: Boolean(o.batch),
    pause: async () => undefined,
    fresh: async () => ({ allowance, balance: o.balance ?? AMOUNT * 5n, now: 2_000_000_000n, permit: o.permit ? { domain: DOMAIN, nonce: 7n } : null }),
    rehearse: async (_from, calls): Promise<StockRehearsal> => {
      rehearsals.push(calls.map((c) => ({ to: c.to, data: c.data })));
      if (o.refuse) return { ok: false, index: calls.length - 1, revert: o.refuse, message: "" };
      return { ok: true, shares: SHARES };
    },
    receipt: async () => ({ status: "success", block: 77n }),
  };
  const prompts = () => asked.filter((a) => PROMPTS.has(a.method));
  return { deps, asked, prompts, rehearsals };
}

const ask = { key: KEY, payIn0: true, tokenIn: TSLA, amountIn: AMOUNT, minShares: minSharesOf(SHARES), coinName: "Tesla" };
const enterArgs = (data: Hex) => decodeFunctionData({ abi: STOCK_GATE_ABI, data }).args as unknown as [unknown, boolean, Address, bigint, bigint, bigint];

describe("a wallet that sends calls together: ONE confirmation", () => {
  it("one wallet_sendCalls, all or nothing, on Robinhood Chain: approve exactly the amount to StockGate, then enter; nothing else is asked", async () => {
    const w = world({ batch: true });
    const done = await joinWithStock(w.deps, ask);
    expect(done.way).toBe("together");
    expect(w.prompts().length).toBe(1);
    const [p] = w.prompts();
    expect(p!.method).toBe("wallet_sendCalls");
    const body = (p!.params as { chainId: string; atomicRequired: boolean; calls: { to: Address; data: Hex; value: Hex }[] }[])[0]!;
    expect(body.chainId).toBe("0x1237");
    expect(body.atomicRequired).toBe(true);
    expect(body.calls.map((c) => getAddress(c.to))).toEqual([TSLA, GATE]);
    expect(body.calls.every((c) => c.value === "0x0")).toBe(true);
    expect(decodeFunctionData({ abi: ERC20_ABI, data: body.calls[0]!.data }).args).toEqual([GATE, AMOUNT]);
    const [, payIn0, tokenIn, amountIn, minShares] = enterArgs(body.calls[1]!.data);
    expect([payIn0, tokenIn, amountIn, minShares]).toEqual([true, TSLA, AMOUNT, ask.minShares]);
    // the exact pair was tried on the chain first, with the minimum shown
    expect(w.rehearsals).toEqual([body.calls.map((c) => ({ to: getAddress(c.to), data: c.data }))]);
  });

  it("a wallet that turns the batch down (EIP-5792 5700) sent nothing, and the page says the next press goes in two steps", async () => {
    const w = world({ batch: true, refuseBatch: 5710 });
    await expect(joinWithStock(w.deps, ask)).rejects.toThrow(/Nothing was sent: press again to do it in two steps/);
    expect(w.asked.filter((a) => a.method === "eth_sendTransaction")).toEqual([]);
  });
});

describe("any other wallet: TWO confirmations, said up front, one press", () => {
  it("approve first (exactly the amount, to StockGate), then the join, rehearsed again after the approval landed", async () => {
    const w = world({ batch: false });
    const done = await joinWithStock(w.deps, ask);
    expect(done.way).toBe("two");
    expect(done.hashes.length).toBe(2);
    const p = w.prompts();
    expect(p.map((x) => x.method)).toEqual(["eth_sendTransaction", "eth_sendTransaction"]);
    const [a, j] = p.map((x) => (x.params as { to: Address; data: Hex; value: Hex }[])[0]!);
    expect(getAddress(a!.to)).toBe(TSLA);
    expect(decodeFunctionData({ abi: ERC20_ABI, data: a!.data }).args).toEqual([GATE, AMOUNT]);
    expect(getAddress(j!.to)).toBe(GATE);
    expect(enterArgs(j!.data)[4]).toBe(ask.minShares);
    expect(w.rehearsals.length).toBe(2);
    expect(w.rehearsals[1]!.length).toBe(1); // the second rehearsal is the join alone, on a chain that has the approval
    expect(w.asked.some((x) => x.method === "wallet_sendCalls")).toBe(false);
  });

  it("each transaction carries the node's own gas estimate plus 30%, never less; with no estimate, the wallet's own", async () => {
    // a join nests calls through Uniswap v4: a wallet that takes an estimate as it is can run out (a permit join did, on a fork, 11-22)
    const w = world({ batch: false });
    const estimates: Hex[] = [];
    w.deps.estimate = async (_from, call) => {
      estimates.push(call.data);
      return call.data.startsWith("0x095ea7b3") ? 46_000n : 1_338_758n;
    };
    await joinWithStock(w.deps, ask);
    const [a, j] = w.prompts().map((x) => (x.params as { data: Hex; gas?: Hex }[])[0]!);
    expect(BigInt(a!.gas!)).toBe(59_800n);
    expect(BigInt(j!.gas!)).toBe(1_740_386n); // 1,338,758 x 1.3, rounded up
    expect(estimates).toEqual([a!.data, j!.data]); // each estimate is of the exact call the wallet is then asked for
    expect(gasWithRoom(1_338_758n)).toBeGreaterThan((1_338_758n * 13n) / 10n - 1n);
    const bare = world({ batch: false });
    await joinWithStock(bare.deps, ask);
    expect(bare.prompts().every((x) => !("gas" in (x.params as object[])[0]!))).toBe(true);
  });

  it("the page says it before the press: Step 1 of 2 and Step 2 of 2, in the coin's own name", () => {
    expect(stockWay(0n, AMOUNT, false)).toBe("two");
    expect(stockWayWords("two", "Tesla")).toContain("Step 1 of 2: allow the hook to use your Tesla. Step 2 of 2: join.");
    expect(stockButton("two")).toMatch(/two confirmations/);
    expect(stockButton("together")).toMatch(/one confirmation/);
  });
});

describe("a token with EIP-2612 in a wallet that cannot batch: a free signature and ONE transaction, no approval transaction", () => {
  it("signs a permit for exactly the amount, to StockGate, at the token's own nonce; then enterWithPermit carries that signature", async () => {
    const w = world({ batch: false, permit: true });
    const done = await joinWithStock(w.deps, ask);
    expect(done.way).toBe("permit");
    expect(w.prompts().map((p) => p.method)).toEqual(["eth_signTypedData_v4", "eth_sendTransaction"]);
    expect(w.asked.filter((a) => TRANSACTIONS.has(a.method)).length).toBe(1);
    const [owner, json] = w.prompts()[0]!.params as [Address, string];
    const t = JSON.parse(json);
    expect(getAddress(owner)).toBe(ME);
    expect(t.domain).toEqual(DOMAIN);
    expect(t.primaryType).toBe("Permit");
    expect(t.message).toEqual({ owner: ME, spender: GATE, value: AMOUNT.toString(), nonce: "7", deadline: (2_000_000_000n + 600n).toString() });
    const tx = (w.prompts()[1]!.params as { to: Address; data: Hex }[])[0]!;
    expect(getAddress(tx.to)).toBe(GATE);
    const d = decodeFunctionData({ abi: STOCK_GATE_ABI, data: tx.data });
    expect(d.functionName).toBe("enterWithPermit");
    const [, payIn0, tokenIn, amountIn, minShares, deadline, permit] = d.args as unknown as [unknown, boolean, Address, bigint, bigint, bigint, { deadline: bigint; v: number; r: Hex; s: Hex }];
    expect([payIn0, tokenIn, amountIn, minShares, deadline]).toEqual([true, TSLA, AMOUNT, ask.minShares, 2_000_000_600n]);
    // the signature in the call is the wallet's own, over exactly that permit: it recovers to the holder
    const signer = await recoverTypedDataAddress({
      domain: DOMAIN,
      types: PERMIT_TYPES,
      primaryType: "Permit",
      message: { owner: ME, spender: GATE, value: AMOUNT, nonce: 7n, deadline: permit.deadline },
      signature: { r: permit.r, s: permit.s, v: BigInt(permit.v) },
    });
    expect(signer).toBe(ME);
    // tried on the chain twice before the transaction: the shares (approve, enter), then the signed call alone
    expect(w.rehearsals.length).toBe(2);
    expect(w.rehearsals[1]![0]!.data).toBe(tx.data);
  });

  it("a wallet that batches still gets ONE confirmation, not a signature and a transaction; no permit, no batch: two transactions", () => {
    expect(stockWay(0n, AMOUNT, true, true)).toBe("together");
    expect(stockWay(0n, AMOUNT, false, true)).toBe("permit");
    expect(stockWay(0n, AMOUNT, false, false)).toBe("two");
    expect(stockWay(AMOUNT, AMOUNT, false, true)).toBe("join");
    expect(transactionsOf("permit")).toBe(1);
    expect(transactionsOf("two")).toBe(2);
    expect(stockWayWords("permit", "Tesla")).toContain("Step 1 of 2: sign to let the hook use your Tesla (free: no network fee). Step 2 of 2: join, one transaction.");
    expect(stockButton("permit")).toMatch(/one transaction/);
  });

  it("a signature the chain refuses (PermitFailed) stops before the transaction", async () => {
    const w = world({ batch: false, permit: true });
    let n = 0;
    const rehearse = w.deps.rehearse;
    w.deps.rehearse = async (from, calls) => (++n === 2 ? { ok: false, index: 0, revert: "0xb78cb0dd", message: "" } : rehearse(from, calls));
    await expect(joinWithStock(w.deps, ask)).rejects.toThrow(/signature did not let the hook use this amount/);
    expect(w.asked.filter((a) => TRANSACTIONS.has(a.method))).toEqual([]);
  });
});

describe("the permit domain: used only when the token's own answers agree", () => {
  /** A token that answers EIP-5267 and EIP-2612 reads with what it is given. */
  const token = (o: { fields?: Hex; chainId?: bigint; contract?: Address; separator?: Hex; throws?: boolean }) =>
    ({
      readContract: async ({ functionName }: { functionName: string }) => {
        if (o.throws) throw new Error("execution reverted");
        if (functionName === "eip712Domain") return [o.fields ?? "0x0f", DOMAIN.name, DOMAIN.version, o.chainId ?? 4663n, o.contract ?? TSLA, "0x" + "00".repeat(32), []];
        if (functionName === "DOMAIN_SEPARATOR") return o.separator ?? permitDomainSeparator(DOMAIN);
        if (functionName === "nonces") return 7n;
        throw new Error(functionName);
      },
    }) as unknown as Reader;

  it("a token whose domain hashes to its own DOMAIN_SEPARATOR gives the domain and the owner's nonce", async () => {
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({}))).value).toEqual({ domain: DOMAIN, nonce: 7n });
  });

  it("anything else gives no permit: another separator, another chain, another contract, a salt or extension, no answer", async () => {
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({ separator: ("0x" + "ab".repeat(32)) as Hex }))).value).toBeNull();
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({ chainId: 1n }))).value).toBeNull();
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({ contract: OTHER }))).value).toBeNull();
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({ fields: "0x1f" }))).value).toBeNull();
    expect((await permitDomainOf(TSLA, ME, 4663, 1n, token({ throws: true }))).value).toBeNull();
  });
});

describe("ETH on Robinhood Chain: ONE confirmation, the ETH goes with the join, nothing to allow first", () => {
  const ethAsk = { ...ask, tokenIn: ETH, amountIn: 10_000_000_000_000_000n, coinName: "ETH" };

  it("one eth_sendTransaction to StockGate carrying exactly the amount, no approval, no batch, no signature, in any wallet", async () => {
    for (const o of [{ batch: true }, { batch: false, permit: true }, { batch: false }]) {
      const w = world(o);
      const done = await joinWithStock(w.deps, ethAsk);
      expect(done.way).toBe("join");
      expect(w.prompts().map((p) => p.method)).toEqual(["eth_sendTransaction"]);
      const tx = (w.prompts()[0]!.params as { to: Address; data: Hex; value: Hex }[])[0]!;
      expect(getAddress(tx.to)).toBe(GATE);
      expect(BigInt(tx.value)).toBe(ethAsk.amountIn);
      expect(enterArgs(tx.data)[2]).toBe(ETH);
    }
  });

  it("the table holds a join paid in ETH to exactly its amount as the value, and nothing else carries value", () => {
    const ethEnter = buildStockEnter(REC, { ...ENTER, tokenIn: ETH }, null);
    expect(ethEnter.value).toBe(ENTER.amountIn);
    expect(assertStockCall(REC, ethEnter).name).toBe("enterWithStock");
    expect(() => assertStockCall(REC, { ...ethEnter, value: ENTER.amountIn + 1n })).toThrow(/exactly its amount/);
    expect(() => assertStockCall(REC, { ...ethEnter, value: 0n })).toThrow(/exactly its amount/);
    const sig = { deadline: 1n, v: 27, r: ("0x" + "11".repeat(32)) as Hex, s: ("0x" + "22".repeat(32)) as Hex };
    expect(() => assertStockCall(REC, buildStockEnterWithPermit(REC, { ...ENTER, tokenIn: ETH }, sig, null))).toThrow(/needs no permit/);
    expect(() => buildStockApprove(REC, ETH, 1n, null)).toThrow(/needs no approval/);
  });

  it("the coins a wallet holds come first, the rest after, each in the record's order", () => {
    const o = (coin: string, balance: bigint | null) => ({ value: { coin, balance } });
    const list = [o("TSLA", 0n), o("NVDA", 5n), o("USDG", 0n), o("ETH", 9n)];
    expect(heldFirst(list).map((x) => x.value.coin)).toEqual(["NVDA", "ETH", "TSLA", "USDG"]);
    expect(heldFirst([o("TSLA", null), o("ETH", null)]).map((x) => x.value.coin)).toEqual(["TSLA", "ETH"]);
  });
});

describe("an approval that already covers the amount: ONE confirmation, the join alone", () => {
  it("no approval is asked for, and no batch, even in a wallet that batches", async () => {
    for (const batch of [false, true]) {
      const w = world({ batch, allowance: AMOUNT });
      const done = await joinWithStock(w.deps, ask);
      expect(done.way).toBe("join");
      expect(w.prompts().length).toBe(1);
      const tx = (w.prompts()[0]!.params as { to: Address; data: Hex }[])[0]!;
      expect(w.prompts()[0]!.method).toBe("eth_sendTransaction");
      expect(getAddress(tx.to)).toBe(GATE);
    }
  });
});

describe("nothing the chain would refuse reaches a wallet", () => {
  it("a price that moved under the minimum shown (StockDoor TooFewShares) stops before any prompt, in words", async () => {
    const w = world({ batch: true, refuse: "0x1fc7e2e0" });
    await expect(joinWithStock(w.deps, ask)).rejects.toThrow(/price moved/);
    expect(w.prompts()).toEqual([]);
  });

  it("a balance under the amount, read again at the press, stops before any prompt", async () => {
    const w = world({ balance: AMOUNT - 1n });
    await expect(joinWithStock(w.deps, ask)).rejects.toThrow(/holds less Tesla/);
    expect(w.prompts()).toEqual([]);
  });

  it("no minimum, no join: a minimum of zero shares is never sent", async () => {
    const w = world({ batch: true });
    await expect(joinWithStock(w.deps, { ...ask, minShares: 0n })).rejects.toThrow(/no minimum/);
    expect(w.prompts()).toEqual([]);
  });

  it("the minimum is the rehearsed shares less half a percent, never zero", () => {
    expect(minSharesOf(10_000n)).toBe(9_950n);
    expect(minSharesOf(1n)).toBe(1n);
    expect(minSharesOf(0n)).toBe(0n);
  });
});

describe("the Robinhood Chain table: exactly two calls, each checked before a wallet sees it", () => {
  const enter = buildStockEnter(REC, ENTER, null);
  const approve = buildStockApprove(REC, TSLA, AMOUNT, null);
  const refused = (f: () => unknown, words: RegExp) => expect(f).toThrow(words);

  it("the join and its approval pass", () => {
    expect(assertStockCall(REC, enter).name).toBe("enterWithStock");
    expect(assertStockCall(REC, approve, { forEnter: enter }).name).toBe("approve");
  });

  it("an approval names StockGate, for exactly the amount paid in, of the coin paid in, and goes with its join", () => {
    refused(() => assertStockCall(REC, approve), /goes with the join/);
    refused(() => assertStockCall(REC, buildStockApprove(REC, TSLA, AMOUNT + 1n, null), { forEnter: enter }), /exactly the amount/);
    refused(() => assertStockCall(REC, buildStockApprove(REC, NVDA, AMOUNT, null), { forEnter: enter }), /the coin the join pays in/);
    const toOther = buildStockApprove({ ...REC, gate: OTHER }, TSLA, AMOUNT, null);
    refused(() => assertStockCall(REC, toOther, { forEnter: enter }), /StockGate as the spender/);
  });

  it("the join goes to the record's StockGate, in a pool of the record's hook and list, for a listed coin, with no value", () => {
    refused(() => assertStockCall(REC, { ...enter, to: OTHER }), /record's StockGate/);
    refused(() => assertStockCall(REC, { ...enter, value: 1n }), /any other join carries no value/);
    refused(() => assertStockCall(REC, buildStockEnter(REC, { ...ENTER, key: { ...KEY, hooks: OTHER } }, null)), /hook in the Robinhood Chain record/);
    refused(() => assertStockCall(REC, buildStockEnter(REC, { ...ENTER, key: { ...KEY, tickSpacing: 10 } }, null)), /not in the Robinhood Chain record/);
    refused(() => assertStockCall(REC, buildStockEnter(REC, { ...ENTER, tokenIn: OTHER }, null)), /not one the record lists/);
    refused(() => assertStockCall(REC, buildStockEnter(REC, { ...ENTER, minShares: 0n }, null)), /minimum of shares above zero/);
    refused(() => assertStockCall(REC, buildStockEnter(REC, { ...ENTER, amountIn: 0n }, null)), /more than nothing/);
  });

  it("enterWithPermit passes the same rules, takes no approval beside it, and its signature has v of 27 or 28", () => {
    const sig = { deadline: 2_000_000_600n, v: 27, r: ("0x" + "11".repeat(32)) as Hex, s: ("0x" + "22".repeat(32)) as Hex };
    const signed = buildStockEnterWithPermit(REC, ENTER, sig, null);
    expect(assertStockCall(REC, signed).name).toBe("enterWithPermit");
    refused(() => assertStockCall(REC, approve, { forEnter: signed }), /needs no approval/);
    refused(() => assertStockCall(REC, buildStockEnterWithPermit(REC, ENTER, { ...sig, v: 1 }, null)), /v of 27 or 28/);
    refused(() => assertStockCall(REC, buildStockEnterWithPermit(REC, { ...ENTER, minShares: 0n }, sig, null)), /minimum of shares above zero/);
    refused(() => assertStockCall(REC, { ...signed, to: OTHER }), /record's StockGate/);
    refused(() => assertOurCall(DEPLOYED, signed), /Robinhood Chain record only/);
    expect(parseSignature).toBeTypeOf("function");
  });

  it("no extra bytes; and neither call passes as a call of the Unichain Sepolia pages", () => {
    refused(() => assertStockCall(REC, { ...enter, data: `${enter.data}00` as Hex }), /does not decode exactly|bytes the table/);
    refused(() => assertOurCall(DEPLOYED, enter), /Robinhood Chain record only/);
    expect(() => assertOurCall(DEPLOYED, approve, { key: KEY, exactApproval: AMOUNT })).toThrow(NotOurCall);
  });
});

describe("the record and the page", () => {
  it("the live record (2026-11-28): Robinhood Chain's kit is live, its hook and gate those of deployments/4663.mandate.json; no pool is open, so it is not deployed and nothing is readable", () => {
    const chain = JSON.parse(readFileSync(path.resolve(__dirname, "../../../deployments/4663.mandate.json"), "utf8")) as { hook: string; gate: string; pools?: unknown };
    expect(stocks.chainId).toBe(4663);
    expect(stocks.hook).toBe(getAddress(chain.hook));
    expect(stocks.gate).toBe(getAddress(chain.gate));
    expect(chain.pools ?? null).toBeNull();
    expect(stocks.pools).toEqual([]);
    expect(stocks.deployed).toBe(false);
    expect(stocksReadable(stocks)).toBe(false);
    expect(stocks.coins).toContain(TSLA);
  });

  it("a stocks block that says deployed needs a hook, a gate and a pool; a pool of native ETH is refused", () => {
    expect(() => parseStocks({ chainId: 4663, deployed: true, hook: HOOK, gate: null, pools: [], coins: [] })).toThrow(/names no hook, gate or pool/);
    expect(() => parseStocks({ chainId: 1301, deployed: false })).toThrow(/Robinhood Chain/);
    expect(() =>
      parseStocks({ chainId: 4663, deployed: false, pools: [{ id: "0x" + "33".repeat(32), key: { currency0: "0x0000000000000000000000000000000000000000", currency1: USDG, fee: 3000, tickSpacing: 60 } }], coins: [] }),
    ).toThrow(/native ETH/);
  });

  it("the money page carries the step only while the Stock Token door's record can be read; the panel itself, unread, has the country notice and Robinhood's page and nothing to press", () => {
    expect(draw(MoneyPage, { rec: NOT_DEPLOYED }).includes("Join with a Stock Token")).toBe(stocksReadable(stocks));
    const html = draw(StockJoinPanel, { rec: { ...stocks, deployed: false } });
    expect(html).toContain("Join with a Stock Token");
    expect(html).toContain("Stock Tokens are not offered in the US and some other countries.");
    expect(html).toContain('href="https://docs.robinhood.com/rhj"');
    // the live record names the door and no pool: it says the record names no pool, not that there is no door, and never "not open yet"
    expect(html).toContain("The hook is live on Robinhood Chain, and its record names no Stock Token pool: there is nothing to press here.");
    expect(html).not.toMatch(/not open yet/i);
    expect(html.match(/<button\b/g) ?? []).toEqual([]);
    const none = draw(StockJoinPanel, { rec: { ...stocks, deployed: false, hook: null, gate: null } });
    expect(none).toContain("The hook&#x27;s record on Robinhood Chain names no Stock Token door: there is nothing to press here.");
    expect(none.match(/<button\b/g) ?? []).toEqual([]);
  });
});

describe("the chain pin (tenth review of G-D4, 2026-11-25): every Robinhood Chain send carries its chainId, the wallet's network read again right before it", () => {
  it("the join's eth_sendTransaction carries chainId 0x1237, with eth_chainId read right before it; a wallet the draw page left on Ethereum (chain 1) sends nothing and is told so", async () => {
    const w = world({ batch: false });
    await joinWithStock(w.deps, { ...ask, tokenIn: ETH, amountIn: 10_000_000_000_000_000n, coinName: "ETH" });
    const i = w.asked.findIndex((a) => a.method === "eth_sendTransaction");
    expect((w.asked[i]!.params as { chainId: string }[])[0]!.chainId).toBe("0x1237");
    expect(w.asked[i - 1]!.method).toBe("eth_chainId");
    const call = buildStockEnter(REC, { ...ENTER, tokenIn: ETH }, null);
    const asked: string[] = [];
    const onOne = { request: async (r: { method: string }) => (asked.push(r.method), r.method === "eth_chainId" ? "0x1" : `0x${"11".repeat(32)}`) };
    const { sendStockCall } = await import("../wallet");
    await expect(sendStockCall(onOne as never, REC, ME, { ...call, value: AMOUNT })).rejects.toThrow(/Your wallet is on chain 1\. Switch it to Robinhood Chain \(chain 4663\) first: nothing was sent/);
    expect(asked).not.toContain("eth_sendTransaction");
  });
});
