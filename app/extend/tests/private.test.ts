// THE PRIVATE PAGE (plan 08 part S): the one flag, the read-back, and the plain words.

import { describe, expect, it } from "vitest";
import { parseRecord } from "../deployment";
import { PrivatePage, DESK_WORDS, deskCheck, verifyWhere } from "../screens/private";
import { NETWORKS } from "../deployment";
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
  it("with no desk in the record: where Pay privately runs (Ethereum, a link naming it), one h1, the exit link, nothing to press", async () => {
    const html = draw(PrivatePage, { rec: NOT_DEPLOYED });
    expect(html).toContain("Pay privately runs on Ethereum, with real money, not on test coins on Unichain Sepolia.");
    expect(html).toContain('href="/private/?net=ethereum"');
    expect(html).not.toMatch(/not open yet/i);
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(html).not.toContain("<button");
    expect(await deskCheck(DEPLOYED, chain(MADE_UP_HOOK) as never)).toEqual({ open: false, title: "No contract", says: DESK_WORDS.noDesk(DEPLOYED.chainName), block: null });
  });

  it("open only when the desk's hook() reads back as the record's hook", async () => {
    expect((await deskCheck(withDesk, chain(MADE_UP_HOOK) as never)).open).toBe(true);
    expect((await deskCheck(withDesk, chain("0x00000000000000000000000000000000000028c9") as never)).open).toBe(false);
    const down = await deskCheck(withDesk, chain(new Error("down")) as never);
    expect(down.open).toBe(false);
    expect(down.says).not.toMatch(/not open yet/i);
  });

  it("a failed read says what was read and how to read it again, titled 'No answer', never 'Not open yet'", async () => {
    const down = await deskCheck(withDesk, chain(new Error("down")) as never);
    expect(down).toEqual({ open: false, title: "No answer", says: `The private-swap contract on ${withDesk.chainName} did not answer this read. Reload to read it again.`, block: null });
    const html = draw(PrivatePage, { rec: withDesk, start: down });
    expect(html).toContain("No answer");
    expect(html).toContain("did not answer this read. Reload to read it again.");
    expect(html).not.toMatch(/not open yet/i);
    const other = await deskCheck(withDesk, chain("0x00000000000000000000000000000000000028c9") as never);
    expect(other.title).toBe("Another hook");
    expect(other.says).toContain("belongs to another hook");
    expect(draw(PrivatePage, { rec: withDesk, start: other })).not.toMatch(/not open yet/i);
  });

  it("open: the banner says what was read, in the present tense, and links to the Verified humans page of the same network where it has one", () => {
    const open = { open: true, title: "Open", says: "Open on Unichain Sepolia.", block: 7n };
    // this record's network has a human check: one link, naming that network
    const here = (Object.keys(NETWORKS) as (keyof typeof NETWORKS)[]).find((k) => NETWORKS[k].chainId === withDesk.chainId)!;
    const html = draw(PrivatePage, { rec: withDesk, start: open, verifyNets: [here] });
    expect(html).toContain("Open on Unichain Sepolia.");
    expect(html).toContain("Verify once with World App on the");
    expect(html).toContain(`href="/human/?net=${here}"`);
    expect(html).not.toMatch(/opens when|is live\.|not open|yet/i);
    // a network with no human check: the banner says only what was read
    const bare = draw(PrivatePage, { rec: withDesk, start: open, verifyNets: [] });
    expect(bare).toContain("Open on Unichain Sepolia.");
    expect(bare).not.toContain("data-verify-link");
    expect(verifyWhere(withDesk, [])).toBeNull();
    expect(verifyWhere(withDesk, [here])).toEqual({ net: here, href: `/human/?net=${here}` });
    // a banner that is not open never offers the link
    expect(draw(PrivatePage, { rec: withDesk, start: { open: false, title: "No answer", says: DESK_WORDS.noAnswer(withDesk.chainName), block: null }, verifyNets: [here] })).not.toContain("data-verify-link");
  });

  it("a record that names the desk and no hook says so: 'No hook', never 'no private-swap contract'", async () => {
    const noHook = await deskCheck({ ...withDesk, hook: null as never }, chain(MADE_UP_HOOK) as never);
    expect(noHook).toEqual({ open: false, title: "No hook", says: DESK_WORDS.noHook(withDesk.chainName), block: null });
    expect(noHook.says).toContain("names no hook");
  });

  it("with a desk: says it is reading it first (never 'not open yet' before a read)", () => {
    const html = draw(PrivatePage, { rec: withDesk });
    expect(html).toContain("Reading the private-swap contract on Unichain Sepolia.");
    expect(html).not.toMatch(/not open yet/i);
  });

  it("says what is public after it goes through, and never that the amount stays hidden for good", () => {
    const html = draw(PrivatePage, { rec: withDesk });
    expect(html).toContain("After it goes through, it is on the public record like any payment");
    expect(html).toContain("We never learn your name.");
    expect(html).not.toMatch(/nullifier|commit|reveal|EIP-712|zero-knowledge/i);
  });

  it("a record that names a desk but no hook is a wrong shape", () => {
    expect(() => parseRecord({ mandate: { chainId: 1301, deployed: false, hook: null, pools: [], privateSwap: DESK } })).toThrow(/privateSwap but no hook/);
  });
});
