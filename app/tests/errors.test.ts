import { describe, expect, it } from "vitest";

import { describeError } from "../lib/errors";

describe("what a person is told when something fails", () => {
  it("a real MetaMask rejection (a plain object, not an Error) is said as it happened: declined, nothing sent", () => {
    // Measured in Chrome with MetaMask: rejections are { code, message, stack }, and `instanceof Error` is false.
    const metamask = { code: 4001, message: "User rejected the request.", stack: "Error: ..." };
    expect(metamask instanceof Error).toBe(false);
    expect(describeError(metamask)).toBe("You declined it in your wallet. Nothing was sent.");
    expect(describeError({ message: "MetaMask Tx Signature: User denied transaction signature." })).toMatch(/declined/);
    expect(describeError(Object.assign(new Error("User rejected the request."), { code: 4001 }))).toMatch(/declined/);
  });

  it("a request that is already open in the wallet says to finish it there", () => {
    const pending = { code: -32002, message: "Request of type 'wallet_requestPermissions' already pending for origin http://localhost:3131. Please wait." };
    expect(describeError(pending)).toMatch(/already has a request open/);
  });

  it("an unknown network, an unauthorised account and a wallet with no fee money each get their own sentence", () => {
    expect(describeError({ code: 4902, message: "Unrecognized chain ID" })).toMatch(/does not know this network/);
    expect(describeError({ code: 4100, message: "The requested account has not been authorized by the user." })).toMatch(/not let this page use that account/);
    expect(describeError({ code: -32603, message: "insufficient funds for gas * price + value" })).toMatch(/enough of the network's coin/);
  });

  it("a nested cause is found (viem wraps the wallet's error)", () => {
    const wrapped = Object.assign(new Error("An unknown RPC error occurred."), { cause: { code: 4001, message: "User rejected the request." } });
    expect(describeError(wrapped)).toMatch(/declined/);
  });

  it("an ordinary Error keeps its own words, a string is itself, and nothing at all is the plain fallback", () => {
    expect(describeError(new Error("Enter a valid payout address first."))).toBe("Enter a valid payout address first.");
    expect(describeError("The price could not be read.")).toBe("The price could not be read.");
    expect(describeError(undefined)).toBe("That did not work.");
    expect(describeError({})).toBe("That did not work.");
    expect(describeError(null)).toBe("That did not work.");
  });

  it("a long message from somewhere else is cut, not poured onto the page", () => {
    expect(describeError({ message: "x".repeat(500) }).length).toBeLessThanOrEqual(220);
  });
});
