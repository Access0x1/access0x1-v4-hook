// THE PROOF AND THE NETWORKS, AS THE FRONT PAGE STATES THEM: each number is the one docs/PROOF.md prints next to its command, and
// extend/tests/proof.test.ts fails when the two differ, so the page cannot keep a count the repository has moved past. The networks are the
// ones script/mainnet.sh and script/robinhood.sh deploy to; the page names no address on them until a live deploy was read back (the record).

/** What `forge test` and the sabotage script printed at the hook commit named here; coverage was measured at 34c3ca2 (src/ and test/ unchanged since). */
export const PROOF = {
  commit: "f3cc7aa",
  tests: 664,
  lines: { hit: 2309, of: 2310 },
  branches: { hit: 566, of: 572 },
  functions: { hit: 336, of: 336 },
  /** `ANCHORS_ONLY=1 bash script/sabotage.sh`: the mutations of src/ the script holds, each run and red. */
  mutations: 526,
  forks: [
    { what: "Robinhood Chain: stocks and Chainlink's stock feeds", passed: 15, of: 15, block: 119_593_279, on: "2026-11-20" },
    { what: "Arrakis managing a position beside the hook, on Ethereum and Base", passed: 2, of: 2, block: null, on: "2026-11-21" },
  ],
} as const;

/** The main networks the kit is built for: script/mainnet.sh's five, then script/robinhood.sh's one. Nothing is live on them yet. */
export const MAINNETS = ["Ethereum", "Base", "Unichain", "Arc", "Ink", "Robinhood Chain"] as const;

/** A count with thousands written out, as the docs write it (2,309). */
export const n = (x: number): string => x.toLocaleString("en-US");
