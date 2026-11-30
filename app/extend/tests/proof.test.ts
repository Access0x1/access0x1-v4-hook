// THE FRONT PAGE'S PROOF IS THE REPOSITORY'S: every number extend/proof.ts gives the front page must be the one docs/PROOF.md prints next to its
// command. On 2026-11-22 PROOF.md still said 528 tests while the hook had 664; a page that copied either by hand would have kept the stale one.
// The networks named as next must be the ones the deploy scripts deploy to, and no address on them may appear before a live deploy.

import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { MAINNETS, PROOF, n } from "../proof";
import { WhereAndProof } from "../screens/home";
import { DEPLOYED, NOT_DEPLOYED, draw } from "./helpers";

const REPO = path.resolve(__dirname, "../../..");
const proofMd = readFileSync(path.join(REPO, "docs/PROOF.md"), "utf8");

describe("the proof on the front page", () => {
  it("the test count is the one forge printed in docs/PROOF.md", () => {
    const m = proofMd.match(/(\d+) tests passed, 0 failed, 0 skipped \((\d+) total tests\)/);
    expect(m, "PROOF.md has no forge test line").not.toBeNull();
    expect(Number(m![1])).toBe(PROOF.tests);
    expect(Number(m![2])).toBe(PROOF.tests);
  });

  it("the coverage is the one docs/PROOF.md prints", () => {
    const line = `lines ${n(PROOF.lines.hit)} of ${n(PROOF.lines.of)}, branches ${n(PROOF.branches.hit)} of ${n(PROOF.branches.of)}, functions ${n(PROOF.functions.hit)} of ${n(PROOF.functions.of)}`;
    expect(proofMd).toContain(line);
  });

  it("the page calls the unrun line a refusal only while exactly one line is unrun, and PROOF.md names every unrun line", () => {
    const left = PROOF.lines.of - PROOF.lines.hit;
    const html = draw(WhereAndProof, { rec: DEPLOYED });
    expect(html.includes("the one left is a refusal that cannot be reached")).toBe(left === 1);
    expect(html).toContain(`${n(PROOF.lines.hit)} of the ${n(PROOF.lines.of)} lines`);
    // every unrun line is named by file and line in the Coverage paragraph (src/<file>.sol:<line>, or :<line> after its file)
    const para = proofMd.slice(proofMd.indexOf("## Coverage"), proofMd.indexOf("## Sabotage"));
    const named = para.match(/src\/[\w/]+\.sol:\d+|` and `:\d+/g) ?? [];
    expect(named.length, "unrun lines named in PROOF.md's Coverage paragraph").toBe(left);
  });

  it("the mutation count is the one docs/PROOF.md prints", () => {
    expect(PROOF.mutations).toBeGreaterThan(0);
    expect(proofMd).toContain(`sabotage: ${PROOF.mutations} red, 0 not caught or not applied`);
  });

  it("the README's proof paragraph states the same counts", () => {
    const readme = readFileSync(path.join(REPO, "README.md"), "utf8");
    expect(readme).toContain(`at commit \`${PROOF.commit}\`, \`forge test\` printed \`${PROOF.tests} tests passed, 0 failed, 0 skipped\``);
    expect(readme).toContain(`lines ${n(PROOF.lines.hit)} of ${n(PROOF.lines.of)}`);
    expect(readme).toContain(`${PROOF.mutations} sabotage mutations`);
  });

  it("each fork result is in docs/PROOF.md", () => {
    for (const f of PROOF.forks) expect(proofMd).toContain(`${f.passed} of ${f.of}`);
  });

  it("the networks named as next are the ones the deploy scripts deploy to", () => {
    const mainnet = readFileSync(path.join(REPO, "script/mainnet.sh"), "utf8");
    for (const m of MAINNETS.slice(0, -1)) expect(mainnet.toLowerCase()).toContain(`${m.name.toLowerCase()})`);
    expect(MAINNETS[MAINNETS.length - 1].name).toBe("Robinhood Chain");
    // exactly the wrapper's chain table, in its order (Arc included, owner 2026-11-26), then Robinhood Chain's own kit
    const ids = [...mainnet.matchAll(/^\s+\w+\)\s+ID=(\d+);/gm)].map((x) => Number(x[1]));
    expect(ids).toEqual([1, 8453, 130, 5042, 57073]);
    expect(MAINNETS.slice(0, -1).map((m) => m.chainId)).toEqual(ids);
  });

  it("verification costs nothing: the verifier calls only Etherscan's contract module, and every rehearsal proves it on its chain", () => {
    // Etherscan's free key is refused the proxy and account modules on Arc, Base and others, never the contract module (2026-11-26)
    const verify = readFileSync(path.join(REPO, "script/utils/explorer_verify.py"), "utf8");
    const modules = [...verify.matchAll(/module=(\w+)/g)].map((x) => x[1]);
    expect(modules.length).toBeGreaterThan(0);
    expect(new Set(modules)).toEqual(new Set(["contract"]));
    const mainnet = readFileSync(path.join(REPO, "script/mainnet.sh"), "utf8");
    expect(mainnet).toContain('explorer_verify.py free "$MANAGER" "$ID"');
  });

  it("a network is live exactly when its record in deployments/ names the hook, and the page links that hook there", () => {
    for (const m of MAINNETS) {
      const rec = path.join(REPO, "deployments", `${m.chainId}.mandate.json`);
      const hook = existsSync(rec) ? (JSON.parse(readFileSync(rec, "utf8")).hook ?? null) : null;
      expect(m.status, m.name).toBe(hook ? "live" : "rehearsed");
      expect(m.hook, m.name).toBe(hook);
    }
    const page = draw(WhereAndProof, { rec: DEPLOYED });
    for (const m of MAINNETS.filter((x) => x.status === "live")) expect(page).toContain(`${m.explorer}/address/${m.hook}#code`);
    expect(page).not.toContain("Nothing is live on them yet");
  });

  it("a live network's pool is said open exactly when its record names the pool; with none, one sentence and no pool shown", () => {
    for (const m of MAINNETS.filter((x) => x.status === "live")) {
      const rec = JSON.parse(readFileSync(path.join(REPO, "deployments", `${m.chainId}.mandate.json`), "utf8"));
      expect(m.pool, m.name).toBe(Boolean(rec.pool));
    }
    const page = draw(WhereAndProof, { rec: DEPLOYED });
    const without = MAINNETS.filter((x) => x.status === "live" && !x.pool).map((x) => x.name);
    if (without.length > 0) {
      // the page writes the names as a list ("A, B and C"), so the sentence is read and each name is looked for in it
      const said = /No pool is open on ([^:.]+?) yet[:.]/.exec(page);
      expect(said, "the sentence is on the page").not.toBeNull();
      const names = said![1].split(/, | and /);
      expect([...names].sort()).toEqual([...without].sort());
    }
    else expect(page).not.toContain("No pool is open on");
  });

  it("the panel says the numbers and links the hook's source only when the record has a hook", () => {
    const live = draw(WhereAndProof, { rec: DEPLOYED });
    expect(live).toContain(`${n(PROOF.tests)} tests pass`);
    expect(live).toContain(`/address/${DEPLOYED.hook}#code`);
    const none = draw(WhereAndProof, { rec: NOT_DEPLOYED });
    // the only addresses left are the mainnets' live hooks, which do not come from this record
    expect(none.match(/\/address\//g)?.length ?? 0).toBe(MAINNETS.filter((m) => m.status === "live").length);
    expect(none).toContain("No hook address");
  });
});
