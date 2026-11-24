// OUR RECORD CHECK FOR THE HOOK: a v4 hook's callbacks are named by the low 14 bits of its address. If the bits and the hook's own
// getHookPermissions() differ, the PoolManager calls the wrong callbacks and NOTHING reverts: the failure is silent. So the page shows
// the check, bit by bit: the address's bits, the permissions the hook declares, and the mask the design fixed (0x28C8).

import type { Address } from "viem";
import { PART_R, type DrawRecord, type MandateRecord, type PartRName } from "./deployment";

export const HOOK_MASK = 0x28c8;
export const ALL_HOOK_BITS = 0x3fff;

/** v4-core Hooks.sol flag order, highest bit first. */
export const FLAGS = [
  ["beforeInitialize", 1 << 13],
  ["afterInitialize", 1 << 12],
  ["beforeAddLiquidity", 1 << 11],
  ["afterAddLiquidity", 1 << 10],
  ["beforeRemoveLiquidity", 1 << 9],
  ["afterRemoveLiquidity", 1 << 8],
  ["beforeSwap", 1 << 7],
  ["afterSwap", 1 << 6],
  ["beforeDonate", 1 << 5],
  ["afterDonate", 1 << 4],
  ["beforeSwapReturnDelta", 1 << 3],
  ["afterSwapReturnDelta", 1 << 2],
  ["afterAddLiquidityReturnDelta", 1 << 1],
  ["afterRemoveLiquidityReturnDelta", 1 << 0],
] as const;

export type FlagName = (typeof FLAGS)[number][0];
export type Permissions = Record<FlagName, boolean>;

export const bitsOf = (p: Permissions): number => FLAGS.reduce((acc, [name, bit]) => (p[name] ? acc | bit : acc), 0);
export const addressBits = (address: Address): number => Number(BigInt(address) & BigInt(ALL_HOOK_BITS));
export const hex4 = (bits: number): string => "0x" + bits.toString(16).toUpperCase().padStart(4, "0");

export type BitRow = { name: FlagName; bit: string; inMask: boolean; inAddress: boolean | null; declared: boolean | null; agrees: boolean };
export type HookCheck = { ok: boolean; mask: string; address: string | null; declared: string | null; rows: BitRow[]; says: string };

/**
 * The check. `address` is the hook's address (null before deployment), `declared` what getHookPermissions() returned at a read (null when
 * no read ran). It is OK only when all three agree on all 14 bits; with nothing read it is never OK, it says what is missing.
 */
export function checkHook(address: Address | null, declared: Permissions | null): HookCheck {
  const a = address ? addressBits(address) : null;
  const d = declared ? bitsOf(declared) : null;
  const rows: BitRow[] = FLAGS.map(([name, bit]) => {
    const inMask = (HOOK_MASK & bit) !== 0;
    const inAddress = a === null ? null : (a & bit) !== 0;
    const isDeclared = d === null ? null : (d & bit) !== 0;
    return { name, bit: hex4(bit), inMask, inAddress, declared: isDeclared, agrees: inAddress === inMask && isDeclared === inMask };
  });
  const ok = a === HOOK_MASK && d === HOOK_MASK;
  const says =
    a === null
      ? "No hook address in the record yet: nothing to check."
      : d === null
        ? `The address carries ${hex4(a)}; the hook's own permissions were not read, so the check is not done.`
        : ok
          ? `The address, the hook's own permissions and the design all say ${hex4(HOOK_MASK)}.`
          : `MISMATCH: the address says ${hex4(a)}, the hook declares ${hex4(d)}, the design says ${hex4(HOOK_MASK)}. Do not use this hook.`;
  return { ok, mask: hex4(HOOK_MASK), address: a === null ? null : hex4(a), declared: d === null ? null : hex4(d), rows, says };
}

// OUR RECORD CHECK FOR PART R (file 08; plan 13 part M): the human check, the pot, the tip jar and the floor-token sale are each their own
// contract, named in the record beside the hook. A name in the record proves nothing; these are read from the chain and must agree with
// it, or no part R line is shown at all (one wrong name means the record is not to be trusted). Nothing named: nothing to show, nothing wrong.

export const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000" as Address;

/** What one read of the chain found for the record's part R names (extend/lens.ts partROf). A part is null when the record does not name
 *  it, or when it holds no code, or when its views did not answer (a contract that is not what the record says). */
export type PartRRead = {
  code: Partial<Record<PartRName, boolean>>;
  pot: { hook: Address; poolManager: Address; safe: Address; human: Address } | null;
  tipJar: { hook: Address; poolManager: Address; safe: Address; human: Address; coordinator: Address } | null;
  /** flEth is the floor sale's own wrapped ETH (flEth()), read at the same block: the side of a floor pool that is not the floor token. */
  floorToDollars: { hook: Address; poolManager: Address; flEth: Address } | null;
  humanCheck: { badges: Address } | null;
};
export type PartRRow = { name: string; ok: boolean; says: string };
export type PartRCheck = { live: boolean; named: PartRName[]; rows: PartRRow[]; says: string };

const same = (a: Address | null | undefined, b: Address | null | undefined): boolean => !!a && !!b && a.toLowerCase() === b.toLowerCase();
const isZero = (a: Address): boolean => same(a, ZERO_ADDRESS);
const addressOf = (rec: MandateRecord, n: PartRName): Address | null => (n === "tipJar" ? (rec.tipJar?.address ?? null) : rec[n]);

/**
 * The check. `read` is null when no read ran. It is live only when the record names at least one part, a read ran, and every row agrees:
 * each named contract holds code; the pot, the jar and the floor sale answer to the record's hook and PoolManager; the pot and the jar
 * name the same Safe; the jar has a VRF coordinator exactly where the record says `draw`; the human check counts the record's badges;
 * and the pot and the jar ask either no human check yet (the Safe names it once, later) or the record's.
 */
export function checkPartR(rec: MandateRecord, read: PartRRead | null): PartRCheck {
  const named = PART_R.filter((n) => addressOf(rec, n) !== null);
  if (named.length === 0) return { live: false, named, rows: [], says: "Not on this network yet: the record names no part R contract." };
  if (read === null) return { live: false, named, rows: [], says: "The record names part R contracts; the chain was not read, so nothing is shown." };
  const rows: PartRRow[] = [];
  const row = (name: string, ok: boolean, says: string) => rows.push({ name, ok, says });
  for (const n of named) row(`${n} holds code`, read.code[n] === true, read.code[n] === true ? `${n} has code at its address.` : `${n} has NO code at its address.`);
  const answers = <K extends "pot" | "tipJar" | "floorToDollars">(n: K) => {
    const v = read[n];
    if (!v) return row(`${n} answers`, false, `${n}'s views did not answer: it is not the contract the record says.`);
    row(`${n}.hook() is the hook`, same(v.hook, rec.hook), `${n} answers to ${v.hook}; the record's hook is ${rec.hook}.`);
    row(`${n}.poolManager() is the PoolManager`, same(v.poolManager, rec.poolManager), `${n} uses ${v.poolManager}; the record's PoolManager is ${rec.poolManager}.`);
  };
  if (rec.pot) answers("pot");
  if (rec.tipJar) answers("tipJar");
  if (rec.floorToDollars) answers("floorToDollars");
  if (read.pot && read.tipJar) row("pot.safe() is tipJar.safe()", same(read.pot.safe, read.tipJar.safe), `The pot's Safe is ${read.pot.safe}; the jar's is ${read.tipJar.safe}.`);
  if (rec.tipJar && read.tipJar) {
    const hasCoordinator = !isZero(read.tipJar.coordinator);
    row(
      "tipJar.coordinator() matches draw",
      hasCoordinator === rec.tipJar.draw,
      rec.tipJar.draw ? `The record says the daily draw runs; the jar's coordinator is ${read.tipJar.coordinator}.` : `The record says no draw; the jar's coordinator is ${read.tipJar.coordinator}.`,
    );
  }
  if (rec.humanCheck) {
    if (!read.humanCheck) row("humanCheck answers", false, "The human check's views did not answer: it is not the contract the record says.");
    else if (rec.badges) row("humanCheck.badges() is the badges", same(read.humanCheck.badges, rec.badges), `The human check counts ${read.humanCheck.badges}; the record's badges are ${rec.badges}.`);
  }
  for (const n of ["pot", "tipJar"] as const) {
    const v = read[n];
    if (!v) continue;
    const ok = isZero(v.human) || same(v.human, rec.humanCheck);
    row(`${n}.human() is none or the human check`, ok, isZero(v.human) ? `${n} has no human check named yet.` : `${n} asks ${v.human}; the record's human check is ${rec.humanCheck ?? "not named"}.`);
  }
  const wrong = rows.filter((r) => !r.ok);
  const live = wrong.length === 0;
  return {
    live,
    named,
    rows,
    says: live ? `Checked: ${named.join(", ")} agree with the record and with the chain.` : `MISMATCH: ${wrong.map((r) => r.name).join("; ")}. No part R line is shown.`,
  };
}

// OUR CHECK OF THE DAILY DRAW ON ETHEREUM (plan 08 R4, gate G-D4): the jar of deployment.json's "draw" record, read on Ethereum at one block.
// The record names no hook there, so the check is the jar's own: it holds code, it has a VRF coordinator exactly where the record says
// `draw`, it asks no human check yet or the record's, and the record's check counts the record's badges. READY is more: the check passed AND
// the jar's human() and subId() are both set (the Safe's setHuman and setSubscription), read from the jar itself, never from the record.

/** What one read of Ethereum found: the jar's code, its views (null when they did not answer), and the record's check (null when unnamed). */
export type DrawRead = {
  code: boolean;
  jar: { coordinator: Address; human: Address; subId: bigint; safe: Address } | null;
  checkCode: boolean | null;
  badges: Address | null;
};
/** `settingUp`: the jar names a human check while the record names none yet (between G-D5's Safe batch and its read-back): not a mismatch,
 *  and never ready, since the check the jar names was not checked against the record's badges. */
export type DrawCheck = { live: boolean; ready: boolean; settingUp: boolean; rows: PartRRow[]; says: string };

export function checkDraw(rec: DrawRecord, read: DrawRead | null): DrawCheck {
  if (!rec.tipJar) return { live: false, ready: false, settingUp: false, rows: [], says: "Not on Ethereum yet: the draw record names no tip jar." };
  if (read === null) return { live: false, ready: false, settingUp: false, rows: [], says: "The draw record names a tip jar; Ethereum was not read, so nothing is shown." };
  const rows: PartRRow[] = [];
  const row = (name: string, ok: boolean, says: string) => rows.push({ name, ok, says });
  row("tipJar holds code", read.code, read.code ? "The jar has code at its address." : "The jar has NO code at its address.");
  const j = read.jar;
  const settingUp = j !== null && !isZero(j.human) && rec.humanCheck === null;
  if (!j) row("tipJar answers", false, "The jar's views did not answer: it is not the contract the record says.");
  else {
    const hasCoordinator = !isZero(j.coordinator);
    row("tipJar.coordinator() matches draw", hasCoordinator === rec.tipJar.draw, `The record says ${rec.tipJar.draw ? "the daily draw runs" : "no draw"}; the jar's coordinator is ${j.coordinator}.`);
    const ok = isZero(j.human) || settingUp || same(j.human, rec.humanCheck);
    row(
      "tipJar.human() is none or the human check",
      ok,
      isZero(j.human)
        ? "The jar has no human check named yet."
        : settingUp
          ? `The jar names ${j.human}; the draw record names no human check yet: being set up.`
          : `The jar asks ${j.human}; the record's human check is ${rec.humanCheck ?? "not named"}.`,
    );
  }
  if (rec.humanCheck) {
    row("humanCheck holds code", read.checkCode === true, read.checkCode === true ? "The human check has code at its address." : "The human check has NO code at its address.");
    row("humanCheck.badges() is the badges", same(read.badges, rec.badges), `The human check counts ${read.badges ?? "nothing it answered"}; the record's badges are ${rec.badges}.`);
  }
  const wrong = rows.filter((r) => !r.ok);
  const live = wrong.length === 0;
  const ready = live && !settingUp && rec.humanCheck !== null && rec.tipJar.draw && j !== null && !isZero(j.human) && j.subId !== 0n;
  return {
    live,
    ready,
    settingUp: live && settingUp,
    rows,
    says: !live
      ? `MISMATCH: ${wrong.map((r) => r.name).join("; ")}. Nothing of the draw is shown.`
      : settingUp
        ? "Checked: the jar names a human check the draw record does not name yet: being set up."
        : ready
          ? "Checked: the jar agrees with the record, and its human check and VRF subscription are set."
          : "Checked: the jar agrees with the record; its human check or VRF subscription is not set yet.",
  };
}
