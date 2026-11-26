// THE LEDGER OF PENDING SENDS (seventh review of G-D4, 2026-11-24; rebuilt as a merge of facts in the eighth, its liveness and prune made
// safe in the ninth): one store, shared by the draw page's jar sends and the badge panel's claims.
//
// The owner's rule stands: nothing is inferred. A send is released only by its OWN final receipt (read twice, a few seconds apart) or the
// person's explicit unlock of THAT send (for a claim, also the facts about that claim: the check counting the wallet, or the voucher's own
// number used).
//
// WHY A MERGE OF FACTS (eighth review): the seventh review's ledger kept every entry in ONE localStorage key, rewritten whole by every tab,
// and merged whole entries by a timestamp ("newest wins"). Browsers give no lock across tabs, and each tab reads its own cached copy of
// localStorage until the other tab's change reaches it, so a write from a tab's stale memory could erase another tab's hash or entry. Now:
//  - ONE KEY PER ENTRY, `hook.sends.<id>`. A save writes only the entry that changed: it reads that key's current value, merges it with
//    this tab's memory, and writes the merge back. Every 'storage' event is merged in, and when this tab knows a fact the stored copy lacks,
//    it writes the merge back: that is what makes the tabs agree.
//  - WHAT HOLDS UNDER PER-TAB CACHES (twenty-third review): "reads that key's current value" is this tab's cached copy, which another tab's
//    write reaches a few ms late. So a write can still leave a fact out of storage for those ms, until the tab that holds the fact hears
//    the write (its 'storage' event) and merges the fact back; while that tab lives the fact comes back, and a fact out of storage never
//    RELEASES a send by itself (a send stays pending without its hash). The one write that releases is the person's unlock, so every unlock
//    press SETTLES first (`unlockSettled`): it reads the key, asks every live tab of this page for its facts of that id (a BroadcastChannel),
//    waits SETTLE_MS, reads the key again, and unlocks only when no live tab holds that send's wallet request and no fact appeared meanwhile;
//    else it merges what it learned and unlocks nothing. Only a write that reaches this tab's cache more than SETTLE_MS late, from a tab
//    frozen or gone before it could answer, is past this.
//  - AN ENTRY IS A SET OF FACTS, each merged by its own rule (`merge`, a join: the same in any order and any grouping, and twice the same as
//    once), so the order of writes and of storage events cannot matter:
//      hash      once non-null, never null again (two different hashes for one entry cannot happen: the stored one, the first, is kept);
//      end       the final receipt, once set, kept;
//      refused   the wallet refused (the person's own "no"), with no hash, set only by the flow that holds the wallet's promise;
//      erred     the wallet gave another error after it was asked: whether it sent cannot be told, so the entry stays pending;
//      unlock    {at, sawHash}: the hash (or null) the page showed when the person pressed; the latest press is kept;
//      askedAt, voucher, call: set once;
//      live      {tab: until}: each tab's heartbeat (below), per tab, a tab's 0 final;
//      at        the last change, for the 24-hour prune and the unlock's wait.
//    The STATUS IS DERIVED (`statusOf`), never stored: an end decides (landed or refused); else refused with no hash is refused; else an
//    unlock that saw the hash the entry has is unlocked; else pending. So an unlock pressed before a hash arrived can never unlock a hashed
//    send: it opens again, marked reopened by derivation, and the page says the wallet sent it after all; and no stale write can erase a
//    hash or a receipt from a tab that holds it (under per-tab caches: see above; the unlock settles first). The one exception is in the
//    tab that holds the wallet's promise: it decides from that promise in its own memory, never from storage, so it never shows a send as
//    unlocked while its own wallet request is open, unless the person unlocked it there.
//  - LIVE ACROSS TABS IS A HEARTBEAT, AND ONLY A HINT FOR WORDS (ninth review): the tab holding a wallet promise for an entry (or, for a
//    claim, its voucher read) writes live[tab] = now + LIVE_MS, again every BEAT_MS until the promise settles, then 0 (final for its tab).
//    Across tabs liveness cannot be known: a hidden tab's timers run once a minute, the back/forward cache freezes a page, iOS suspends it.
//    So a lapsed heartbeat is never a reason to offer the unlock sooner: for an entry another tab (or an earlier page life) asked, the
//    unlock is offered only once its heartbeat is stale AND ASK_UNLOCK_MS has passed since its askedAt, its last change and the last
//    heartbeat stored in it (`unlockable`), STORED FACTS ONLY (tenth review: never a clock of this page life, so a reload never restarts
//    the minute); a press before that unlocks nothing, in the tab that holds the request too (ASK_UNLOCK_MS after its ask). LIVE_MS is
//    90 s, so a throttled holder (one beat a minute)
//    stays live. A pagehide into the back/forward cache (persisted) only stops the timers, and pageshow (or the page shown again) beats at
//    once; only a pagehide that ends the page writes 0.
//  - "SHOWN" IS THIS TAB'S OWN MEMORY, never mirrored, so another tab always learns how a send ended.
//  - PRUNED INTO A TOMBSTONE: every tab decides from the facts alone that an entry is resolved and older than 24 hours, or is a voucher
//    read that never asked the wallet (askedAt null, no hash) 24 hours after its last fact; the one exception (tenth review) is a voucher
//    read this page life still holds, which its own late heartbeat never prunes (a laptop that slept a day with the read open). Its key then
//    keeps a tombstone {id, chainId, account, hash, end, refused, unlock, gone} for 30 days: a late tab's copy with fewer facts merges INTO
//    it and stays resolved, never written back as pending; only a hash the tombstone did not resolve (a send the wallet made after all)
//    brings the entry back, pending. A tab holding a promise keeps its facts aside (`held`) for that hash.
//  - A KEY UNDER hook.sends. THAT CANNOT BE READ COUNTS AS A LOCK: its text is never rewritten or erased (no heartbeat, merge, tombstone
//    or compaction writes to it), except by its own unlock (`forget`), which removes that key only.
//  - THE SEVENTH BUILD'S ONE BLOB (`hook.sends`, never deployed): read once in its old shape; every entry with no final receipt comes in
//    as its own entry with its old status as facts (pending, with or without a hash, its askedAt kept; an unlock as that unlock; a refusal
//    with no hash as that refusal), whatever its age, and leaves the blob once it is done here (twentieth review: the blob shrinks); an
//    entry with a final receipt is done, and an entry that cannot be read leaves with it. It never locks another wallet.
//  - A storage that is missing, blocked or broken changes nothing but that: the ledger works in memory, and says so (eleventh review;
//    measured since the twentieth): `durable()` is a fresh probe at the moment of asking (a write, read and remove of a probe key outside
//    hook.sends.), `fault()` its cause or the cause of this tab's last write that did not land, and `unsaved(id)` what storage holds for
//    that entry now. On Ethereum the pages ask no wallet to send unless durable() is true and the send's own record read back.
//  - A COPY WHOSE KEY IS GONE (eleventh review; twenty-second: whatever its age) is written back while keep() keeps it: a pending send that
//    was asked or has a hash, at any age (a page frozen with an old copy brings it back pending, the safe direction: its receipt or the
//    person's unlock ends it), or a never-asked one under a day old.
//  - THE LAST GATE (twelfth review, 2026-11-25): `lastGate(id)`, run by every page right before eth_sendTransaction, after any network
//    switch and wallet read: (a) every key read again; (b) its own entry still pending, not unlocked, not dropped, no hash; (c) no other
//    entry of the same wallet, network and kind pending (a hash that came late to a send unlocked meanwhile, another tab's send) and no record
//    this page cannot read; (d) its ask written, and, where the storage must hold the ledger (Ethereum), read back from storage. Any failure
//    drops the entry (the wallet was never asked to send) and answers why.
//  - A TOMBSTONE NEVER SWALLOWS A FACT IT LACKS (twelfth review): it keeps askedAt and erred too, and a copy carrying an ask, a hash, an
//    error or an end the tombstone does not hold brings the entry back, merged.
//  - THE SWITCH PROMPT IS A FACT TOO (`switching`, per tab: 1 while that tab's wallet is asked to switch networks for the entry, 0 once that
//    ended, final), mirrored so another tab says the wallet is asked to switch, never that the send is read on the chain (a hint for words).
//  - FACTS STORAGE DOES NOT HOLD are said per entry (`unsaved(id)`, measured since the twentieth review): its facts (a hash) live in this
//    page's memory only.
//  - THIRTEENTH REVIEW (2026-11-25): those entries are listed page-wide (`unsavedSends`), whatever wallet the page shows; a key that turned
//    unreadable holds none of this tab's facts; a key whose id this tab holds the facts of a pending send for is never offered for Forget
//    here (its facts go back once it is forgotten elsewhere); a full read drops every unreadable key no longer in storage; a gate stop leaves
//    no pending copy of the never-asked entry in storage.
//  - FOURTEENTH REVIEW (2026-11-25): "holds the facts of" means facts THIS TAB WROTE (`wrote`): an entry it opened, or one it wrote an ask,
//    a hash, an unlock, an error or an end of. A copy only READ from another tab is not this tab's: when its key spoils, the copy is dropped
//    here and the key is listed by unreadable() with its Forget, like any record this page cannot read. A key of this tab's own send that
//    spoils locks only that send's wallet, network and kind (this tab knows what it is), and its facts count as not saved (`unsaved`).
//  - FIFTEENTH REVIEW (2026-11-25): a copy only READ from another tab that carries a hash or an ask (`kept`) is never dropped when its key
//    spoils: this tab keeps its facts in memory (a known hash is never thrown away), it stays pending, locks only its own wallet, network
//    and kind, and counts as not saved (said page-wide with its hash, its Check again and its unlock). Its unlock follows the 60 s rule of
//    stored facts (`unlockable`), with or without a hash. The Forget of that key (pressed in another tab, or a stale button) removes the key
//    but not these facts, which are written back at once. A read copy with neither a hash nor an ask is dropped as before. A Forget of any
//    key whose facts this tab holds writes them back at once. The last gate refuses an entry opened more than a day ago in this page life
//    ("waited": a page frozen for days asks nothing).
//  - SIXTEENTH REVIEW (2026-11-25): A KEPT COPY NEVER OFFERS AN UNLOCK WHILE ITS KEY IS SPOILED (its writer's heartbeats and hash cannot
//    land on that key, so its stored facts are frozen and the 60 s rule would free the wallet beside a live request): `unlockable` and
//    `unlockAt` say no, and `unlock` writes nothing. Its way out is `repair(id, shown)`: the spoiled text is removed only while it still
//    equals what the page showed (as forget re-reads it), and this tab's kept facts are written back at once, as a change (its `at` now),
//    so the live writer's next heartbeat and its hash land again; then the normal rules apply.
//  - SEVENTEENTH REVIEW (2026-11-25): REPAIR NEVER ERASES. `repair` writes the kept facts with setItem over the spoiled key (setItem replaces
//    the value; nothing is removed first), and only once that write reads back equal is the key no longer unreadable here. A write that fails
//    (site data full) leaves the spoiled text in storage untouched, the key unreadable here, the copy kept and pending, and `repairFailed`
//    says so. A Repair whose shown text is stale reads the key again (the page draws what it holds now). The seventh build's blob is removed
//    only once every entry it carried was written and read back. `hashed` takes only a 0x-prefixed 32-byte hex hash (`isTxHash`): anything
//    else is never stored as a hash; the entry is marked erred (the pages say the wallet's own words).
//  - EIGHTEENTH REVIEW (2026-11-25): THE OLD BLOB NEVER WRITES OVER WHAT IT DOES NOT OWN: `legacy` writes an entry only where its key is
//    absent; a key holding a tombstone is left to the tombstone's law (a hash it resolved stays resolved; only a hash it did not resolve
//    brings the entry back, as write() does); a key holding text this page cannot read is never written over: the blob's copy is kept here
//    (a kept copy: it locks only its own wallet, network and kind, and is repaired by the person). The blob is read at most once per page
//    life. `fault()` says what failed (`StorageFault`: site data full, blocked, or a write that did not read back); a failed Repair answers
//    by that cause too.
//  - NINETEENTH REVIEW (2026-11-25): A WALLET'S ANSWER THAT IS NOT A HASH IS A STORED FACT (`badAnswer`, set once, plain text of at most
//    ANSWER_MAX characters), so a reload or another tab says the same words.
//  - TWENTIETH REVIEW (2026-11-25): SAVED IS MEASURED, NOT REMEMBERED. Five rounds in a row found a new way for a set of ids whose write
//    once failed to lock the storage's trust for good (a kept copy, Check again on one, another tab storing the same facts, a refused entry
//    nobody writes again, a write that did not hold): it recorded a PAST event and was cleared only by a later write of the same id. It is
//    gone, with every flag kept from before. Now: `durable()` is a fresh probe at the moment of asking (no flag, no cache); `fault()` is
//    that probe's cause, else the cause of this tab's last write that did not land (cleared by the next one that lands and reads back);
//    `unsaved(id)` is derived when asked: this tab's facts of that entry are not all in what storage holds for its key NOW (a stored copy
//    without one of them, a tombstone that lacks one, a key this page cannot read, or no copy where the ledger would write one back), so
//    another tab storing the same facts clears it, a write that did not hold shows it, and a refused, never-asked entry (no fact anyone
//    needs) is not unsaved. `unsavedSends` lists every pending entry so measured, kept copies too, and every entry ended here whose key
//    cannot be read (with its Repair, or said ended beside its Forget). A Tip or a claim on Ethereum is asked only while durable() is true
//    AND its own open() read back; the last gate probes again and reads its ask back. An entry's unsaved state never locks a wallet but its
//    own. NO RELEASE BY AGE: the old blob imports every entry whose key is absent, whatever its age, and SHRINKS: an entry leaves the blob
//    once it is done here (written and read back, already that record, left to its tombstone, ended, or unreadable); the blob is rewritten
//    with the rest and removed when none is left. So a landed send never comes back from a blob this build shrank (a blob an earlier build
//    kept whole can bring one back pending, the safe direction: Check again ends it), and a pending hashed one is released only by its own
//    receipt or the person's unlock.
//  - TWENTY-FIRST REVIEW (2026-11-26): NO RELEASE BY AGE IN keep() ITSELF: an entry storage lacks is kept and written back while it is
//    pending and was asked (askedAt), with or without a hash, whatever its age; only a never-asked entry ages out (a day). An asked, hashless,
//    erred send leaves only by the person's unlock or a stored end. A TAB'S OWN SPOILED KEY IS REPAIRED (`repairable`): `repair` writes this
//    tab's own pending send's facts over its spoiled key as it does a kept copy's (setItem, nothing removed first, unreadable here until the
//    read-back), so its hash no longer lives only in this page's memory.
//  - TWENTY-SECOND REVIEW (2026-11-26): NO RELEASE BY AGE IN THE WRITE-BACK EITHER: the full read writes back EVERY entry keep() keeps
//    whose key is absent, whatever its age (it wrote back only within the 30-day tombstone horizon, so a send asked 31 days before site
//    data was cleared lived in one tab's memory and a new tab's send of that wallet passed the last gate).
//  - TWENTY-THIRD REVIEW (2026-11-26): AN UNLOCK SETTLES BEFORE IT RELEASES (above: what holds under per-tab caches). Every page's unlock
//    button (no request, checked, a wallet's answer that is not a hash, an erred send) runs `unlockSettled`; the page says "Checking…"
//    meanwhile, and a press that did not unlock says why (another tab holds the send, or its record changed).
//  - TWENTY-FOURTH REVIEW (2026-11-26): THE LAST GATE SETTLES ACROSS TABS TOO. Under per-tab caches two tabs opening a send of the same
//    wallet, network and kind within the few ms before each other's write reaches their cache would both pass the gate's step (c). So on
//    Ethereum the gate holds the browser's Web Lock (navigator.locks) "hook.send.<chainId>.<wallet lower case>.<kind>", exclusive and taken
//    only if available (`sendLock`, which every page awaits right before the gate; the gate itself answers "busy" for a chain-1 entry whose
//    lock this tab does not hold): from the gate until this send's record has its hash saved (or the wallet refused, or erred and that is
//    saved, or the send ended, was dropped or unlocked), then SETTLE_MS more, so every other tab's cache holds that record before another
//    gate of that wallet and kind can pass. A press that cannot take the lock is refused, its wallet never asked to send. The browser
//    releases a lock when its tab closes. `anyPending` says whether ANY send is pending in the ledger (every wallet, kind and network, saved
//    or not, or a record this page cannot read): while it is, no page says to free or clear site data (freeing it erases those records).
//    THE REMAINING LIMITS: (1) a browser WITHOUT navigator.locks (the Web Locks API) keeps the behaviour before this review: two tabs
//    opening a send of one wallet inside the cache-sync window can both pass the gate; (2) a FROZEN HOLDER: a tab in the back/forward cache,
//    or frozen by the browser, whose wallet request is still open, answers nothing over the channel and writes nothing, so the person's
//    unlock press elsewhere releases that send by the rule (their word that the wallet shows no request); if that wallet answers after all,
//    a late hash reopens it (the entry is pending again, said as sent after all).
//  - TWENTY-FIFTH REVIEW (2026-11-26): HELD IS A SEND A WALLET MAY HAVE SEEN, READ FRESH. `anyPending` counts exactly the entries keep()
//    keeps for good (asked, or a hash, or erred), of every wallet, kind and network, in this tab's memory and in the promises it holds live,
//    plus a record this page cannot read; a never-asked entry (a voucher read, a claim stopped before its wallet was asked to send, a press
//    dropped before the gate) never makes it true, in any tab. It reads every key again first (as the gate and sendable do), and so does
//    `resume` (pageshow, visibilitychange): a page restored from the back/forward cache, whose 'storage' events were lost, sees other tabs'
//    sends. `heldSends` lists those entries, so the pages name each one (what, wallet, network, where to finish it). A press in the SAME tab
//    within SETTLE_MS of its own ended send of that wallet and kind waits that settle out (at most SETTLE_MS + LOCK_MARGIN_MS) and then asks
//    for the lock, instead of answering "busy". Two more limits of the lock, stated: (3) the lock is released SETTLE_MS after this send's
//    record is saved, on the reading that every other tab's cache takes a write within that time; a cache that takes the write later than
//    SETTLE_MS lets a second tab pass the gate for that wallet and kind (the twenty-fifth review's model, each cache taking writes LAG ms
//    late, in order: clean at a LAG of 700 ms or less over 3000 runs, a second pass at 900 ms and above); (4) a frozen tab keeps its lock
//    (no timer, no event runs there) until it thaws or closes, so after the person unlocks that tab's send elsewhere, the next press of that
//    wallet may wait for that tab: it is refused with words that say to finish that send there or close that tab.

import type { Hex } from "viem";
import type { Built } from "./calls";

/** A badge voucher as the host site answers it (the claim it signed, and what it is for). */
export type Voucher = { ok: true; again: boolean; step: { to: `0x${string}`; data: Hex }; chainId?: number; badges?: string };
export type SendStatus = "pending" | "landed" | "refused" | "unlocked";
/** A final receipt: its status and block. */
export type SendEnd = { status: "success" | "reverted"; block: bigint };
/** The person's unlock: when, and the hash (or none) the page showed at the press. */
export type Unlock = { at: number; sawHash: Hex | null };
/** Each tab's heartbeat for this entry, by tab: live while its `until` (ms) is ahead; 0 is final for that tab. */
export type Live = Record<string, number>;
type Common = {
  id: string;
  chainId: number;
  /** lower case */
  account: string;
  hash: Hex | null;
  /** when the wallet was asked (ms); null while a claim's voucher is still read before the wallet is asked */
  askedAt: number | null;
  end?: SendEnd;
  refused?: true;
  /** the wallet gave an error other than the person's refusal after it was asked: whether it sent cannot be told */
  erred?: true;
  /** the wallet's answer to the send that is not a transaction hash, as plain text (`answerText`), set once (nineteenth review) */
  badAnswer?: string;
  unlock?: Unlock;
  live?: Live;
  /** each tab's switch-network prompt for this entry: 1 while its wallet is asked to switch, 0 once that ended (final for its tab) */
  switching?: Live;
  /** the last change (ms), for the 24-hour prune and the unlock's wait */
  at: number;
};
export type JarFacts = Common & { kind: "jar"; call: Built };
export type ClaimFacts = Common & { kind: "claim"; voucher: Voucher };
/** An entry as it is stored: facts only. */
export type SendFacts = JarFacts | ClaimFacts;
/** A pruned entry, kept 30 days under its key: what resolved it, its ask and a wallet error (twelfth review: a copy with a fact the
 *  tombstone lacks brings the entry back), and when it was pruned. */
export type Grave = { id: string; chainId: number; account: string; hash: Hex | null; askedAt?: number; erred?: true; end?: SendEnd; refused?: true; unlock?: Unlock; gone: number };
/** Why the last gate stopped a send (the entry is dropped), or "ok": its ask written (and read back where the storage must hold it). */
export type GateAnswer = "ok" | "unlocked" | "gone" | "stopped" | "other" | "unsaved" | "unread" | "waited" | "busy";
/** What a Repair did (seventeenth review): written back and read back equal; not written (site data full: the spoiled text stays, the copy
 *  stays kept); the key no longer held the text shown (read again, nothing written); or no kept copy of that id here. */
export type RepairAnswer = "repaired" | StorageFault | "changed" | "none";
/** Why the storage does not hold what it is given (eighteenth review): a quota error (site data full), any other refusal (site data blocked,
 *  or no storage at all), or a write that did not read back as written. */
export type StorageFault = "full" | "blocked" | "unwritten";
/** A storage error by its cause: a quota error (its name, its message, or the codes browsers give it) is "full"; any other is "blocked". */
export function faultOf(e: unknown): StorageFault {
  const o = e as { name?: unknown; message?: unknown; code?: unknown } | null;
  if (o && typeof o === "object" && (o.code === 22 || o.code === 1014 || [o.name, o.message].some((x) => typeof x === "string" && /quota/i.test(x)))) return "full";
  return "blocked";
}
/** What a page reads besides the facts: derived, never stored. */
type Derived = {
  status: SendStatus;
  /** a hash arrived after an unlock that did not see it: the wallet sent it after all */
  reopened?: true;
  /** the final receipt's block */
  block?: bigint;
};
export type JarEntry = JarFacts & Derived;
export type ClaimEntry = ClaimFacts & Derived;
export type SendEntry = JarEntry | ClaimEntry;
export type SendKind = SendEntry["kind"];
type Opening = { chainId: number; account: string; asked: boolean } & ({ kind: "jar"; call: Built } | { kind: "claim"; voucher: Voucher });

export type Ledger = {
  /** every entry of one wallet on one network not yet shown in this tab once resolved, oldest first; of one kind when given */
  list(chainId: number, account: string, kind?: SendKind): SendEntry[];
  /** the pending ones of those */
  pending(chainId: number, account: string, kind?: SendKind): SendEntry[];
  /** a pending entry of these, or a record this page cannot read */
  locked(chainId: number, account: string, kind?: SendKind): boolean;
  get(id: string | null | undefined): SendEntry | undefined;
  /** every key read from storage again now (before a lock is asked: another tab's write whose event has not run yet) */
  fresh(): void;
  /** a new entry, pending, with an id of its own and this tab's heartbeat; `asked`: the wallet is asked now (else a claim's voucher is read
   *  first) */
  open(o: Opening): SendEntry;
  /** this entry's wallet is asked now: its time */
  asked(id: string): void;
  /** this entry's wallet request ended (an answer or a refusal): its heartbeat ends, final for this tab */
  answered(id: string): void;
  /** this entry's wallet gave an error that is not the person's refusal: it stays pending (erred), its heartbeat ends; `answer`: the wallet
   *  answered with something that is not a transaction hash (`answerText`), stored once (nineteenth review) */
  errored(id: string, answer?: string): void;
  /** this tab holds the wallet's promise (or the voucher read) for this entry */
  isLive(id: string | null | undefined): boolean;
  /** another tab's heartbeat for this entry is still ahead (a hint for words only) */
  liveElsewhere(id: string | null | undefined): boolean;
  /** a pending entry with no hash whose "no request" unlock may be offered now: in the tab that holds it, ASK_UNLOCK_MS after the ask; else
   *  once no other tab's heartbeat is ahead and ASK_UNLOCK_MS has passed since its askedAt, its last change and the last heartbeat stored
   *  in it (stored facts only: a reload never restarts the minute); never for a `kept` copy while its key is spoiled (sixteenth review:
   *  its writer's heartbeats cannot reach that key, so its stored facts are frozen; `repair` first) */
  unlockable(id: string | null | undefined): boolean;
  /** when that unlock may be offered (ms, the ledger's clock), from stored facts only; null for an entry with a hash, resolved, a voucher
   *  read this tab still holds, or a `kept` copy (sixteenth review: repaired first) */
  unlockAt(id: string | null | undefined): number | null;
  /** this entry may still go to the wallet now: read from storage first, pending by its own facts (no unlock in any tab, no end, no
   *  refusal) and no hash. Asked right before eth_sendTransaction: an unlock pressed meanwhile (a long network switch) stops the send. */
  sendable(id: string | null | undefined): boolean;
  /** this entry's hash, from the flow that holds its promise; only a 0x-prefixed 32-byte hex hash (seventeenth review): anything else is never
   *  stored as a hash, the entry is marked erred instead (whether it sent cannot be told) */
  hashed(e: string | { id: string }, hash: Hex): SendEntry | undefined;
  /** this entry's end by its own receipt (or, for a claim, the facts about it); "refused" with no end: the wallet refused, no hash */
  resolve(id: string | null | undefined, status: "landed" | "refused", end?: SendEnd): void;
  /** the person's unlock, pressed where the page showed `saw` (a hash, or none): the entry is read from storage first, and nothing is
   *  written when it holds another hash by then, or, for none, when it is not `unlockable` there. Answers the entry as it stands after. */
  unlock(id: string | null | undefined, saw: Hex | null): SendEntry | undefined;
  /** THE PERSON'S UNLOCK PRESS, SETTLED (twenty-third review): what every page's unlock button runs. The key read again, every live tab
   *  of this page asked over the channel for its facts of that id, SETTLE_MS waited, the key read again; `unlock` runs only when no tab
   *  that holds the send's wallet request answered and no fact appeared meanwhile (an answer's facts, or another tab's write that reached
   *  this tab's cached storage late); else the facts are merged and nothing is unlocked. */
  unlockSettled(id: string | null | undefined, saw: Hex | null): Promise<UnlockAnswer>;
  /** the same in two steps (`unlockSettled` waits SETTLE_MS between them): the press (the key read, the tabs asked), then its end */
  unlockPress(id: string | null | undefined, saw: Hex | null): { finish(): UnlockAnswer };
  /** a claim whose wallet was never asked (its voucher read stopped it): ended, nothing went out */
  drop(id: string | null | undefined): void;
  /** this tab showed this resolved entry: every resolved entry of its key and kind leaves this tab's lists (never another tab's) */
  shown(id: string | null | undefined): void;
  /** the keys under hook.sends. this page cannot read, but for a key whose id this tab holds a pending send's facts for (thirteenth review:
   *  never offered for Forget here; its facts go back once another tab forgets it) */
  unreadable(): string[];
  /** the text of a key this page cannot read, as it read it (what the page shows the person) */
  unreadText(key: string): string | null;
  /** the person's unlock of a record this page cannot read, pressed where the page showed `shown`: that key is read again at the press and
   *  removed only while it still holds exactly that text; otherwise nothing is done (the record changed) and the page is told */
  forget(key: string, shown: string): void;
  /** the storage holds what it is given NOW: a fresh probe (write, read, remove of the probe key) at the moment of asking, never a flag kept
   *  from before (twentieth review); false when it is missing or blocked, the write throws, or it does not read back */
  durable(): boolean;
  /** why the storage does not hold what it is given: the fresh probe's cause, else the cause of this tab's last write that did not land
   *  (until the next one that lands and reads back), else null (twentieth review) */
  fault(): StorageFault | null;
  /** this entry holds an unlock fact (in memory, in the promise this tab holds, or in its tombstone) */
  everUnlocked(id: string | null | undefined): boolean;
  /** the wallet is asked to SWITCH network for this entry (no send asked yet): this page's memory, and mirrored as the entry's
   *  `switching` fact for other tabs' words; the page is told */
  switching(id: string, on: boolean): void;
  isSwitching(id: string | null | undefined): boolean;
  /** another tab, with a current heartbeat, marks this entry as asking its wallet to switch networks (a hint for words only) */
  switchingElsewhere(id: string | null | undefined): boolean;
  /** THE LAST GATE, right before eth_sendTransaction (twelfth review): every key read again; this entry still sendable; no other entry of
   *  its wallet, network and kind pending and no record this page cannot read; then its ask written and, with `durable`, read back from
   *  storage. Any failure drops the entry (its wallet was never asked to send) and answers why. */
  lastGate(id: string, o: { durable: boolean }): GateAnswer;
  /** TWENTY-FOURTH REVIEW: the send lock of this entry's wallet, network and kind (Web Locks, exclusive, only if available), taken right
   *  before the last gate on Ethereum: "taken" (held from now until its hash is saved, it is refused or erred and that is saved, or it ended,
   *  was dropped or unlocked, then SETTLE_MS more), "busy" (another tab holds it: the gate answers "busy"), "none" (no lock is needed: off
   *  Ethereum, or a browser without navigator.locks, today's behaviour) */
  sendLock(id: string): Promise<"taken" | "busy" | "none">;
  /** TWENTY-FOURTH REVIEW: a send is pending in the ledger, of any wallet, kind and network, saved or not, or a record this page cannot read
   *  (it may be one): while it is, no page says to free or clear site data. TWENTY-FIFTH REVIEW: only a send a wallet may have seen (asked,
   *  hashed or erred; never a never-asked entry), every key read again first. TWENTY-SIXTH REVIEW: `chainId`: only that network's sends
   *  (the pages pass Ethereum's: a valueless claim on the test network never holds the storage remedy back), and every unreadable record */
  anyPending(chainId?: number): boolean;
  /** TWENTY-FIFTH REVIEW: the sends `anyPending` counts (a send a wallet may have seen: asked, hashed or erred, still pending), of every
   *  wallet, kind and network, every key read again first, oldest first: each is named where the hold words are said; `chainId`: only
   *  that network's (twenty-sixth review) */
  heldSends(chainId?: number): SendEntry[];
  /** measured when asked (twentieth review): this tab's facts of this entry are not all in what storage holds for its key now (a copy
   *  without one, a tombstone that lacks one, a key this page cannot read, or no copy where the ledger would write one back): they live in
   *  this page's memory only */
  unsaved(id: string | null | undefined): boolean;
  /** a copy only read from another tab, with a hash or an ask, whose key spoiled: its facts are held in this page's memory (fifteenth
   *  review), said page-wide; never unlocked while its key is spoiled, only repaired (sixteenth review) */
  kept(id: string | null | undefined): boolean;
  /** a record "Repair that record" writes back (twenty-first review): a `kept` copy, or this tab's own pending send whose key spoiled (its
   *  facts, a hash among them, in this page's memory only until it is repaired) */
  repairable(id: string | null | undefined): boolean;
  /** "Repair that record" of a `kept` copy (sixteenth review): its key read again at the press; only while it still holds exactly `shown`
   *  (or nothing), this tab's kept facts are written over it with setItem (a change: its `at` now), so the writer's heartbeats and hash land
   *  again. Seventeenth review: nothing is removed first; the key stops being unreadable here only once the write reads back equal; a write
   *  that fails leaves the spoiled text, the key and the kept copy as they were ("full"); a stale `shown` reads the key again ("changed").
   *  The page is told every time. */
  repair(id: string, shown: string): RepairAnswer;
  /** this kept copy's last Repair could not write, by its cause (eighteenth review), or null: said beside its Repair button */
  repairFailed(id: string | null | undefined): StorageFault | null;
  /** every pending entry of this network this page holds that is `unsaved`, of any wallet and kind (thirteenth review: said page-wide,
   *  whatever wallet the page shows now), kept copies too, and every entry ended here (its final receipt) whose key cannot be read (twentieth
   *  review: with its Repair, or said ended beside its Forget), oldest first */
  unsavedSends(chainId: number): SendEntry[];
  /** the page goes away (pagehide): its timers stop; `persisted` (the back/forward cache) writes nothing, else every heartbeat of this
   *  tab ends, final */
  leave(persisted?: boolean): void;
  /** the page is shown again (pageshow, visibilitychange to visible): every key is read again (twenty-fifth review: its 'storage' events may
   *  have been lost meanwhile) and the page told of a change, then every entry this tab still holds beats at once, and on */
  resume(): void;
  /** told after every change, this tab's or another's, and when another tab's heartbeat runs out */
  subscribe(fn: () => void): () => void;
};

/** What a settled unlock press did (twenty-third review): unlocked; not, because another live tab holds that send's wallet request
 *  ("held") or a fact of it appeared while the press settled ("changed"); or not, by the ledger's own rules ("refused": a hash or an end it
 *  holds by then, a kept copy, a press not offered). `entry`: the entry as it stands after. */
export type UnlockAnswer = { entry: SendEntry | undefined; why: "unlocked" | "held" | "changed" | "refused" };
/** The other tabs of this page, by a BroadcastChannel ("hook.sends") in the page (twenty-third review): what an unlock press asks. */
export type SendsChannel = { postMessage(m: unknown): void; addEventListener?(type: "message", fn: (e: { data?: unknown }) => void): void; close?(): void };
export const CHANNEL_NAME = "hook.sends";
/** How long an unlock press waits for another tab's answer and for another tab's write to reach this tab's cached storage (a few ms). */
export const SETTLE_MS = 750;
/** How much longer than SETTLE_MS a press in the same tab waits for its own ended send's lock to be let go (twenty-fifth review). */
export const LOCK_MARGIN_MS = 250;
/** The browser's Web Locks (navigator.locks) as the ledger uses them (twenty-fourth review): `cb` gets the lock, or null when it is not
 *  available; the lock is held until the promise `cb` returns settles. */
export type SendLocks = { request(name: string, opts: { mode: "exclusive"; ifAvailable: true }, cb: (lock: unknown) => unknown): Promise<unknown> };
/** The send lock's name (twenty-fourth review): one per network, wallet and kind. */
export const lockName = (chainId: number, account: string, kind: SendKind): string => `hook.send.${chainId}.${account.toLowerCase()}.${kind}`;

type KeyValue = { getItem(key: string): string | null; setItem(key: string, value: string): void; removeItem?(key: string): void; key?(i: number): string | null; readonly length?: number };
type Timer = (fn: () => void, ms: number) => () => void;
export const SENDS_PREFIX = "hook.sends.";
/** The seventh build's ledger, one blob under one key: read once in its old shape, then removed. */
export const LEGACY_KEY = "hook.sends";
export const keyOf = (id: string): string => `${SENDS_PREFIX}${id}`;
/** The key a page life writes, reads and removes once to learn whether the storage holds what it is given (outside hook.sends.). */
export const PROBE_KEY = "hook.probe";
/** How long a heartbeat holds (90 s: a hidden tab's timers may run once a minute), and how often the tab holding a promise writes it. */
export const LIVE_MS = 90_000;
export const BEAT_MS = 5000;
/** A "no request" unlock waits this long after the ask, and, for another tab's ask, after its last stored fact or heartbeat. */
export const ASK_UNLOCK_MS = 60_000;
const DAY_MS = 86_400_000;
/** A tombstone is kept this long after its prune. */
const GRAVE_MS = 30 * DAY_MS;
const HASH_RE = /^0x[0-9a-fA-F]{64}$/;
/** A transaction hash as the ledger stores one: 0x and 32 bytes of hex (seventeenth review: a wallet's other answer is never stored). */
export const isTxHash = (h: unknown): h is Hex => typeof h === "string" && HASH_RE.test(h);
const UINT_RE = /^\d+$/;
/** The most characters of a wallet's answer that is not a hash the ledger stores (nineteenth review). */
export const ANSWER_MAX = 200;
/** A wallet's answer that is not a transaction hash as the ledger stores it and the pages quote it: its JSON text (or its string form), every
 *  control or line-separator character a space, at most ANSWER_MAX characters (nineteenth review). */
export function answerText(answer: unknown): string {
  let text: string;
  try {
    text = typeof answer === "string" ? JSON.stringify(answer) : (JSON.stringify(answer) ?? String(answer));
  } catch {
    text = String(answer);
  }
  return plainAnswer(text);
}
/** Text as the ledger stores a wallet's answer: every control or line-separator character a space, at most ANSWER_MAX characters. */
function plainAnswer(raw: string): string {
  const text = raw.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g, " ");
  if (text.length <= ANSWER_MAX) return text;
  const cut = text.slice(0, ANSWER_MAX);
  // never half of a surrogate pair
  return /[\ud800-\udbff]$/.test(cut) ? `${cut.slice(0, -1)} ` : cut;
}
const isAnswer = (a: unknown): a is string => typeof a === "string" && a.length <= ANSWER_MAX && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(a);
const ours = (key: string) => key === LEGACY_KEY || key.startsWith(SENDS_PREFIX);

let made = 0;
/** An id no other entry has: the time, a count of this page life, and a random part (another tab's count starts at 0 too). */
const newId = (): string => `${Date.now().toString(36)}-${(made++).toString(36)}-${Math.random().toString(36).slice(2, 12)}`;

/** The status, from the facts: an end decides; else refused with no hash; else an unlock that saw the hash the entry has; else pending. */
export function statusOf(f: SendFacts): SendStatus {
  if (f.end) return f.end.status === "success" ? "landed" : "refused";
  if (f.refused && !f.hash) return "refused";
  if (f.unlock && f.unlock.sawHash === f.hash) return "unlocked";
  return "pending";
}

// per tab: a 0 is final for that tab, else the later `until` (a join per key, so a join of the whole)
const mergeLive = (a: Live | undefined, b: Live | undefined): Live | undefined => {
  if (!a) return b;
  if (!b) return a;
  const out: Live = { ...a };
  for (const [tab, until] of Object.entries(b)) {
    const was = out[tab];
    out[tab] = was === undefined ? until : was === 0 || until === 0 ? 0 : Math.max(was, until);
  }
  return out;
};

const laterUnlock = (a: Unlock, b: Unlock): Unlock => {
  if (a.at !== b.at) return b.at > a.at ? b : a;
  return (b.sawHash ?? "") < (a.sawHash ?? "") ? b : a;
};

/** Two copies of one entry as one: `base` (the stored copy) first, each fact by its own rule; only ever adds facts. */
export function merge<T extends SendFacts>(base: T, other: SendFacts): T {
  const askedAt = base.askedAt === null ? other.askedAt : other.askedAt === null ? base.askedAt : Math.min(base.askedAt, other.askedAt);
  const end = base.end ?? other.end;
  const refused = base.refused || other.refused;
  const erred = base.erred || other.erred;
  // set once: the first answer stored is kept (nineteenth review)
  const badAnswer = base.badAnswer ?? other.badAnswer;
  // the latest press; two in one millisecond: the one that saw no hash (or the smaller hash), so the pick is the same in every order
  const unlock = !base.unlock ? other.unlock : !other.unlock ? base.unlock : laterUnlock(base.unlock, other.unlock);
  const live = mergeLive(base.live, other.live);
  const switching = mergeLive(base.switching, other.switching);
  const { end: _e, refused: _r, erred: _x, badAnswer: _a, unlock: _u, live: _l, switching: _w, ...rest } = base;
  return {
    ...rest,
    hash: base.hash ?? other.hash,
    askedAt,
    at: Math.max(base.at, other.at),
    ...(end ? { end } : {}),
    ...(refused ? { refused: true as const } : {}),
    ...(erred ? { erred: true as const } : {}),
    ...(badAnswer !== undefined ? { badAnswer } : {}),
    ...(unlock ? { unlock } : {}),
    ...(live ? { live } : {}),
    ...(switching ? { switching } : {}),
  } as T;
}

/** An entry's facts as the mirror keeps them, in one fixed order (every bigint as a string): two copies with the same facts are the same text. */
export function textOf(f: SendFacts): string {
  const x: Record<string, unknown> = { id: f.id, kind: f.kind, chainId: f.chainId, account: f.account, hash: f.hash, askedAt: f.askedAt, at: f.at };
  if (f.end) x.end = { status: f.end.status, block: f.end.block.toString() };
  if (f.refused) x.refused = true;
  if (f.erred) x.erred = true;
  if (f.badAnswer !== undefined) x.badAnswer = f.badAnswer;
  if (f.unlock) x.unlock = { at: f.unlock.at, sawHash: f.unlock.sawHash };
  if (f.live) x.live = Object.fromEntries(Object.entries(f.live).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
  if (f.switching) x.switching = Object.fromEntries(Object.entries(f.switching).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
  if (f.kind === "jar") x.call = { name: f.call.name, to: f.call.to, data: f.call.data, value: f.call.value.toString(), suffix: f.call.suffix, words: f.call.words };
  else x.voucher = f.voucher;
  return JSON.stringify(x);
}

/** One entry's facts read back from its text, or null when it is not a whole entry (then it is kept as text, never erased). */
export function entryOf(text: string): SendFacts | null {
  let x: Record<string, unknown>;
  try {
    x = JSON.parse(text) as Record<string, unknown>;
  } catch {
    return null;
  }
  if (!x || typeof x !== "object" || Array.isArray(x)) return null;
  const { id, chainId, account, hash, askedAt, at, kind } = x;
  if (typeof id !== "string" || typeof chainId !== "number" || typeof account !== "string" || typeof at !== "number") return null;
  const isHash = (h: unknown) => h === null || (typeof h === "string" && HASH_RE.test(h));
  if (!isHash(hash) || !(askedAt === null || typeof askedAt === "number")) return null;
  const e0 = x.end as { status?: unknown; block?: unknown } | undefined;
  let end: SendEnd | undefined;
  if (e0 !== undefined) {
    if (!e0 || (e0.status !== "success" && e0.status !== "reverted") || typeof e0.block !== "string" || !UINT_RE.test(e0.block)) return null;
    end = { status: e0.status, block: BigInt(e0.block) };
  }
  if (x.refused !== undefined && x.refused !== true) return null;
  if (x.erred !== undefined && x.erred !== true) return null;
  if (x.badAnswer !== undefined && !isAnswer(x.badAnswer)) return null;
  const u0 = x.unlock as { at?: unknown; sawHash?: unknown } | undefined;
  if (u0 !== undefined && (!u0 || typeof u0.at !== "number" || !isHash(u0.sawHash))) return null;
  const live = liveOf(x.live);
  if (live === null) return null;
  const switching = x.switching === undefined ? undefined : liveOf(x.switching);
  if (switching === null) return null;
  const common: Common = {
    id,
    chainId,
    account: account.toLowerCase(),
    hash: hash as Hex | null,
    askedAt: askedAt as number | null,
    at,
    ...(end ? { end } : {}),
    ...(x.refused === true ? { refused: true as const } : {}),
    ...(x.erred === true ? { erred: true as const } : {}),
    ...(typeof x.badAnswer === "string" ? { badAnswer: x.badAnswer } : {}),
    ...(u0 ? { unlock: { at: u0.at as number, sawHash: u0.sawHash as Hex | null } } : {}),
    ...(live ? { live } : {}),
    ...(switching ? { switching } : {}),
  };
  if (kind === "jar") {
    const c = x.call as Record<string, unknown> | undefined;
    if (!c || typeof c.name !== "string" || typeof c.to !== "string" || typeof c.data !== "string" || typeof c.value !== "string" || !UINT_RE.test(c.value)) return null;
    const call = { name: c.name, to: c.to, data: c.data, value: BigInt(c.value), suffix: typeof c.suffix === "string" ? c.suffix : null, words: typeof c.words === "string" ? c.words : "" } as Built;
    return { ...common, kind: "jar", call };
  }
  if (kind === "claim") {
    const v = x.voucher as { step?: { to?: unknown; data?: unknown } } | undefined;
    if (!v || typeof v !== "object" || !v.step || typeof v.step.to !== "string" || typeof v.step.data !== "string") return null;
    return { ...common, kind: "claim", voucher: v as Voucher };
  }
  return null;
}

/** The heartbeats as stored: {tab: until}, or the eighth build's one {tab, until}; undefined for none, null when not readable. */
function liveOf(l: unknown): Live | undefined | null {
  if (l === undefined) return undefined;
  if (!l || typeof l !== "object" || Array.isArray(l)) return null;
  const o = l as Record<string, unknown>;
  if (typeof o.tab === "string" && typeof o.until === "number" && Object.keys(o).length === 2) return { [o.tab]: o.until };
  const out: Live = {};
  for (const [tab, until] of Object.entries(o)) {
    if (typeof until !== "number") return null;
    out[tab] = until;
  }
  return out;
}

/** A tombstone's text, in one fixed order. */
export function graveText(g: Grave): string {
  const x: Record<string, unknown> = { id: g.id, chainId: g.chainId, account: g.account, hash: g.hash };
  if (g.askedAt !== undefined) x.askedAt = g.askedAt;
  if (g.erred) x.erred = true;
  if (g.end) x.end = { status: g.end.status, block: g.end.block.toString() };
  if (g.refused) x.refused = true;
  if (g.unlock) x.unlock = { at: g.unlock.at, sawHash: g.unlock.sawHash };
  x.gone = g.gone;
  return JSON.stringify(x);
}

/** A tombstone read back from its text, or null when the text is not one. */
export function graveOf(text: string): Grave | null {
  let x: Record<string, unknown>;
  try {
    x = JSON.parse(text) as Record<string, unknown>;
  } catch {
    return null;
  }
  if (!x || typeof x !== "object" || Array.isArray(x) || typeof x.gone !== "number") return null;
  const { id, chainId, account, hash } = x;
  const isHash = (h: unknown) => h === null || (typeof h === "string" && HASH_RE.test(h));
  if (typeof id !== "string" || typeof chainId !== "number" || typeof account !== "string" || !isHash(hash)) return null;
  const e0 = x.end as { status?: unknown; block?: unknown } | undefined;
  if (e0 !== undefined && (!e0 || (e0.status !== "success" && e0.status !== "reverted") || typeof e0.block !== "string" || !UINT_RE.test(e0.block))) return null;
  if (x.refused !== undefined && x.refused !== true) return null;
  if (x.erred !== undefined && x.erred !== true) return null;
  if (x.askedAt !== undefined && typeof x.askedAt !== "number") return null;
  const u0 = x.unlock as { at?: unknown; sawHash?: unknown } | undefined;
  if (u0 !== undefined && (!u0 || typeof u0.at !== "number" || !isHash(u0.sawHash))) return null;
  return {
    id,
    chainId,
    account: account.toLowerCase(),
    hash: hash as Hex | null,
    ...(typeof x.askedAt === "number" ? { askedAt: x.askedAt } : {}),
    ...(x.erred === true ? { erred: true as const } : {}),
    ...(e0 ? { end: { status: e0.status as "success" | "reverted", block: BigInt(e0.block as string) } } : {}),
    ...(x.refused === true ? { refused: true as const } : {}),
    ...(u0 ? { unlock: { at: u0.at as number, sawHash: u0.sawHash as Hex | null } } : {}),
    gone: x.gone,
  };
}

/** An entry's facts compacted into its tombstone. */
const graveFrom = (f: SendFacts, gone: number): Grave => ({
  id: f.id,
  chainId: f.chainId,
  account: f.account,
  hash: f.hash,
  ...(f.askedAt !== null ? { askedAt: f.askedAt } : {}),
  ...(f.erred ? { erred: true as const } : {}),
  ...(f.end ? { end: f.end } : {}),
  ...(f.refused ? { refused: true as const } : {}),
  ...(f.unlock ? { unlock: f.unlock } : {}),
  gone,
});
/** Two tombstones of one entry as one: every fact kept, the later prune. */
const mergeGraves = (a: Grave, b: Grave): Grave => {
  const f = merge(asFacts(a), asFacts(b));
  return graveFrom(f, Math.max(a.gone, b.gone));
};
const asFacts = (g: Grave, over?: SendFacts): SendFacts => {
  const { live: _l, switching: _w, erred: _x, ...base } = (over ?? { kind: "jar", call: {} }) as SendFacts;
  return {
    ...base,
    id: g.id,
    chainId: g.chainId,
    account: g.account,
    hash: g.hash,
    askedAt: g.askedAt ?? null,
    at: over?.at ?? 0,
    ...(g.erred ? { erred: true } : {}),
    ...(g.end ? { end: g.end } : {}),
    ...(g.refused ? { refused: true } : {}),
    ...(g.unlock ? { unlock: g.unlock } : {}),
  } as SendFacts;
};
/** A copy of an entry merged into its tombstone. A tombstone never swallows a fact it lacks (twelfth review): a copy that carries an ask, a
 *  hash, a wallet error or an end the tombstone does not hold brings the entry back, merged (a pruned read that asked the wallet after all,
 *  or a send the wallet made after all); else the tombstone, with every fact kept. */
function intoGrave(f: SendFacts, g: Grave): { back: SendFacts } | { grave: Grave } {
  const m = merge(f, asFacts(g, f));
  const lacks = (f.askedAt !== null && g.askedAt === undefined) || (f.hash !== null && g.hash === null) || (!!f.erred && !g.erred) || (!!f.end && !g.end);
  if (lacks) return { back: m };
  return { grave: graveFrom(m, g.gone) };
}

/** The person's own "no" in the wallet: EIP-1193's 4001, CAIP's 5000 (both viem's UserRejectedRequestError), or that error, found on the
 *  error or under its cause, data.originalError or data.cause (a wallet's wrapping), at most REFUSAL_DEPTH levels down (eleventh review). By
 *  code or name only, never by message. Any other error after the wallet was asked does not say whether it sent. */
const REFUSAL_DEPTH = 5;
export function isRefusal(e: unknown, depth = 0): boolean {
  if (depth > REFUSAL_DEPTH || !e || typeof e !== "object") return false;
  const o = e as { code?: unknown; name?: unknown; cause?: unknown; data?: { originalError?: unknown; cause?: unknown } | null };
  if (o.code === 4001 || o.code === 5000 || o.name === "UserRejectedRequestError") return true;
  const d = o.data && typeof o.data === "object" ? o.data : null;
  return [o.cause, d?.originalError, d?.cause].some((x) => isRefusal(x, depth + 1));
}

/** An entry as a page reads it: its facts and what is derived from them. */
function viewOf(f: SendFacts): SendEntry {
  const status = statusOf(f);
  return { ...f, status, ...(!f.end && f.hash && f.unlock && f.unlock.sawHash !== f.hash ? { reopened: true as const } : {}), ...(f.end ? { block: f.end.block } : {}) } as SendEntry;
}
/** The facts of an entry a page holds (a view): what is derived is left out. */
function factsOf(e: SendEntry | SendFacts): SendFacts {
  const { status: _s, reopened: _r, block: _b, ...f } = e as SendEntry;
  return f as SendFacts;
}

/**
 * A ledger in memory, mirrored into `storage` (localStorage in the page). `listen` is handed a function to call when another tab changed
 * the mirror (the page's 'storage' event, with its key, or null for all). `now` is the clock (ms); `o.tab` this page life's name in the
 * heartbeats; `o.timer` the timer for heartbeats and for another tab's heartbeat running out.
 */
export function sendLedger(
  storage: () => KeyValue | null | undefined = () => null,
  listen?: (changed: (key?: string | null) => void) => void,
  now: () => number = Date.now,
  o: { tab?: string; timer?: Timer; channel?: SendsChannel | null; settle?: (ms: number) => Promise<void>; locks?: SendLocks | null } = {},
): Ledger {
  const tab = o.tab ?? newId();
  const settleWait = o.settle ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const channel = o.channel ?? null;
  const locks = o.locks ?? null;
  /** the send locks this tab holds, by entry id (twenty-fourth review): their release, and whether it is scheduled */
  const lockHeld = new Map<string, { free: () => void; leaving: boolean; name: string }>();
  /** each send lock this tab asked for, by its name: settled once the browser let it go (twenty-fifth review: a press in this tab waits it out) */
  const lockGone = new Map<string, Promise<void>>();
  /** entries whose lock request could not be made (the API threw): no lock is needed for them, as without the API */
  const lockless = new Set<string>();
  /** this tab's unlock presses still settling, by their question: the answers other tabs sent (each tab's facts, and whether it holds
   *  that send's wallet request) */
  const asking = new Map<string, { text: string; holds: boolean }[]>();
  const timer: Timer =
    o.timer ??
    ((fn, ms) => {
      const h = setTimeout(fn, ms);
      return () => clearTimeout(h);
    });
  const mem = new Map<string, SendFacts>();
  /** keys of the mirror this tab could not read, with their raw text: never rewritten, removed only by their own unlock */
  const junk = new Map<string, string>();
  /** pruned entries' tombstones, by id */
  const graves = new Map<string, Grave>();
  /** entries whose wallet promise (or voucher read) this tab holds, each with the stop of its heartbeat's timer */
  const holding = new Map<string, () => void>();
  /** the last facts of every entry this tab holds: what its hash is written onto, should the entry be pruned meanwhile */
  const held = new Map<string, SendFacts>();
  /** entries this tab holds that the person unlocked here (another tab's unlock never releases this tab's own open request) */
  const unlockedHere = new Set<string>();
  /** resolved entries this tab showed: in no list of this tab any more */
  const shownHere = new Set<string>();
  /** entries whose wallet this tab asked to switch network, no send asked yet */
  const switchingHere = new Set<string>();
  /** entries this tab wrote a fact of (opened, asked, hashed, unlocked, erred, ended): its own, never a copy it only read */
  const wrote = new Set<string>();
  /** copies only read from another tab, with a hash or an ask, kept here when their key spoiled (fifteenth review) */
  const keptRead = new Set<string>();
  /** kept copies whose last Repair could not write, by its cause (seventeenth and eighteenth reviews) */
  const repairFull = new Map<string, StorageFault>();
  /** when this page life opened each entry it opened (its own clock): the last gate refuses one opened more than a day ago */
  const openedAt = new Map<string, number>();
  /** the cause of this tab's last write to the storage that did not land (a refusal by its cause, or a write that did not read back), until
   *  the next one that lands and reads back: a measure of the storage, never a record of which entries failed (twentieth review) */
  let writeFault: StorageFault | null = null;
  /** the seventh build's blob was read in this page life (eighteenth review: at most once) */
  let legacyRead = false;
  const fns = new Set<() => void>();
  let loaded = false;
  let expiry: (() => void) | null = null;
  /** the page is in the back/forward cache (its timers stopped), or gone (its heartbeats ended for good) */
  let paused = false;
  let gone = false;

  // every use is inside a try: a storage that is missing, blocked or broken is only that
  const box = (): KeyValue | null => {
    try {
      return storage() ?? null;
    } catch {
      return null;
    }
  };
  // a voucher read that never asked the wallet: no hash, no ask
  const orphan = (f: SendFacts) => f.askedAt === null && f.hash === null;
  // Resolved (or a voucher read that never asked the wallet) and a day past its last fact: pruned into a tombstone. Every tab decides it from
  // the facts alone, but a voucher read this page life still holds is no orphan here: its own late heartbeat (a laptop that slept a day)
  // never prunes it (tenth review). A tab holding a promise keeps its entry fresh with every heartbeat, and keeps its facts aside (`held`)
  // for the hash that may still come.
  const stale = (f: SendFacts) => (statusOf(f) !== "pending" || (orphan(f) && !holding.has(f.id))) && f.at < now() - DAY_MS;
  // An entry storage lacks (no key, not even a tombstone): written back while it is pending. TWENTY-FIRST REVIEW: NO RELEASE BY AGE, HERE
  // ITSELF: a send whose wallet was asked (askedAt), with or without a hash, erred or not, is kept whatever its age; it leaves only by its
  // own end, a refusal, or the person's unlock. Only a never-asked entry (no ask, no hash) older than a day is dropped here: no wallet was
  // asked to send it.
  const keep = (f: SendFacts) => statusOf(f) === "pending" && (f.hash !== null || f.askedAt !== null || f.at >= now() - DAY_MS);

  const elsewhere = (f: SendFacts, t = now()) => Object.entries(f.live ?? {}).some(([k, until]) => k !== tab && until > t);
  /** the last heartbeat stored in an entry, by any tab (a heartbeat holds LIVE_MS from its beat; a 0 is final and says nothing) */
  const lastBeat = (f: SendFacts) => Math.max(0, ...Object.values(f.live ?? {}).map((until) => (until > 0 ? until - LIVE_MS : 0)));
  /** when the "no request" unlock of another tab's ask may be offered: ASK_UNLOCK_MS after its ask, its last change and its last heartbeat,
   *  all stored facts (never a clock of this page life: a reload never restarts the minute) */
  const unlockAt = (f: SendFacts) => Math.max(f.askedAt ?? 0, f.at, lastBeat(f)) + ASK_UNLOCK_MS;
  /** that time in this tab, for an entry pending as this tab shows it: for the request it holds, ASK_UNLOCK_MS after the ask (a voucher read it
   *  holds: never) */
  const unlockTime = (f: SendFacts): number | null =>
    f.hash || isKept(f.id) || view(f).status !== "pending" ? null : holding.has(f.id) ? (f.askedAt === null ? null : f.askedAt + ASK_UNLOCK_MS) : unlockAt(f);
  const unlockableNow = (f: SendFacts): boolean => {
    const at = unlockTime(f);
    if (at === null) return false;
    return (holding.has(f.id) || !elsewhere(f)) && now() >= at;
  };
  // the tab that holds an entry's promise decides from that promise: another tab's unlock never shows its own open request as unlocked
  const view = (f: SendFacts): SendEntry => {
    const v = viewOf(f);
    return v.status === "unlocked" && holding.has(f.id) && !unlockedHere.has(f.id) ? { ...v, status: "pending" } : v;
  };
  // TWENTY-FIFTH REVIEW: HELD = A SEND A WALLET MAY HAVE SEEN: the entries keep() keeps whatever their age (asked, or a hash, or erred), still
  // pending as this tab shows them; a never-asked entry (a voucher read, a claim stopped before its wallet was asked) never holds anything
  const seen = (f: SendFacts) => (f.hash !== null || f.askedAt !== null || !!f.erred) && view(f).status === "pending";
  /** an unreadable key of a pending send whose facts THIS TAB WROTE (fourteenth review: never a copy it only read), or whose promise it
   *  holds: never forgotten from here */
  const ownKey = (key: string): boolean => {
    if (!key.startsWith(SENDS_PREFIX)) return false;
    const id = key.slice(SENDS_PREFIX.length);
    const f = mem.get(id) ?? held.get(id);
    return holding.has(id) || (wrote.has(id) && !!f && statusOf(f) === "pending");
  };
  /** a copy only read from another tab, with a hash or an ask, whose key spoiled: its facts held here (fifteenth review) */
  const isKept = (id: string): boolean => keptRead.has(id) && mem.has(id) && junk.has(keyOf(id));
  /** a record a Repair writes back (twenty-first review): a kept copy, or this tab's own pending send whose key spoiled (its facts, a hash
   *  among them, live only in this page's memory until then) */
  const isRepairable = (id: string): boolean => isKept(id) || (junk.has(keyOf(id)) && ownKey(keyOf(id)) && !!(mem.get(id) ?? held.get(id)));
  /** an unreadable key this tab knows the send of: its own pending send, or a kept copy (pending: it locks only its own wallet, network and
   *  kind; ended here by its own receipt or the person's unlock: it locks nothing here), never listed as unreadable here */
  const knownKey = (key: string): boolean => ownKey(key) || (key.startsWith(SENDS_PREFIX) && isKept(key.slice(SENDS_PREFIX.length)));
  // a write that was refused, by its cause; or one that landed, read back: as written, or not (the record was not held)
  const wroteBack = (s: KeyValue, key: string, text: string): void => {
    try {
      writeFault = s.getItem(key) === text ? null : "unwritten";
    } catch (e) {
      writeFault = faultOf(e);
    }
  };
  const put = (s: KeyValue, f: SendFacts) => {
    // a key this page cannot read is never written over (a heartbeat included): its facts stay in this page's memory, and unsaved() measures
    // them as not saved (thirteenth and twentieth reviews)
    if (junk.has(keyOf(f.id))) return;
    const text = textOf(f);
    try {
      s.setItem(keyOf(f.id), text);
    } catch (e) {
      // kept in memory; what storage holds says it is not saved
      writeFault = faultOf(e);
      return;
    }
    wroteBack(s, keyOf(f.id), text);
  };
  const putGrave = (s: KeyValue, g: Grave) => {
    // nor by a tombstone: an unreadable key may hold a send this build cannot read
    if (junk.has(keyOf(g.id))) return;
    const text = graveText(g);
    try {
      s.setItem(keyOf(g.id), text);
    } catch (e) {
      writeFault = faultOf(e);
      return;
    }
    wroteBack(s, keyOf(g.id), text);
  };
  // whether the storage holds what it is given: a write, a read and a remove of the probe key; null when it does, else why not
  const probe = (): StorageFault | null => {
    const s = box();
    if (!s) return "blocked";
    const token = `${tab}:${now()}`;
    try {
      s.setItem(PROBE_KEY, token);
      const back = s.getItem(PROBE_KEY) === token;
      s.removeItem?.(PROBE_KEY);
      return back ? null : "unwritten";
    } catch (e) {
      return faultOf(e);
    }
  };
  /** the storage holds what it is given NOW: a fresh probe at the moment of asking (twentieth review: never a flag kept from before) */
  const holdsNow = (): boolean => probe() === null;
  // SAVED IS MEASURED, NOT REMEMBERED (twentieth review): what storage holds for an entry's key NOW, against every fact this tab knows of
  // it: "saved" (the stored copy, or its tombstone, holds them all), "lacks" (no copy, or one without a fact this tab knows), "junk" (the key
  // holds text this page cannot read as that entry, or cannot be read at all); "none" when this tab holds no facts of it. A copy storage
  // lacks that the ledger itself would not write back (resolved, or never asked and a day old: `keep`) holds no fact anyone needs: "saved".
  const measure = (id: string): "saved" | "lacks" | "junk" | "none" => {
    const f = mem.get(id) ?? (holding.has(id) ? held.get(id) : undefined);
    if (!f) return "none";
    const s = box();
    let t: string | null = null;
    if (s) {
      try {
        t = s.getItem(keyOf(id));
      } catch {
        return "junk";
      }
    }
    if (t === null) return keep(f) ? "lacks" : "saved";
    const g = graveOf(t);
    if (g) return g.id !== id ? "junk" : "back" in intoGrave(f, g) ? "lacks" : "saved";
    const e = entryOf(t);
    if (!e || e.id !== id) return "junk";
    return textOf(merge(e, f)) === textOf(e) ? "saved" : "lacks";
  };
  // the stored copy of an entry holds its ask (the last gate's read-back on Ethereum)
  const askedBack = (id: string): boolean => {
    const s = box();
    if (!s) return false;
    try {
      const t = s.getItem(keyOf(id));
      const e = t === null ? null : entryOf(t);
      return !!e && e.id === id && e.askedAt !== null && !e.hash;
    } catch {
      return false;
    }
  };
  // an entry this tab just wrote reads back as written
  const readsBack = (f: SendFacts): boolean => {
    const s = box();
    if (!s) return false;
    try {
      return s.getItem(keyOf(f.id)) === textOf(f);
    } catch {
      return false;
    }
  };
  const remove = (s: KeyValue, key: string) => {
    try {
      s.removeItem?.(key);
    } catch {
      // a convenience only
    }
  };
  /** the mirror's keys that are ours; with no way to list them, the ones this tab knows */
  const keys = (s: KeyValue): string[] => {
    if (typeof s.key !== "function" || typeof s.length !== "number") return [...[...mem.keys(), ...graves.keys()].map(keyOf), ...junk.keys()];
    const out: string[] = [];
    for (let i = 0; i < s.length; i++) {
      const k = s.key(i);
      if (k && ours(k)) out.push(k);
    }
    return out;
  };
  // The seventh build's one blob, in its old shape ({id: entry text}, each with its status): each entry with no final receipt comes in as its
  // own entry, its old status as facts (pending as it was, with or without a hash, askedAt kept; unlocked as an unlock of the hash it had;
  // refused with no hash as that refusal), nothing dropped silently. EIGHTEENTH REVIEW: IT NEVER WRITES OVER WHAT IT DOES NOT OWN. An entry
  // is written only where its key is absent; a key holding a tombstone is left to the tombstone's law (a hash it resolved stays resolved;
  // only one it did not resolve brings the entry back, as write() does); a key holding the entry already is that record; a key holding text
  // this page cannot read is never written over: the blob's copy (with a hash or an ask) is kept here, as a copy read from another tab is
  // when its key spoils. TWENTIETH REVIEW: NO RELEASE BY AGE, AND THE BLOB SHRINKS. Every entry is imported where its key is absent, whatever
  // its age (a pending hashed send is released only by its own receipt or the person's unlock), and an entry LEAVES the blob once it is
  // done here: written and read back, already that record, left to its tombstone, or ended (a final receipt), or not readable at all; the
  // blob is rewritten with only the entries still to import (a key that could not be read or written, or a spoiled key under a kept copy),
  // and removed once none is left. So a landed send never comes back from a blob THIS BUILD SHRANK: it left the blob when it was first
  // written (twenty-first review: a blob an earlier build kept whole can still hold a send that later landed here as pending; once its
  // tombstone expired it comes back pending, the safe direction, and Check again ends it by its receipt). Answers the keys it read, and
  // whether this tab's memory changed.
  const legacy = (s: KeyValue, raw: string): { keys: string[]; changed: boolean } => {
    const wrote: string[] = [];
    let changed = false;
    let all: unknown = null;
    try {
      all = JSON.parse(raw);
    } catch {
      // not readable: removed (it predates every deploy)
    }
    /** the blob's entries still to import, by their blob key, as they were */
    const left: Record<string, unknown> = {};
    let size = 0;
    if (all && typeof all === "object" && !Array.isArray(all)) {
      for (const [bid, text] of Object.entries(all as Record<string, unknown>)) {
        size++;
        const e = typeof text === "string" ? entryOf(text) : null;
        if (!e || e.end) continue;
        let was: unknown;
        try {
          was = (JSON.parse(text as string) as { status?: unknown }).status;
        } catch {
          was = undefined;
        }
        const { live: _l, ...f0 } = e;
        const f: SendFacts =
          was === "unlocked" && !f0.unlock ? { ...f0, unlock: { at: f0.at, sawHash: f0.hash } } : was === "refused" && !f0.hash ? { ...f0, refused: true } : f0;
        const key = keyOf(f.id);
        wrote.push(key);
        const mine = mem.get(f.id);
        const copy = mine ? merge(mine, f) : f;
        let t: string | null;
        try {
          t = s.getItem(key);
        } catch {
          // not read: nothing is written over what this page cannot see; the copy is held in this page's memory (measured as not saved)
          if (!mine || textOf(mine) !== textOf(copy)) changed = true;
          mem.set(f.id, copy);
          left[bid] = text;
          continue;
        }
        if (t !== null) {
          const g = graveOf(t);
          if (g && g.id === f.id) {
            // a tombstone: its law decides (eighteenth review)
            const grave = graves.has(f.id) ? mergeGraves(g, graves.get(f.id)!) : g;
            const law = intoGrave(copy, grave);
            if ("back" in law) {
              graves.delete(f.id);
              mem.set(f.id, law.back);
              put(s, law.back);
              changed = true;
              if (!readsBack(law.back)) left[bid] = text;
            } else {
              graves.set(f.id, law.grave);
              if (mine) {
                mem.delete(f.id);
                changed = true;
              }
            }
            continue;
          }
          const stored = entryOf(t);
          // the entry itself (imported before): that record stands, the full read takes it in
          if (stored && stored.id === f.id) continue;
          // text this page cannot read: never written over; the blob's copy is kept here (it locks only its own wallet, network and kind,
          // and is repaired by the person), or, with neither a hash nor an ask, that record stays what locks; the entry stays in the blob
          if (junk.get(key) !== t) changed = true;
          junk.set(key, t);
          if (copy.hash !== null || copy.askedAt !== null) {
            if (!mine || textOf(mine) !== textOf(copy)) changed = true;
            mem.set(f.id, copy);
            keptRead.add(f.id);
          }
          left[bid] = text;
          continue;
        }
        // absent: written, and read back, whatever its age (twentieth review)
        if (!mine || textOf(mine) !== textOf(copy)) changed = true;
        mem.set(f.id, copy);
        put(s, copy);
        if (!readsBack(copy)) left[bid] = text;
      }
    }
    const rest = Object.keys(left).length;
    if (rest === 0) {
      remove(s, LEGACY_KEY);
      changed = true;
    } else if (rest < size) {
      // the blob shrinks: what was done here leaves it (a refusal keeps it whole: every entry is still found there)
      try {
        s.setItem(LEGACY_KEY, JSON.stringify(left));
      } catch {
        // kept whole; each entry done here is that record or its tombstone, which a later read finds first
      }
    }
    return { keys: wrote, changed };
  };

  // The mirror into memory, key by key (all of them, or one): each stored copy merged with this tab's (the stored copy first), written back
  // when this tab knows a fact it lacks; a tombstone takes in every copy of its entry, which comes back only with a hash it did not resolve;
  // an entry storage lacks is written back unless it is resolved and a day old; a key that cannot be read is kept as text. Says whether
  // anything changed here.
  const pull = (only?: string | null): boolean => {
    const s = box();
    if (!s) return false;
    let list: string[];
    try {
      list = only ? [only] : keys(s);
    } catch {
      return false;
    }
    let changed = false;
    const seenKeys = new Set<string>();
    for (const key of list) {
      // the seventh build's blob is read at most once per page life (eighteenth review)
      if (key === LEGACY_KEY && legacyRead) {
        seenKeys.add(key);
        continue;
      }
      let raw: string | null;
      try {
        raw = s.getItem(key);
      } catch {
        seenKeys.add(key);
        continue;
      }
      if (raw === null) continue;
      seenKeys.add(key);
      if (key === LEGACY_KEY) {
        legacyRead = true;
        const got = legacy(s, raw);
        for (const k of got.keys) seenKeys.add(k);
        if (got.changed) changed = true;
        continue;
      }
      const g = graveOf(raw);
      const e = g ? null : entryOf(raw);
      const id = g?.id ?? e?.id;
      if (!id || keyOf(id) !== key) {
        if (junk.get(key) !== raw) changed = true;
        junk.set(key, raw);
        // the key of an entry this page holds (fourteenth review): this tab's own send keeps its facts, in memory only (measured as not
        // saved); a copy only read from another tab with a hash or an ask is kept too
        // (fifteenth review: a known hash is never thrown away), not saved, locking only its own wallet, while it is pending or ended by
        // its final receipt (sixteenth review: a copy unlocked elsewhere is not final, its writer may still hold a hash this tab cannot
        // hear of, so it is that record, unreadable); one with neither is that record, now unreadable: dropped here, so it never locks
        // unsaid and its Forget frees it
        const jid = key.startsWith(SENDS_PREFIX) ? key.slice(SENDS_PREFIX.length) : null;
        if (jid && mem.has(jid)) {
          const f = mem.get(jid)!;
          if (ownKey(key)) {
            // this tab's own send keeps its facts here (twentieth review: nothing is written onto that key; measured as not saved)
          } else if (wrote.has(jid) && !keptRead.has(jid) && !!f.end) {
            // this tab's own send ended here by its receipt (twenty-first review): its end is kept, said ended beside the record's Forget,
            // which writes it back; a full read never drops it
          } else if ((keptRead.has(jid) || !wrote.has(jid)) && (f.hash !== null || f.askedAt !== null) && (statusOf(f) === "pending" || !!f.end)) {
            keptRead.add(jid);
          } else {
            mem.delete(jid);
            changed = true;
          }
        }
        continue;
      }
      if (junk.delete(key)) changed = true;
      const mine = mem.get(id);
      const grave = g ? (graves.has(id) ? mergeGraves(g, graves.get(id)!) : g) : graves.get(id);
      if (grave) {
        // a tombstone (stored, or this tab's): every copy merged into it
        const copy = e ? (mine ? merge(e, mine) : e) : (mine ?? (holding.has(id) ? held.get(id) : undefined));
        const into = copy ? intoGrave(copy, grave) : { grave };
        if ("back" in into) {
          graves.delete(id);
          mem.set(id, into.back);
          if (holding.has(id)) held.set(id, into.back);
          put(s, into.back);
          changed = true;
          continue;
        }
        const old = graves.get(id);
        graves.set(id, into.grave);
        if (mine) {
          mem.delete(id);
          changed = true;
        }
        if (into.grave.gone < now() - GRAVE_MS) {
          graves.delete(id);
          remove(s, key);
        } else if (graveText(into.grave) !== raw) putGrave(s, into.grave);
        if (!old || graveText(old) !== graveText(into.grave)) changed = true;
        continue;
      }
      const m = mine ? merge(e!, mine) : e!;
      if (stale(m)) {
        if (mine) changed = true;
        mem.delete(id);
        const t = graveFrom(m, now());
        graves.set(id, t);
        putGrave(s, t);
        continue;
      }
      const text = textOf(m);
      if (!mine || textOf(mine) !== text) changed = true;
      mem.set(id, m);
      if (text !== textOf(e!)) put(s, m);
    }
    const inList = new Set(list);
    // a key no longer in storage is no longer unreadable: the one read (only) or, with a full read, every key it did not find (thirteenth
    // review: another tab's Forget whose 'storage' event never came here)
    for (const key of [...junk.keys()]) {
      if ((inList.has(key) || (!only && typeof s.key === "function")) && !seenKeys.has(key)) {
        junk.delete(key);
        changed = true;
      }
    }
    // a tombstone storage no longer has (removed after 30 days): gone here too
    for (const id of [...graves.keys()]) if ((!only || keyOf(id) === only) && !seenKeys.has(keyOf(id))) graves.delete(id);
    for (const [id, f] of [...mem]) {
      const key = keyOf(id);
      if ((only && key !== only) || seenKeys.has(key)) continue;
      if (keep(f)) {
        // TWENTY-SECOND REVIEW: NO RELEASE BY AGE IN THE WRITE-BACK EITHER: every entry keep() keeps (pending, and asked or hashed, or a
        // never-asked one under a day) is written back whatever its age, so a new tab reads it and its wallet stays locked there too
        put(s, f);
      } else {
        mem.delete(id);
        changed = true;
      }
    }
    return changed;
  };
  // THE SEND LOCK'S RELEASE (twenty-fourth review): once this tab's send has its hash saved, or a refusal, or an error saved, or it ended,
  // was dropped or unlocked, the lock is held SETTLE_MS more (every other tab's cache then holds that record), then let go
  const checkLocks = () => {
    for (const [id, h] of lockHeld) {
      if (h.leaving) continue;
      const f = mem.get(id) ?? held.get(id);
      const done = !f || graves.has(id) || statusOf(f) !== "pending" || ((f.hash !== null || !!f.erred) && measure(id) === "saved");
      if (!done) continue;
      h.leaving = true;
      const let_go = () => {
        lockHeld.delete(id);
        h.free();
      };
      try {
        timer(let_go, SETTLE_MS);
      } catch {
        let_go();
      }
    }
  };
  const tell = () => {
    checkLocks();
    for (const f of [...fns]) {
      try {
        f();
      } catch {
        // one listener's failure is its own
      }
    }
  };
  // what changes with no write: another tab's heartbeat running out, and another tab's ask becoming unlockable: this tab is told then
  const watchExpiry = () => {
    expiry?.();
    expiry = null;
    const t = now();
    let next = Infinity;
    for (const f of mem.values()) {
      if ((f.hash && !isKept(f.id)) || statusOf(f) !== "pending" || holding.has(f.id)) continue;
      for (const [k, until] of Object.entries(f.live ?? {})) if (k !== tab && until > t) next = Math.min(next, until);
      const at = unlockAt(f);
      if (at > t) next = Math.min(next, at);
    }
    if (next === Infinity) return;
    try {
      expiry = timer(() => {
        expiry = null;
        tell();
        watchExpiry();
      }, next - t + 1);
    } catch {
      // no timer: the next change tells
    }
  };
  const load = () => {
    if (loaded) return;
    loaded = true;
    pull();
    watchExpiry();
  };
  // one entry's change: its key read first and merged with memory, the change added (facts only), written back alone; onto a tombstone,
  // the entry comes back only with a hash the tombstone did not resolve
  const write = (id: string, change: (f: SendFacts) => SendFacts, o2: { base?: SendFacts; quiet?: boolean } = {}): SendEntry | undefined => {
    load();
    pull(keyOf(id));
    const cur = mem.get(id) ?? o2.base ?? held.get(id);
    if (!cur) return undefined;
    let next: SendFacts = merge({ ...change(cur), at: Math.max(now(), cur.at) }, cur);
    const grave = graves.get(id);
    if (grave) {
      const into = intoGrave(next, grave);
      if ("grave" in into) {
        graves.set(id, into.grave);
        if (holding.has(id)) held.set(id, next);
        const s = box();
        if (s) putGrave(s, into.grave);
        if (!o2.quiet) tell();
        return undefined;
      }
      graves.delete(id);
      next = into.back;
    }
    mem.set(id, next);
    if (holding.has(id)) held.set(id, next);
    const s = box();
    if (s) put(s, next);
    watchExpiry();
    if (!o2.quiet) tell();
    else if (lockHeld.has(id)) checkLocks();
    return view(next);
  };
  const setLive = (id: string, until: number) => void write(id, (f) => ({ ...f, live: { ...(f.live ?? {}), [tab]: until } }), { quiet: true });
  // this tab's heartbeat for an entry it holds: now, and again every BEAT_MS (only with a storage another tab could read, and never while
  // the page is in the back/forward cache)
  const beat = (id: string) => {
    if (!holding.has(id) || gone) return;
    holding.get(id)!();
    holding.set(id, () => {});
    setLive(id, now() + LIVE_MS);
    if (paused || !box()) return;
    try {
      holding.set(id, timer(() => beat(id), BEAT_MS));
    } catch {
      // no timer: the heartbeat runs out, and another tab reads it as stale (words only)
    }
  };
  const hold = (id: string) => {
    if (holding.has(id)) return;
    holding.set(id, () => {});
    const f = mem.get(id);
    if (f) held.set(id, f);
    beat(id);
  };
  const release = (id: string) => {
    const stop = holding.get(id);
    if (!stop) return;
    stop();
    setLive(id, 0);
    holding.delete(id);
    held.delete(id);
    // no longer this tab's: when another tab may unlock it, this tab is told too
    watchExpiry();
    // a spoiled key this tab held the promise of may now be a record the page lists for its Forget (twenty-first review: an ended own send
    // whose key cannot be read): the page is told, so it draws that Forget
    if (junk.has(keyOf(id))) tell();
  };
  try {
    listen?.((key) => {
      if (key !== null && key !== undefined && !ours(key)) return;
      if (!loaded) {
        load();
        return tell();
      }
      const changed = pull(key ?? null);
      watchExpiry();
      if (changed) tell();
    });
  } catch {
    // no live news from other tabs: a reload still reads them
  }
  // THE CHANNEL (twenty-third review): another tab's unlock press asks for this tab's facts of an id; this tab answers with what it holds of
  // it in memory (every fact, whether storage has it yet or not) and whether it holds that send's wallet request; its own press collects
  // the answers. A page gone (pagehide, not the back/forward cache) answers no more.
  const hear = (data: unknown) => {
    const m = data as { kind?: unknown; id?: unknown; q?: unknown; from?: unknown; text?: unknown; holds?: unknown } | null;
    if (!m || typeof m !== "object" || typeof m.q !== "string" || m.from === tab) return;
    if (m.kind === "facts") {
      const got = asking.get(m.q);
      if (got && typeof m.text === "string") got.push({ text: m.text, holds: m.holds === true });
      return;
    }
    if (m.kind !== "ask" || typeof m.id !== "string" || gone) return;
    load();
    const f = mem.get(m.id) ?? held.get(m.id);
    if (!f) return;
    try {
      channel?.postMessage({ kind: "facts", q: m.q, id: m.id, from: tab, text: textOf(f), holds: holding.has(m.id) });
    } catch {
      // no answer: the asking tab still waits and reads its storage again
    }
  };
  try {
    channel?.addEventListener?.("message", (e) => hear(e?.data));
  } catch {
    // no channel: a press still waits and reads its storage again
  }
  /** an entry's facts as a settling press compares them: every fact but its last-change time and this tab's own heartbeat and switch */
  const sigOf = (f: SendFacts | undefined): string => {
    if (!f) return "";
    const others = (l: Live | undefined) => {
      const x = Object.entries(l ?? {}).filter(([k]) => k !== tab);
      return x.length ? Object.fromEntries(x) : undefined;
    };
    const { live: _l, switching: _w, ...rest } = f;
    const live = others(f.live);
    const switching = others(f.switching);
    return textOf({ ...rest, at: 0, ...(live ? { live } : {}), ...(switching ? { switching } : {}) } as SendFacts);
  };

  const list = (chainId: number, account: string, kind?: SendKind): SendEntry[] => {
    load();
    const who = account.toLowerCase();
    return [...mem.values()]
      .filter((f) => f.chainId === chainId && f.account === who && (!kind || f.kind === kind) && !stale(f))
      .map(view)
      .filter((e) => !(shownHere.has(e.id) && e.status !== "pending"))
      .sort((a, b) => (a.askedAt ?? a.at) - (b.askedAt ?? b.at));
  };
  /** the person's unlock, after the key was read: `offered`, whether a "no request" button was offered on the copy the page showed */
  const unlockNow = (id: string, saw: Hex | null, offered: boolean): SendEntry | undefined => {
    pull(keyOf(id));
    const f = mem.get(id);
    if (!f) return undefined;
    // a kept copy whose key is still spoiled is never unlocked (sixteenth review): its writer may still hold the request, and its
    // heartbeats cannot reach that key; it is repaired first
    if (isKept(id)) {
      tell();
      return view(f);
    }
    // already unlocked on what this press saw (another tab's press): the person's word here too
    if (f.hash === saw && statusOf(f) === "unlocked") {
      unlockedHere.add(id);
      tell();
      return view(f);
    }
    // the press saw another hash than the entry holds now (a hash that came after the page drew it): nothing is unlocked
    if (f.hash !== saw || statusOf(f) !== "pending") {
      tell();
      return view(f);
    }
    // a request with no hash: only once its unlock may be offered, in the tab that holds it too (ASK_UNLOCK_MS after its ask): a stale or
    // early button unlocks nothing
    if (saw === null && (!offered || !unlockableNow(f))) {
      tell();
      return view(f);
    }
    unlockedHere.add(id);
    wrote.add(id);
    return write(id, (x) => ({ ...x, unlock: { at: Math.max(now(), (x.unlock?.at ?? 0) + 1), sawHash: saw } }));
  };
  const ledger: Ledger = {
    list,
    pending: (chainId, account, kind) => list(chainId, account, kind).filter((e) => e.status === "pending"),
    // a record this page cannot read locks every wallet; this tab's own send whose key spoiled locks only its own (it is in the list)
    locked: (chainId, account, kind) => list(chainId, account, kind).some((e) => e.status === "pending") || ledger.unreadable().length > 0,
    get(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return f ? view(f) : undefined;
    },
    fresh() {
      load();
      if (pull()) tell();
      watchExpiry();
    },
    open(op) {
      load();
      const t = now();
      const common = { id: newId(), chainId: op.chainId, account: op.account.toLowerCase(), hash: null, askedAt: op.asked ? t : null, at: t };
      const f: SendFacts = op.kind === "jar" ? { ...common, kind: "jar", call: op.call } : { ...common, kind: "claim", voucher: op.voucher };
      mem.set(f.id, f);
      wrote.add(f.id);
      openedAt.set(f.id, t);
      const s = box();
      if (s) put(s, f);
      // whether it read back is measured by unsaved(id) when a page asks (twentieth review): a send is asked only where it did
      hold(f.id);
      tell();
      return view(mem.get(f.id)!);
    },
    asked(id) {
      wrote.add(id);
      write(id, (f) => (f.askedAt === null ? { ...f, askedAt: now() } : f));
      hold(id);
    },
    answered: (id) => release(id),
    errored(id, answer) {
      wrote.add(id);
      const said = answer === undefined ? undefined : plainAnswer(answer);
      write(id, (f) => ({ ...f, erred: true, ...(said !== undefined && f.badAnswer === undefined ? { badAnswer: said } : {}) }), { quiet: true });
      release(id);
      tell();
    },
    isLive: (id) => !!id && holding.has(id),
    liveElsewhere(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return !!f && elsewhere(f);
    },
    unlockable(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return !!f && unlockableNow(f);
    },
    unlockAt(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return f ? unlockTime(f) : null;
    },
    sendable(id) {
      if (!id) return false;
      load();
      pull(keyOf(id));
      const f = mem.get(id) ?? held.get(id);
      // by its own facts, never the holder's view: another tab's unlock (or a refusal, an end) stops it too
      return !!f && !graves.has(id) && !junk.has(keyOf(id)) && !f.hash && statusOf(f) === "pending";
    },
    hashed(e, hash) {
      const id = typeof e === "string" ? e : e.id;
      const base = typeof e === "object" && "kind" in e ? factsOf(e as SendEntry) : undefined;
      wrote.add(id);
      // a wallet's answer that is not a transaction hash is never stored as one (seventeenth review): whether it sent cannot be told
      if (!isTxHash(hash)) return write(id, (f) => ({ ...f, erred: true, askedAt: f.askedAt ?? now(), ...(f.badAnswer === undefined ? { badAnswer: answerText(hash) } : {}) }), { base });
      return write(id, (f) => (f.hash ? f : { ...f, hash, askedAt: f.askedAt ?? now() }), { base });
    },
    resolve(id, status, end) {
      if (!id) return;
      wrote.add(id);
      if (end) write(id, (f) => (f.end ? f : { ...f, end }));
      else if (status === "refused") write(id, (f) => (f.hash ? f : { ...f, refused: true }));
    },
    unlock(id, saw) {
      if (!id) return undefined;
      load();
      // a "no request" press counts only where its button was drawn: offered on the copy the page showed, and still after the read below
      const shownCopy = mem.get(id);
      return unlockNow(id, saw, !!shownCopy && unlockableNow(shownCopy));
    },
    unlockPress(id, saw) {
      if (!id) return { finish: () => ({ entry: undefined, why: "refused" as const }) };
      load();
      const shownCopy = mem.get(id);
      const offered = !!shownCopy && unlockableNow(shownCopy);
      // (1) the key read again, (2) every live tab asked for its facts of this id
      pull(keyOf(id));
      const before = sigOf(mem.get(id) ?? held.get(id));
      const q = `${tab}:${newId()}`;
      const answers: { text: string; holds: boolean }[] = [];
      asking.set(q, answers);
      try {
        channel?.postMessage({ kind: "ask", q, id, from: tab });
      } catch {
        // no channel: the wait and the second read still stand
      }
      return {
        finish(): UnlockAnswer {
          asking.delete(q);
          // (3) after the wait, the key read again: another tab's write that reached this tab's cached storage late is in now
          pull(keyOf(id));
          // (4) every answer's facts merged (a fact the stored copy lacks is written back)
          let merged = false;
          for (const a of answers) {
            const f = entryOf(a.text);
            if (!f || f.id !== id) continue;
            const cur = mem.get(id);
            if (cur && textOf(merge(cur, f)) === textOf(cur)) continue;
            write(id, (x) => merge(x, f), { base: f, quiet: true });
            merged = true;
          }
          const now2 = mem.get(id) ?? held.get(id);
          const view2 = now2 ? view(now2) : undefined;
          if (merged || answers.length) {
            watchExpiry();
            tell();
          }
          // a live tab holds that send's wallet request: never unlocked from here
          if (answers.some((a) => a.holds)) return { entry: view2, why: "held" };
          // a fact appeared while the press settled: the page shows the send as it stands now
          if (sigOf(now2) !== before) return { entry: view2, why: "changed" };
          const after = unlockNow(id, saw, offered);
          return { entry: after, why: after?.status === "unlocked" ? "unlocked" : "refused" };
        },
      };
    },
    async unlockSettled(id, saw) {
      const press = ledger.unlockPress(id, saw);
      if (id) {
        try {
          await settleWait(SETTLE_MS);
        } catch {
          // a wait that failed still ends in the second read
        }
      }
      return press.finish();
    },
    drop(id) {
      if (!id) return;
      release(id);
      ledger.resolve(id, "refused");
    },
    shown(id) {
      const e = ledger.get(id);
      if (!e || e.status === "pending") return;
      for (const x of list(e.chainId, e.account, e.kind)) if (x.status !== "pending") shownHere.add(x.id);
      shownHere.add(e.id);
      tell();
    },
    unreadable() {
      load();
      return [...junk.keys()].filter((k) => !knownKey(k));
    },
    unreadText(key) {
      load();
      return junk.get(key) ?? null;
    },
    forget(key, shown) {
      load();
      // a record whose send this tab holds the facts of is never forgotten from here (thirteenth review)
      if (!junk.has(key) || ownKey(key)) return void tell();
      const s = box();
      // the key read again at the press: removed only while it still holds the text the page showed (eleventh review)
      let stored: string | null = null;
      try {
        stored = s ? s.getItem(key) : (junk.get(key) ?? null);
      } catch {
        return void tell();
      }
      // already gone (another tab's Forget whose event never came here): no longer unreadable, nothing to remove (thirteenth review)
      if (stored === null) {
        junk.delete(key);
        return void tell();
      }
      if (stored !== shown) return void tell();
      if (s) remove(s, key);
      junk.delete(key);
      // facts this tab holds of that key's send (a kept copy, or one resolved here) are written back at once: never forgotten here
      // (fifteenth review)
      const fid = key.startsWith(SENDS_PREFIX) ? key.slice(SENDS_PREFIX.length) : null;
      const known = fid ? mem.get(fid) : undefined;
      if (s && known) put(s, known);
      tell();
    },
    durable() {
      load();
      return holdsNow();
    },
    fault() {
      load();
      return probe() ?? writeFault;
    },
    everUnlocked(id) {
      if (!id) return false;
      load();
      return !!(mem.get(id)?.unlock ?? held.get(id)?.unlock ?? graves.get(id)?.unlock);
    },
    switching(id, on) {
      if (on === switchingHere.has(id)) return;
      if (on) switchingHere.add(id);
      else switchingHere.delete(id);
      // mirrored for other tabs' words (twelfth review): 1 while asked, 0 once that ended, final for this tab
      write(id, (f) => ({ ...f, switching: { ...(f.switching ?? {}), [tab]: on ? 1 : 0 } }), { quiet: true });
      tell();
    },
    isSwitching: (id) => !!id && switchingHere.has(id),
    switchingElsewhere(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return !!f && elsewhere(f) && Object.entries(f.switching ?? {}).some(([k, on]) => k !== tab && on === 1);
    },
    lastGate(id, o) {
      ledger.switching(id, false);
      // (a) every key read from storage again: another tab's write whose 'storage' event has not run yet counts too
      ledger.fresh();
      const stop = (why: GateAnswer): GateAnswer => {
        ledger.drop(id);
        // the wallet was never asked to send: no pending copy of it is left in storage either, where the drop's own write did not land
        // (thirteenth review: a reload then finds nothing pending)
        const s = box();
        if (s && !junk.has(keyOf(id))) {
          try {
            const t = s.getItem(keyOf(id));
            const e = t === null ? null : entryOf(t);
            if (e && e.id === id && !e.hash && statusOf(e) === "pending") remove(s, keyOf(id));
          } catch {
            // not read: the drop in memory stands
          }
        }
        return why;
      };
      // (b) its own entry: still pending by its own facts, not unlocked, not dropped, no hash
      if (!ledger.sendable(id) || !mem.has(id)) return stop(ledger.everUnlocked(id) ? "unlocked" : graves.has(id) || !mem.has(id) ? "gone" : "stopped");
      // opened more than a day ago in this page life (fifteenth review): a page frozen for days asks nothing
      const began = openedAt.get(id);
      if (began !== undefined && now() - began > DAY_MS) return stop("waited");
      // (b2) TWENTY-FOURTH REVIEW: on Ethereum, with the browser's Web Locks, this tab holds this send's lock (taken by `sendLock` right
      // before): another tab inside the cache-sync window holds it, or none was taken, and nothing is sent
      const mine = mem.get(id)!;
      if (locks && mine.chainId === 1 && !lockHeld.has(id) && !lockless.has(id)) return stop("busy");
      // (c) no other entry of this wallet, network and kind pending (a late hash for a send unlocked meanwhile, another tab's send, this
      // tab's own send whose key spoiled), and no record this page cannot read ("unread", said with its Forget; fourteenth review: this
      // tab's own spoiled send is in the list above, and locks only its own wallet and kind)
      const own = mem.get(id)!;
      if (list(own.chainId, own.account, own.kind).some((e) => e.id !== id && e.status === "pending")) return stop("other");
      if (ledger.unreadable().length > 0) return stop("unread");
      // (d) its ask written; where the storage must hold the ledger, read back from storage
      ledger.asked(id);
      if (o.durable && !(holdsNow() && askedBack(id))) {
        // a storage that holds what it is given now, but not this ask: that record was not held
        if (holdsNow() && writeFault === null) writeFault = "unwritten";
        return stop("unsaved");
      }
      return "ok";
    },
    async sendLock(id) {
      load();
      const f = mem.get(id);
      if (!f || f.chainId !== 1 || !locks) return "none" as const;
      if (lockHeld.has(id)) return "taken" as const;
      const name = lockName(f.chainId, f.account, f.kind);
      // TWENTY-FIFTH REVIEW: this tab's own ended send of the same wallet and kind still settles (its lock is let go SETTLE_MS after its
      // end): wait that out, at most SETTLE_MS + LOCK_MARGIN_MS, then ask; a send of this tab still in flight is "busy" as before
      const mine = [...lockHeld.values()].filter((h) => h.name === name);
      if (mine.length > 0 && mine.every((h) => h.leaving)) {
        const gone = lockGone.get(name);
        await new Promise<void>((done) => {
          let stop: () => void = () => {};
          const end = () => {
            stop();
            done();
          };
          try {
            stop = timer(end, SETTLE_MS + LOCK_MARGIN_MS);
          } catch {
            // no timer: the release alone ends the wait
          }
          void (gone ?? Promise.resolve()).then(end, end);
        });
      }
      return new Promise<"taken" | "busy" | "none">((answer) => {
        let said = false;
        const say = (a: "taken" | "busy" | "none") => {
          if (said) return;
          said = true;
          answer(a);
        };
        try {
          let got = false;
          const asked = locks.request(name, { mode: "exclusive", ifAvailable: true }, (lock) => {
            if (!lock) return void say("busy");
            got = true;
            // held until this tab lets go (checkLocks), or the browser releases it when the tab closes
            return new Promise<void>((free) => {
              lockHeld.set(id, { free, leaving: false, name });
              say("taken");
              checkLocks();
            });
          });
          const settled = Promise.resolve(asked).then(
            () => {},
            () => {
              if (!said) lockless.add(id);
              say("none");
            },
          );
          // the browser lets the lock go when that promise settles: what a later press of this tab waits for (twenty-fifth review)
          if (got || !said) lockGone.set(name, settled);
        } catch {
          // the API is there but refused the request: as without it (today's behaviour, the header's limit)
          lockless.add(id);
          say("none");
        }
      });
    },
    anyPending(chainId) {
      return ledger.heldSends(chainId).length > 0 || ledger.unreadable().length > 0;
    },
    heldSends(chainId) {
      load();
      // TWENTY-FIFTH REVIEW: read fresh (as the gate does): another tab's send whose 'storage' event never came is in what storage holds
      // now; the page is told after this answer, never while it draws
      if (pull()) {
        watchExpiry();
        Promise.resolve().then(tell, () => {});
      }
      const out = new Map<string, SendFacts>();
      for (const f of mem.values()) if (seen(f) && !graves.has(f.id)) out.set(f.id, f);
      for (const id of holding.keys()) {
        const f = held.get(id);
        if (f && seen(f) && !out.has(id)) out.set(id, f);
      }
      return [...out.values()]
        .filter((f) => chainId === undefined || f.chainId === chainId)
        .map(view)
        .sort((a, b) => (a.askedAt ?? a.at) - (b.askedAt ?? b.at));
    },
    unsaved(id) {
      if (!id) return false;
      load();
      const m = measure(id);
      return m === "lacks" || m === "junk";
    },
    kept(id) {
      load();
      return !!id && isKept(id);
    },
    repairable(id) {
      load();
      return !!id && isRepairable(id);
    },
    repair(id, shown) {
      load();
      const key = keyOf(id);
      const answer = (a: RepairAnswer): RepairAnswer => {
        watchExpiry();
        tell();
        return a;
      };
      // a kept copy, or this tab's own pending send whose key spoiled (twenty-first review)
      if (!isRepairable(id)) {
        repairFull.delete(id);
        return answer("none");
      }
      const s = box();
      // the key read again at the press: written over only while it still holds the text the page showed (as forget re-reads it)
      let stored: string | null = null;
      try {
        stored = s ? s.getItem(key) : (junk.get(key) ?? null);
      } catch (e) {
        // the storage refused even the read: by its cause (eighteenth review)
        const why = faultOf(e);
        writeFault = why;
        repairFull.set(id, why);
        return answer(why);
      }
      // stale (another tab repaired or changed it, and this tab missed its event): the key read again, so the page draws what it holds now
      // (seventeenth review: never a silent no-op)
      if (stored !== null && stored !== shown) {
        pull(key);
        return answer("changed");
      }
      // REPAIR NEVER ERASES (seventeenth review): this tab's kept facts written over the spoiled text with setItem, which replaces it, as a
      // change (its `at` now: the writer's next heartbeat and hash land on them, and the 60 s rule runs from the repair); nothing removed
      // first. The key stops being unreadable here only once that write reads back equal; a write that fails (site data full) leaves the
      // spoiled text, the key unreadable here, and the copy kept and pending
      const f = (mem.get(id) ?? held.get(id))!;
      const back: SendFacts = { ...f, at: Math.max(now(), f.at) };
      const text = textOf(back);
      // why it failed, by its cause (eighteenth review): no storage (blocked), the write refused (full or blocked), or not read back
      let why: StorageFault = "blocked";
      let ok = false;
      if (s) {
        try {
          s.setItem(key, text);
          ok = s.getItem(key) === text;
          why = "unwritten";
        } catch (e) {
          ok = false;
          why = faultOf(e);
        }
      }
      if (!ok) {
        writeFault = why;
        repairFull.set(id, why);
        return answer(why);
      }
      junk.delete(key);
      writeFault = null;
      repairFull.delete(id);
      mem.set(id, back);
      if (holding.has(id)) held.set(id, back);
      return answer("repaired");
    },
    repairFailed(id) {
      load();
      return id && isRepairable(id) ? (repairFull.get(id) ?? null) : null;
    },
    unsavedSends(chainId) {
      load();
      // measured now (twentieth review): every pending entry whose facts storage does not hold, and every ended one whose end this tab
      // knows while its key holds text this page cannot read (a kept copy, with its Repair; else said as ended, beside its Forget)
      const out: SendEntry[] = [];
      const ids = new Set([...mem.keys(), ...[...holding.keys()].filter((id) => held.has(id))]);
      for (const id of ids) {
        const f = mem.get(id) ?? held.get(id);
        if (!f || f.chainId !== chainId) continue;
        const m = measure(id);
        if (m !== "lacks" && m !== "junk") continue;
        const v = view(f);
        if (v.status === "pending" || (!!f.end && m === "junk")) out.push(v);
      }
      return out.sort((a, b) => (a.askedAt ?? a.at) - (b.askedAt ?? b.at));
    },
    leave(persisted = false) {
      paused = true;
      for (const [id, stop] of [...holding]) {
        stop();
        holding.set(id, () => {});
        // only a page that really goes away ends its heartbeats (final): a page kept in the back/forward cache may come back
        if (!persisted) setLive(id, 0);
      }
      if (!persisted) gone = true;
    },
    resume() {
      if (gone) return;
      paused = false;
      // TWENTY-FIFTH REVIEW: every key read again (a page restored from the back/forward cache missed other tabs' 'storage' events)
      if (loaded && pull()) tell();
      watchExpiry();
      for (const id of [...holding.keys()]) beat(id);
    },
    subscribe(fn) {
      fns.add(fn);
      return () => void fns.delete(fn);
    },
  };
  return ledger;
}

/** The page's one ledger: it outlives every page and panel, and through localStorage a reload, the tab and every other tab. */
export const SENDS: Ledger = sendLedger(
  () => (typeof localStorage === "undefined" ? null : localStorage),
  (changed) => {
    const on = (globalThis as { addEventListener?: (type: string, fn: (e: { key?: string | null }) => void) => void }).addEventListener;
    if (typeof on !== "function") return;
    on.call(globalThis, "storage", (e) => changed(e?.key ?? null));
  },
  Date.now,
  {
    // the other tabs of this page (twenty-third review): an unlock press asks them for their facts of its send
    channel: (() => {
      try {
        const Channel = (globalThis as { BroadcastChannel?: new (name: string) => SendsChannel & { unref?: () => void } }).BroadcastChannel;
        if (typeof Channel !== "function") return null;
        const c = new Channel(CHANNEL_NAME);
        // (Node's own, under the tests: it never keeps the process alive)
        c.unref?.();
        return c;
      } catch {
        return null;
      }
    })(),
    // the browser's Web Locks (twenty-fourth review): the last gate on Ethereum holds its send lock; without them, today's behaviour
    locks: (() => {
      try {
        const l = (globalThis as { navigator?: { locks?: SendLocks } }).navigator?.locks;
        return l && typeof l.request === "function" ? l : null;
      } catch {
        return null;
      }
    })(),
  },
);
{
  // the page going away (pagehide): into the back/forward cache (persisted) its timers only stop; else its heartbeats end at once, so
  // another tab need not wait for them to run out. Shown again (pageshow, or the tab visible again): every entry it holds beats at once.
  const on = (globalThis as { addEventListener?: (type: string, fn: (e?: { persisted?: boolean }) => void) => void }).addEventListener;
  if (typeof on === "function") {
    on.call(globalThis, "pagehide", (e) => SENDS.leave(e?.persisted === true));
    on.call(globalThis, "pageshow", () => SENDS.resume());
  }
  const doc = (globalThis as { document?: { visibilityState?: string; addEventListener?: (type: string, fn: () => void) => void } }).document;
  if (doc && typeof doc.addEventListener === "function") doc.addEventListener("visibilitychange", () => void (doc.visibilityState === "visible" && SENDS.resume()));
}
