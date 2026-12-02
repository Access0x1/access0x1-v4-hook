# AGENTS.md

For a coding agent opening this repository. Every path and command below exists in this tree; read the file named before acting on it.

## What this is

Access0x1 Hook (its contract is named `Mandate`): one Uniswap v4 hook (address bits `0x28C8`), Hookathon project HK-UHI11-1185. Proprietary (`LICENSE`, every source file
`SPDX-License-Identifier: UNLICENSED`); `app/` keeps its own MIT licence (`app/LICENSE`).

| Path | What it holds |
|---|---|
| `src/Mandate.sol` | the hook. No owner, no pause, no proxy |
| `src/libraries/` | the logic; Opening, Money, Curation, Swapping, Orders and Waits are linked at compile time and run by DELEGATECALL |
| `src/helpers/`, `src/price/`, `src/interfaces/` | the helpers (pot, tip jar, stats, the Robinhood Chain stock helpers, AgentFloat, ...), the Chainlink price source and relays, `IMandate` |
| `test/` | forge suites; `test/fork/` talks to a chain only when its RPC variables are set, else each test returns at once |
| `script/` | deploy kits (`*.s.sol`), their wrappers (`*.sh`) and the checks (`*.py`) |
| `app/` | the pages at access0x1.com/hook. The hook's own code is `app/extend/`; every other file is GitHat's `immutable` template, byte for byte |
| `deployments/` | the chain records (`<chain id>.mandate.json` once sent, `<chain id>.rehearsal.json` before). `1.mandate.json`, `8453.mandate.json`, `130.mandate.json` and `4663.mandate.json` are the live kits of 2026-11-29, one hook address `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` on all four, and the first three carry the ETH/USDC `pool` (Ethereum's and Base's records also carry `rangeDesk.pool`, the desk pool of tick spacing 20: five pools are open in all); read every address from them, never type one. Robinhood Chain's `4663.mandate.json` holds the hook, door, gate, the stock helpers, AgentFloat, StockStarter, MandateFill and the libraries; no pool of the hook is open there. Unichain Sepolia's `1301.mandate.json` is the fixed build's test kit of 2026-11-28 (hook, helpers, the ETH/USDC pool with its first deposit; no pot, no World ID check), the one `app/deployment.json` names |
| `docs/` | HOW-IT-WORKS, INTEGRATING, ON-CHAIN, PROOF, ROBINHOOD |
| `analysis/` | the static-analysis gate and its reviewed list `accepted.json` (each entry with its reason) |
| `sdk/`, `cre/price-relay/` | the attribution helper, the CRE price relay |

Read first: `README.md`, then `docs/PROOF.md`, `SECURITY.md`, `HOOKLIST.md`, `FIXES.md`.

## Commands that exist

| Command | What it does |
|---|---|
| `bash install-deps.sh` | puts `lib/` at the pinned commits (`lib/` is not tracked; needs the network) |
| `forge test` | the suite; no key, no `.env`, no network (`foundry.toml`: solc 0.8.38, cancun, `via_ir = false`, 10,000 fuzz runs; output in `.forge/`) |
| `bash script/sabotage.sh [filter]` | breaks each key rule once and requires a red test; `ANCHORS_ONLY=1` only checks every mutation still applies |
| `bash script/analyze.sh` | forge lint, slither, aderyn, sizes, the agent file, the chain record; fails on any finding not reviewed in `analysis/accepted.json`. Run alone |
| `bash script/coverage.sh` | forge coverage of `src/` (several minutes); `--sum <lcov file>` only sums a report on disk |
| `python3 script/agent-file.py` | regenerates the ABI files and `app/extend/public/mandate.agent.json` from forge's build; `--check` fails on drift |
| `python3 script/on-chain-check.py` | fails when `docs/ON-CHAIN.md` lacks an address of a chain record |
| `python3 script/hooklist-check.py <chain> <hook>` | the Uniswap hooklist's own deterministic steps against a deployed hook (reads the network) |
| `npm run check` in `app/` | typecheck and the unit tests (`npx vitest run` in `app/` runs `extend/tests/` too, `app/extend/README.md`) |
| `npm run verify` in `app/` | compares the template copy's tree hash with `PINNED.json`; changes nothing |
| `bash script/build-site.sh` | builds and checks the static export of `app/extend` under `/hook`; `--check <dir>` checks an export; with a fleet path it also copies there |
| `bash script/deploy.sh rehearse` / `handoff <keystore-name>` | rehearses on a fork, or prints the one command the owner runs; never broadcasts |

## Rules written in this repository

- **Nothing is sent without the owner.** `script/deploy.sh` never broadcasts and never touches a key; it prints the command the owner
  runs. The live stages of `script/mainnet.sh`, `script/unichain-sepolia.sh`, `script/robinhood.sh` and `script/nudge.sh` SEND, and
  each needs a terminal, the typed word SEND and the keystore password. `script/mainnet.sh <chain> check` sends nothing (a local fork).
- **Keys live in the Foundry keystore** (`--account <keystore-name>`, `docs/INTEGRATING.md`). The explorer key is read by the scripts
  from a file outside the repository (`ENV_FILE` overrides it). Never print, copy or commit a key, and never add a `.env`.
- **One heavy job at a time on this Mac.** `script/build-site.sh`, `script/coverage.sh` and `script/restore-proof.sh` refuse to start
  while forge, anvil, vitest or next build runs; `script/analyze.sh` says run it alone. Queue behind the lock with `lockf -k`
  (`script/human-sabotage.sh` shows the form).
- **The app outside `app/extend/` is a pinned template.** Its release hash covers every file outside `extend/` and `deployment.json`
  (`app/extend/README.md`; pin and tree hash in `README.md`, "Borrowed code"). Our code and our dependencies go in `app/extend/`
  (`extend/package.json`), never in the template's files or its `package.json`.
- **Numbers in documents come from a command, with its date and commit.** `docs/PROOF.md` opens with the rule; `README.md` writes
  "On <date>, at commit <sha>, <command> printed ...". A number with no command behind it is not written.
- **Addresses are read from the chain records, never typed** (`README.md`, `docs/ON-CHAIN.md`).
- **`FIXES.md`: one dated line per reading, nothing deleted.** A sabotage id it names must exist in `app/extend/sabotage.json`
  (`app/extend/tests/fixes.test.ts` reads them).
- **Report a security problem privately** to the repository's owner first (`SECURITY.md`).

## Never touch

- `lib/` (pinned by `install-deps.sh`), `out/` and `cache/` (earlier work; `foundry.toml` builds into `.forge/`).
- Generated files: `app/extend/mandate.abi.json`, `app/extend/partr.abi.json`, `app/extend/stock.abi.json`,
  `app/extend/public/mandate.agent.json` (run `script/agent-file.py`); the copy of the export in the fleet's
  `apps/access-com/public/hook` (only `script/build-site.sh` writes it).
- `deployments/*.json` and `broadcast/`: written by the deploy wrappers and read by their refusals; stage-2 records that carry the
  split wallets are kept out of git on purpose (`.gitignore`). Never add them.
- Template files in `app/` outside `app/extend/` and `app/deployment.json`.
- `LICENSE` and the SPDX headers: the code is proprietary; never describe it otherwise.
- `analysis/accepted.json` except to add a reviewed finding with its reason (`script/analyze.sh` also fails on a stale entry).
