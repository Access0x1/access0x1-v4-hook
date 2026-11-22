// THE PRIVATE PAGE (plan 08 part S): the one flag, the read-back, and the plain words.

import { describe, expect, it } from "vitest";
import { parseRecord } from "../deployment";
import { PrivatePage, PRIVATE_WORDS, deskCheck } from "../screens/private";
import { DEPLOYED, MADE_UP_HOOK, NOT_DEPLOYED, draw } from "./helpers";

const DESK = "0x00000000000000000000000000000000000d35c0";
const withDesk = { ...DEPLOYED, privateSwap: DESK as `0x${string}` };
const chain = (hook: string | Error) => ({
  getBlock: async () => ({ number: 7n, timestamp: 1n }),
  readContract: async () => {
    if (hook instanceof Error) throw hook;
    return hook;
  },
});

describe("the private page", () => {
  it("with no desk in the record: not open yet, one h1, the exit link, nothing to press", async () => {
    const html = draw(PrivatePage, { rec: NOT_DEPLOYED });
    expect(html).toContain("Private swaps are not open yet.");
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(html).not.toContain("<button");
    expect(await deskCheck(DEPLOYED, chain(MADE_UP_HOOK) as never)).toEqual({ open: false, says: PRIVATE_WORDS.notYet, block: null });
  });

  it("open only when the desk's hook() reads back as the record's hook", async () => {
    expect((await deskCheck(withDesk, chain(MADE_UP_HOOK) as never)).open).toBe(true);
    expect((await deskCheck(withDesk, chain("0x00000000000000000000000000000000000028c9") as never)).open).toBe(false);
    const down = await deskCheck(withDesk, chain(new Error("down")) as never);
    expect(down.open).toBe(false);
    expect(down.says).toContain("not open yet");
  });

  it("says what is public after it goes through, and never that the amount stays hidden for good", () => {
    const html = draw(PrivatePage, { rec: NOT_DEPLOYED });
    expect(html).toContain("After it goes through, it is on the public record like any payment");
    expect(html).toContain("We never learn your name.");
    expect(html).not.toMatch(/nullifier|commit|reveal|EIP-712|zero-knowledge/i);
  });

  it("a record that names a desk but no hook is a wrong shape", () => {
    expect(() => parseRecord({ mandate: { chainId: 1301, deployed: false, hook: null, pools: [], privateSwap: DESK } })).toThrow(/privateSwap but no hook/);
  });
});
