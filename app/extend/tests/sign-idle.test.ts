// WHY "Sign in my wallet" IS GREY, in words (sign.ts signIdle): the press-every-button run found it grey with nothing beside it.
import { describe, expect, it } from "vitest";
import { signIdle } from "../sign";

const ok = { live: true, account: "0x00000000000000000000000000000000000a11ce", hasMessage: true, fits: true, chainName: "Base" };

describe("signIdle", () => {
  it("is null only when everything is ready", () => expect(signIdle(ok)).toBeNull());
  it("names the first missing thing, in order", () => {
    expect(signIdle({ ...ok, live: false, account: null })).toBeNull();
    expect(signIdle({ ...ok, account: null, hasMessage: false })).toBe("Connect the curator's wallet on Base to sign.");
    expect(signIdle({ ...ok, hasMessage: false, fits: false })).toBe("Type a width in whole ticks and the minutes it stays good; a sender must be a full 0x address or blank.");
    expect(signIdle({ ...ok, fits: false })).toBe("Pick a width the pool allows (the range shown above): the hook would refuse any other.");
  });
});
