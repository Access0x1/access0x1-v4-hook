// The made-up part R record shared by the part R tests: every contract of part R named at a made-up address on the made-up hook, and the
// read of a chain that agrees with every name. Nothing is ever read from these addresses.

import { getAddress, type Address } from "viem";
import { expect } from "vitest";
import { parseDraw, parseRecord, type DrawRecord, type MandateRecord } from "../deployment";
import { checkDraw, checkPartR, ZERO_ADDRESS, type DrawCheck, type DrawRead, type PartRCheck, type PartRRead } from "../record";
import { MADE_UP_HOOK } from "./helpers";

export const a = (n: number): Address => getAddress("0x" + n.toString(16).padStart(40, "0"));
export const HOOK = getAddress(MADE_UP_HOOK);
export const PM = a(0x04);
export const SAFE = a(0x5afe);
export const HUMAN = a(0x4c);
export const BADGES = a(0xb4);
export const POT = a(0x907);
export const JAR = a(0x1a2);
export const FLOOR = a(0xf100);
export const VRF = a(0x5f2);
export const FLETH = a(0xf1e7);
export const OTHER = a(0xbad);

/** A record on 1301 that names every part of part R, with `extra` laid over it. */
export const partRRecord = (extra: Record<string, unknown> = {}): MandateRecord =>
  parseRecord({
    mandate: {
      chainId: 1301,
      chainName: "Unichain Sepolia",
      deployed: true,
      poolManager: PM,
      hook: HOOK,
      lens: null,
      priceSource: null,
      mask: "0x28C8",
      pools: [],
      humanCheck: HUMAN,
      badges: BADGES,
      pot: POT,
      tipJar: { address: JAR, draw: true },
      floorToDollars: FLOOR,
      ...extra,
    },
  });

/** What a chain that agrees with every name answers: every part holds code and names the record's hook, PoolManager and Safe. */
export const goodRead = (rec: MandateRecord): PartRRead => ({
  code: { humanCheck: true, badges: true, pot: true, tipJar: true, floorToDollars: true },
  pot: { hook: HOOK, poolManager: PM, safe: SAFE, human: HUMAN },
  tipJar: { hook: HOOK, poolManager: PM, safe: SAFE, human: ZERO_ADDRESS, coordinator: rec.tipJar?.draw ? VRF : ZERO_ADDRESS },
  floorToDollars: { hook: HOOK, poolManager: PM, flEth: FLETH },
  humanCheck: { badges: BADGES },
});

/** The record check on that chain: the only way a part R call is let through. */
export const liveFor = (rec: MandateRecord): PartRCheck => {
  const c = checkPartR(rec, goodRead(rec));
  expect(c.live, c.says).toBe(true);
  return c;
};

// ---- the daily draw on Ethereum (plan 08 R4 G-D4): its own record, deployment.json "draw", and its own check ----

/** A made-up Ethereum draw record: the jar with its draw, the badges and the check, with `extra` laid over it. */
export const drawRecord = (extra: Record<string, unknown> = {}): DrawRecord =>
  parseDraw({ chainId: 1, chainName: "Ethereum", tipJar: { address: JAR, draw: true }, badges: BADGES, humanCheck: HUMAN, jarSetAt: 26_487_200, ...extra });

/** What Ethereum answers for that record once the Safe set both: the jar's code, coordinator, check, subscription and Safe; the check's badges. */
export const goodDrawRead = (rec: DrawRecord, jar: Partial<NonNullable<DrawRead["jar"]>> = {}): DrawRead => ({
  code: true,
  jar: { coordinator: rec.tipJar?.draw ? VRF : ZERO_ADDRESS, human: rec.humanCheck ?? ZERO_ADDRESS, subId: 42n, safe: SAFE, ...jar },
  checkCode: rec.humanCheck ? true : null,
  badges: rec.humanCheck ? rec.badges : null,
});

/** The draw check on that chain, both set: the only way a draw call is let through. */
export const readyFor = (rec: DrawRecord): DrawCheck => {
  const c = checkDraw(rec, goodDrawRead(rec));
  expect(c.ready, c.says).toBe(true);
  return c;
};
