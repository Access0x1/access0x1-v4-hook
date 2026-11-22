// THE HOOK'S ADDRESS IS ITS PERMISSIONS: the low 14 bits of the address must equal what getHookPermissions() declares and the design's
// 0x28C8. The declared flags are read here from src/Mandate.sol itself, so this file follows the contract, not a copy of it.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { HookCheck } from "../components/hook-check";
import { FLAGS, HOOK_MASK, addressBits, bitsOf, checkHook, type Permissions } from "../record";
import { draw } from "./helpers";

const mandateSol = readFileSync(join(process.cwd(), "../src/Mandate.sol"), "utf8");
const declaredInSource = (): Permissions => {
  const body = /function getHookPermissions\(\)[\s\S]*?Hooks\.Permissions\(\{([\s\S]*?)\}\)/.exec(mandateSol)?.[1] ?? "";
  const entries = [...body.matchAll(/(\w+):\s*(true|false)/g)].map((m) => [m[1] as string, m[2] === "true"] as const);
  expect(entries.length).toBe(14);
  return Object.fromEntries(entries) as Permissions;
};
const flip = (address: string, bit: number) => ("0x" + (BigInt(address) ^ BigInt(bit)).toString(16).padStart(40, "0")) as `0x${string}`;
const HOOK = "0x00000000000000000000000000000000000028c8" as const;

describe("the permission bits", () => {
  it("src/Mandate.sol declares exactly 0x28C8, the mask the design fixed and the contract's comment states", () => {
    expect(bitsOf(declaredInSource())).toBe(HOOK_MASK);
    expect(mandateSol).toContain("The address bits are 0x28C8");
    expect(FLAGS.length).toBe(14);
    expect(FLAGS.reduce((a, [, b]) => a | b, 0)).toBe(0x3fff);
  });

  it("an address with those bits and the declared permissions pass; nothing read never passes", () => {
    expect(addressBits("0xabcdef00000000000000000000000000000068c8")).toBe(0x28c8);
    expect(checkHook(HOOK, declaredInSource()).ok).toBe(true);
    expect(checkHook(HOOK, null).ok).toBe(false);
    expect(checkHook(null, declaredInSource()).ok).toBe(false);
    expect(checkHook(null, null).says).toContain("nothing to check");
  });

  it("each of the 14 bits flipped in the address fails, and names the mismatch", () => {
    for (const [, bit] of FLAGS) {
      const c = checkHook(flip(HOOK, bit), declaredInSource());
      expect(c.ok, `bit ${bit}`).toBe(false);
      expect(c.says).toContain("MISMATCH");
      expect(c.rows.filter((r) => !r.agrees).length).toBe(1);
    }
  });

  it("a hook that declares other permissions than its address fails", () => {
    const p = { ...declaredInSource(), afterSwapReturnDelta: true };
    expect(checkHook(HOOK, p).ok).toBe(false);
  });

  it("the panel shows every bit, and 'Not checked' when nothing was read", () => {
    const html = draw(HookCheck, { address: null, permissions: null, sample: true });
    expect(html).toContain("Not checked");
    // a callback's name carries break chances (<wbr>) so a phone wraps it at its words; the name itself is still all there
    const words = html.replace(/<wbr\/?>/g, "");
    for (const [name] of FLAGS) expect(words).toContain(`>${name}<`);
    const ok = draw(HookCheck, { address: HOOK, permissions: { value: declaredInSource(), unit: "14 callback flags", call: "Mandate.getHookPermissions()", block: 9n }, sample: false });
    expect(ok).toContain("Checked");
    expect(ok).toContain("block 9");
    expect(ok).not.toContain("(they differ)");
    // a mismatch is said in words on the row where it is, not only in the sentence above
    const bad = draw(HookCheck, { address: HOOK, permissions: { value: { ...declaredInSource(), afterSwapReturnDelta: true }, unit: "14 callback flags", call: "Mandate.getHookPermissions()", block: 9n }, sample: false });
    expect(bad).toContain("Mismatch");
    expect(bad.match(/\(they differ\)/g)).toHaveLength(1);
  });
});
