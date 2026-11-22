// PART R IN THE RECORD (plan 13 part M, slice M1): the record names the human check, the badges, the pot, the tip jar and the floor-token
// sale, and a page shows a part only after the chain agrees with every name. Each check is broken here once, alone, on a made-up chain
// (an in-memory reader: which address holds code, what each view answers), and must fail with its own row and no other.

import { ContractFunctionRevertedError, getAddress, type Address } from "viem";
import { describe, expect, it } from "vitest";
import { mandate, parseRecord, PART_R, type MandateRecord } from "../deployment";
import { partROf, type PartRReader } from "../lens";
import { checkPartR, ZERO_ADDRESS } from "../record";
import { MADE_UP_HOOK } from "./helpers";

const a = (n: number): Address => getAddress("0x" + n.toString(16).padStart(40, "0"));
const HOOK = getAddress(MADE_UP_HOOK);
const PM = a(0x04);
const SAFE = a(0x5afe);
const HUMAN = a(0x4c);
const BADGES = a(0xb4);
const POT = a(0x907);
const JAR = a(0x1a2);
const FLOOR = a(0xf100);
const VRF = a(0x5f2);
const OTHER = a(0xbad);

type Views = Record<string, Address> | "revert";
type World = Map<string, { code: boolean; views: Views }>;

/** The chain the record is checked against: every part as stage 1 of a main network deploys it, the human check already named in the pot. */
function goodWorld(): World {
  return new Map<string, { code: boolean; views: Views }>([
    [HUMAN.toLowerCase(), { code: true, views: { badges: BADGES } }],
    [BADGES.toLowerCase(), { code: true, views: {} }],
    [POT.toLowerCase(), { code: true, views: { hook: HOOK, poolManager: PM, safe: SAFE, human: HUMAN } }],
    [JAR.toLowerCase(), { code: true, views: { hook: HOOK, poolManager: PM, safe: SAFE, human: ZERO_ADDRESS, coordinator: VRF } }],
    [FLOOR.toLowerCase(), { code: true, views: { hook: HOOK, poolManager: PM } }],
  ]);
}

/** A reader over a made-up chain. It counts its calls, so a record that names nothing can be shown to cause no read at all. */
function reader(world: World, network?: { code?: Error; views?: Error }) {
  let calls = 0;
  const r = {
    async getCode({ address }: { address: Address }) {
      calls++;
      if (network?.code) throw network.code;
      return world.get(address.toLowerCase())?.code ? ("0x6080" as const) : undefined;
    },
    async readContract({ address, functionName }: { address: Address; functionName: string }) {
      calls++;
      if (network?.views) throw network.views;
      const v = world.get(address.toLowerCase())?.views;
      if (!v || v === "revert" || !(functionName in v)) throw new ContractFunctionRevertedError({ abi: [], functionName });
      return v[functionName];
    },
  };
  return { reader: r as unknown as PartRReader, calls: () => calls };
}

const record = (extra: Record<string, unknown>): MandateRecord =>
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

const failing = async (rec: MandateRecord, world: World): Promise<string[]> => {
  const read = await partROf(rec, 9n, reader(world).reader);
  const c = checkPartR(rec, read.value);
  expect(c.live).toBe(false);
  expect(c.says).toContain("MISMATCH");
  return c.rows.filter((r) => !r.ok).map((r) => r.name);
};

describe("part R in the record", () => {
  it("the live test network's record names none of them, so nothing is read and every part says not on this network yet", async () => {
    for (const n of PART_R) expect(mandate[n], n).toBeNull();
    const r = reader(goodWorld());
    const read = await partROf(mandate, 9n, r.reader);
    expect(r.calls()).toBe(0);
    expect(read.value).toEqual({ code: {}, pot: null, tipJar: null, floorToDollars: null, humanCheck: null });
    const c = checkPartR(mandate, read.value);
    expect(c.live).toBe(false);
    expect(c.named).toEqual([]);
    expect(c.says).toContain("Not on this network yet");
  });

  it("a jar must say whether the draw runs, and no part R name stands without a hook", () => {
    expect(record({ tipJar: { address: JAR, draw: false } }).tipJar).toEqual({ address: JAR, draw: false });
    expect(() => record({ tipJar: { address: JAR } })).toThrow(/draw true or false/);
    expect(() => record({ tipJar: { address: JAR, draw: "yes" } })).toThrow(/draw true or false/);
    expect(() => record({ tipJar: { draw: true } })).toThrow(/draw true or false/);
    expect(() => record({ pot: "0x1234" })).toThrow(/pot is not an address/);
    expect(() => record({ hook: null })).toThrow(/names a part R contract but no hook/);
    expect(record({ humanCheck: null, badges: null, pot: null, tipJar: null, floorToDollars: null, hook: null }).hook).toBeNull();
  });

  it("every part agreeing with the chain is live, with every row read at one block", async () => {
    const rec = record({});
    const read = await partROf(rec, 9n, reader(goodWorld()).reader);
    expect(read.block).toBe(9n);
    const c = checkPartR(rec, read.value);
    expect(c.rows.filter((r) => !r.ok)).toEqual([]);
    expect(c.live).toBe(true);
    expect(c.named).toEqual(["humanCheck", "badges", "pot", "tipJar", "floorToDollars"]);
    expect(c.rows.length).toBe(16);
  });

  it("no read is never live", () => {
    const c = checkPartR(record({}), null);
    expect(c.live).toBe(false);
    expect(c.says).toContain("not read");
  });

  it("a network failure is thrown, never shown as a mismatch: on the code reads and on the view reads", async () => {
    await expect(partROf(record({}), 9n, reader(goodWorld(), { code: new Error("fetch failed") }).reader)).rejects.toThrow("fetch failed");
    await expect(partROf(record({}), 9n, reader(goodWorld(), { views: new Error("timed out") }).reader)).rejects.toThrow("timed out");
  });

  const views = (w: World, address: Address) => w.get(address.toLowerCase())!.views as Record<string, Address>;
  const breaks: [string, (w: World) => void, Record<string, unknown>, string[]][] = [
    ["a pot of another hook", (w) => (views(w, POT).hook = OTHER), {}, ["pot.hook() is the hook"]],
    ["a jar of another hook", (w) => (views(w, JAR).hook = OTHER), {}, ["tipJar.hook() is the hook"]],
    ["a floor sale of another hook", (w) => (views(w, FLOOR).hook = OTHER), {}, ["floorToDollars.hook() is the hook"]],
    ["a pot on another PoolManager", (w) => (views(w, POT).poolManager = OTHER), {}, ["pot.poolManager() is the PoolManager"]],
    ["a jar on another PoolManager", (w) => (views(w, JAR).poolManager = OTHER), {}, ["tipJar.poolManager() is the PoolManager"]],
    ["a floor sale on another PoolManager", (w) => (views(w, FLOOR).poolManager = OTHER), {}, ["floorToDollars.poolManager() is the PoolManager"]],
    ["a pot and a jar of two Safes", (w) => (views(w, JAR).safe = OTHER), {}, ["pot.safe() is tipJar.safe()"]],
    ["a jar with a coordinator where the record says no draw", () => {}, { tipJar: { address: JAR, draw: false } }, ["tipJar.coordinator() matches draw"]],
    ["a jar without a coordinator where the record says the draw runs", (w) => (views(w, JAR).coordinator = ZERO_ADDRESS), {}, ["tipJar.coordinator() matches draw"]],
    ["a human check counting other badges", (w) => (views(w, HUMAN).badges = OTHER), {}, ["humanCheck.badges() is the badges"]],
    ["a pot asking another human check", (w) => (views(w, POT).human = OTHER), {}, ["pot.human() is none or the human check"]],
    ["a jar asking another human check", (w) => (views(w, JAR).human = OTHER), {}, ["tipJar.human() is none or the human check"]],
    ["a pot asking a human check the record does not name", () => {}, { humanCheck: null, badges: null }, ["pot.human() is none or the human check"]],
    ["a pot whose views revert", (w) => (w.get(POT.toLowerCase())!.views = "revert"), {}, ["pot answers"]],
    ["a human check whose views revert", (w) => (w.get(HUMAN.toLowerCase())!.views = "revert"), {}, ["humanCheck answers"]],
    ["badges with no code", (w) => (w.get(BADGES.toLowerCase())!.code = false), {}, ["badges holds code"]],
    ["a pot with no code", (w) => (w.get(POT.toLowerCase())!.code = false), {}, ["pot holds code", "pot answers"]],
    ["a jar with no code", (w) => (w.get(JAR.toLowerCase())!.code = false), {}, ["tipJar holds code", "tipJar answers"]],
    ["a floor sale with no code", (w) => (w.get(FLOOR.toLowerCase())!.code = false), {}, ["floorToDollars holds code", "floorToDollars answers"]],
  ];

  for (const [what, breakIt, extra, rows] of breaks) {
    it(`${what} fails, with its own row`, async () => {
      const w = goodWorld();
      breakIt(w);
      expect(await failing(record(extra), w)).toEqual(rows);
    });
  }

  it("a human check with no code fails without reading its views", async () => {
    const w = goodWorld();
    w.get(HUMAN.toLowerCase())!.code = false;
    expect(await failing(record({}), w)).toEqual(["humanCheck holds code", "humanCheck answers"]);
  });
});
