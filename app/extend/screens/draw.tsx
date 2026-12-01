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
import { sendDrawCall, tracked, walletOrError, type Eip1193 } from "../wallet";
import {
  ASK_UNLOCK_MS,
  CANCEL_SWITCH,
  ERRED_WORDS,
  FORGET_UNLOCK,
  HELD_WORDS,
  LOST_WORDS,
  BAD_ANSWER_UNLOCK,
  NO_REQUEST_UNLOCK,
  OTHER_TAB_WORDS,
  READY_CANCEL_MS,
  READY_THERE_WORDS,
  READY_WORDS,
  RECEIPT_AGAIN_MS,
  SWITCH_THERE_WORDS,
  SWITCH_WORDS,
  UNLOCK_WORDS,
  UNREAD_WORDS,
  REPAIRED_WORDS,
  UNLOCK_CHECKING_WORDS,
  unlockRefusedWords,
  UnsavedLines,
  WorldVerify,
  badAnswerOf,
  badAnswerWords,
  isBadAnswer,
  isNotSavedWords,
  notSavedWords,
  refusedWords,
  HeldSends,
  PENDING_HOLD_WORDS,
  causeGone,
  notSavedCause,
  claimShown,
  onWatchChange,
  passLastGate,
  pinAccount,
  takeSendLock,
  recheckById,
  watchingSend,
  keepSaid,
  notAHash,
  saidOf,
  unlockWords,
  walletSaid,
} from "../components/world-verify";
import { SENDS, SENDS_PREFIX, isRefusal, isTxHash, type JarEntry, type UnlockAnswer } from "../sends";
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
 *  setHuman, the jar's setSubscription, the pot's setHuman. A record that names the check was written after World ID's stage (the kit's
 *  `human` sends: the badges, the issuer's role, the check and the pot's setHuman), so then only the jar's calls are left.
 *  `fromOwner`: the subscription is the one the owner's live send creates first. */
function safeBatch(rec: DrawRecord, j: { safe: Address; coordinator: Address }, humanLeft: boolean, subLeft: boolean, fromOwner: boolean): string {
  const calls = [
    ...(humanLeft && rec.humanCheck === null ? [`grant the issuer ${DRAW_KIT.issuer} its role on the badges (grantRole)`] : []),
    ...(humanLeft ? [`the jar's setHuman naming the check${rec.humanCheck ? ` ${rec.humanCheck}` : ""}`] : []),
    ...(subLeft ? [fromOwner ? "the jar's setSubscription naming that subscription" : `the jar's setSubscription naming the owner's subscription on Chainlink VRF's coordinator ${j.coordinator}`] : []),
    ...(humanLeft && rec.humanCheck === null ? [`the pot ${DRAW_KIT.pot}'s setHuman naming the same check`] : []),
  ];
  const list = calls.length > 1 ? `${calls.slice(0, -1).join(", ")}, and ${calls.at(-1)}` : calls[0];
  return `the Safe ${j.safe} signs one batch of ${calls.length} call${calls.length === 1 ? "" : "s"}: ${list}`;
}

/** The page's own sentence: no jar, no draw, not read, checking, a mismatch, being set up (the jar names a check the record does not name
 *  yet, between G-D5's Safe batch and its read-back), what is left (every step, each with the addresses there are), or open. */
export function drawSentence(s: DrawState, rec: DrawRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  const where = rec.chainName;
  if (!rec.tipJar) return { live: false, tone: "info", words: `The draw record on ${where} names no tip jar: there is nothing to press here.` };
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
  /** this send's own entry in the ledger of sends (extend/sends.ts): every write of it goes by this id, never by wallet */
  id?: string;
  hash: Hex;
  call: Built;
  result: "waiting" | "success" | "reverted" | "unknown" | "dropped";
  block?: bigint;
  /** kept from before this page was loaded (a reload, or a return to the page): no watch of this page saw it */
  back?: true;
  /** Check again found nothing: the head block it read first, and that block's time */
  seen?: { block: bigint; at: bigint };
  /** the person unlocked this send, and then the wallet gave its hash after all: held again */
  reopened?: true;
};

/** A send whose hash has no final receipt yet, and that the person has not unlocked: it may still land, so nothing else is sent. */
export const unresolved = (s: Sent | null): boolean => s !== null && (s.result === "waiting" || s.result === "unknown");

/** A send the ledger holds, as the page shows it: pending with its hash is not seen yet (kept from before this page's own watch), resolved
 *  by its own end or the person's unlock; one with no hash is not a Sent (LostLine says it). */
export function sentOf(e: JarEntry): Sent | null {
  if (!e.hash) return null;
  const base = { id: e.id, hash: e.hash, call: e.call, ...(e.block === undefined ? {} : { block: e.block }), ...(e.reopened ? { reopened: true as const } : {}) };
  if (e.status === "pending") return { ...base, result: "unknown", back: true };
  if (e.status === "unlocked") return { ...base, result: "dropped" };
  return e.end ? { ...base, result: e.end.status, block: e.end.block } : null;
}

/** Said when the ledger holds a send of this wallet that the page's own last send does not show (components/world-verify.tsx, shared with
 *  the last gate's words since the twelfth review). */
export { HELD_WORDS };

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

/** Every jar send of this page, real ETH on Ethereum: refused, with the wallet never asked, while the last send is unresolved. `prepare`
 *  (the account pin) runs after the network switch and the jar's reads, then the chain is read again, then `gate` (the last gate) runs
 *  synchronously as the very last step before eth_sendTransaction (sixteenth review: an unlock pressed during any wallet round trip stops
 *  the send there). */
export async function drawSend(o: {
  pending: Sent | null;
  provider: Eip1193;
  rec: DrawRecord;
  account: Address;
  call: Built;
  ctx: DrawContext;
  onAsk?: () => void;
  prepare?: () => Promise<void>;
  gate?: () => void;
  onSwitch?: () => void;
}): Promise<Hex> {
  if (unresolved(o.pending)) throw new Error(`Your last send ${o.pending?.hash} has not been seen on Ethereum yet: nothing else is sent until it lands or is refused. Press Check again, or Unlock: I checked my wallet.`);
  // the page's ledger entry is made here (and may still refuse), before the wallet sees anything; the wallet's ask is recorded by the last
  // gate right before eth_sendTransaction (gate), after any network switch (onSwitch: eleventh review) and the account pin (prepare)
  o.onAsk?.();
  return sendDrawCall(o.provider, o.rec, o.account, o.call, o.ctx, { prepare: o.prepare, gate: o.gate, onSwitch: o.onSwitch });
}

/** A send of the page, from the button to the watch's end: `onAsk` makes its ledger entry (its id) as the wallet is asked; `onSent` gets the
 *  hash the moment the wallet returns it, before any read, so the lock is on before the watch begins. */
export async function sendWatched(
  o: {
    pending: Sent | null;
    provider: Eip1193;
    rec: DrawRecord;
    account: Address;
    call: Built;
    ctx: DrawContext;
    reader: Reader;
    onAsk?: () => string;
    prepare?: () => Promise<void>;
    gate?: () => void;
    onSwitch?: () => void;
    onSent: (s: Sent) => void;
    watch?: { wait?: (ms: number) => Promise<void>; tries?: number };
  },
): Promise<Sent> {
  const asked: { id?: string } = {};
  const hash = await drawSend({ ...o, onAsk: () => void (asked.id = o.onAsk?.()) });
  // an answer that is not a transaction hash is never stored as one (seventeenth review): an error after the wallet was asked, its words
  // quoted, so the send stays held (erred)
  if (!isTxHash(hash)) throw notAHash(hash);
  const first: Sent = { ...(asked.id ? { id: asked.id } : {}), hash, call: o.call, result: "waiting" };
  // its receipt is watched from here (fourteenth review: an unsaved line says keep this tab open only while a watch runs)
  if (first.id) watchingSend(first.id, true);
  const unmark = () => {
    if (first.id) watchingSend(first.id, false);
  };
  try {
    o.onSent(first);
  } catch (e) {
    unmark();
    throw e;
  }
  return watchSent(first, o.reader, o.watch).finally(unmark);
}

const CALL_WORDS: Partial<Record<Built["name"], string>> = { approve: "Approval", tip: "Tip", enter: "Entry", close: "Close", expire: "Expire", claimPrize: "Claim" };
/** The button each send is pressed with, to press again (fourteenth review: the account pin's words). */
const BUTTON_WORDS: Partial<Record<Built["name"], string>> = { approve: "Approve", tip: "Tip", enter: "Enter today's draw", close: "Close it", expire: "Expire", claimPrize: "Claim" };

/** A send unlocked on the person's word whose hash the wallet gave after all: said first, as its own sentence. */
const REOPENED_LINE = "Your wallet sent it after all: it was unlocked on your word, and then your wallet gave its hash.";
const capital = (words: string): string => words.charAt(0).toUpperCase() + words.slice(1);
/** Where a send not seen yet stands: read at a block; kept from before this page's own watch (a reload, or another tab's send: never "from
 *  this page"); or not seen after this page's own two-minute watch. */
const unseenWords = (sent: Sent): string =>
  sent.seen ? `Still not seen at block ${sent.seen.block.toString()}, ${timeOf(sent.seen.at)}.` : sent.back ? "sent earlier and not seen yet." : "not seen yet after two minutes.";

/** The last send's line: its hash and link, and while it is not seen, Check again and Unlock: I checked my wallet (never a resend). The
 *  unlock is drawn only when given (seventeenth review: never for a send the ledger would refuse to unlock). */
export function SentLine({ sent, checkAgain, unlock, busy }: { sent: Sent; checkAgain: () => void; unlock?: () => void; busy: boolean }) {
  return (
    <>
      <p role="status">
        {CALL_WORDS[sent.call.name] ?? sent.call.name} <code>{sent.hash}</code>:{" "}
        {sent.result === "waiting" && "sent, waiting for the network…"}
        {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
        {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing moved except the network fee.`}
        {sent.result === "waiting" && sent.reopened && " Your wallet sent it after all: it was unlocked on your word, and then your wallet gave its hash."}
        {sent.result === "unknown" && `${sent.reopened ? `${REOPENED_LINE} ${capital(unseenWords(sent))}` : unseenWords(sent)} It may still land, so nothing else can be sent from this page until it resolves.`}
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
          {unlock && (
            <>
              <button type="button" onClick={unlock} disabled={busy}>
                Unlock: I checked my wallet
              </button>
              <p className="hint">{UNLOCK_WORDS}</p>
            </>
          )}
        </>
      )}
    </>
  );
}

/** Where a send with no hash stands (eighth review of G-D4, 2026-11-24): this tab holds the wallet's promise ("here"), another tab's
 *  heartbeat is current ("elsewhere", a hint for words only), or no current heartbeat ("none"). */
export type Held = "here" | "elsewhere" | "none";

/** A send of this wallet the wallet was asked for, with no hash yet: in this tab it says the wallet was asked, and 60 s after the ask
 *  (ASK_UNLOCK_MS) offers the unlock for a request that never answers; with another tab's heartbeat current it says so and offers nothing;
 *  with none it says, truly, that the wallet may still show it (or that the wallet gave an error, with the wallet's own words, `said`), and
 *  offers the unlock only when `due`: the ledger's own minute after the ask, its last fact and its last heartbeat, stored facts only (tenth
 *  review of G-D4), never at once. Until then its words say when the unlock appears (`left`, ms), never "you can unlock it". A hash that
 *  comes later locks it again. */
export function LostLine({
  entry,
  held,
  waited,
  due = false,
  left = null,
  said = null,
  switching = false,
  switchingThere = false,
  ready = false,
  cancel,
  unlock,
  busy,
}: {
  entry: JarEntry;
  held: Held;
  waited: boolean;
  due?: boolean;
  left?: number | null;
  said?: string | null;
  /** this page's wallet is asked to SWITCH to Ethereum for this send, no send asked yet (eleventh review): said so, with Cancel, no unlock */
  switching?: boolean;
  /** another tab marks this send as asking its wallet to switch networks (twelfth review: its mirrored fact) */
  switchingThere?: boolean;
  /** this page's own send not asked yet has waited READY_CANCEL_MS: Cancel is offered (twelfth review) */
  ready?: boolean;
  cancel?: () => void;
  unlock: () => void;
  busy: boolean;
}) {
  const what = CALL_WORDS[entry.call.name] ?? entry.call.name;
  // this page's own send whose wallet is not asked to send yet: its switch prompt, or its wallet got ready (network and jar reads)
  const notAsked = held === "here" && entry.askedAt === null;
  const inSwitch = notAsked && switching;
  const offer = held === "here" ? waited : held === "none" && due;
  return (
    <>
      <p role="status">
        {held === "elsewhere"
          ? entry.askedAt === null
            ? switchingThere
              ? SWITCH_THERE_WORDS
              : READY_THERE_WORDS
            : OTHER_TAB_WORDS
          : inSwitch
            ? SWITCH_WORDS
            : notAsked
              ? READY_WORDS
              : held === "here"
                ? `Your wallet was asked to confirm this send (${what}): confirm or reject it there. Nothing else is sent meanwhile.`
                : entry.erred && isBadAnswer(said)
                  ? badAnswerWords(said, offer, left)
                  : `${entry.erred ? ERRED_WORDS : LOST_WORDS} ${unlockWords(offer, left)}`}
      </p>
      {notAsked && (switching || ready) && cancel && (
        <button type="button" onClick={cancel}>
          {CANCEL_SWITCH}
        </button>
      )}
      {entry.erred && said && !isBadAnswer(said) && (
        <p className="hint" data-kind="error">
          {said}
        </p>
      )}
      {offer && (
        <>
          {/* the page's own hung request holds the runner: this unlock is never disabled by it */}
          <button type="button" onClick={unlock} disabled={busy && held !== "here"}>
            {entry.erred && isBadAnswer(said) ? BAD_ANSWER_UNLOCK : NO_REQUEST_UNLOCK}
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
    </>
  );
}

/** A record of an earlier send this page cannot read (a spoiled text, or the seventh review's one blob): every send locked until the
 *  person's unlock, which removes that record only. */
export function UnreadLine({ forget, busy }: { forget: () => void; busy: boolean }) {
  return (
    <>
      <p role="status">{UNREAD_WORDS}</p>
      <button type="button" onClick={forget} disabled={busy}>
        {FORGET_UNLOCK}
      </button>
      <p className="hint">{UNLOCK_WORDS}</p>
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
  heldByPage = false,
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
  /** the page lists the held sends under its own refusal: the badge panel does not list them a second time (twenty-sixth review) */
  heldByPage?: boolean;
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
          <dd>{v.human ? "yes" : "no"}</dd>
          <dt>In today&apos;s draw</dt>
          <dd>{v.entered ? "yes" : "no"}</dd>
        </dl>
      )}
      {needsHuman && <WorldVerify rec={rec} account={account} connect={connect} onDone={onDone} inPage heldByPage={heldByPage} />}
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
  // this page is still drawn: a page the person left writes nothing on screen, though its flows still end their OWN sends in the ledger
  const alive = useRef(true);
  const [, ledgerChanged] = useState(0);
  // a send of this wallet with no hash (its wallet promise here, in another tab, or held by no page)
  const [lost, setLost] = useState<JarEntry | null>(null);
  // a record of an earlier send this page cannot read (its key, and its text as the page showed it)
  const [unread, setUnread] = useState<{ key: string; text: string } | null>(null);
  // the page's own send whose wallet has not answered: the person's unlock ends the page's wait for it (the wallet's answer, if one ever
  // comes, still writes its hash, which locks again)
  const hung = useRef<{ id: string; free: () => void } | null>(null);
  // the page's own request whose minute after the ask is over (its unlock is offered then), by its id
  const [waitedFor, setWaitedFor] = useState<string | null>(null);
  // the page's own send not asked yet whose READY_CANCEL_MS are over (its Cancel is offered then), by its id
  const [readyFor, setReadyFor] = useState<string | null>(null);
  // a second's tick while an unlock is counted down in words
  const [, tick] = useState(0);
  // "Check again" of an unsaved send by its id (fourteenth review): the one read now, and those it found no receipt for
  const [checkingSaved, setCheckingSaved] = useState<string | null>(null);
  const [savedNone, setSavedNone] = useState<ReadonlySet<string>>(new Set());
  // those whose receipt read failed (fifteenth review: "could not read the chain", never "not seen")
  const [savedFailed, setSavedFailed] = useState<ReadonlySet<string>>(new Set());
  // the record the last Repair pressed here wrote back (eighteenth review): "That record is repaired.", until that record's send resolves, the
  // wallet changes, or the person's next action (nineteenth review)
  const [repaired, setRepaired] = useState<string | null>(null);
  // TWENTY-THIRD REVIEW: AN UNLOCK SETTLES BEFORE IT RELEASES: while a press settles (the other tabs asked, SETTLE_MS, the record read again)
  // the page says "Checking…" and the unlock buttons wait (LostLine's, SentLine's and the page-wide lines'); Tip, Enter and Claim do not
  // look at it (twenty-fourth review: the send being unlocked stays pending until the press ends, so the ledger refuses a draw send of the
  // same wallet meanwhile with HELD_WORDS); a press that did not unlock says why, until the next press
  const [unlocking, setUnlocking] = useState(false);
  const [unlockSaid, setUnlockSaid] = useState<string | null>(null);
  const show = (s: Sent | null) => {
    last.current = s;
    setSentState(s);
  };
  const unreadNow = () => {
    const key = SENDS.unreadable()[0];
    setUnread(key === undefined ? null : { key, text: SENDS.unreadText(key) ?? "" });
  };
  // A send lives in the ledger of sends (SENDS: every tab, a reload, leaving the page and coming back) by its OWN id until its own final
  // receipt or the person's unlock of it, and is shown only while its wallet is the page's. A flow writes only its own entry: an orphaned
  // watch, or a wallet that answers after an unlock, never ends or replaces another send. A hash for a send already unlocked holds it again.
  const setSent = (s: Sent | null, who: string | null, settled?: UnlockAnswer) => {
    // the person's unlock: written first, and said only as the ledger answers it (seventeenth review): a press the ledger refuses (a kept
    // copy whose key is spoiled, a hash that came meanwhile) never says "unlocked"; the send is shown as the ledger holds it. TWENTY-THIRD
    // REVIEW: written only by the settled press (`settled`, from settleUnlock); with none, nothing is unlocked here
    if (s?.id && who && s.result === "dropped") {
      if (!settled) return;
      const after = settled.entry;
      if (after && settled.why !== "unlocked") {
        const held = after.kind === "jar" && !SENDS.kept(after.id) ? sentOf(after) : null;
        if (alive.current && live(who)) show(held);
        if (held && !unresolved(held) && alive.current && live(who)) SENDS.shown(after.id);
        return;
      }
    }
    const before = s?.id ? SENDS.get(s.id) : undefined;
    const reopening = !!s?.id && s.result === "waiting" && before?.status === "unlocked";
    const here = alive.current && live(who);
    if (here) show(s && reopening ? { ...s, reopened: true } : s);
    if (!s?.id || !who) return;
    if (s.result === "waiting") {
      SENDS.hashed(s.id, s.hash);
    } else if (s.result === "success" || s.result === "reverted") {
      SENDS.resolve(s.id, s.result === "success" ? "landed" : "refused", { status: s.result, block: s.block ?? 0n });
    }
    // "dropped": the person's unlock of the send the page showed (its hash is what they saw), written above
    // "unknown": the entry stays as it is, pending with its hash; an end this page showed leaves this tab's lists
    if (here && !unresolved(s)) SENDS.shown(s.id);
  };
  // what the ledger holds for the page's wallet now: the send shown follows its own entry (ended elsewhere: shown as it ended); a pending
  // send with a hash that the page does not show comes in (one held again after its unlock first); one with no hash that this page cannot
  // follow is said by LostLine; with nothing shown, an end no page showed yet is shown once
  const sync = () => {
    // a repaired record whose send resolved is said no more (nineteenth review)
    setRepaired((r) => (r && SENDS.get(r)?.status !== "pending" ? null : r));
    const who = acct.current;
    if (!who) {
      show(null);
      setLost(null);
      unreadNow();
      return;
    }
    const list = SENDS.list(rec.chainId, who, "jar") as JarEntry[];
    // a kept copy whose key is spoiled (sixteenth review) is said only by the page-wide line, with its repair: never by SentLine or
    // LostLine, whose unlock it may not have (it still locks every send of its wallet)
    const pending = list.filter((e) => e.status === "pending" && !SENDS.kept(e.id));
    // a send this page shows whose key spoiled after it was shown (seventeenth review): it leaves SentLine, so only the page-wide line (its
    // Repair, no unlock) says it
    if (last.current?.id && SENDS.kept(last.current.id)) show(null);
    const cur = last.current;
    const own = cur?.id ? list.find((e) => e.id === cur.id) : undefined;
    if (cur && unresolved(cur) && own && own.status !== "pending") {
      show(sentOf(own));
      SENDS.shown(own.id);
    }
    const hashed = pending.filter((e) => e.hash);
    const next = hashed.find((e) => e.reopened) ?? hashed.at(-1);
    if (next && (!unresolved(last.current) || (next.reopened && last.current?.id !== next.id))) show(sentOf(next));
    // a send with no hash, wherever its wallet promise is: LostLine says where (this tab, another tab, or no page)
    setLost(pending.find((e) => !e.hash) ?? null);
    unreadNow();
    if (!last.current && pending.length === 0) {
      const end = list.filter((e) => e.status === "landed" || e.status === "refused").at(-1);
      const said = end ? sentOf(end) : null;
      if (end && said) {
        show(said);
        SENDS.shown(end.id);
      }
    }
  };
  // on Ethereum, a storage that cannot hold the ledger (site data blocked or full): the wallet is asked nothing, and the page says why
  // (eleventh review of G-D4)
  const unsaved = !!account && !SENDS.durable();
  // every send this page holds whose facts could not be saved (twelfth review), PAGE-WIDE (thirteenth review): a tip or a claim, of any
  // wallet, whatever wallet is connected now; each with its hash and wallet, never "reload"; while one exists the page says no NOT_SAVED
  // (the badge panel inside the page leaves them to the page)
  const unsavedAll = SENDS.unsavedSends(rec.chainId);
  // TWENTY-FIFTH REVIEW: the storage refusal below is drawn, and says the hold words: the held sends are named under it
  const refusalDrawn = (unsaved && unsavedAll.length === 0) || isNotSavedWords(problem);
  const heldUnderRefusal =
    refusalDrawn && refusedWords(SENDS.fault() ?? notSavedCause(problem), false, unsaved, unsavedAll.length > 0, causeGone(SENDS), SENDS.anyPending(rec.chainId)).includes(PENDING_HOLD_WORDS);
  // never "reload" while ANY of them exists, with a hash or none yet (fifteenth review): a reload would lose this page's hold on it
  // every send button waits while a send of this wallet is pending anywhere in the ledger (this page's, another tab's, one it cannot follow)
  const locked = unresolved(sent) || (!!account && SENDS.locked(rec.chainId, account, "jar")) || unsaved;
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

  // A send of this wallet not seen resolve, kept from before (a reload, another tab, or leaving the page and coming back): shown as not seen,
  // with Check again and the unlock, every send locked until its own receipt or the person's unlock. Another wallet's send is not this one's.
  useEffect(() => {
    show(null);
    setRepaired(null);
    sync();
  }, [account]);
  // every change of the ledger, this tab's or another's (the 'storage' event): followed at once, so another tab's send locks this one live
  useEffect(() => {
    alive.current = true;
    const stop = SENDS.subscribe(() => {
      sync();
      ledgerChanged((n) => n + 1);
    });
    // a watch that starts or gives up changes the unsaved lines' words (fourteenth review)
    const stopWatch = onWatchChange(() => ledgerChanged((n) => n + 1));
    return () => {
      alive.current = false;
      stop();
      stopWatch();
    };
  }, []);

  // the page's own request (this tab holds it): its unlock is offered ASK_UNLOCK_MS after the ask, so the page is drawn again then
  // (counted from the eth_sendTransaction ask: no clock runs while the wallet is only asked to switch network, eleventh review)
  const lostHere = !!lost && SENDS.isLive(lost.id);
  useEffect(() => {
    if (!lost || !lostHere || lost.askedAt === null) return;
    const id = lost.id;
    const left = ASK_UNLOCK_MS - (Date.now() - lost.askedAt);
    if (left <= 0) return void setWaitedFor(id);
    const t = setTimeout(() => setWaitedFor(id), left);
    return () => clearTimeout(t);
  }, [lost?.id, lostHere, lost?.askedAt]);

  // the page's own send not asked yet (its wallet's network or the jar read through it hangs): Cancel READY_CANCEL_MS later (twelfth review)
  useEffect(() => {
    if (!lost || !lostHere || lost.askedAt !== null) return;
    const id = lost.id;
    const t = setTimeout(() => setReadyFor(id), READY_CANCEL_MS);
    return () => clearTimeout(t);
  }, [lost?.id, lostHere, lost?.askedAt]);

  // a send with no hash whose unlock is not offered yet: its words count the seconds down, drawn again each second until it is
  const lostLeft = lost && !lostHere ? SENDS.unlockAt(lost.id) : null;
  const counting = !!lost && !lostHere && !SENDS.unlockable(lost.id) && lostLeft !== null;
  useEffect(() => {
    if (!counting) return;
    const t = setTimeout(() => tick((n) => n + 1), 1000);
    return () => clearTimeout(t);
  });

  // Read once the check passed, and again when the wallet changes.
  useEffect(() => {
    if (on) refresh();
    // Only these start a read: `refresh` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account]);

  // the watch never ends at "waiting": a failed read goes on watching, and no receipt is "unknown" (the hash kept, every send locked until
  // Check again finds a receipt for it, or the person unlocks it). A wallet switch during the watch: the send stays the sender's, and the
  // page reads again for the wallet it has now.
  // The wallet is asked: this send's own entry is made at that moment (askedAt, no hash), and a send of this wallet still pending in the
  // ledger refuses it with the wallet never asked.
  const ask = (who: string, call: Built): string => {
    // storage read again first: another tab's send whose 'storage' event has not run yet still refuses this one
    SENDS.fresh();
    if (SENDS.locked(rec.chainId, who, "jar")) throw new Error(HELD_WORDS);
    // no send asked yet: the wallet's ask is recorded by the last gate right before eth_sendTransaction (gate)
    const id = SENDS.open({ chainId: rec.chainId, account: who, kind: "jar", call, asked: false }).id;
    // real ETH only over a storage that holds the ledger (eleventh review): open() reads its own entry back, and one that did not hold (or
    // a storage blocked, full or missing) is dropped with the wallet asked nothing
    // twentieth review: the storage holds what it is given NOW (a fresh probe) AND this entry's own open() read back (measured, not saved
    // otherwise)
    if (!SENDS.durable() || SENDS.unsaved(id)) {
      SENDS.drop(id);
      SENDS.shown(id);
      throw new Error(notSavedWords(SENDS.fault()));
    }
    return id;
  };
  const send = async (call: Built, ctx: DrawContext) => {
    setRepaired(null);
    const who = account;
    if (!who) throw new Error("Connect your wallet first.");
    // the wallet is got ready first (its network, the jar read through it): "Confirm in your wallet…" only once it is asked to send
    // (thirteenth review)
    setPhase("ready");
    const asked: { id?: string } = {};
    // the person's unlock of this send while its wallet never answers ends the page's wait here; the flow itself goes on, so a hash that
    // comes after all is still written (and locks again)
    let free: () => void = () => {};
    let gone = false;
    const freed = new Promise<"freed">((r) => (free = () => r("freed")));
    const onAsk = () => {
      asked.id = ask(who, call);
      hung.current = { id: asked.id, free };
      return asked.id;
    };
    // right before eth_sendTransaction (after the network switch and the jar's reads): this send's own entry, read from storage, must still
    // be pending by its own facts; an unlock (here or in another tab) or a Cancel meanwhile sends nothing. Only then is the wallet's ask
    // recorded: its askedAt and its unlock's minute start at the real ask (eleventh review). While the wallet is asked to switch network,
    // the page says so and offers Cancel.
    const onSwitch = () => {
      if (!asked.id) return;
      // a send cancelled or unlocked meanwhile never asks the wallet even to switch: the last gate stops it, with its words
      if (!SENDS.sendable(asked.id)) passLastGate(SENDS, asked.id, { durable: true, claim: false, button: BUTTON_WORDS[call.name] ?? call.name });
      SENDS.switching(asked.id, true);
    };
    // THE ACCOUNT PIN (fourteenth review) first: the wallet's account read again; anything but this send's account sends nothing. Then
    // the chain is read again (wallet.ts pinnedSend), and then, SYNCHRONOUSLY with no await before eth_sendTransaction (sixteenth review),
    // THE LAST GATE (twelfth review), shared with the badge claim: every key read again, this send still sendable, no other send of this
    // wallet and kind pending (a late hash for a send unlocked meanwhile; a badge claim is another kind: in the tab that keeps a spoiled
    // claim record it locks claims only, while a tab that reads that record afresh cannot tell what it is and locks every send), its ask
    // written and read back from storage; else nothing is sent.
    // "Confirm in your wallet…" only once the gate passed: never for a send a later read stops.
    const prepare = async () => {
      if (!asked.id) return;
      await pinAccount(w!.provider, who, SENDS, asked.id, BUTTON_WORDS[call.name] ?? call.name);
      // TWENTY-FOURTH REVIEW: the send lock of this wallet's draw sends (Web Locks), right before the gate: another tab sending one of
      // them (inside the few ms before its record reaches this tab's storage) refuses this press, its wallet never asked to send
      await takeSendLock(SENDS, asked.id);
    };
    const gate = () => {
      if (!asked.id) return;
      passLastGate(SENDS, asked.id, { durable: true, claim: false, button: BUTTON_WORDS[call.name] ?? call.name });
      if (alive.current) setPhase("wallet");
    };
    const onSent = (s: Sent) => {
      if (hung.current?.id === asked.id) hung.current = null;
      setPhase("network");
      setSent(s, who);
    };
    // whether the wallet was ever asked to send: an error before it sent nothing
    let w: ReturnType<typeof tracked<Eip1193>> | null = null;
    const flow = (async () => {
      try {
        w = tracked(walletOrError());
        const end = await sendWatched({ pending: last.current, provider: w.provider, rec, account: who as Address, call, ctx, reader: eth, onAsk, prepare, gate, onSwitch, onSent });
        setSent(end, who);
        if (!alive.current) return;
        if (!live(who)) await readLive();
        else if (end.block !== undefined) await readAll(end.block, who);
      } catch (e) {
        // the wallet gave no hash: the person's refusal (or an error before the wallet was asked to send) is nothing sent, and this send's
        // own entry says so (it never touches another); any other error after the wallet was asked cannot tell, so the send stays held, said
        // with ERRED_WORDS and the wallet's own words, never with problemOf's "nothing was sent" (tenth review of G-D4)
        if (asked.id && !SENDS.get(asked.id)?.hash) {
          if (w?.asked() && !isRefusal(e)) {
            keepSaid(asked.id, walletSaid(e));
            SENDS.errored(asked.id, badAnswerOf(e));
            return;
          }
          SENDS.resolve(asked.id, "refused");
        }
        throw e;
      } finally {
        if (asked.id) {
          SENDS.switching(asked.id, false);
          SENDS.answered(asked.id);
        }
        if (hung.current?.id === asked.id) hung.current = null;
        // a flow the page stopped waiting for ends its own phase when it ends
        if (gone && alive.current) setPhase(null);
      }
    })();
    try {
      if ((await Promise.race([flow, freed])) === "freed") {
        gone = true;
        void flow.catch(() => undefined);
      }
    } finally {
      setPhase(null);
    }
  };

  // Check again: the head first, then the same hash's receipt, read twice a few seconds apart; nothing found is said at that block and its
  // time; then the jar is read, at least at the receipt's block
  const recheck = run(async () => {
    const s = last.current;
    setRepaired(null);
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
  // the person's unlock press, settled (twenty-third review): the ledger asks the other tabs and reads the record again before it unlocks;
  // the page says "Checking…" meanwhile, and why when it did not unlock
  const settleUnlock = async (id: string, saw: Hex | null): Promise<UnlockAnswer> => {
    setUnlockSaid(null);
    setUnlocking(true);
    try {
      const a = await SENDS.unlockSettled(id, saw);
      if (alive.current) setUnlockSaid(a.why === "held" || a.why === "changed" ? unlockRefusedWords(a.why, a.entry?.status) : null);
      return a;
    } finally {
      if (alive.current) setUnlocking(false);
    }
  };
  // Unlock: I checked my wallet: the receipt is read first (a landed send is said as done), then the lock opens (settled) and the jar is
  // read again
  const release = run(async () => {
    setRepaired(null);
    const s = last.current;
    const who = acct.current;
    if (!s) return;
    setPhase("reading");
    try {
      const now = await releaseSent(s, eth);
      const settled = now.result === "dropped" && now.id && who ? await settleUnlock(now.id, now.hash) : undefined;
      setSent(now, who, settled);
      await readAll(now.block ?? 0n, who);
    } finally {
      setPhase(null);
    }
  });

  // "Unlock: my wallet shows no request", for a send with no hash: the person's word ends THAT send only. Its entry is read from storage at
  // the press: a hash that came meanwhile (after this line was drawn) is kept and shown, never unlocked. For the page's own request that
  // never answered, the page's wait for it ends too.
  const releaseLost = async () => {
    setRepaired(null);
    const e = lost;
    const who = acct.current;
    if (!e || unlocking) return;
    const { entry: after } = await settleUnlock(e.id, null);
    if (after?.status === "unlocked") {
      SENDS.shown(e.id);
      if (hung.current?.id === e.id) hung.current.free();
    }
    sync();
    void readAll(0n, who).catch(() => undefined);
  };
  // "Check again" of an unsaved send by its id, whatever wallet is connected (fourteenth review): its receipt read twice, 3 s apart
  const checkSaved = (id: string) => {
    if (checkingSaved) return;
    setRepaired(null);
    setCheckingSaved(id);
    const without = (was: ReadonlySet<string>) => [...was].filter((x) => x !== id);
    void recheckById(SENDS, id, eth)
      .then(
        (done) => {
          setSavedNone((was) => new Set(without(was).concat(done ? [] : [id])));
          setSavedFailed((was) => new Set(without(was)));
        },
        // the receipt could not be read: said so, never "not seen" (fifteenth review)
        () => {
          setSavedNone((was) => new Set(without(was)));
          setSavedFailed((was) => new Set([...without(was), id]));
        },
      )
      .finally(() => {
        if (alive.current) setCheckingSaved(null);
      });
  };
  // "Unlock: forget that record": storage read first (another tab's write whose 'storage' event has not run), then that key removed only
  // while it still holds the text the page showed (eleventh review)
  const forgetUnread = () => {
    setRepaired(null);
    SENDS.fresh();
    if (unread) SENDS.forget(unread.key, unread.text);
    sync();
  };
  // "Cancel" while the wallet is asked to switch to Ethereum (at once), or while it is got ready (READY_CANCEL_MS after it began: a wallet
  // read that hangs, twelfth review): no send was asked, so the send is dropped and the page's wait ends; a wallet that answers later sends
  // nothing (the last gate finds it ended)
  const cancelSwitch = () => {
    setRepaired(null);
    const e = lost;
    if (!e || !SENDS.isLive(e.id) || (!SENDS.isSwitching(e.id) && readyFor !== e.id)) return;
    const now = SENDS.get(e.id);
    if (!now || now.askedAt !== null || now.hash) return;
    SENDS.drop(e.id);
    SENDS.switching(e.id, false);
    SENDS.shown(e.id);
    if (hung.current?.id === e.id) hung.current.free();
    sync();
  };

  const v = reads?.draw.value ?? null;
  // the badge panel is drawn inside the page (EnterPanel's needsHuman): it offers Check again and the unlock of the connected wallet's own
  // claim, so the page-wide line does not offer them a second time (fifteenth review)
  const panelHere = on && !!account && v !== null && v.human === false;
  // only for the claim the panel SHOWS (sixteenth review): a second pending claim of the connected wallet gets them page-wide
  const panelClaim = (id: string) => panelHere && !!account && claimShown(SENDS, rec.chainId, account)?.id === id;
  // "Unlock" of one unsaved send by its id, where the line offers it (sixteenth review): its hash, or none, as the line showed it; the
  // ledger reads its key again at the press
  const unlockSaved = async (id: string, hash: Hex | null) => {
    setRepaired(null);
    // a send with a hash: its receipt read at the press, twice, 3 s apart, as SentLine's release (seventeenth review): one found ends it as
    // it landed (or was refused), never unlocked; a failed read leaves the person's word
    if (hash !== null) {
      if (checkingSaved) return;
      setCheckingSaved(id);
      let done = false;
      try {
        done = await recheckById(SENDS, id, eth);
      } catch {
        done = false;
      } finally {
        if (alive.current) setCheckingSaved(null);
      }
      if (done) return sync();
    }
    if (unlocking) return;
    const { entry: after } = await settleUnlock(id, hash);
    if (after?.status === "unlocked") SENDS.shown(id);
    sync();
  };
  // "Repair that record" of a kept copy (sixteenth review): written over only while its key still holds the text the line showed; one that
  // wrote it back says so (eighteenth review)
  const repairSaved = (id: string, shown: string) => {
    setRepaired(SENDS.repair(id, shown) === "repaired" ? id : null);
    sync();
  };
  // the Forget of an ended kept copy's record (twenty-fourth review): removed only while its key still holds the text the line showed
  const forgetSaved = (id: string, shown: string) => {
    setRepaired(null);
    SENDS.forget(`${SENDS_PREFIX}${id}`, shown);
    sync();
  };
  // the ledger would take the person's unlock of the send SentLine shows (seventeenth review): pending on the hash it shows, not a kept copy
  // whose key is spoiled; a send with no entry of its own is the page's word alone
  const takesUnlock = (s: Sent): boolean => {
    if (!s.id) return true;
    const e = SENDS.get(s.id);
    return !e || (e.status === "pending" && e.hash === s.hash && !SENDS.kept(s.id));
  };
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
      netSwitch={false}
      title="Daily draw"
      realMoneyOn={DRAW_NETWORK.chainName}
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

      {on && <EnterPanel rec={rec} on={on} account={account} connect={connect} v={v} busy={busy} phase={phase} enter={enter} locked={locked} heldByPage={heldUnderRefusal} onDone={() => void readAll(0n, account).catch(() => undefined)} />}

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

      {on && (sent || lost || unread || unsaved || unsavedAll.length > 0 || repaired || unlocking || unlockSaid || problem || connectProblem) && (
        <div className="panel stack">
          {unlocking && (
            <p role="status" className="hint">
              {UNLOCK_CHECKING_WORDS}
            </p>
          )}
          {unlockSaid && !unlocking && (
            <p role="alert" className="hint" data-kind="error">
              {unlockSaid}
            </p>
          )}
          <UnsavedLines
            sends={unsavedAll}
            connected={account}
            checkAgain={checkSaved}
            checking={checkingSaved ?? (unlocking ? "unlock" : null)}
            none={savedNone}
            failed={savedFailed}
            ownCheck={(id) => (!!sent && sent.id === id && sent.result === "unknown") || panelClaim(id)}
            ledger={SENDS}
            unlock={unlockSaved}
            ownUnlock={(id) => lost?.id === id || sent?.id === id || panelClaim(id)}
            repair={repairSaved}
            forget={forgetSaved}
          />
          {/* by what failed NOW (eighteenth review): drawn while the storage does not hold the ledger (a fresh probe fails).
              TWENTY-FIRST REVIEW: A REFUSED PRESS IS NEVER SILENT: a send refused because its own record did not save is said whatever the
              cause and whatever other sends are unsaved (then never "reload"), by the cause measured now, else the one it named; it stays
              until the next press.
              TWENTY-SECOND REVIEW: once a fresh probe passes and nothing this page holds is unsaved, that refusal is said in the past (what
              failed at the press), never "cannot save … is full" in the present; while a send is held unsaved, it never says to free or
              clear site data.
              TWENTY-FOURTH REVIEW: HELD MEANS EVERY PENDING SEND: while any send is pending in the ledger (every wallet, kind and network, saved
              or not: SENDS.anyPending), it never says to free or allow site data, present or past (freeing it erases those records) */}
          {((unsaved && unsavedAll.length === 0) || isNotSavedWords(problem)) && (
            <p role="alert" className="hint" data-kind="error">
              {refusedWords(SENDS.fault() ?? notSavedCause(problem), false, unsaved, unsavedAll.length > 0, causeGone(SENDS), SENDS.anyPending(rec.chainId))}
            </p>
          )}
          {/* TWENTY-FIFTH REVIEW: THE HOLD LINE NAMES WHAT IT HOLDS: under the hold words, each send they are about, one line (what, wallet,
              network, the page that shows it; this page is in the export while it is shown); "keep this tab open" only beside a send this
              tab holds live */}
          {/* TWENTY-SIXTH REVIEW: Ethereum's sends only (the hold is real ETH's), "on this page" for this page's own, no link beside a send this
              tab holds live; drawn once: the badge panel inside leaves the list to this one while it is shown (heldByPage) */}
          {heldUnderRefusal && <HeldSends sends={SENDS.heldSends(rec.chainId)} live={(id) => SENDS.isLive(id)} drawPage here="draw" unread={SENDS.unreadable().length} />}
          {repaired && (
            <p role="status" className="hint">
              {REPAIRED_WORDS}
            </p>
          )}
          {unread && <UnreadLine forget={forgetUnread} busy={busy} />}
          {lost && (
            <LostLine
              entry={lost}
              held={lostHere ? "here" : SENDS.liveElsewhere(lost.id) ? "elsewhere" : "none"}
              waited={waitedFor === lost.id}
              due={SENDS.unlockable(lost.id)}
              left={lostLeft === null ? null : lostLeft - Date.now()}
              said={saidOf(lost, lost.status === "pending")}
              switching={SENDS.isSwitching(lost.id)}
              switchingThere={SENDS.switchingElsewhere(lost.id)}
              ready={readyFor === lost.id}
              cancel={cancelSwitch}
              unlock={() => void releaseLost()}
              busy={busy || unlocking}
            />
          )}
          {sent && <SentLine sent={sent} checkAgain={recheck} unlock={takesUnlock(sent) ? release : undefined} busy={busy || unlocking} />}
          {/* never "reload" while a send's hash lives in this page's memory only; an unreadable record is said by its own line, with its Forget
              (fourteenth review: gone with the record once it is forgotten) */}
          {(problem || connectProblem) && !isNotSavedWords(problem) && problem !== UNREAD_WORDS && (
            <p role="alert" className="hint" data-kind="error">
              {problem ?? connectProblem}
            </p>
          )}
        </div>
      )}
    </PageFrame>
  );
}
