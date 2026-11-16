import { describe, expect, it } from "vitest";

import { CHECK_GROUPS, LIMITS, NAV, STAGGER_MAX, orderTools, shortHex, stagger } from "../lib/design";
import { checkRecord, type ChainRecord, type ReadClient } from "../lib/record";
import { HOLD_MS, POSES, TRANSITIONS, next, type UiEvent, type UiState } from "../lib/ui-state";

const EVENTS: UiEvent[] = ["start", "succeed", "fail", "reset"];

describe("pose to pose: the key poses of an action and the only moves between them", () => {
  it("has four poses, and every one can be left", () => {
    expect([...POSES].sort()).toEqual(["busy", "done", "error", "idle"]);
    for (const pose of POSES) expect(Object.keys(TRANSITIONS[pose]).length, pose).toBeGreaterThan(0);
  });

  it("walks the happy path and the sad path, and settles back to idle", () => {
    const walk = (events: UiEvent[], from: UiState = "idle") => events.reduce((s, e) => next(s, e), from);
    expect(walk(["start", "succeed"])).toBe("done");
    expect(walk(["start", "succeed", "reset"])).toBe("idle");
    expect(walk(["start", "fail"])).toBe("error");
    expect(walk(["start", "fail", "reset"])).toBe("idle");
    expect(walk(["start", "fail", "start", "succeed"])).toBe("done"); // try again straight from the error
  });

  it("ignores a press while busy (one thing at a time) and an answer nobody asked for", () => {
    expect(next("busy", "start")).toBe("busy");
    expect(next("idle", "succeed")).toBe("idle");
    expect(next("idle", "fail")).toBe("idle");
    expect(next("done", "succeed")).toBe("done");
    expect(next("idle", "reset")).toBe("idle");
    expect(next("busy", "reset")).toBe("busy");
  });

  it("every pose reached from every pose by every event is one of the four (nothing falls outside the drawn poses)", () => {
    for (const from of POSES) for (const event of EVENTS) expect(POSES).toContain(next(from, event));
  });

  it("holds the finished poses briefly: the celebration longer than the shake, both short", () => {
    expect(HOLD_MS.error).toBeLessThan(HOLD_MS.done);
    expect(HOLD_MS.done).toBeLessThanOrEqual(2000);
    expect(HOLD_MS.error).toBeGreaterThanOrEqual(400); // long enough to be seen
  });
});

describe("Miller's and Hick's laws: the limits are data the pages are built from", () => {
  it("the navigation has at most seven items, the most used first, and a plain item only for a static page", () => {
    expect(NAV.length).toBeLessThanOrEqual(LIMITS.nav);
    expect(NAV[0]).toMatchObject({ href: "/", label: "Customer" }); // frequency of use: the area of the most common action (a person paying) comes first
    for (const item of NAV) expect(item.href.startsWith("/")).toBe(true);
    expect(new Set(NAV.map((n) => n.href)).size).toBe(NAV.length);
  });

  it("every group of checks is a chunk of at most five, and together they cover each check exactly once", async () => {
    for (const group of CHECK_GROUPS) expect(group.checks.length, group.id).toBeLessThanOrEqual(LIMITS.group);
    // Run the record check on a world where everything matches, and see which ids it makes.
    const A = (n: number) => `0x${n.toString(16).padStart(40, "0")}` as `0x${string}`;
    const rec = {
      chainId: 1, name: "t", testnet: true, rpc: "x", explorer: "x",
      router: { address: A(1), proxyCodeHash: "0x00", implementation: A(2), implementationCodeHash: "0x00", owner: A(9), ownerIsContract: true },
      lanes: { address: A(3), proxyCodeHash: "0x00", implementation: A(4), implementationCodeHash: "0x00" },
      usdc: { address: A(5), decimals: 6, codeHash: "0x00" },
    } as unknown as ChainRecord;
    const client: ReadClient = {
      getChainId: async () => 1,
      getCode: async () => "0x",
      getStorageAt: async () => "0x",
      readContract: async () => A(9),
    };
    // with a Uniswap record for the network, so the four checks of Uniswap's contracts are made too
    const uniswap = { chainId: 1, name: "t", testnet: true, block: 1, poolManager: { address: A(20), codeHash: "0x00" as `0x${string}`, owner: A(21) }, v4Quoter: { address: A(22), codeHash: "0x00" as `0x${string}` } };
    const made = (await checkRecord(client, rec, { walletChainId: 1, uniswap })).checks.map((c) => c.id);
    const grouped = CHECK_GROUPS.flatMap((g) => [...g.checks]);
    expect([...grouped].sort()).toEqual([...made].sort());
    expect(new Set(grouped).size).toBe(grouped.length);
  });

  it("the staggered entrance never uses an index above the cap", () => {
    expect(stagger(-3)).toEqual({ "--i": 0 });
    expect(stagger(2)).toEqual({ "--i": 2 });
    expect(stagger(99)).toEqual({ "--i": STAGGER_MAX });
    expect(stagger(1.9)).toEqual({ "--i": 1 });
  });
});

describe("frequency of use and Hick's law: the merchant tools are in the order they are used, with one primary", () => {
  const ids = (t: ReturnType<typeof orderTools>) => t.map((x) => x.id);
  const primaries = (t: ReturnType<typeof orderTools>) => t.filter((x) => x.primary).map((x) => x.id);

  it("a new merchant: Register first, open and primary; the other two wait, closed", () => {
    const tools = orderTools({ configured: false, owed: null });
    expect(ids(tools)).toEqual(["register", "read", "claim"]);
    expect(primaries(tools)).toEqual(["register"]);
    expect(tools.filter((t) => t.open).map((t) => t.id)).toEqual(["register"]);
  });

  it("a merchant: Read first and primary, Claim next, Register last and closed", () => {
    for (const owed of [null, BigInt(0)]) {
      const tools = orderTools({ configured: true, owed });
      expect(ids(tools)).toEqual(["read", "claim", "register"]);
      expect(primaries(tools)).toEqual(["read"]);
      expect(tools.find((t) => t.id === "register")?.open).toBe(false);
    }
  });

  it("owed something: Claim takes the primary IN PLACE (the order does not move under the reader's eyes)", () => {
    const before = orderTools({ configured: true, owed: null });
    const after = orderTools({ configured: true, owed: BigInt(1_000_000) });
    expect(ids(after)).toEqual(ids(before));
    expect(primaries(after)).toEqual(["claim"]);
  });

  it("always exactly one primary, never more tools open than the Hick limit, and every tool present once", () => {
    for (const configured of [false, true]) {
      for (const owed of [null, BigInt(0), BigInt(5)]) {
        const tools = orderTools({ configured, owed });
        expect(primaries(tools)).toHaveLength(LIMITS.primaryPerPage);
        expect(tools.filter((t) => t.open).length).toBeLessThanOrEqual(LIMITS.choices);
        expect([...ids(tools)].sort()).toEqual(["claim", "read", "register"]);
      }
    }
  });
});

describe("Miller's law: a long value is chunked, the whole of it kept", () => {
  it("shows the first six and the last four characters of a hex value, and leaves short things alone", () => {
    expect(shortHex("0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC")).toBe("0x3C44" + String.fromCharCode(0x2026) + "93BC");
    expect(shortHex("0x1234")).toBe("0x1234");
    expect(shortHex("hello, not a hex value at all")).toBe("hello, not a hex value at all");
    const hash = `0x${"ab".repeat(32)}`;
    expect(shortHex(hash)).toHaveLength(11);
  });
});
