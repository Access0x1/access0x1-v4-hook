// The panel shows a width only from the desk's own Chosen event in a receipt: these are the two Base receipts' desk logs as read on
// 2026-12-05 (blocks 64878195 and 64881192), and a log from another address or another event shows nothing.
import { describe, expect, it } from "vitest";
import { chosenOf, CRE_WRITES } from "../components/cre-choices";

const DESK = "0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F";
const TOPIC = "0x2202018dd3fd2b0c58f78a4c5b1046bd4b9ae11204f109a10a66ac2cc1fe5e59";
const ID = "0x1eff438836dc63103c130a7b02feba31baaf6b35c84a9f8b803120fff0a446d0";
const BY = "0x000000000000000000000000f8344cfd5c43616a4366c34e3eee75af79a74482";
const word = (n: number) => n.toString(16).padStart(64, "0");

describe("what Chainlink's workflow chose", () => {
  it("reads the width from the desk's Chosen event", () => {
    expect(chosenOf([{ address: DESK, topics: [TOPIC, ID, BY], data: `0x${word(640)}` }])).toBe(640);
    expect(chosenOf([{ address: DESK.toLowerCase(), topics: [TOPIC, ID, BY], data: `0x${word(600)}` }])).toBe(600);
  });
  it("shows nothing for another contract or another event", () => {
    expect(chosenOf([{ address: "0x0000000000000000000000000000000000000001", topics: [TOPIC, ID, BY], data: `0x${word(640)}` }])).toBeNull();
    expect(chosenOf([{ address: DESK, topics: [`0x${"ab".repeat(32)}`, ID], data: `0x${word(640)}` }])).toBeNull();
  });
  it("names the two writes recorded in docs/CONFIDENTIAL.md", () => {
    expect(CRE_WRITES).toHaveLength(2);
  });
});
