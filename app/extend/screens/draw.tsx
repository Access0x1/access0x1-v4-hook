"use client";

// THE DAILY DRAW PAGE, ON ETHEREUM (plan 13 part M3b; plan 08 R4 gate G-D4): the tip jar's daily draw. Chainlink VRF v2.5 has no Unichain
// network, so the jar lives on Ethereum (chain 1) and this page reads deployment.json's "draw" record, never the Unichain Sepolia record. A
// verified human enters once a UTC day, free of any coin; anyone tips a prize coin into the next prize; when a day is over anyone closes it
// (every tip not yet won becomes its prize and Chainlink VRF is asked for one word, which picks the winner among that day's entrants); a day
// whose answer has not come within three days anyone may expire, and its prize goes back to the next draw; the winner claims each prize
// coin to their own wallet. Nothing of the jar is shown or pressable until the jar was checked on Ethereum at one block (use-partr.ts
// useDrawCheck) AND its human check and VRF subscription are both set, read from the jar itself (human(), subId()); until then the page
// names what is left, each with its address. Every read goes through Ethereum's own client (lens.drawClient), every call through
// extend/calls.ts assertDrawCall, and every send asks the wallet to switch to Ethereum first, then reads human() and subId() again through
// the wallet's own network (wallet.ts). A wallet the jar does not count as human sees the human step for Ethereum (components/world-verify.tsx,
// given the draw record).

import { useEffect, useRef, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { buildApprove, buildClaimPrize, buildClose, buildDrawApprove, buildEnter, buildExpire, buildTip, builderCode, drawNotOpen, type Built, type DrawContext } from "../calls";
import { DRAW_KIT, DRAW_NETWORK, draw, type DrawRecord, type MandateRecord } from "../deployment";
import { allowanceOf, balanceOf, drawClient, drawOf, head, isNative, receiptOf, tokenOf, type DrawDay, type DrawPrize, type DrawView, type Reader, type Reading } from "../lens";
import { formatUnitsExact, parseUnitsExact } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, useDrawCheck, type DrawState, type PartRState } from "../use-partr";
import { sendDrawCall, walletOrError, type Eip1193 } from "../wallet";
import { claimKey, RECEIPT_AGAIN_MS, UNLOCK_WORDS, WorldVerify } from "../components/world-verify";
import { PageFrame, Source, WalletLine } from "../components/frame";

/** What a person pays on Ethereum, said once, before the open page's first button. No gas figure (re-review of G-D4, 2026-11-24): the
 *  fork's figures were execution only, with no 21000 base, no calldata and warm state, so a real transaction always costs more; the wallet
 *  shows the real fee before anyone confirms. */
export const DRAW_GAS_WORDS =
  "Each step here (claiming the badge, approving a token to the jar, tipping, entering, closing a day, claiming a prize, expiring a day) is a real transaction on Ethereum, paid in real ETH: your wallet shows its network fee before you confirm.";

/** How much ETH the owner's live send puts into the VRF subscription: FUND_WEI, his number (script/mainnet.sh), with no default. */
export const DRAW_FUND_WORDS = "an amount the owner sets, never under the least one answer costs, read from the coordinator; no amount is stated in the record or the plan yet";

/** The draw's randomness, in words: a subscription NAMED on the jar (subId), which is not a claim that it holds enough to pay. */
export const randomnessWords = (subId: bigint): string =>
  subId !== 0n ? `a subscription is named: Chainlink VRF subscription ${subId.toString()}` : "no subscription is named yet: no day can close until the Safe names the Chainlink VRF subscription";

/** TipJar.ANSWER_WAIT: three days, in seconds. */
export const ANSWER_WAIT_SECONDS = 259_200n;
const DAY_MS = 86_400_000;

type Coin = { symbol: string; decimals: number };
export type Reads = {
  draw: Reading<DrawView>;
  /** the head block's time, for whether an asked day may be expired */
  now: bigint;
  coins: Coin[];
  /** per prize coin, in the order of draw.coins; null with no wallet, and an allowance null for the network's own coin */
  balances: (bigint | null)[];
  allowances: (bigint | null)[];
};

const same = (a: string | null | undefined, b: string | null | undefined): boolean => !!a && !!b && a.toLowerCase() === b.toLowerCase();
const ZERO = "0x0000000000000000000000000000000000000000";

/** The Safe's one batch, only the calls still left, in script/EthereumDraw.s.sol safeCalls' order: the issuer's role on the badges, the jar's
 *  setHuman, the jar's setSubscription, the pot's setHuman. `fromOwner`: the subscription is the one the owner's live send creates first. */
function safeBatch(rec: DrawRecord, j: { safe: Address; coordinator: Address }, humanLeft: boolean, subLeft: boolean, fromOwner: boolean): string {
  const calls = [
    ...(humanLeft
      ? [`grant the issuer ${DRAW_KIT.issuer} its role on the badges${rec.badges ? ` ${rec.badges}` : ""} (grantRole)`, `the jar's setHuman naming the check${rec.humanCheck ? ` ${rec.humanCheck}` : ""}`]
      : []),
    ...(subLeft ? [fromOwner ? "the jar's setSubscription naming that subscription" : `the jar's setSubscription naming the owner's subscription on Chainlink VRF's coordinator ${j.coordinator}`] : []),
    ...(humanLeft ? [`the pot ${DRAW_KIT.pot}'s setHuman naming the same check`] : []),
  ];
  const list = calls.length > 1 ? `${calls.slice(0, -1).join(", ")}, and ${calls.at(-1)}` : calls[0];
  return `the Safe ${j.safe} signs one batch of ${calls.length} call${calls.length === 1 ? "" : "s"}: ${list}`;
}

/** The page's own sentence: no jar, no draw, not read, checking, a mismatch, being set up (the jar names a check the record does not name
 *  yet, between G-D5's Safe batch and its read-back), what is left (every step, each with the addresses there are), or open. */
export function drawSentence(s: DrawState, rec: DrawRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  const where = rec.chainName;
  if (!rec.tipJar) return { live: false, tone: "info", words: `Not on ${where} yet: the draw record names no tip jar, so there is nothing to press here.` };
  if (!rec.tipJar.draw) return { live: false, tone: "info", words: `The daily draw does not run on ${where}: the record's jar has no draw.` };
  if (s.problem) return { live: false, tone: "warn", words: `${where} was not read (${s.problem}), so none of this is shown. Load the page again.` };
  if (s.checking || !s.read) return { live: false, tone: "info", words: `Checking the jar on ${where} before anything is shown…` };
  if (!s.check.live || !s.read.jar) return { live: false, tone: "warn", words: `The jar on ${where} does not match the draw record, so nothing of it is shown and nothing can be sent to it.` };
  const j = s.read.jar;
  const subLeft = j.subId === 0n;
  if (s.check.settingUp) {
    // the jar names the check, so the owner's sends and the Safe's batch went through; what is left is the site's record (and, if the jar
    // names no subscription, the Safe's setSubscription first)
    const rest = "its draw record names the badges and the check, read back from the chain, and the site is published with it";
    const left = subLeft ? `what is left: ${safeBatch(rec, j, false, true, false)}; then the site's: ${rest}` : `so the owner's sends and the Safe's batch are done; what is left is the site's: ${rest}`;
    return {
      live: false,
      tone: "info",
      words: `The daily draw on ${where} is being set up. Read at block ${s.block?.toString()}: the jar ${rec.tipJar.address} names the human check ${j.human} and ${randomnessWords(j.subId)}, ${left}. Nothing of the draw is shown or sent until then.`,
    };
  }
  const humanLeft = same(j.human, ZERO);
  if (humanLeft || subLeft) {
    // no check in the record: the owner's live send is left too (G-D5: the badges, the check, and, unless the jar names one already, the
    // subscription created, funded and given the jar as its consumer); a record that names the check was read back after those sends
    const owner = !subLeft
      ? `first the owner's live send deploys the badges and the human check (the jar already names its randomness: ${randomnessWords(j.subId)})`
      : `first the owner's live send deploys the badges and the human check, creates a Chainlink VRF subscription on the coordinator ${j.coordinator}, funds it with ETH (${DRAW_FUND_WORDS}) and adds the jar as its consumer (addConsumer)`;
    // G-D5's order: the owner's live send, the Safe's batch, then the site's own step (the record read back, then one access-com deploy)
    const what =
      rec.humanCheck === null
        ? `${owner}; then ${safeBatch(rec, j, humanLeft, subLeft, true)}; then the site's: its draw record names the badges and the check, read back from the chain, and the site is published with it`
        : safeBatch(rec, j, humanLeft, subLeft, false);
    return {
      live: false,
      tone: "info",
      words: `${drawNotOpen(where)} Read at block ${s.block?.toString()} from the jar ${rec.tipJar.address}, what is left: ${what}. Nothing can be entered, tipped, closed or claimed until every step above is done.`,
    };
  }
  return { live: true, tone: "info", words: `Checked on ${where} at block ${s.block?.toString()}: the jar is the one the record names, and its human check and its VRF subscription are set.` };
}

/** A day number (UTC days since 1970) as its date. */
export const dayDate = (day: bigint): string => new Date(Number(day) * DAY_MS).toISOString().slice(0, 10);

/** Where a day stands, in words. */
export function stateWords(d: DrawDay, today: bigint, account: string | null): string {
  if (d.state === "Open") {
    if (d.day >= today) return "taking entries";
    return d.entries > 0 ? "over, waiting to be closed" : "nobody entered";
  }
  if (d.state === "Asked") return "closed, waiting for Chainlink VRF's answer";
  if (d.state === "Won") return same(d.winner, account) ? "won by you" : `won by ${d.winner}`;
  return "ended with no winner";
}

/** CLOSE can be pressed only when there is a day with entries that is over, and the Safe has set the VRF subscription (TipJar.close). */
export const canClose = (v: Pick<DrawView, "next" | "today" | "subId">): boolean => v.next.any && v.next.day < v.today && v.subId !== 0n;

/** EXPIRE can be pressed only for an asked day whose answer has not come within three days of asking (TipJar.expire). */
export const canExpire = (d: DrawDay, now: bigint): boolean => d.state === "Asked" && now >= d.askedAt + ANSWER_WAIT_SECONDS;

/** What the connected wallet may claim of a day: only the winner, only a prize coin with something in it, only once (TipJar.claim). */
export function claimable(d: DrawDay, account: string | null): DrawPrize[] {
  if (d.state !== "Won" || !same(d.winner, account)) return [];
  return d.prizes.filter((p) => p.amount > 0n && !p.claimed);
}

/** Why Enter cannot be pressed, the first missing thing only; null when it can (or a request is open). */
export function enterBlocker(s: { busy: boolean; account: string | null; human: boolean | null; entered: boolean | null }): string | null {
  if (s.busy) return null;
  if (!s.account) return "Connect your wallet first (step 2).";
  if (s.human === null || s.entered === null) return "Reading your wallet…";
  if (!s.human) return "Only a verified human can enter: verify with World ID just above, once, with this wallet.";
  if (s.entered) return "You are in today's draw. You can enter again tomorrow (a new UTC day).";
  return null;
}

/** The approval a tip in a token needs, and the tip it is checked against: exactly the amount the tip takes, to the draw record's jar. */
export function drawTipApproval(rec: DrawRecord, coin: Address, amount: bigint, code: string | null): { call: Built; forCall: Built } {
  return { call: buildDrawApprove(rec, coin, amount, code), forCall: buildTip(rec, { coin, amount }, code) };
}

/** A jar send the page made, and where it stands. Only two things end a send the page has not seen land (fifth review of G-D4, 2026-11-24,
 *  the owner's lead, after four rounds of inference each opened a new hole): a final receipt for its own hash ("success" or "reverted"),
 *  or the person's own word after checking their wallet ("dropped"). Nothing is inferred from the account's nonce or the jar's state:
 *  anyone can tip, close or expire, and a private relay's send has no answer by hash and no honest "pending" count. */
export type Sent = {
  hash: Hex;
  call: Built;
  result: "waiting" | "success" | "reverted" | "unknown" | "dropped";
  block?: bigint;
  /** kept from before this page was loaded (a reload, or a return to the page): no watch of this page saw it */
  back?: true;
  /** Check again found nothing: the head block it read first, and that block's time */
  seen?: { block: bigint; at: bigint };
};

/** A send whose hash has no final receipt yet, and that the person has not unlocked: it may still land, so nothing else is sent. */
export const unresolved = (s: Sent | null): boolean => s !== null && (s.result === "waiting" || s.result === "unknown");

/** A send kept for one wallet until it resolves: its hash, its call, and its block when one is known. */
export type KeptSend = { hash: Hex; call: Built; block?: bigint };
export type SendStore = { get(key: string): KeptSend | undefined; set(key: string, s: KeptSend): void; delete(key: string): unknown };
type KeyValue = { getItem(key: string): string | null; setItem(key: string, value: string): void };
const SENDS_KEY = "hook.drawSends";
const HASH_RE = /^0x[0-9a-fA-F]{64}$/;

/** The page's unresolved sends, one per wallet (claimKey: chain and account), in memory and mirrored into `storage` (sessionStorage in the
 *  page) as the badge panel's claimStore is: a send outlives a reload or a return to the page (sixth review of G-D4, 2026-11-24), and a
 *  storage that is missing, blocked or broken changes nothing but that. */
export function sendStore(storage: () => KeyValue | null | undefined = () => null): SendStore {
  const mem = new Map<string, KeptSend>();
  let loaded = false;
  const box = (): KeyValue | null => {
    try {
      return storage() ?? null;
    } catch {
      return null;
    }
  };
  const load = () => {
    if (loaded) return;
    loaded = true;
    try {
      const raw = box()?.getItem(SENDS_KEY);
      const all = raw ? (JSON.parse(raw) as Record<string, { hash?: unknown; call?: Record<string, unknown>; block?: unknown }>) : {};
      for (const [k, s] of Object.entries(all ?? {})) {
        const call = s?.call;
        if (!s || typeof s.hash !== "string" || !HASH_RE.test(s.hash) || !call || typeof call.name !== "string" || typeof call.to !== "string" || typeof call.data !== "string" || mem.has(k)) continue;
        const built = { name: call.name, to: call.to, data: call.data, value: BigInt(String(call.value ?? "0")), suffix: typeof call.suffix === "string" ? call.suffix : null, words: typeof call.words === "string" ? call.words : "" } as Built;
        mem.set(k, { hash: s.hash as Hex, call: built, ...(typeof s.block === "string" ? { block: BigInt(s.block) } : {}) });
      }
    } catch {
      // a convenience only
    }
  };
  const save = () => {
    try {
      const out = Object.fromEntries([...mem].map(([k, s]) => [k, { hash: s.hash, call: { ...s.call, value: s.call.value.toString() }, ...(s.block === undefined ? {} : { block: s.block.toString() }) }]));
      box()?.setItem(SENDS_KEY, JSON.stringify(out));
    } catch {
      // a convenience only
    }
  };
  return {
    get(key) {
      load();
      return mem.get(key);
    },
    set(key, s) {
      load();
      mem.set(key, s);
      save();
    },
    delete(key) {
      load();
      const had = mem.delete(key);
      save();
      return had;
    },
  };
}

/** The page's one store of unresolved sends: it outlives every DrawPage, and through sessionStorage a reload. */
export const DRAW_SENDS = sendStore(() => (typeof sessionStorage === "undefined" ? null : sessionStorage));

/** A block's time as the person reads it, in UTC. */
const timeOf = (at: bigint): string => `${new Date(Number(at) * 1000).toISOString().slice(11, 16)} UTC`;

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/** The watch after a send: the hash's receipt every 2 seconds, `tries` times. A failed read is not an answer: the watch goes on (as the
 *  badge panel's claim does). No receipt by the end is "unknown", which offers Check again and the unlock; it never stays "waiting". */
export async function watchSent(first: Sent, c: Reader = drawClient(), o: { wait?: (ms: number) => Promise<void>; tries?: number } = {}): Promise<Sent> {
  const wait = o.wait ?? sleep;
  for (let i = 0; i < (o.tries ?? 60); i++) {
    await wait(2000);
    let r: Awaited<ReturnType<typeof receiptOf>> = null;
    try {
      r = await receiptOf(first.hash, c);
    } catch {
      continue;
    }
    if (r) return { ...first, result: r.status, block: r.block };
  }
  return { ...first, result: "unknown" };
}

/** "Check again": the same hash's receipt through Ethereum's client, and when there is none, read once more RECEIPT_AGAIN_MS later before it
 *  is said as not seen (a lagging backend never hides a mined send). A final receipt resolves the send; none keeps it locked, however many
 *  times it is pressed. The page reads the jar after it. */
export async function recheckSent(s: Sent, c: Reader = drawClient(), o: { wait?: (ms: number) => Promise<void> } = {}): Promise<Sent> {
  let r = await receiptOf(s.hash, c);
  if (!r) {
    await (o.wait ?? sleep)(RECEIPT_AGAIN_MS);
    r = await receiptOf(s.hash, c);
  }
  return r ? { ...s, result: r.status, block: r.block } : s;
}

/** "Unlock: I checked my wallet": the receipt is read first, twice as Check again reads it, so a send that landed is said as done (or
 *  refused); with none, or a failed read, the lock opens on the person's word, in words that claim neither done nor failed. The page then
 *  reads the jar (and the wallet's human check in it) and shows what it finds. */
export async function releaseSent(s: Sent, c: Reader = drawClient(), o: { wait?: (ms: number) => Promise<void> } = {}): Promise<Sent> {
  try {
    const now = await recheckSent(s, c, o);
    if (!unresolved(now)) return now;
  } catch {
    // not read: the person's word still opens the lock, in words that say nothing about the send failing
  }
  return { ...s, result: "dropped" };
}

/** Every jar send of this page, real ETH on Ethereum: refused, with the wallet never asked, while the last send is unresolved. */
export async function drawSend(o: { pending: Sent | null; provider: Eip1193; rec: DrawRecord; account: Address; call: Built; ctx: DrawContext }): Promise<Hex> {
  if (unresolved(o.pending)) throw new Error(`Your last send ${o.pending?.hash} has not been seen on Ethereum yet: nothing else is sent until it lands or is refused. Press Check again, or Unlock: I checked my wallet.`);
  return sendDrawCall(o.provider, o.rec, o.account, o.call, o.ctx);
}

/** A send of the page, from the button to the watch's end: `onSent` gets the hash the moment the wallet returns it, before any read, so the
 *  lock is on before the watch begins. */
export async function sendWatched(
  o: { pending: Sent | null; provider: Eip1193; rec: DrawRecord; account: Address; call: Built; ctx: DrawContext; reader: Reader; onSent: (s: Sent) => void; watch?: { wait?: (ms: number) => Promise<void>; tries?: number } },
): Promise<Sent> {
  const hash = await drawSend(o);
  const first: Sent = { hash, call: o.call, result: "waiting" };
  o.onSent(first);
  return watchSent(first, o.reader, o.watch);
}

const CALL_WORDS: Partial<Record<Built["name"], string>> = { approve: "Approval", tip: "Tip", enter: "Entry", close: "Close", expire: "Expire", claimPrize: "Claim" };

/** The last send's line: its hash and link, and while it is not seen, Check again and Unlock: I checked my wallet (never a resend). */
export function SentLine({ sent, checkAgain, unlock, busy }: { sent: Sent; checkAgain: () => void; unlock: () => void; busy: boolean }) {
  return (
    <>
      <p role="status">
        {CALL_WORDS[sent.call.name] ?? sent.call.name} <code>{sent.hash}</code>:{" "}
        {sent.result === "waiting" && "sent, waiting for the network…"}
        {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
        {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing moved except the network fee.`}
        {sent.result === "unknown" &&
          `${sent.seen ? `Still not seen at block ${sent.seen.block.toString()}, ${timeOf(sent.seen.at)}.` : sent.back ? "sent from this page before and not seen yet." : "not seen yet after two minutes."} It may still land, so nothing else can be sent from this page until it resolves.`}
        {sent.result === "dropped" && "unlocked on your word that you checked your wallet: the page lets you send again, and the jar above shows what landed."}{" "}
        <a href={`${DRAW_NETWORK.explorer}/tx/${sent.hash}`} target="_blank" rel="noreferrer">
          Open it on Etherscan
        </a>
        .
      </p>
      {sent.result === "unknown" && (
        <>
          <button type="button" onClick={checkAgain} disabled={busy}>
            Check again
          </button>
          <button type="button" onClick={unlock} disabled={busy}>
            Unlock: I checked my wallet
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
    </>
  );
}

/** The draw, the prize coins' names and, with a wallet, what it holds of each and has approved to the jar, at one block of Ethereum (never
 *  older than `atLeast`), all through the one reader given. */
export async function readDraw(jar: Address, who: Address | null, atLeast: bigint, c: Reader = drawClient()): Promise<Reads> {
  const h = (await head(c)).value;
  const block = h.number > atLeast ? h.number : atLeast;
  const d = await drawOf(jar, who, block, 7, c);
  const list = d.value.coins;
  const [coins, balances, allowances] = await Promise.all([
    Promise.all(list.map(async (x) => (await tokenOf(x, block, c, DRAW_NETWORK.nativeCurrency)).value)),
    Promise.all(list.map(async (x) => (who ? (await balanceOf(x, who, block, c)).value : null))),
    Promise.all(list.map(async (x) => (who && !isNative(x) ? (await allowanceOf(x, who, jar, block, c)).value : null))),
  ]);
  return { draw: d, now: h.timestamp, coins, balances, allowances };
}

// The Unichain-Sepolia-shaped record's jar sentence and tip approval. No page uses them since the draw moved to Ethereum: the kit's fork test
// (tests/partr.fork.test.ts M4b) still holds a Mandate record's jar to them, until the fork check of this page on Ethereum takes its place.
export function jarSentence(s: PartRState, rec: MandateRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  if (rec.tipJar === null) return { live: false, tone: "info", words: `Not on ${rec.chainName} yet: this network's record names no tip jar, so there is nothing to press here.` };
  const c = partRSentence(s, rec.chainName);
  if (!c.live) return c;
  if (!rec.tipJar.draw) return { live: false, tone: "info", words: `The daily draw does not run on ${rec.chainName}: the record's jar has no draw. A donation to a pool's providers still goes through the pool page.` };
  return c;
}
export function tipApproval(rec: MandateRecord, coin: Address, amount: bigint, code: string | null): { call: Built; forCall: Built } {
  return { call: buildApprove(rec, coin, amount, code, "tipJar"), forCall: buildTip(rec, { coin, amount }, code) };
}

/** Step 2: who may enter. While the jar does not count the wallet, World's Verify (in its panel) is the one primary action and Enter is
 *  not; once it counts, Enter is. */
export function EnterPanel({
  rec,
  on,
  account,
  connect,
  v,
  busy,
  phase,
  enter,
  onDone,
  locked = false,
}: {
  rec: DrawRecord;
  on: boolean;
  account: string | null;
  connect: () => void;
  v: Pick<DrawView, "human" | "entered"> | null;
  busy: boolean;
  phase: Phase;
  enter: () => void;
  onDone: () => void;
  /** the page's last send is not seen yet: Enter waits for it */
  locked?: boolean;
}) {
  const blocker = enterBlocker({ busy, account, human: v?.human ?? null, entered: v?.entered ?? null });
  const canEnter = on && !!v && blocker === null && !busy;
  // the human step: a wallet the jar does not count as human, read live from the jar
  const needsHuman = on && !!account && v !== null && v.human === false;
  return (
    <div className="panel stack">
      <h2>2. Enter today</h2>
      <WalletLine account={account} chainName={rec.chainName} live={on} connect={connect} />
      {v && v.human !== null && (
        <dl className="facts">
          <dt>Verified human, by the jar&apos;s check</dt>
          <dd>{v.human ? "yes" : "not yet"}</dd>
          <dt>In today&apos;s draw</dt>
          <dd>{v.entered ? "yes" : "not yet"}</dd>
        </dl>
      )}
      {needsHuman && <WorldVerify rec={rec} account={account} connect={connect} onDone={onDone} />}
      {/* the one primary action is Verify while the wallet is not counted, Enter once it is */}
      <button type="button" data-primary={needsHuman ? undefined : "true"} onClick={enter} disabled={!canEnter || locked} aria-busy={busy}>
        {busyLabel(phase) ?? "Enter today's draw"}
      </button>
      {blocker && <p className="hint">{blocker}</p>}
    </div>
  );
}

/** `given`: a check already made (a test, or a snapshot of a fork); without it the page checks the jar on Ethereum itself. */
export function DrawPage({ rec = draw, given }: { rec?: DrawRecord; given?: DrawState }) {
  const dc = useDrawCheck(rec, given);
  const sentence = drawSentence(dc, rec);
  // open only with the jar checked on Ethereum AND its human check and VRF subscription both set (read from the jar, not the record)
  const on = sentence.live && dc.check.ready && rec.tipJar !== null && rec.tipJar.draw;
  const jar = rec.tipJar?.address as Address;
  const eth = drawClient();
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [reads, setReads] = useState<Reads | null>(null);
  const [coinAt, setCoinAt] = useState(0);
  const [amount, setAmount] = useState("");
  const [sent, setSentState] = useState<Sent | null>(null);
  // the last send, also kept in a ref so a send started from an older render still sees it
  const last = useRef<Sent | null>(null);
  // the page's wallet NOW, read at once by a flow that started for another one (a switch mid-flow never mixes two wallets)
  const acct = useRef<string | null>(account);
  acct.current = account;
  const live = (who: string | null) => (who ?? "").toLowerCase() === (acct.current ?? "").toLowerCase();
  const show = (s: Sent | null) => {
    last.current = s;
    setSentState(s);
  };
  // a send is kept for the wallet that sent it until it resolves (DRAW_SENDS: a reload, or leaving the page and coming back, keeps it), and
  // shown only while that wallet is the page's
  const setSent = (s: Sent | null, who: string | null) => {
    if (who) {
      const key = claimKey(rec.chainId, who);
      if (s && unresolved(s)) DRAW_SENDS.set(key, { hash: s.hash, call: s.call, ...(s.block === undefined ? {} : { block: s.block }) });
      else DRAW_SENDS.delete(key);
    }
    if (live(who)) show(s);
  };
  const locked = unresolved(sent);
  const code = builderCode();

  // the jar and the wallet `who` (the page's wallet now, by default) at one block: nothing is read or kept for a wallet the page no longer has
  const readAll = async (atLeast = 0n, who: string | null = acct.current) => {
    if (!live(who)) return;
    const r = await readDraw(jar, who as Address | null, atLeast, eth);
    if (live(who)) setReads(r);
  };
  // the jar and the page's wallet now, again while the wallet changed during the read (the runner drops the read a change starts)
  const readLive = async (atLeast = 0n) => {
    for (;;) {
      const who = acct.current;
      await readAll(atLeast, who);
      if (live(who)) return;
    }
  };
  const refresh = run(async () => {
    setPhase("reading");
    try {
      await readLive();
    } finally {
      setPhase(null);
    }
  });

  // A send of this wallet not seen resolve, kept from before (a reload, or leaving the page and coming back): shown as not seen, with Check
  // again and the unlock, every send locked until its own receipt or the person's unlock. Another wallet's kept send is not this one's.
  useEffect(() => {
    const k = account ? DRAW_SENDS.get(claimKey(rec.chainId, account)) : undefined;
    show(k ? { hash: k.hash, call: k.call, result: "unknown", back: true, ...(k.block === undefined ? {} : { block: k.block }) } : null);
  }, [account]);

  // Read once the check passed, and again when the wallet changes.
  useEffect(() => {
    if (on) refresh();
    // Only these start a read: `refresh` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account]);

  // the watch never ends at "waiting": a failed read goes on watching, and no receipt is "unknown" (the hash kept, every send locked until
  // Check again finds a receipt for it, or the person unlocks it). A wallet switch during the watch: the send stays the sender's, and the
  // page reads again for the wallet it has now.
  const send = async (call: Built, ctx: DrawContext) => {
    const who = account;
    if (!who) throw new Error("Connect your wallet first.");
    setPhase("wallet");
    try {
      const end = await sendWatched({ pending: last.current, provider: walletOrError(), rec, account: who as Address, call, ctx, reader: eth, onSent: (s) => { setPhase("network"); setSent(s, who); } });
      setSent(end, who);
      if (!live(who)) await readLive();
      else if (end.block !== undefined) await readAll(end.block, who);
    } finally {
      setPhase(null);
    }
  };

  // Check again: the head first, then the same hash's receipt, read twice a few seconds apart; nothing found is said at that block and its
  // time; then the jar is read, at least at the receipt's block
  const recheck = run(async () => {
    const s = last.current;
    const who = acct.current;
    if (!s) return;
    setPhase("reading");
    try {
      const h = (await head(eth)).value;
      const now = await recheckSent(s, eth);
      setSent(unresolved(now) ? { ...now, seen: { block: h.number, at: h.timestamp } } : now, who);
      await readAll(now.block ?? 0n, who);
    } finally {
      setPhase(null);
    }
  });
  // Unlock: I checked my wallet: the receipt is read first (a landed send is said as done), then the lock opens and the jar is read again
  const release = run(async () => {
    const s = last.current;
    const who = acct.current;
    if (!s) return;
    setPhase("reading");
    try {
      const now = await releaseSent(s, eth);
      setSent(now, who);
      await readAll(now.block ?? 0n, who);
    } finally {
      setPhase(null);
    }
  });

  const v = reads?.draw.value ?? null;
  const todayDay = v?.days[0] ?? null;
  const coinIn = v && reads ? (reads.coins[coinAt] ?? null) : null;
  const coinAddress = v ? (v.coins[coinAt] ?? null) : null;
  const typed = coinIn ? parseUnitsExact(amount, coinIn.decimals) : null;
  const balance = reads ? (reads.balances[coinAt] ?? null) : null;
  const allowance = reads ? (reads.allowances[coinAt] ?? null) : null;
  const tokenTip = coinAddress !== null && !isNative(coinAddress);
  const tipNeedsApproval = tokenTip && typed !== null && typed > 0n && (allowance ?? 0n) < typed;
  const tipValid = typed !== null && typed > 0n && balance !== null && typed <= balance;
  const amountOf = (value: bigint, at: number) => (reads?.coins[at] ? `${formatUnitsExact(value, reads.coins[at]!.decimals)} ${reads.coins[at]!.symbol}` : value.toString());
  const coinIndex = (coin: Address) => (v ? v.coins.findIndex((c) => same(c, coin)) : -1);

  const ctx: DrawContext = { draw: dc.check };
  const enter = run(async () => send(buildEnter(rec, code), ctx));
  const approveTip = run(async () => {
    if (!coinAddress || typed === null || typed === 0n) throw new Error("Choose a coin and type an amount first.");
    const { call, forCall } = drawTipApproval(rec, coinAddress, typed, code);
    await send(call, { ...ctx, forCall });
  });
  const tip = run(async () => {
    if (!coinAddress || !tipValid || tipNeedsApproval || typed === null) throw new Error("Type an amount you hold, and approve it to the jar first if it is a token.");
    await send(buildTip(rec, { coin: coinAddress, amount: typed }, code), ctx);
  });
  const close = run(async () => send(buildClose(rec, code), ctx));
  const expire = (day: bigint) => run(async () => send(buildExpire(rec, day, code), ctx))();
  const claim = (day: bigint, coin: Address) =>
    run(async () => {
      if (!account) throw new Error("Connect your wallet first.");
      await send(buildClaimPrize(rec, { day, coin, to: account as Address }, code), ctx);
    })();

  return (
    <PageFrame
      title="Daily draw"
      lead="On Ethereum: a verified human enters once a day, with no coin to put in. Tips make the prize. When a day is over anyone may close it, Chainlink VRF picks one of that day's entrants, and the winner takes the prize to their own wallet."
    >
      <Banner tone={sentence.tone}>{sentence.words}</Banner>
      {on && <p className="hint">{DRAW_GAS_WORDS}</p>}

      {on && reads && v && (
        <div className="panel stack">
          <h2>1. Today&apos;s draw</h2>
          <dl className="facts">
            <dt>Today (UTC)</dt>
            <dd className="num">{dayDate(v.today)}</dd>
            <dt>Entries today</dt>
            <dd className="num">{todayDay ? todayDay.entries : 0}</dd>
            <dt>The prize so far</dt>
            <dd className="num">{v.coins.length === 0 ? "no prize coin is set yet" : v.coins.map((_, i) => amountOf(v.open[i] ?? 0n, i)).join(", ")}</dd>
            <dt>The draw&apos;s randomness</dt>
            <dd>{randomnessWords(v.subId)}</dd>
          </dl>
          <Source r={reads.draw} />
          <p className="muted">
            Entering moves no coin; it costs only the network fee, in ETH. A day with entries closes once it is over; if Chainlink VRF has not answered within three days of
            being asked, anyone may expire that day and its prize goes back to the next draw.
          </p>
        </div>
      )}

      {on && <EnterPanel rec={rec} on={on} account={account} connect={connect} v={v} busy={busy} phase={phase} enter={enter} locked={locked} onDone={() => void readAll(0n, account).catch(() => undefined)} />}

      {on && reads && v && v.coins.length > 0 && coinIn && (
        <div className="panel stack">
          <h2>3. Add to the prize</h2>
          <p className="muted">A tip goes into the next day that closes. It is not yours to take back: it is that day&apos;s prize, or the next one&apos;s if that day ends with no winner.</p>
          <label className="field">
            Prize coin
            <select value={coinAt} onChange={(e) => setCoinAt(Number(e.target.value))} disabled={busy}>
              {reads.coins.map((c, i) => (
                <option key={v.coins[i]} value={i}>
                  {c.symbol}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            Amount of {coinIn.symbol}
            <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy} />
          </label>
          <dl className="facts">
            <dt>Your wallet holds</dt>
            <dd className="num">{balance === null ? "connect your wallet" : amountOf(balance, coinAt)}</dd>
          </dl>
          {tipNeedsApproval && typed !== null && (
            <button type="button" onClick={approveTip} disabled={busy || locked}>
              {`Approve exactly ${amountOf(typed, coinAt)} to the jar`}
            </button>
          )}
          <button type="button" onClick={tip} disabled={busy || locked || !account || !tipValid || tipNeedsApproval}>
            Tip
          </button>
          {typed === null && amount.trim() !== "" && <p className="hint">That is not an amount: type a plain number, with no more decimals than the coin has.</p>}
          {typed !== null && balance !== null && typed > balance && <p className="hint">That is more than your wallet holds of this coin.</p>}
        </div>
      )}

      {on && reads && v && (
        <div className="panel stack">
          <h2>4. Close a day that is over</h2>
          <p>
            {v.next.any
              ? `Next to close: ${dayDate(v.next.day)}${v.next.day < v.today ? "." : ", once it is over."}`
              : "No day with entries is waiting to be closed."}
          </p>
          <button type="button" onClick={close} disabled={busy || locked || !canClose(v)}>
            Close it
          </button>
          {v.next.any && v.next.day < v.today && v.subId === 0n && <p className="hint">It cannot close until the Safe sets the Chainlink VRF subscription.</p>}
          {v.days
            .filter((d) => canExpire(d, reads.now))
            .map((d) => (
              <button key={`expire-${d.day}`} type="button" onClick={() => expire(d.day)} disabled={busy || locked}>
                {`Expire ${dayDate(d.day)}: no answer within three days`}
              </button>
            ))}
        </div>
      )}

      {on && reads && v && (
        <div className="panel stack">
          <h2>5. The last seven days</h2>
          <dl className="facts">
            {v.days.slice(1).map((d) => (
              <div key={String(d.day)}>
                <dt>{dayDate(d.day)}</dt>
                <dd>
                  {d.entries} {d.entries === 1 ? "entry" : "entries"}, {stateWords(d, v.today, account)}
                  {d.prizes.some((p) => p.amount > 0n) &&
                    `; prize ${d.prizes
                      .filter((p) => p.amount > 0n)
                      .map((p) => `${amountOf(p.amount, coinIndex(p.coin))}${p.claimed ? " (claimed)" : ""}`)
                      .join(", ")}`}
                </dd>
              </div>
            ))}
          </dl>
          {v.days.flatMap((d) =>
            claimable(d, account).map((p) => (
              <button key={`claim-${d.day}-${p.coin}`} type="button" onClick={() => claim(d.day, p.coin)} disabled={busy || locked}>
                {`Claim ${amountOf(p.amount, coinIndex(p.coin))} from ${dayDate(d.day)} to your wallet`}
              </button>
            )),
          )}
        </div>
      )}

      {on && (sent || problem || connectProblem) && (
        <div className="panel stack">
          {sent && <SentLine sent={sent} checkAgain={recheck} unlock={release} busy={busy} />}
          {(problem || connectProblem) && (
            <p role="alert" className="hint" data-kind="error">
              {problem ?? connectProblem}
            </p>
          )}
        </div>
      )}
    </PageFrame>
  );
}
