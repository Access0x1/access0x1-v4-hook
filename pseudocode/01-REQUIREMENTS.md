# 01. Requirements: everything the sessions asked for, in one list

Source tags: W9 = Workshop 9 (Nov 3), W12 = Workshop 12 (Nov 12), OH = office hours (Nov 6), OWN = the owner's own
decisions, CROPS = the Ethereum Foundation's four words, NEW = found while planning. Priority: MUST, SHOULD, COULD.

## A. What Uniswap asked for (W9, W12)
The full matrix of these asks, with the answer for each, is file 15. The rows below are the short form.
| # | Requirement | Pri | Proof |
|---|---|---|---|
| A1 | management inside the pool by the hook, no wrapper vault | MUST | shares of one range the hook owns; exit in kind test |
| A2 | automation plus accountability | MUST | signed range + on-chain curator record + clawed-back fee |
| A3 | trigger, execution or curator layer that is not "it rebalances" | MUST | Chainlink centre; signed execution; record, fee, migration |
| A4 | the rogue-manager answer | MUST | bounds fixed at open; fuzz tries to leave them and cannot |
| A5 | who controls the allow list, how fast it changes, what happens to LPs when a strategy is removed | MUST | registry Safe, 48 h wait, close-only on removal |
| A6 | performance fees | MUST | high-water mark, vesting, clawback tests |
| A7 | strategy migration for curators | MUST | `migrate` moves shares in one call |
| A8 | back testing (shadow mode) | SHOULD | a replay with a control test: it must reproduce the hook's real fees before any candidate is trusted (15, part D) |
| A9 | a genuine integration with a real curator (Arrakis) | SHOULD | fork test on an Ethereum or Base fork (15, part E) |
| A10 | avoid generic auto-rebalancers | MUST | the range never reads the pool's own price to centre |

## B. Hookathon rules (W12)
| # | Requirement | Pri |
|---|---|---|
| B1 | repo public, or tell the host before the deadline and add the graders | MUST |
| B2 | demo video under 5 min (aim 4 to 5), own voice, problem / how it works / comparison | MUST |
| B3 | a valid hook with tests or a working front end; a front end must be deployed publicly | MUST |
| B4 | commits inside the window (D0 tag, then new work) | MUST |
| B5 | README: partner integrations (only those done), borrowed code credited | MUST |
| B6 | originality: nothing copied from workshops uncredited | MUST |
| B7 | intake form Monday Nov 16; week 1 and week 2 check-ins | MUST |
| B8 | submit only when 100% done: no taking back | MUST |
| B9 | early review by Tom (DM him) | SHOULD |

## C. CROPS (Ethereum Foundation)
| # | Requirement | Pri | Gap found 2026-11-12 |
|---|---|---|---|
| C1 | no admin, no upgrade, no remove callback | MUST | done |
| C2 | open source: the licence must be an open one when public | MUST | repo is UNLICENSED; BUSL is not open source |
| C3 | private reads: Anon-RPC, fail closed | SHOULD | demo gateway only; own gateway not built |
| C4 | an exit that works without our front end | MUST | designed in 13, part G (a static page, tested with no server running); to build |
| C5 | the page can be checked against the code (reproducible build, hash in ENS) | COULD | designed in 13, parts C and E (pinned template, tree hash, review list); to build |
| C6 | a one-time owner proven human, unlinkable | SHOULD | private funding of the fresh account not built |
| C7 | no tracker in any client | MUST | grep found none |

## D. The owner's decisions (OWN)
| # | Requirement | Pri |
|---|---|---|
| D1 | immutable on chain; a rebuild is a new deployment that takes the old one's place in the repo, the old address staying on chain and named in What is what | MUST |
| D2 | the hook is for anyone; no Access0x1 or token code inside it | MUST |
| D3 | helpers and libraries so the hook only calls them; room for more inside the hook | SHOULD |
| D4 | a World check ("super verified") per pool, gating deposits or opening only, never an exit | COULD |
| D5 | the app fee share, out of the 20% cap | SHOULD |
| D6 | a dynamic, verified list of tokens a pool may use | COULD |
| D7 | names and logos by maths from the hash (PoolMath, built in the singleton repo), shown in the app | SHOULD |
| D8 | "log in with your pool" | COULD |
| D9 | the Thorin look for the Hookathon front end (tokens in extend/theme.css, 13 part H) | COULD |
| D10 | liquidity can be brought home from competitors' v3 positions | MUST (built: Migrate) |
| D11 | the token gets its own hook; the Hookathon hook stays token-free | MUST |

## E. Gaps found by comparing the layers to the sessions (2026-11-12)
1. The layer table left out: limit-order and CoW user calls (place, cancel, take, take back); share transfers; plug-in
   notices on deposit, withdraw, migrate and transfer; the helper doors (Deposits, Migrate, Share, split); the lens.
2. Decided but not in the hook: app fee share, World check, dynamic verified list, log in with your pool, one address.
3. Asked by Uniswap, not built: shadow-mode back testing, the Arrakis integration, the hooklist filing (all three now answered in file 15).
4. To test that may hide a hole: donations into the pool; the `afterSwap` fallback route; the one unlock callback with
   six actions; stranger tests on every state-changing function; a failed re-centre is silent.

## F. Added 2026-11-13 (each with the file that answers it)
| # | Requirement | Pri | Answered in |
|---|---|---|---|
| F1 | every coin gets a Chainlink price; new coins and feed kinds can be added; a dead feed never traps an exit; CRE is a feed kind; the public wait is timed for judging | MUST | 08 |
| F2 | the v4 security checklist (seven failure patterns, each with a rule and a test) | MUST | 09 |
| F3 | one library (hook, Click, NFTeria, UNICA pieces); the public core apart from the private layer; the money side apart from the person side; a token a stranger can get | SHOULD | 07 |
| F4 | every use pays; nothing needs a server of ours in the path of a swap or an exit; the hook keeps working without us | MUST | 11 |
| F5 | our apps run on the kit and the kit on the hook; every sentence of the video has a gate | MUST (for the video) | 14 |
| F6 | the `immutable` template (kit usage three ways; pinned; revocable listing) and the Hookathon front end built on it and kept apart | MUST | 13 |
| F7 | a module and its screen are built together (the curve screen) | MUST | 13, part A and B |
| F8 | the hooklist name is the contract's own plain name; the ready-to-paste form answers | MUST | 11 part F; hookathon/FORM-ANSWERS.md |
| F9 | the builder's answer sheet: every open question has a default | MUST | 11 part E; 06 |
| F10 | the one-day build, block by block, each with a proof | MUST | 10 |

## G. Order of importance
MUST items first, then the SHOULDs that earn the most score (A8, A9, B9, C4), then COULDs. `05-BUILD-ORDER.md` fixes the project calendar and `10-BUILD-DAY.md` the build day.
