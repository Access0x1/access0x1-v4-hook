// THE PAGES' OWN READS ON THE MAINNET KIT'S FORK (plan 13 M4). script/mainnet.sh <chain> check pool opens a pool on an anvil fork (on
// the live kit where this tree's kit is on chain, on a kit the fork builds first where it is not: the pool with every switch on, a swap
// each way, the pot's COLLECT), writes the kit's addresses to a facts file, and runs this file against that fork. Every test here holds
// the pages' own functions (the record check, the reads, the sentences, the calls they build and check) to the kit's contracts at the
// same block. "Render" means exactly that: the numbers and words a page would show are the contracts' own answers, and the call a page
// would send pays what the page said it would.
//
// M4a: the record check, live on the real kit and broken twice; HUMAN: the terms the page shows are the pot's, and the page's read of the
// swap (previewPotSwap) equals what the page's own swap call then pays, out and rebate, exactly.
// M4b: DRAW: a whole day as the draw page runs it, every button's decision held to whether the jar takes the call, and every number the
// page shows held to what the jar then pays.
//
// Skipped unless MANDATE_RPC_URL (the fork) and MANDATE_FORK_FACTS (the facts file) are both set. Nothing here signs: every account is
// impersonated by anvil on the fork only. So that a rebate is paid and an entry is taken, the human check is made to say yes to everyone,
// on the fork only (a stand-in, never a real check). Two starts are met, and both are run:
//   - a kit that names no check yet (a fork that built the kit itself): the Safe is impersonated to name the stand-in, as the owner's
//     World action later names the real one;
//   - the live kit, which already names its check (setHuman works once, so the Safe cannot name another): the record the pages carry
//     names that check, and the stand-in's code is put at the check's own address.
// The jar's subscription the same way: made on the fork where the jar names none, the live one used where the Safe has named it.
// The fork is put back after each test.

import { readFileSync } from "node:fs";
import {
  createPublicClient,
  createTestClient,
  decodeEventLog,
  decodeFunctionData,
  encodeAbiParameters,
  encodeFunctionData,
  getAddress,
  http,
  keccak256,
  parseAbi,
  parseAbiItem,
  parseUnits,
  toHex,
  type Abi,
  type Address,
  type Hex,
} from "viem";
import { beforeAll, describe, expect, it, vi } from "vitest";
import { buildClaimPrize, buildClose, buildEnter, buildExpire, buildTip, PARTR_ABI, type Built, type Context } from "../calls";
import type { MandateRecord, PoolKey } from "../deployment";
import { balanceOf, drawOf, potTermsOf, previewPotSwap, type PartRReader, type Reader } from "../lens";
import { ANSWER_WAIT_SECONDS, canClose, canExpire, claimable, enterBlocker, jarSentence, stateWords, tipApproval } from "../screens/draw";
import { capLeft, DEADLINE_SECONDS, minOutOf, potSentence, potSwapCall, termsText } from "../screens/human";
import { runCheck, type PartRState } from "../use-partr";
import { sendOurCall, type Eip1193 } from "../wallet";

vi.setConfig({ testTimeout: 180_000 }); // a fork reads the network the first time it is asked for a piece of state

const RPC = process.env.MANDATE_RPC_URL;
const FACTS = process.env.MANDATE_FORK_FACTS;
const ON = Boolean(RPC && FACTS);

/** What the kit put on the fork (script/mainnet.sh pages_on_fork): addresses only, no split, no key. */
type Facts = {
  chainId: number;
  chainName: string;
  poolManager: Address;
  hook: Address;
  pot: Address;
  tipJar: Address;
  floor: Address;
  stats: Address;
  source: Address;
  safe: Address;
  coin0: Address;
  coin1: Address;
  /** the fork's first own block: everything the kit did is at or after it */
  fromBlock: number;
};

const ZERO: Address = "0x0000000000000000000000000000000000000000";
/** Runtime code that answers every call with the 32-byte word 1: isHuman says yes to everyone. A stand-in, on the fork only: the real check
 *  needs World's own answer, which a fork cannot make. */
const YES_TO_EVERYONE: Hex = "0x600160005260206000f3";
/** The one question a human check answers (src/interfaces/IHuman.sol). */
const IS_HUMAN_ABI = parseAbi(["function isHuman(address account) view returns (bool)"]);
/** Test actors: plain addresses nobody uses, each checked below to hold no code on the forked chain before it is used. */
const STAND_IN: Address = getAddress("0x00000000000000000000000000000000000a11ce");
const SWAPPER: Address = getAddress("0x00000000000000000000000000000000000b0b03");
const ENTRANTS: readonly [Address, Address] = [getAddress("0x00000000000000000000000000000000000e0e00"), getAddress("0x00000000000000000000000000000000000e0e01")];
const TIPPER: Address = getAddress("0x00000000000000000000000000000000000d1b00");
const SUBSCRIBER: Address = getAddress("0x00000000000000000000000000000000000d1b01");
/** An input, not a kit value: 0.001 of the native coin, for a tip and for the swap that buys the tipper's dollars. */
const SMALL = 10n ** 15n;
/** TipJar.today() is block time / 1 days: a UTC day, in seconds. */
const DAY = 86_400n;
/** The VRF v2.5 coordinator's subscription calls a Safe makes (lib/chainlink-evm SubscriptionAPI.sol). The request reads no balance
 *  (VRFCoordinatorV2_5.requestRandomWords), so this fork makes the subscription and leaves it unfunded: funding pays for Chainlink's real
 *  answer, which a fork cannot make. */
const VRF_ABI = parseAbi([
  "function createSubscription() returns (uint256 subId)",
  "function addConsumer(uint256 subId, address consumer)",
  "function pendingRequestExists(uint256 subId) view returns (bool)",
  "event SubscriptionCreated(uint256 indexed subId, address owner)",
]);
/** The OP-stack's L1FeeVault predeploy (the same address on every OP-stack chain, by the protocol). An OP-stack chain charges an L1 data
 *  fee beside gas and pays it into this vault; anvil 1.8.3 charges it on a Base fork and names it nowhere in the receipt. So the fee a
 *  transaction paid is what the vault received in its block, when the block holds that one transaction. Measured 2026-11-21 on a Base
 *  fork: charged 7,132,277,687 and 17,782,811,931 wei, the vault received 7,132,277,687 and 17,782,811,931 wei; the GasPriceOracle's
 *  getL1Fee of the same transactions said 787,213,400 wei more each time, so it is not the measure. Where the vault holds no code, the
 *  chain charges no such fee. */
const L1_FEE_VAULT: Address = getAddress("0x420000000000000000000000000000000000001a");
/** The PoolManager's own record of every pool it opens (v4-core IPoolManager.Initialize). */
const INITIALIZE = parseAbiItem(
  "event Initialize(bytes32 indexed id, address indexed currency0, address indexed currency1, uint24 fee, int24 tickSpacing, address hooks, uint160 sqrtPriceX96, int24 tick)",
);

const poolIdOf = (k: PoolKey): Hex =>
  keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
      [k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks],
    ),
  );

describe.skipIf(!ON)("the pages' own reads on the mainnet kit, on a fork (plan 13 M4)", () => {
  // the body is collected even when skipped: the clients need some URL, and none is ever called without a fork
  const facts: Facts = ON ? JSON.parse(readFileSync(FACTS as string, "utf8")) : ({} as Facts);
  const transport = http(RPC ?? "http://127.0.0.1:1", { timeout: 60_000 });
  // no cache: each test puts the fork back (evm_revert), so a block number remembered from inside the last copy is above the head
  const pub = createPublicClient({ transport, cacheTime: 0 });
  const test = createTestClient({ mode: "anvil", transport });
  const reader = pub as unknown as Reader;
  const partRReader = pub as unknown as PartRReader;
  /** A wallet as the page sees one: anvil answers eth_chainId and eth_sendTransaction for any impersonated account. */
  const wallet: Eip1193 = { request: (a) => pub.request(a as never) as Promise<unknown> };

  // the kit's pool, as the PoolManager recorded it when the kit opened it on the fork: nothing of the key is typed here
  let key: PoolKey;
  let poolId: Hex;
  /** The human check the kit's pot names as the fork starts: null on a kit the fork built itself, the live check on the live kit. */
  let kitCheck: Address | null = null;
  beforeAll(async () => {
    const named = getAddress((await pub.readContract({ address: getAddress(facts.pot), abi: PARTR_ABI.HumanRebate, functionName: "human" })) as Address);
    kitCheck = named === ZERO ? null : named;
    const logs = await pub.getLogs({ address: getAddress(facts.poolManager), event: INITIALIZE, fromBlock: BigInt(facts.fromBlock), toBlock: "latest" });
    const ours = logs.filter((l) => getAddress(l.args.hooks as Address) === getAddress(facts.hook));
    expect(ours.length, "the kit opened exactly one pool of its hook on the fork").toBe(1);
    const a = ours[0].args;
    key = { currency0: getAddress(a.currency0 as Address), currency1: getAddress(a.currency1 as Address), fee: Number(a.fee), tickSpacing: Number(a.tickSpacing), hooks: getAddress(facts.hook) };
    expect([key.currency0, key.currency1], "the pool's coins are the kit's").toEqual([getAddress(facts.coin0), getAddress(facts.coin1)]);
    poolId = poolIdOf(key);
    expect(poolId, "the pool id the pages compute is the PoolManager's").toBe(a.id);
    for (const who of [STAND_IN, SWAPPER, ...ENTRANTS, TIPPER, SUBSCRIBER]) expect(await pub.getCode({ address: who }), `${who} holds code on this chain`).toBeUndefined();
  });

  /** The record a page would carry for this network, built here because the app's parser takes the live test network's record only (M5
   *  adds one record per network). Every address is the kit's own, from the facts file; the human check, unless a test names one, is
   *  the one the kit's pot names as the fork starts (none on a kit the fork built itself). */
  const recordOf = (o: { draw: boolean; pot?: Address; humanCheck?: Address | null }): MandateRecord => ({
    chainId: facts.chainId,
    chainName: facts.chainName,
    deployed: true,
    poolManager: getAddress(facts.poolManager),
    hook: getAddress(facts.hook),
    lens: null,
    priceSource: getAddress(facts.source),
    swapRouter: null,
    mask: "0x28C8",
    pools: [{ id: poolId, label: "The kit's pool", note: null, key: { currency0: key.currency0, currency1: key.currency1, fee: key.fee, tickSpacing: key.tickSpacing } }],
    humanCheck: o.humanCheck === undefined ? kitCheck : o.humanCheck,
    badges: null,
    badgesTest: false,
    pot: getAddress(o.pot ?? facts.pot),
    tipJar: { address: getAddress(facts.tipJar), draw: o.draw },
    floorToDollars: facts.floor && facts.floor !== ZERO ? getAddress(facts.floor) : null,
    floorPools: [],
    privateSwap: null,
  });

  const headBlock = async () => pub.getBlockNumber();
  /** The L1 data fee the chain charged a transaction beside its gas: what the chain's L1FeeVault received in the transaction's block,
   *  which holds that one transaction alone (checked); none where the chain has no such vault. */
  async function l1FeeOf(hash: Hex, block: bigint): Promise<bigint> {
    if (!(await pub.getCode({ address: L1_FEE_VAULT, blockNumber: block }))) return 0n;
    const b = await pub.getBlock({ blockNumber: block });
    expect(b.transactions, "the block holds this one transaction, so the vault's gain is its fee").toEqual([hash]);
    return (await pub.getBalance({ address: L1_FEE_VAULT, blockNumber: block })) - (await pub.getBalance({ address: L1_FEE_VAULT, blockNumber: block - 1n }));
  }
  const check = (rec: MandateRecord): Promise<PartRState> => runCheck(rec, headBlock, partRReader);
  const wrongRows = (s: PartRState) => s.check.rows.filter((r) => !r.ok);
  /** The jar's own answer: a coordinator means the daily draw runs on this network. */
  const drawOnChain = async (): Promise<boolean> =>
    ((await pub.readContract({ address: getAddress(facts.tipJar), abi: PARTR_ABI.TipJar, functionName: "coordinator" })) as Address) !== ZERO;

  /** Runs `body` and puts the fork back as it was, so each test starts from the kit as the script left it. */
  async function onCopy(body: () => Promise<void>) {
    const snap = await test.snapshot();
    try {
      await body();
    } finally {
      await test.revert({ id: snap });
    }
  }

  /** A transaction from `from`, which anvil impersonates (fork only), paying its gas from the account's own ETH. */
  async function sendAs(from: Address, to: Address, data: Hex, o: { value?: bigint; gas?: bigint } = {}) {
    const tx: Record<string, string> = { from, to, data, value: toHex(o.value ?? 0n) };
    if (o.gas !== undefined) tx.gas = toHex(o.gas);
    const hash = (await test.request({ method: "eth_sendTransaction", params: [tx] } as never)) as Hex;
    return { hash, receipt: await pub.waitForTransactionReceipt({ hash }) };
  }
  /** FORK ONLY, said aloud: the Safe, impersonated, sends one of its own calls. */
  async function asSafe(to: Address, data: Hex, what: string) {
    const safe = getAddress(facts.safe);
    await test.impersonateAccount({ address: safe });
    await test.setBalance({ address: safe, value: 10n ** 18n });
    const { receipt } = await sendAs(safe, to, data);
    expect(receipt.status, `the Safe's ${what} on the fork`).toBe("success");
  }
  /** The page's own way: the call the page built, checked by the page's own check, sent through the page's wallet code. */
  async function pageSends(from: Address, rec: MandateRecord, call: Built, ctx: Context) {
    const hash = await sendOurCall(wallet, rec, from, call, ctx);
    const receipt = await pub.waitForTransactionReceipt({ hash });
    expect(receipt.status, `the page's ${call.name}`).toBe("success");
    return { hash, receipt };
  }
  /** The chain refuses a transaction: the node will not take it, or it is mined and reverts. */
  async function refusedAs(from: Address, to: Address, data: Hex, o: { value?: bigint; gas?: bigint }): Promise<boolean> {
    try {
      return (await sendAs(from, to, data, o)).receipt.status === "reverted";
    } catch {
      return true;
    }
  }
  /** What the jar emitted in a receipt, decoded with its own ABI. */
  const eventsOf = (receipt: { logs: readonly { address: Address; data: Hex; topics: readonly Hex[] }[] }, at: Address, abi: (typeof PARTR_ABI)["TipJar"]) =>
    receipt.logs
      .filter((l) => getAddress(l.address) === at)
      .map((l) => decodeEventLog({ abi, data: l.data, topics: l.topics as [Hex, ...Hex[]] }) as unknown as { eventName: string; args: Record<string, unknown> });
  const timeOf = async (blockNumber: bigint) => (await pub.getBlock({ blockNumber })).timestamp;
  /** FORK ONLY: the yes-to-everyone stand-in, put at an address that held no code (checked above). */
  const putStandIn = () => test.setCode({ address: STAND_IN, bytecode: YES_TO_EVERYONE });

  /** FORK ONLY, said aloud: makes the human check of the pot or of the jar say yes to everyone, and returns the address that check is
   *  at (what the pages' record then names). A kit that names no check yet: the Safe (impersonated) names the stand-in, as the owner's
   *  World action later names the real one. The live kit, which already names its check (setHuman works once, so the Safe cannot name
   *  another): the stand-in's code is put at that check's own address, and the contract goes on naming the address it named. */
  async function everyoneIsHuman(at: Address, abi: Abi, what: string): Promise<Address> {
    const named = async () => getAddress((await pub.readContract({ address: at, abi, functionName: "human" })) as Address);
    let before = await named();
    if (before === ZERO && kitCheck) {
      // the kit's check is named on the pot and not yet here (Ethereum's jar, 2026-12-01). The record holds ONE human check, so the
      // Safe names the same one here, as it would live; the stand-in's code then goes to that address below
      await asSafe(at, encodeFunctionData({ abi, functionName: "setHuman", args: [kitCheck] }), `setHuman on ${what}`);
      before = await named();
      expect(before, `${what} names the kit's check`).toBe(kitCheck);
    }
    if (before === ZERO) {
      await putStandIn();
      await asSafe(at, encodeFunctionData({ abi, functionName: "setHuman", args: [STAND_IN] }), `setHuman on ${what}`);
      expect(await named(), `${what} names the stand-in`).toBe(STAND_IN);
      return STAND_IN;
    }
    expect(await pub.getCode({ address: before }), `the check ${what} names holds code`).toBeDefined();
    expect(await pub.readContract({ address: before, abi: IS_HUMAN_ABI, functionName: "isHuman", args: [SWAPPER] }), "the live check does not know a test wallet").toBe(false);
    await test.setCode({ address: before, bytecode: YES_TO_EVERYONE });
    expect(await pub.readContract({ address: before, abi: IS_HUMAN_ABI, functionName: "isHuman", args: [SWAPPER] }), "the stand-in's code answers at the check's address").toBe(true);
    expect(await named(), `${what} still names the check it named`).toBe(before);
    return before;
  }

  describe("M4a: the record check", () => {
    it("on the real kit every row agrees, the jar's draw read from the jar itself", async () => {
      const s = await check(recordOf({ draw: await drawOnChain() }));
      expect(s.problem, "the chain was read").toBeNull();
      expect(wrongRows(s), s.check.says).toEqual([]);
      expect(s.check.live).toBe(true);
      // a live kit's record names its human check; a kit the fork built names none yet
      expect(s.check.named).toEqual([...(kitCheck ? ["humanCheck"] : []), "pot", "tipJar", ...(facts.floor && facts.floor !== ZERO ? ["floorToDollars"] : [])]);
      // the views the check compared are the kit's own
      expect(getAddress(s.read?.pot?.hook as Address)).toBe(getAddress(facts.hook));
      expect(getAddress(s.read?.pot?.safe as Address)).toBe(getAddress(facts.safe));
      expect(getAddress(s.read?.tipJar?.safe as Address)).toBe(getAddress(facts.safe));
      expect(potSentence(s, recordOf({ draw: await drawOnChain() })).live).toBe(true);
    });

    it("broken once: a record naming the stats helper as the pot fails on the pot's own rows only, and nothing is shown", async () => {
      const rec = recordOf({ draw: await drawOnChain(), pot: getAddress(facts.stats) });
      const s = await check(rec);
      expect(s.problem).toBeNull();
      expect(s.check.live).toBe(false);
      const wrong = wrongRows(s).map((r) => r.name);
      expect(wrong.length, s.check.says).toBeGreaterThan(0);
      expect(wrong.every((n) => n.startsWith("pot")), wrong.join("; ")).toBe(true);
      expect(potSentence(s, rec)).toEqual({ live: false, tone: "warn", words: "These contracts do not match this network's record, so none of them is shown and nothing can be sent to them." });
    });

    it("broken twice: a record whose draw is the opposite of the jar's coordinator fails on that one row", async () => {
      const s = await check(recordOf({ draw: !(await drawOnChain()) }));
      expect(s.problem).toBeNull();
      expect(s.check.live).toBe(false);
      expect(wrongRows(s).map((r) => r.name)).toEqual(["tipJar.coordinator() matches draw"]);
    });
  });

  describe("M4a: HUMAN", () => {
    it("the terms the page shows are the pot's own: rate, caps, held, lowest fee, and the words for them", async () => {
      const block = await headBlock();
      const t = (await potTermsOf(getAddress(facts.pot), key, poolId, null, block, reader)).value;
      const pot = getAddress(facts.pot);
      const read = (functionName: string, args: readonly unknown[]) => pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName, args, blockNumber: block });
      const [rate, cap0, cap1] = (await read("termsOf", [poolId])) as [number, bigint, bigint];
      const [held0, held1] = (await read("potOf", [poolId])) as [bigint, bigint];
      expect({ rateBps: t.rateBps, cap0: t.cap0, cap1: t.cap1, held0: t.held0, held1: t.held1 }).toEqual({ rateBps: Number(rate), cap0, cap1, held0, held1 });
      // the kit's terms (MainnetKit._potTerms): the most the pot allows, and a daily cap on each coin
      expect(t.rateBps).toBe(Number(await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "MAX_RATE_BPS" })));
      expect(t.cap0 > 0n && t.cap1 > 0n, "a daily cap on each coin").toBe(true);
      expect(t.lowestFee, "the pool's lowest fee: its curve's base").toBeGreaterThan(0);
      expect(t.held0 + t.held1, "COLLECT left something in the pot").toBeGreaterThan(0n);
      expect(t.used0 === 0n && t.used1 === 0n, "no account named: nothing used").toBe(true);
      // the words, as numbers again: the rate in percent, the fee in percent, and what comes back as lowest fee x rate
      const words = termsText(t);
      expect(parseUnits(words.rate.replace(/%$/, ""), 2)).toBe(BigInt(t.rateBps));
      expect(parseUnits(words.fee.replace(/%$/, ""), 4)).toBe(BigInt(t.lowestFee));
      expect(parseUnits(words.back.replace(/%$/, ""), 8)).toBe(BigInt(t.lowestFee) * BigInt(t.rateBps));
    });

    it("a wallet no human check has verified is paid nothing back, whether the kit names its check yet or not: the page's read says 0", async () => {
      await onCopy(async () => {
        await test.setBalance({ address: SWAPPER, value: 10n ** 18n });
        // a kit the fork built itself names no check yet; the live kit names its own, and that check does not know this wallet
        if (kitCheck !== null) {
          expect(await pub.readContract({ address: kitCheck, abi: IS_HUMAN_ABI, functionName: "isHuman", args: [SWAPPER] }), "the kit's check on a test wallet").toBe(false);
        }
        const block = await headBlock();
        const now = (await pub.getBlock({ blockNumber: block })).timestamp;
        const amountIn = 10n ** 14n;
        const p = (await previewPotSwap(getAddress(facts.pot), key, true, amountIn, SWAPPER, now + DEADLINE_SECONDS, block, reader)).value;
        expect(p.out, "the pool pays something for 0.0001 of the native coin").toBeGreaterThan(0n);
        expect(p.rebate).toBe(0n);
      });
    });

    it("the page's read of the swap equals what the page's own swap call then pays, out and rebate, exactly (the rebate's differential test)", async () => {
      await onCopy(async () => {
        const checkAt = await everyoneIsHuman(getAddress(facts.pot), PARTR_ABI.HumanRebate, "the pot");
        const rec = recordOf({ draw: await drawOnChain(), humanCheck: checkAt });
        const s = await check(rec);
        expect(wrongRows(s), s.check.says).toEqual([]);
        expect(potSentence(s, rec).live).toBe(true);

        await test.setBalance({ address: SWAPPER, value: 10n ** 18n });
        const pot = getAddress(facts.pot);
        const block = await headBlock();
        const now = (await pub.getBlock({ blockNumber: block })).timestamp;
        const deadline = now + DEADLINE_SECONDS;
        const amountIn = 10n ** 14n; // 0.0001 of the native coin in (currency0), so no approval is needed
        const t = (await potTermsOf(pot, key, poolId, SWAPPER, block, reader)).value;
        const preview = (await previewPotSwap(pot, key, true, amountIn, SWAPPER, deadline, block, reader)).value;

        // what the page's terms say should come back: lowest fee x rate, then the cap left, then what the pot holds
        const byRate = (amountIn * BigInt(t.lowestFee) * BigInt(t.rateBps)) / (1_000_000n * 10_000n);
        const left = capLeft(t.cap0, t.used0);
        const expected = [byRate, left, t.held0].reduce((m, x) => (x < m ? x : m));
        expect(expected, "a rebate is due").toBeGreaterThan(0n);
        expect(preview.rebate).toBe(expected);
        expect(preview.rebate).toBe(
          (await pub.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "rebateOf", args: [key, true, amountIn, SWAPPER], blockNumber: block })) as bigint,
        );

        // the page's own swap call, checked by the page's own check, sent the page's own way
        const call = potSwapCall(rec, key, { zeroForOne: true, amountIn, out: preview.out, deadline }, null);
        expect(call.value).toBe(amountIn);
        const eth0 = (await balanceOf(key.currency0, SWAPPER, block, reader)).value;
        const usd0 = (await balanceOf(key.currency1, SWAPPER, block, reader)).value;
        const potEth0 = await pub.getBalance({ address: pot, blockNumber: block });
        const hash = await sendOurCall(wallet, rec, SWAPPER, call, { partR: s.check });
        const receipt = await pub.waitForTransactionReceipt({ hash });
        expect(receipt.status).toBe("success");
        expect(receipt.blockNumber).toBe(block + 1n);

        const events = receipt.logs
          .filter((l) => getAddress(l.address) === pot)
          .map((l) => decodeEventLog({ abi: PARTR_ABI.HumanRebate, data: l.data, topics: l.topics }) as unknown as { eventName: string; args: Record<string, unknown> });
        const swapped = events.find((e) => e.eventName === "Swapped");
        const rebated = events.find((e) => e.eventName === "Rebated");
        expect(swapped?.args.amountOut, "the pool paid what the page read").toBe(preview.out);
        expect(rebated?.args.amount, "the pot paid back what the page read").toBe(preview.rebate);
        // the call the chain ran is the page's, with the page's minimum (the read's output less half a percent) and deadline
        const sent = await pub.getTransaction({ hash });
        const ran = decodeFunctionData({ abi: PARTR_ABI.HumanRebate, data: sent.input });
        expect(ran.functionName).toBe("swap");
        expect((ran.args as readonly unknown[]).slice(1)).toEqual([true, amountIn, minOutOf(preview.out), deadline]);
        expect(sent.value).toBe(amountIn);

        // and the account's own balances, at the receipt's block
        const eth1 = (await balanceOf(key.currency0, SWAPPER, receipt.blockNumber, reader)).value;
        const usd1 = (await balanceOf(key.currency1, SWAPPER, receipt.blockNumber, reader)).value;
        expect(usd1 - usd0).toBe(preview.out);
        // the pot paid exactly the rebate, in the native coin: nothing else left it
        expect(potEth0 - (await pub.getBalance({ address: pot, blockNumber: receipt.blockNumber }))).toBe(preview.rebate);
        // the swapper, to the wei: amountIn out, the rebate back, gas at its price (the receipt's), and on an OP-stack chain the L1 data
        // fee, which the receipt does not name (anvil 1.8.3) and the chain's own GasPriceOracle prices exactly
        const fee = receipt.gasUsed * receipt.effectiveGasPrice + (await l1FeeOf(hash, receipt.blockNumber));
        expect(eth1, "the swapper's ETH after").toBe(eth0 - amountIn + preview.rebate - fee);

        // the page's next read shows today's rebate as used
        const after = (await potTermsOf(pot, key, poolId, SWAPPER, receipt.blockNumber, reader)).value;
        expect(after.used0).toBe(preview.rebate);
        expect(after.held0).toBe(t.held0 - preview.rebate);
      });
    });
  });

  describe("M4b: DRAW", () => {
    it("where the record's draw is not the jar's, the page shows nothing of the draw and builds no draw call", async () => {
      const draw = await drawOnChain();
      const rec = recordOf({ draw: false });
      const builds: [string, () => Built][] = [
        ["enter", () => buildEnter(rec, null)],
        ["close", () => buildClose(rec, null)],
        ["expire", () => buildExpire(rec, 0n, null)],
        ["tip", () => buildTip(rec, { coin: ZERO, amount: SMALL }, null)],
        ["claim", () => buildClaimPrize(rec, { day: 0n, coin: ZERO, to: TIPPER }, null)],
      ];
      for (const [name, build] of builds) expect(build, `a ${name} on a record with no draw`).toThrow();
      const s = await check(rec);
      expect(s.problem).toBeNull();
      if (draw) {
        // this jar draws: a record saying it does not fails on that one row, and the page says the contracts do not match
        expect(wrongRows(s).map((r) => r.name)).toEqual(["tipJar.coordinator() matches draw"]);
        expect(jarSentence(s, rec)).toEqual({ live: false, tone: "warn", words: "These contracts do not match this network's record, so none of them is shown and nothing can be sent to them." });
      } else {
        // this jar has no draw: the record is right, and the page says the draw does not run here
        expect(wrongRows(s), s.check.says).toEqual([]);
        const words = jarSentence(s, rec);
        expect(words.live).toBe(false);
        expect(words.words.startsWith(`The daily draw does not run on ${rec.chainName}`), words.words).toBe(true);
      }
    });

    it("a whole day as the page runs it: ENTER free, tips, CLOSE only when the jar takes it, EXPIRE, the coordinator's answer, the winner's CLAIM", async (ctx) => {
      if (!(await drawOnChain())) return ctx.skip(); // this fork's jar has no draw: the test above holds the page to that
      await onCopy(async () => {
        const jar = getAddress(facts.tipJar);
        const readJar = <T,>(functionName: string, args: readonly unknown[] = [], blockNumber?: bigint) =>
          pub.readContract({ address: jar, abi: PARTR_ABI.TipJar, functionName, args, blockNumber }) as Promise<T>;
        const drawAt = async (who: Address | null, block: bigint) => (await drawOf(jar, who, block, 7, reader)).value;
        // the page's own constant is the jar's
        expect(ANSWER_WAIT_SECONDS, "the page's answer wait").toBe(await readJar<bigint>("ANSWER_WAIT"));
        for (const who of [...ENTRANTS, TIPPER, SUBSCRIBER]) await test.setBalance({ address: who, value: 10n ** 18n });

        // 1. before these wallets are verified humans (a kit the fork built names no check yet; the live check does not know them):
        //    the page refuses ENTER, and so does the chain. The subscription is the Safe's to name: none on a kit the fork built, the
        //    live one where the Safe has named it.
        const plain = recordOf({ draw: true });
        let block = await headBlock();
        let v = await drawAt(ENTRANTS[0], block);
        const subAtStart = v.subId;
        expect(v.human, "this wallet is not a verified human yet").toBe(false);
        // this test reads whole numbers off the jar, so the day must start with nothing open and no entry of ours
        expect([v.entered, v.open], "the jar as the fork starts: no entry of ours, no tip waiting for a draw").toEqual([false, [0n, 0n]]);
        expect(enterBlocker({ busy: false, account: ENTRANTS[0], human: v.human, entered: v.entered })?.startsWith("Only a verified human")).toBe(true);
        await expect(pub.call({ account: ENTRANTS[0], to: jar, data: buildEnter(plain, null).data })).rejects.toThrow();

        // 2. FORK ONLY: the jar's human check says yes to everyone (the stand-in: named by the Safe, or put at the live check's address)
        const checkAt = await everyoneIsHuman(jar, PARTR_ABI.TipJar, "the jar");
        const rec = recordOf({ draw: true, humanCheck: checkAt });
        const s = await check(rec);
        expect(wrongRows(s), s.check.says).toEqual([]);
        expect(jarSentence(s, rec).live).toBe(true);
        const ctxR: Context = { partR: s.check };

        // 3. ENTER: the page's call carries no value. The same call with 1 wei is refused by the page's own check before any wallet, and
        //    by the chain when sent around the page (enter is not payable).
        const enter = buildEnter(rec, null);
        expect(enter.value).toBe(0n);
        await expect(sendOurCall(wallet, rec, ENTRANTS[1], { ...enter, value: 1n }, ctxR)).rejects.toThrow(/carries no value/);
        const gas = await pub.estimateGas({ account: ENTRANTS[1], to: jar, data: enter.data });
        expect(await refusedAs(ENTRANTS[1], jar, enter.data, { value: 1n, gas }), "the chain took ENTER with 1 wei").toBe(true);
        block = await headBlock();
        const day = (await drawAt(null, block)).today;
        expect(await readJar<boolean>("entered", [day, ENTRANTS[1]], block), "a refused ENTER entered nobody").toBe(false);
        for (const [n, who] of ENTRANTS.entries()) {
          const { receipt } = await pageSends(who, rec, buildEnter(rec, null), ctxR);
          const ev = eventsOf(receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Entered");
          expect(ev?.args, `${who} entered`).toEqual({ day, who, n: BigInt(n) });
        }
        block = await headBlock();
        v = await drawAt(ENTRANTS[0], block);
        expect([v.entered, v.days[0].day, v.days[0].entries]).toEqual([true, day, ENTRANTS.length]);
        expect(enterBlocker({ busy: false, account: ENTRANTS[0], human: v.human, entered: v.entered })?.startsWith("You are in today's draw")).toBe(true);
        await expect(pub.call({ account: ENTRANTS[0], to: jar, data: enter.data }), "a second entry the same day").rejects.toThrow();

        // 4. TIPS: ETH as the page sends it; and dollars the tipper bought from the kit's pool through the page's own swap
        const usd = v.coins.find((c) => c !== ZERO) as Address;
        expect(v.coins, "the prize coins are the network's own coin and the pool's dollar").toEqual([ZERO, key.currency1]);
        const jarEth0 = (await balanceOf(ZERO, jar, block, reader)).value;
        const jarUsd0 = (await balanceOf(usd, jar, block, reader)).value;
        const tipEth = buildTip(rec, { coin: ZERO, amount: SMALL }, null);
        expect(tipEth.value, "an ETH tip carries exactly its amount").toBe(SMALL);
        const t1 = await pageSends(TIPPER, rec, tipEth, ctxR);
        expect(eventsOf(t1.receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Tipped")?.args.amount).toBe(SMALL);

        block = await headBlock();
        const deadline = (await timeOf(block)) + DEADLINE_SECONDS;
        const quote = (await previewPotSwap(getAddress(facts.pot), key, true, SMALL, TIPPER, deadline, block, reader)).value;
        const usdBefore = (await balanceOf(usd, TIPPER, block, reader)).value;
        const bought = await pageSends(TIPPER, rec, potSwapCall(rec, key, { zeroForOne: true, amountIn: SMALL, out: quote.out, deadline }, null), ctxR);
        const got = (await balanceOf(usd, TIPPER, bought.receipt.blockNumber, reader)).value - usdBefore;
        expect(got, "the tipper got what the page's read said").toBe(quote.out);
        const approval = tipApproval(rec, usd, got, null);
        await pageSends(TIPPER, rec, approval.call, { partR: s.check, spender: "tipJar", forCall: approval.forCall });
        const t2 = await pageSends(TIPPER, rec, approval.forCall, ctxR);
        expect(eventsOf(t2.receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Tipped")?.args.amount).toBe(got);

        block = t2.receipt.blockNumber;
        v = await drawAt(TIPPER, block);
        expect(v.open, "the next prize, coin by coin").toEqual([SMALL, got]);
        expect((await balanceOf(ZERO, jar, block, reader)).value - jarEth0).toBe(SMALL);
        expect((await balanceOf(usd, jar, block, reader)).value - jarUsd0).toBe(got);

        // 5. CLOSE: not while the day runs, and, where the jar names no subscription yet, not until it does. canClose says no exactly
        //    when the jar would refuse.
        const close = buildClose(rec, null);
        expect(canClose(v), "the day is not over").toBe(false);
        await expect(pub.call({ account: TIPPER, to: jar, data: close.data })).rejects.toThrow();
        await test.setNextBlockTimestamp({ timestamp: (day + 1n) * DAY });
        await test.mine({ blocks: 1 });
        block = await headBlock();
        v = await drawAt(TIPPER, block);
        expect([v.today, v.next.any, v.next.day, v.subId]).toEqual([day + 1n, true, day, subAtStart]);
        const vrf = getAddress(await readJar<Address>("coordinator"));
        let subId = subAtStart;
        if (subAtStart === 0n) {
          // a kit the fork built: the Safe has named no subscription yet, so CLOSE is refused by the page and by the chain
          expect(canClose(v), "the day is over, but no subscription").toBe(false);
          await expect(pub.call({ account: TIPPER, to: jar, data: close.data })).rejects.toThrow();

          // FORK ONLY: a subscription made the way the Safe makes it: created by an account, the jar its consumer, named by the Safe
          const made = await sendAs(SUBSCRIBER, vrf, encodeFunctionData({ abi: VRF_ABI, functionName: "createSubscription" }));
          const createdLog = made.receipt.logs
            .filter((l) => getAddress(l.address) === vrf)
            .map((l) => {
              try {
                return decodeEventLog({ abi: VRF_ABI, data: l.data, topics: l.topics });
              } catch {
                return null;
              }
            })
            .find((e) => e?.eventName === "SubscriptionCreated");
          subId = (createdLog?.args as { subId: bigint }).subId;
          expect((await sendAs(SUBSCRIBER, vrf, encodeFunctionData({ abi: VRF_ABI, functionName: "addConsumer", args: [subId, jar] }))).receipt.status).toBe("success");
          await asSafe(jar, encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "setSubscription", args: [subId, true] }), "setSubscription on the jar");
          block = await headBlock();
          v = await drawAt(TIPPER, block);
        }
        // the live kit: the subscription the Safe named is the one the jar asks through
        expect(v.subId).toBe(subId);
        expect(canClose(v), "the day is over and there is a subscription").toBe(true);

        const closed = await pageSends(TIPPER, rec, close, ctxR);
        const asked = eventsOf(closed.receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Asked")?.args as { day: bigint; requestId: bigint; entries: bigint };
        expect([asked.day, asked.entries]).toEqual([day, BigInt(ENTRANTS.length)]);
        expect(await pub.readContract({ address: vrf, abi: VRF_ABI, functionName: "pendingRequestExists", args: [subId] }), "the coordinator holds the request").toBe(true);
        block = closed.receipt.blockNumber;
        v = await drawAt(TIPPER, block);
        let d = v.days.find((x) => x.day === day);
        expect(d?.state).toBe("Asked");
        expect(d?.requestId).toBe(asked.requestId);
        expect(d?.prizes.map((p) => [p.coin, p.amount])).toEqual([
          [ZERO, SMALL],
          [usd, got],
        ]);
        expect(v.open, "every tip became the prize").toEqual([0n, 0n]);
        expect(canClose(v), "nothing left to close").toBe(false);
        expect(stateWords(d!, v.today, TIPPER)).toBe("closed, waiting for Chainlink VRF's answer");
        expect(canExpire(d!, await timeOf(block)), "just asked").toBe(false);
        await expect(pub.call({ account: TIPPER, to: jar, data: buildExpire(rec, day, null).data })).rejects.toThrow();

        // 6. EXPIRE, on a copy: no answer within the wait, and the prize goes back to the next draw
        await onCopy(async () => {
          await test.setNextBlockTimestamp({ timestamp: d!.askedAt + ANSWER_WAIT_SECONDS });
          await test.mine({ blocks: 1 });
          const b = await headBlock();
          const w = await drawAt(TIPPER, b);
          const dd = w.days.find((x) => x.day === day)!;
          expect(canExpire(dd, await timeOf(b)), "the wait is over").toBe(true);
          const ex = await pageSends(TIPPER, rec, buildExpire(rec, day, null), ctxR);
          const lapsed = eventsOf(ex.receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Lapsed")?.args;
          expect(lapsed).toEqual({ day, why: Number(await readJar<number>("NO_ANSWER")) });
          const after = await drawAt(TIPPER, ex.receipt.blockNumber);
          expect(after.days.find((x) => x.day === day)?.state).toBe("Lapsed");
          expect(after.open, "the prize is the next draw's again").toEqual([SMALL, got]);
        });

        // 7. THE ANSWER, from the real coordinator's address (FORK ONLY). A fork cannot make Chainlink's proof (it needs the oracle's
        //    secret key), so the call the coordinator makes after checking it is made from its address; test/fork/Draw.fork.t.sol does
        //    the same and also proves the 100,000 gas the coordinator forwards.
        const word = BigInt(keccak256(toHex("mandate-pages-fork-word")));
        await test.setBalance({ address: vrf, value: (await pub.getBalance({ address: vrf })) + 10n ** 18n });
        const answered = await sendAs(vrf, jar, encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "rawFulfillRandomWords", args: [asked.requestId, [word]] }));
        expect(answered.receipt.status).toBe("success");
        block = answered.receipt.blockNumber;
        const entrant = getAddress(await readJar<Address>("entrantOf", [day, word % BigInt(ENTRANTS.length)], block));
        v = await drawAt(entrant, block);
        d = v.days.find((x) => x.day === day);
        expect(d?.state).toBe("Won");
        expect(d?.winner, "the winner is the entrant at word mod entries").toBe(entrant);
        expect(ENTRANTS).toContain(entrant);
        const winner = entrant;
        const loser = ENTRANTS.find((x) => x !== winner) as Address;
        expect(stateWords(d!, v.today, winner)).toBe("won by you");
        expect(stateWords(d!, v.today, loser)).toBe(`won by ${winner}`);
        expect(claimable(d!, loser), "nothing for the other entrant").toEqual([]);
        const prizes = claimable(d!, winner);
        expect(prizes.map((p) => [p.coin, p.amount])).toEqual([
          [ZERO, SMALL],
          [usd, got],
        ]);

        // 8. CLAIM: the winner takes each prize to their own wallet, exactly what the page showed, once
        for (const p of prizes) {
          const who0 = (await balanceOf(p.coin, winner, block, reader)).value;
          const jar0 = (await balanceOf(p.coin, jar, block, reader)).value;
          const call = buildClaimPrize(rec, { day, coin: p.coin, to: winner }, null);
          const { hash, receipt } = await pageSends(winner, rec, call, ctxR);
          const ev = eventsOf(receipt, jar, PARTR_ABI.TipJar).find((e) => e.eventName === "Claimed")?.args;
          expect(ev).toEqual({ day, coin: p.coin, to: winner, amount: p.amount });
          block = receipt.blockNumber;
          const who1 = (await balanceOf(p.coin, winner, block, reader)).value;
          expect(jar0 - (await balanceOf(p.coin, jar, block, reader)).value, "the jar paid exactly the prize").toBe(p.amount);
          const fee = p.coin === ZERO ? receipt.gasUsed * receipt.effectiveGasPrice + (await l1FeeOf(hash, block)) : 0n;
          expect(who1, "the winner's balance, to the smallest unit").toBe(who0 + p.amount - fee);
        }
        v = await drawAt(winner, block);
        d = v.days.find((x) => x.day === day);
        expect(d?.prizes.every((p) => p.claimed)).toBe(true);
        expect(claimable(d!, winner), "nothing left to claim").toEqual([]);
        await expect(pub.call({ account: winner, to: jar, data: buildClaimPrize(rec, { day, coin: ZERO, to: winner }, null).data })).rejects.toThrow();
      });
    });
  });
});
