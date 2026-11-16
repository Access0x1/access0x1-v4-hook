# 10. THE BUILD DAY: FROM PSEUDOCODE TO CODE (the SINGLETON, in its own repo)

> BUILDER: this day builds THE HOOK (the singleton). Since 2026-11-14 (decision 28 of [06](06-OPEN-DECISIONS.md)) it is built first in the PRIVATE repo `Access0x1/access0x1-singleton-hook`, on anvil only, with its real history; the submission repo `Access0x1/access0x1-v4-hook` (branch `the-hook`, decision 22) is where it is built again, fresh, from Mon Nov 16 at 12:01 (pass 2, the submission)
> (see [README.md](README.md), "Two targets"). It does not need the Hookathon window. Read first: [02](02-ARCHITECTURE.md) (the design), [08](08-PRICE-AND-GROWTH.md) (prices),
> [09](09-SECURITY.md) (safety), [11](11-PAY-PER-USE-CROPS-AND-ANSWERS.md) part E (the answer sheet), [15](15-UNISWAP-WANTS-AND-MUST-DO.md) (what must be satisfied).

Added 2026-11-13 from the owner's direction: everything is planned, so the code is written in one day, line by line from the pseudocode. The core build started on 2026-11-14 in the private repo (the owner's choice); this is the order for the work. The host's rule applies: starting early is fine, some commits must fall inside the window, earlier code is credited; the history is never replayed, squashed or re-dated. The work is done twice: PASS 1 now, lean, to prove the design and find what breaks (surprises go into `FIXES.md` in the private repo); PASS 2 from Mon Nov 16 at 12:01, written fresh in the submission repo from this pseudocode and FIXES.md, fixing as it goes.

READY CHECK (run 2026-11-14, the day before the start at Mon Nov 16, 12:01 am; nothing of the hook is built)
  PROVEN  A fresh clone of `Access0x1/access0x1-singleton-hook` (c85f689) installs its libraries with `./install-deps.sh` (9 libraries, all at their pins and
          unmodified) and `forge test` passes: 41 tests, 0 failed, no key, no `.env`, no network after the install. (My first attempt failed once on `mkdir: lib`
          straight after the clone and could not be reproduced; the second run from a clean tree passed. If it happens again, remove `lib/` and re-run.)
  PINNED  solc 0.8.38, cancun, via_ir false, runs 20, bytecode_hash none, fuzz 10,000 (foundry.toml); the libraries by full commit SHA (install-deps.sh).
  DECISION 22 and 28  decided 2026-11-14: the code is written in `~/Desktop/access0x1-singleton-hook` (private, one collaborator; anvil only), which already holds all eleven libraries and 41 tests; the submission repo
          `~/Desktop/access0x1-v4-hook` has the same pins (solc 0.8.38, cancun, via_ir false, runs 20, bytecode_hash none; compared 2026-11-14) and holds the kit's tests for the six libraries that have none in the private repo. On Nov 16 at 12:01 pass 2 starts on the branch `the-hook` of the submission repo (the kit, with its `app/`, scripts and 893 tests; its proven libraries stay and are credited). PROVEN 2026-11-14 at main `26ed979`: `./run.sh test` there passes (90 test suites, 893 tests, 0 failed, 341 s). Run it again at 12:01 before the branch is cut.
  MASK      derived 2026-11-14 by `python3 from-scratch/hook-mask.py`: 0x28C8; its 16 self-checks pass; v4-core's bits, the kit's two live hooks and the hooklist's 5,019 entries agree.
          Run it again at 12:01 and at freeze, before mining; it fails if the table, the pipeline and the module table disagree.
  IN PLACE  every library of the earlier kit is copied in (Compass, Intents, CoW, Limits, Plugins, CuratorMath, ExactRead, PoolMath) plus FeeShare, FeeCurve (with
          HOOK_MAX_SWAP_FEE, 1%) and Gate; the six copied libraries still need their own tests (Block 1).
  DECIDED  every open call in 06 has a default that stands (rows 18 to 20 are new: the 1% fee maximum, HookSwap and IHookStats on, the protocol-fee limit stated).
  DESIGN INPUTS FROM THE 2026-11-13 CALL are in 02, 03, 06 and 15 part F item 7: HOOK_MAX_SWAP_FEE, HookSwap from the CoW module (M7), IHookStats from the lens,
          quote equals execution (a V4Quoter test in Block 3), the 60-day and depth rules (after the build).
  NOT NEEDED BEFORE BLOCK 5  RPC keys (fork rehearsal), a keystore, any signature. Docker is only for the submission repo's `./run.sh container test`.
  OWNER, BEFORE OR AT THE START  nothing blocks the first block. Still the owner's: the contract's plain name (at freeze), the licence call, the Safe signer moves.
  NOW (since 2026-11-14)  in `~/Desktop/access0x1-singleton-hook`: Block 0, then Block 1 and on, each block ending in its proof, each idea its own small commit made when the work is done; `./install-deps.sh` once, `forge test` stays green; nothing is deployed, signed or broadcast anywhere; forks of public RPCs are read-only.
  AT 12:01 ON MON NOV 16 (pass 2)  `cd ~/Desktop/access0x1-v4-hook && git switch main && git pull && ./run.sh test` (the kit's suite green), set the tag `hookathon-start` on that commit, `git switch -c the-hook`, fill the README's fork statement (pass 1: the private repo, its first commit and dates, and that this pass is a rewrite; every reused file with its source), push the branch; then build again from Block 0, fresh, reading this pseudocode and `FIXES.md` and never pass 1's files, small commits as the work is done, fixing as it goes. The side repo stays private and is archived when pass 2 ships.

RULES OF THE DAY
  1  The pseudocode leads. Code follows it step by step. A change to the design goes into the pseudocode FIRST.
  2  Each block ends with its proof (tests green, each broken once on purpose and caught) before the next starts.
  3  The earlier kit stays as it is on chain and as the tag `archive/two-hook-kit-2026-11-14`. THE HOOK is built twice (pass 1 in the private repo, pass 2 on the branch `the-hook`); pass 2 takes the kit's place in `src/` when the branch merges.
  4  No signing and no mainnet on the build day. Fork rehearsals only.
  5  The bytes are measured at every block. If the hook grows too big, a module moves out; a safety check never does.
  6  Anything not on the answer sheet is NOT guessed: write "OPEN" at the top of that verb's section, stop that block and go to the next block that does not depend on it.
  7  The history is the real history. Small commits, one idea each, made when the work is done. Nothing is squashed, rebased, re-dated or replayed to change when a part appears to have been written; the fork statement says it. Part of the project is left for the window as real work (06, decision 28).
  8  AGENTS (owner, 2026-11-14: "you can send opus mediums to do work, don't waste our tokens, make sure it goes in the right place"): Opus at medium effort, one at a time (parallel forge starves the Mac), each with an exact brief of at most 400 words: the repo, the files it may create or change, the pseudocode lines it implements, the test and sabotage it must show, what it must not touch. No agent commits, pushes, deploys, signs, runs a network call or touches another repo or `lib/`; its report is at most 10 lines (files, test count, what is not done). I run `forge test` and `git status` in every repo before I commit. A small or tightly coupled piece is written by me, not delegated.
  9  THE THIN HOOK (owner, 2026-11-14): the hook has no logic of its own; every verb, every module and every view lives in a library that fits 24,576 bytes (02 section 13). FIXES.md (pass 1): one line per surprise, what broke, why, what pass 2 does.

HONEST SCOPE: the core hook (the eight verbs and modules M1 to M3) plus its libraries and its safety tests is a real day of work. The helpers (Deposits, Migrate,
Share, Doors, Names, Replay) and the optional modules (M4 to M13, M15 and M16) are further days: they are listed so the day's code leaves room for them, and the day is not
called finished without the core proofs.

DONE FOR THE DAY MEANS: every block's proof is green; a tagged commit; the pseudocode matches the code (or was updated first); SECURITY.md and the audit-ready kit exist.

THE ORDER
  BLOCK 0  Set up
           pin the libraries (install-deps), the toolchain (solc 0.8.38, cancun, via_ir false, runs 20, bytecode_hash none), the empty thin hook with its address check (0x28C8, generated by hook-mask.py --solidity; every callback of the mask implemented, the
           ones not yet built as stubs that return the selector and a zero delta); commit.
           PROOF: it compiles; the permission check passes and a wrong mask fails.
  BLOCK 1  The libraries still missing, and tests for the ones without
           FeeBook (settle up: clawback, vest, fee, marks; from CuratorMath and PoolMath) -> Compass and Intents tested here (they have no tests in this repo yet)
           -> Limits and CoW (orders and waiting swaps) tested standalone as far as possible -> Plugins tested with hostile plug-ins -> FeeShare fuzzed against the
           20% cap together with the curator fee.
           PROOF: each library has its own tests and a sabotage.
  BLOCK 2  The core verbs, in the pseudocode's order
           OPEN (with its price source and its modules) -> JOIN -> SWAP (before and after; re-centre skipped logs RecentreSkipped) -> STEER (rule, then signed) ->
           SETTLE UP -> LEAVE -> SWITCH -> TRANSFER
           PROOF after each verb: its NEEDS refuse, its DOES happen, its NEVER holds.
  BLOCK 3  The promises as invariants, and the stranger tests
           the table in 02 section 9 as stateful tests; the three accounting invariants (09, pattern 3); a stranger tries every function, including: a zero-amount
           transferFrom must not notify the plug-in; a donation to the pool breaks nothing; an exit works with a stale price; the afterSwap fallback route is
           reached in both modes; checkpoint on an unknown pool; cancel and take with another pool's key; `place` refused on a close-only or gated pool; a
           pinned error on every refusal (no bare expectRevert); the first opener of a pool key owns its rules (a test that pins it); and the new tests of 09 part H
           (same-block deposit-swap-withdraw, a gift, a 1-wei pool, signature replay and malleability, Merkle edge cases, the gate stand-in, a value view inside a
           callback, plug-in gas starvation, list maximums, an expired deadline).
           PROOF: green across random sequences.
  BLOCK 4  Hostile mocks
           fee-on-transfer, rebasing, reentrant and pausable tokens; reverting and lying price sources; a gas-burning plug-in; a malicious pool; direct PoolManager
           calls; every hostile module plugged in at once.
           PROOF: swap and LEAVE work in every case; nothing leaks.
  BLOCK 5  Fork rehearsal
           the real PoolManager and Chainlink feeds on a fork: the whole life of a pool, the Robinhood Chain fork (4663) with the Stock Token/USDG pools, the stock and USDG feeds and the token reads (gates G-RH1 to G-RH3 of 08 part P), the Arc native/ERC-20 check, a price source with an added coin (with the
           short testnet wait), and the one-address mask 0x28C8 against Arrakis's module on an Ethereum fork and a Base fork (the returns-delta bit has never been
           tested against it; the result decides what the README may claim).
           PROOF: the pool's life reads back as the pseudocode says.
  BLOCK 6  Measure and freeze
           bytes of the hook; the risk self-score (the framework's nine dimensions); Cyfrin's 370-item checklist walked once and tabled (09 part H, D11); SECURITY.md with the seven answers; our review summary in Cyfrin's format (09 part H, D12); INVARIANTS.md, ASSUMPTIONS.md per
           function, the in-house pass report, the symbolic results table; then FREEZE: no edits, mine the address from the final bytecode, rehearse that exact
           commit; choose the contract's plain name before mining (11, part F).
           PROOF: a tagged commit, the mined address, the rehearsal passing.

AFTER THE DAY (not on it), in this order (02 section 11G.6): the helpers that make the hook useful (Deposits, Migrate, Share, Doors, Names), then M4 and M5, then
orders, then M11 and M12 behind measurements; the replay and the Arrakis fork suite for the singleton (they exist first in the submission repo, file 05); the
singleton's own front end by the same method as the submission's (13 D); the Cyfrin audit-report read; the cold review; the owner's signature, verification,
and the hooklist and allowlist filings (file 15, part F).
