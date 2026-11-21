// THE COINS IN PLAIN WORDS: a person who has never held test ETH or test USDC is told what each is and where to get some for free.

import { describe, expect, it } from "vitest";
import { CIRCLE_TEST_USDC, GET_COINS, coinWords } from "../coins";

describe("coin words", () => {
  it("ETH (currency address 0) says it pays the network fee and links the faucets and the bridge guide", () => {
    const c = coinWords("0x0000000000000000000000000000000000000000", "ETH");
    expect(c.name).toBe("ETH");
    expect(c.what).toMatch(/no value/);
    expect(c.what).toMatch(/network fee/);
    expect(c.get.map((l) => l.href)).toEqual([GET_COINS.ethFaucets, GET_COINS.ethBridge]);
  });

  it("Circle's test USDC is named and links Circle's faucet, in any letter case of its address", () => {
    for (const a of [CIRCLE_TEST_USDC, CIRCLE_TEST_USDC.toLowerCase()]) {
      const c = coinWords(a as `0x${string}`, "USDC");
      expect(c.name).toBe("USDC");
      expect(c.get.map((l) => l.href)).toEqual([GET_COINS.usdcFaucet]);
    }
  });

  it("any other coin is named by its symbol and address, with no link that was not checked", () => {
    const c = coinWords("0xC65975cbF84CF63541F9A512dB88dE6D03b3e2b1", "tETH");
    expect(c.name).toBe("tETH");
    expect(c.what).toContain("0xC65975cbF84CF63541F9A512dB88dE6D03b3e2b1");
    expect(c.get).toEqual([]);
  });

  it("every link is https and on the three sites it was checked on", () => {
    for (const href of Object.values(GET_COINS)) expect(href).toMatch(/^https:\/\/(developers\.uniswap\.org\/docs\/unichain\/|faucet\.circle\.com$)/);
  });
});
