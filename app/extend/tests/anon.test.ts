import { describe, expect, it, vi } from "vitest";
import { AnonUnavailable, createReadFetch, type ReadStatus, type Worker } from "../anon";

// PRIVATE READS (anon.ts), tested with a stand-in worker. The rule that matters most: a failure is a failure, never a direct read.
const ok = (body = "{}") => new Response(body);
function fakeWorker(over: Partial<Worker> = {}): Worker {
  return { fetch: vi.fn(async () => ok("anon")) as unknown as Worker["fetch"], ready: Promise.resolve(), close: vi.fn(), ...over };
}
const make = (over: Partial<Parameters<typeof createReadFetch>[0]> = {}) => {
  const direct = vi.fn(async () => ok("direct")) as unknown as typeof fetch;
  const statuses: ReadStatus[] = [];
  const r = createReadFetch({ isBrowser: true, makeWorker: async () => fakeWorker(), direct, timeoutMs: 50, requestTimeoutMs: 50, onStatus: (s) => statuses.push(s), ...over });
  return { r, direct, statuses };
};

describe("reads go through the anonymizing worker", () => {
  it("answers from the worker, never from a direct request, and reports private", async () => {
    const { r, direct, statuses } = make();
    expect(await (await r.fetch("https://rpc.example")).text()).toBe("anon");
    expect(direct).not.toHaveBeenCalled();
    expect(statuses).toEqual(["starting", "private"]);
  });
  it("makes one worker for many reads", async () => {
    const mk = vi.fn(async () => fakeWorker());
    const { r } = make({ makeWorker: mk });
    await Promise.all([r.fetch("a"), r.fetch("b"), r.fetch("c")]);
    expect(mk).toHaveBeenCalledTimes(1);
  });
});

describe("it fails closed", () => {
  it("a worker that will not start is a failed read, not a direct one", async () => {
    const { r, direct } = make({ makeWorker: async () => { throw new Error("gateway down"); } });
    await expect(r.fetch("x")).rejects.toBeInstanceOf(AnonUnavailable);
    expect(direct).not.toHaveBeenCalled();
    expect(r.status()).toBe("failed");
  });
  it("a worker that never becomes ready times out as a failed read", async () => {
    const { r, direct } = make({ makeWorker: async () => fakeWorker({ ready: new Promise(() => {}) }) });
    await expect(r.fetch("x")).rejects.toThrow(/timed out/);
    expect(direct).not.toHaveBeenCalled();
  });
  it("a request that fails inside the worker fails THIS read, keeps the worker, and never goes direct", async () => {
    let n = 0;
    const mk = vi.fn(async () => fakeWorker({ fetch: (async () => { if (n++ === 0) throw new Error("exit timed out"); return ok("again"); }) as unknown as Worker["fetch"] }));
    const { r, direct } = make({ makeWorker: mk });
    await expect(r.fetch("x")).rejects.toBeInstanceOf(AnonUnavailable);
    expect(r.status()).toBe("private");
    expect(await (await r.fetch("x")).text()).toBe("again");
    expect(mk).toHaveBeenCalledTimes(1);
    expect(direct).not.toHaveBeenCalled();
  });
  it("three failed requests in a row replace the worker (a dead one fails every call), and the read is still never direct", async () => {
    const dead = fakeWorker({ fetch: (async () => { throw new Error("worker error"); }) as unknown as Worker["fetch"] });
    const mk = vi.fn().mockResolvedValueOnce(dead).mockResolvedValueOnce(fakeWorker());
    const { r, direct } = make({ makeWorker: mk });
    for (let i = 0; i < 3; i++) await expect(r.fetch("x")).rejects.toBeInstanceOf(AnonUnavailable);
    expect(r.status()).toBe("failed");
    expect(dead.close).toHaveBeenCalled();
    expect(await (await r.fetch("x")).text()).toBe("anon");
    expect(mk).toHaveBeenCalledTimes(2);
    expect(direct).not.toHaveBeenCalled();
  });
  it("a success clears the count: failures that are not in a row never replace the worker", async () => {
    let n = 0;
    const flaky = fakeWorker({ fetch: (async () => { if (n++ % 2 === 0) throw new Error("exit timed out"); return ok("anon"); }) as unknown as Worker["fetch"] });
    const mk = vi.fn().mockResolvedValue(flaky);
    const { r } = make({ makeWorker: mk });
    for (let i = 0; i < 6; i++) await r.fetch("x").catch(() => undefined);
    expect(mk).toHaveBeenCalledTimes(1);
  });
  it("a request that hangs after the worker is up times out as a failed read, keeps the worker, and never goes direct", async () => {
    let n = 0;
    const mk = vi.fn(async () => fakeWorker({ fetch: ((() => (n++ === 0 ? new Promise(() => {}) : Promise.resolve(ok("anon")))) as unknown) as Worker["fetch"] }));
    const { r, direct } = make({ makeWorker: mk });
    await expect(r.fetch("x")).rejects.toThrow(/timed out/);
    expect(r.status()).toBe("private");
    expect(await (await r.fetch("x")).text()).toBe("anon");
    expect(mk).toHaveBeenCalledTimes(1);
    expect(direct).not.toHaveBeenCalled();
  });
  it("on the server there is no worker and no direct read", async () => {
    const { r, direct } = make({ isBrowser: false });
    await expect(r.fetch("x")).rejects.toThrow(/browser/);
    expect(direct).not.toHaveBeenCalled();
  });
});

describe("the pages read directly until the visitor asks for private reads", () => {
  it("direct with nothing saved and after a press back to direct; private only for the saved press", async () => {
    const { startsDirect } = await import("../anon");
    expect(startsDirect(null)).toBe(true);
    expect(startsDirect("1")).toBe(true);
    expect(startsDirect("0")).toBe(false);
  });
});

describe("the switch between direct and private reads", () => {
  it("after setDirect(true) reads go direct and say so; setDirect(false) returns to private", async () => {
    const { r, direct, statuses } = make();
    r.setDirect(true);
    expect(await (await r.fetch("x")).text()).toBe("direct");
    expect(r.status()).toBe("direct");
    r.setDirect(false);
    expect(await (await r.fetch("x")).text()).toBe("anon");
    expect(direct).toHaveBeenCalledTimes(1);
    expect(statuses).toContain("direct");
  });
  it("choosing direct while the worker starts does not show private afterwards", async () => {
    let up!: () => void;
    const { r } = make({ makeWorker: async () => fakeWorker({ ready: new Promise<void>((res) => (up = res)) }) });
    const first = r.fetch("x");
    await new Promise((res) => setTimeout(res, 0));
    r.setDirect(true);
    up();
    await first;
    expect(r.status()).toBe("direct");
  });
  it("a saved choice starts direct and starts no worker", async () => {
    const mk = vi.fn(async () => fakeWorker());
    const { r } = make({ startDirect: true, makeWorker: mk });
    await r.fetch("x");
    expect(mk).not.toHaveBeenCalled();
  });
});

describe("the pages' policy lets private reads through, and only what they need", () => {
  it("connect-src names the bootstrap's origin and the Tor bundle's origin", async () => {
    const { CONTENT_POLICY } = await import("../components/site");
    const { BOOTSTRAP_RPC, TOR_BUNDLE_ORIGIN } = await import("../anon");
    const connect = CONTENT_POLICY.split("; ").find((d) => d.startsWith("connect-src "))!.split(" ");
    expect(connect).toContain(new URL(BOOTSTRAP_RPC).origin);
    expect(connect).toContain(TOR_BUNDLE_ORIGIN);
    expect(new Set(connect).size).toBe(connect.length);
  });
});
