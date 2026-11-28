# PROVE: the Mandate front end, each check and its command

All commands run in `app/` of this repository, offline (no network: the tests use a scripted client, never a chain). One test process at a
time. This file lives in `extend/` and not in `app/`, because every file of `app/` outside `extend/` and `deployment.json` is the template's,
byte for byte, and is covered by its tree hash (check A2).

| # | Check | Where | Command |
|---|---|---|---|
| A2 | The template's 270 files are byte for byte the GitHat `immutable` template (fleet commit `42564bf3`, tree hash `9c29a94b…bc1`); one changed byte is named | `extend/tests/template.test.ts` | `npx vitest run extend/tests/template.test.ts` and `node scripts/verify.mjs` (prints the tree hash; says DRAFT because the template is not released) |
| E1 | The exit page: says "This page sends nothing until you press Exit", one h1, one primary action (Exit), disabled until the exact amounts were read; not deployed shows the Sample tag; a deployed record with no read claims nothing | `extend/tests/exit.test.ts` | `npx vitest run extend/tests/exit.test.ts` |
| E2 | The exit has no gate and reads no price: it imports only price-free reads from the lens, and those reads touch no price source (proven to fail on a planted `referencePrice` import) | `extend/tests/gates.test.ts` | `npx vitest run extend/tests/gates.test.ts` |
| E3 | The exit works from a static export: no API route, every page prerendered as static HTML | `extend/next.config.ts` | `npx next build extend --webpack` (writes `extend/out/`; `--webpack` because Turbopack refuses a `node_modules` symlinked from outside the repository) |
| G1 | One read client: only `extend/lens.ts` makes a client or names a transport, once; pages never call viem's client directly | `extend/tests/gates.test.ts`, `extend/tests/math.test.ts` | `npx vitest run extend/tests/gates.test.ts extend/tests/math.test.ts` |
| G1a | Private reads: in a visitor's browser every read client carries `anon.ts`'s Tor fetch; a failure is a failed read, never a direct one; direct only by the visitor's choice; sabotages AN1-AN8 | `extend/tests/anon.test.ts`, `extend/tests/gates.test.ts`, `extend/e2e-anon.mjs` (real browser: private, no direct request, fails closed with the bootstrap blocked, the visitor's choice) | `npx vitest run extend/tests/anon.test.ts extend/tests/gates.test.ts && node extend/e2e-anon.mjs` |
| G2 | Only `extend/wallet.ts` asks a wallet to send, only `extend/sign.ts` asks for a signature; no unlimited approval, no eval, no remote script; none of the banned words; every sample shown is tagged | `extend/tests/gates.test.ts` | as G1 |
| C1 | The calls table: each selector is its signature's and is in the ABI from `forge inspect Mandate abi`; value, another target, hidden bytes, an unlisted selector, a key naming another hook, and a non-exact approval are refused; the ERC-8021 builder-code suffix is accepted and optional | `extend/tests/calls.test.ts` | `npx vitest run extend/tests/calls.test.ts` |
| D1 | The fee: the page's arithmetic equals a plain transcription of FeeCurve.lpFee and Swapping._fee in 5,000 seeded cases (proven to fail on a planted slope swap) | `extend/tests/fee.test.ts` | `npx vitest run extend/tests/fee.test.ts` |
| D2 | Shares: costOf and payoutOf equal a plain PoolMath in 5,000 seeded cases; a join rounds up, an exit down | `extend/tests/shares.test.ts` | `npx vitest run extend/tests/shares.test.ts` |
| D3 | Pool ids and the slot0 slot equal `cast keccak $(cast abi-encode ...)`; slot0 decodes v4's own example word; tick math meets TickMath's constants and definition; Compass.inside's rules | `extend/tests/math.test.ts` | `npx vitest run extend/tests/math.test.ts` |
| P1 | The pool page with the sample: the range band's shapes sit at their ticks and the table under it says the same; the fee sentence and table; the price age; every read of the loader pinned to one block | `extend/tests/pool.test.ts` | `npx vitest run extend/tests/pool.test.ts` |
| P2 | Money, Curators, Sign: render with the sample; the join plan in exact units; the next step from the allowances; a signed width checked against the bounds, deadline and price | `extend/tests/pages.test.ts` | `npx vitest run extend/tests/pages.test.ts` |
| S1 | The EIP-712 width mirrors `src/libraries/Intents.sol`: both type strings are read from the source; the page's digest equals the contract's computation at 201 messages (proven to fail on a planted `int32`) | `extend/tests/sign.test.ts` | `npx vitest run extend/tests/sign.test.ts` |
| R1 | The hook's low 14 address bits, `getHookPermissions()` and the design's 0x28C8 agree; the declared flags are parsed from `src/Mandate.sol`; each of the 14 bits flipped is caught | `extend/tests/record.test.ts` | `npx vitest run extend/tests/record.test.ts` |
| T1 | `extend/theme.css` is custom properties only, no colour value, every `var()` defined by the template | `extend/tests/theme.test.ts` | `npx vitest run extend/tests/theme.test.ts` |
| N1 | On a 360 px phone no screen runs off the page: every `<dl>` is the template's `facts` list and every `<table>` sits in a `table-scroll` box (measured 2026-11-19: /curators was 41 px over, /pool 3 px); the not-deployed notice is whole sentences with no chip inside; undoing any of the three turns the test red | `extend/tests/narrow-screen.test.ts` | `npx vitest run extend/tests/narrow-screen.test.ts`, then a 360 px browser check of the six live pages |
| F1 | The front page's proof panel: its test count, coverage and mutation count are the ones `docs/PROOF.md` prints next to their commands, and the README says the same; each fork result is in PROOF.md; the networks named as next are the deploy scripts' own; the hook's source link appears only when the record has a hook (proven to fail on a planted count) | `extend/tests/proof.test.ts` | `npx vitest run extend/tests/proof.test.ts` |
| W1 | World ID, the badge claim: the call access0x1.com answers with is sent only if it is CredentialSbt.claim (selector `0x851eb79d`) to the record's badges, for the wallet that asked, of type keccak256("access0x1.human"), with no value, no bytes after the arguments and a named issuer, on a network whose record names real badges and the check; the panel shows only after the record check passed; each refusal from the site reads in words; the content policy adds World's bridge and nothing else of World's (18 breaks, WV1-WV18, all red) | `extend/tests/world-verify.test.ts`, `extend/tests/human.test.ts` | `npx vitest run extend/tests/world-verify.test.ts`, then `node extend/sabotage.mjs WV1 WV2 WV3 WV4 WV5 WV6 WV7 WV8 WV9 WV10 WV11 WV12 WV13 WV14 WV15 WV16 WV17 WV18` |
| ALL | Types, and every test of the template and of ours | | `npx tsc --noEmit` then `npx vitest run` |

## Not proven here, and what was proven by hand

- The render tests read the markup the server renders, before any effect runs; no browser runs in the test suite. By hand, on Unichain
  Sepolia, the live pages at access0x1.com/hook were driven with a real wallet: a join (`d969b98`), a join in one confirmation (`dc630e3`)
  and an exit that paid exactly the minimums it read (`3dd4a23`).
- The cost of a join is pinned to the live pool's first join, taken from its receipt (`extend/tests/quote.test.ts`); the swap that puts
  Chainlink's price back before a join runs on a fork of Unichain Sepolia (`extend/tests/restore.fork.test.ts`, started by
  `script/restore-proof.sh`; skipped without `MANDATE_FORK_RPC`). An exit on a fork with no server running is not done.
- The fee and the tick math are compared with transcriptions and with TickMath's constants, not with golden vectors written by a Foundry
  test or with a fork call at random points.
- The hook has no view that returns a swap's fee; the pages compute it and say so.
