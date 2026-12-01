// THE END OF THE WAIT (fix round of the network switch, 2026-12-01): on an address naming a main network the head script hid the page
// (net.ts NET_WAIT_SCRIPT sets data-net-wait); components/net-link.tsx NetReady shows it again once the page has drawn with this load's
// network, and never before (while hydrating, the network is not known: null). A NetReady that never takes the attribute away leaves every
// main-network page hidden behind the 6 s line, so this holds it: React's two hooks are stood in for (the effect runs at once; the store
// answers as the browser's or as the server's snapshot) and the real component is called.

import { afterEach, describe, expect, it, vi } from "vitest";

const react = vi.hoisted(() => ({ hydrating: false, effects: 0 }));
vi.mock("react", async (orig) => {
  const m = await orig<typeof import("react")>();
  return {
    ...m,
    useEffect: (run: () => void) => {
      react.effects += 1;
      run();
    },
    useSyncExternalStore: (_sub: unknown, client: () => unknown, server: () => unknown) => (react.hydrating ? server() : client()),
  };
});

import { NetReady } from "../components/net-link";
import { NET_WAIT_ATTR } from "../net";

const page = () => {
  const removed: string[] = [];
  (globalThis as { document?: unknown }).document = { documentElement: { removeAttribute: (n: string) => removed.push(n) } };
  return removed;
};
afterEach(() => {
  delete (globalThis as { document?: unknown }).document;
  react.hydrating = false;
  react.effects = 0;
});

describe("NetReady: the page is shown once it has drawn with this load's network", () => {
  it("once the network is known, it takes data-net-wait off <html>, and draws nothing itself", () => {
    const removed = page();
    expect(NetReady()).toBeNull();
    expect(react.effects).toBe(1);
    expect(removed).toEqual([NET_WAIT_ATTR]);
    expect(NET_WAIT_ATTR).toBe("data-net-wait");
  });

  it("while the page hydrates (the network not known yet), it leaves the page hidden", () => {
    react.hydrating = true;
    const removed = page();
    NetReady();
    expect(removed).toEqual([]);
  });
});
