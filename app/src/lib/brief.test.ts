import { describe, expect, it } from "vitest";
import { asks, beyond, crops, fixed, limits, usedFor } from "@/lib/brief";

// The brief page makes claims; these keep them honest. A "built" ask must name the test that holds it; a "not built" ask must say so and name none.
describe("the brief page", () => {
  it("every built ask names a proof, every not-built ask names none", () => {
    for (const a of asks) {
      if (a.status === "built") expect(a.proof.length, a.quote).toBeGreaterThan(0);
      else expect(a.proof, a.quote).toBe("");
    }
  });
  it("keeps the two asks we have not built visible", () => {
    expect(asks.filter((a) => a.status === "not built").length).toBe(2);
  });
  it("quotes are unique and the beyond-the-brief items each name a proof", () => {
    expect(new Set(asks.map((a) => a.quote)).size).toBe(asks.length);
    for (const b of beyond) expect(b.proof.length, b.title).toBeGreaterThan(0);
  });
  it("never claims what is not true", () => {
    // Two sentences name a banned word only to deny it.
    const text = JSON.stringify({ asks, beyond, limits, crops, usedFor, fixed }).toLowerCase().replace("nothing here has a mainnet return.", "").replace("reviewed in-house; not audited.", "");
    for (const banned of ["audited", "mainnet return", "best price", "guaranteed", "yield"]) expect(text.includes(banned), banned).toBe(false);
  });
  it("CROPS has its four letters, and every part says what it is for, to both readers, with a proof", () => {
    expect(crops.map((c) => c.letter).join("")).toBe("CROPS");
    for (const c of crops) expect(c.proof.length, c.word).toBeGreaterThan(0);
    for (const u of usedFor) {
      expect(u.forLp.length, u.part).toBeGreaterThan(0);
      expect(u.forDev.length, u.part).toBeGreaterThan(0);
      expect(u.proof.length, u.part).toBeGreaterThan(0);
    }
  });
  it("every fixed row that says built names a proof, and the Arrakis row stays not built", () => {
    for (const f of fixed) {
      if (f.status === "built") expect(f.proof.length, f.lacked).toBeGreaterThan(0);
      else expect(f.proof, f.lacked).toBe("");
    }
    expect(fixed.filter((f) => f.status === "not built").length).toBe(1);
  });
});
