// Uniswap's brief in the host's own words (UHI11 theme workshop, Workshop 9, 3 November 2026), and what this hook answers. The same asks, with
// the same status, are in the hook's README ("What Uniswap asked for"). A status is "built" only where a named test holds it; "not built" says so.

export type Status = "built" | "not built";

export type Ask = {
  /** The host's words, as read from the recording. */
  quote: string;
  /** What the hook does, in one sentence. */
  answer: string;
  status: Status;
  /** The test or file that holds the answer (empty only where the status is "not built"). */
  proof: string;
  /** The screen that shows it, if one does. */
  screen?: { href: string; label: string };
};

export const asks: readonly Ask[] = [
  {
    quote: "The theme is asking you to bring that management inside of the pool directly through hooks.",
    answer: "Everyone holds shares of one range the hook owns, and deposits and exits in kind, straight against the pool. No wrapper vault.",
    status: "built",
    proof: "invariant_sharesAddUp, invariant_claimsMatchIdle",
    screen: { href: "/", label: "Pool" },
  },
  {
    quote:
      "Pair automation with accountability. Auto rebalancing alone is a bot. A vault alone is a wrapper. And combine automated management with verifiable curator performance and the real exit rights for LPs.",
    answer: "The rule and the signed move; the curator's record and a fee that is clawed back; an exit that is never blocked.",
    status: "built",
    proof: "invariant_everyoneCanExitNow, invariant_feeNeverAboveItsShareOfTheGain",
    screen: { href: "/curators", label: "Curators" },
  },
  {
    quote: "your differentiator needs to be the trigger, the execution, or a curator layer on top, not just it rebalances automatically",
    answer:
      "The range is centred on Chainlink's price, and the pool's own price never moves it. The execution is a curator's signed range, submitted in its own transaction, never inside a swap. The curator layer is the record, the fee and migration.",
    status: "built",
    proof: "test_swapsNeverMoveTheRange, test_rangeFollowsChainlink",
    screen: { href: "/sign", label: "Sign a range" },
  },
  {
    quote: "hooks that enable performance fees back testing and strategy migration for curators",
    answer: "A fee only above a high-water mark, at most 20%, vested and clawed back; shares move to another pool in one call. Back testing is not built.",
    status: "built",
    proof: "invariant_feeNeverAboveItsShareOfTheGain, test_migrateMovesSharesInOneCall",
    screen: { href: "/earnings", label: "Earnings" },
  },
  {
    quote: "the trust model is the whole product. If your design can't answer what happens if the manager goes rogue, it isn't really finished.",
    answer:
      "The bounds are fixed when the pool opens and the fuzzer cannot leave them. Every holder, the curator included, can take everything out. No admin function, nothing upgradeable.",
    status: "built",
    proof: "testFuzz_rogueCuratorNeverLeavesTheBounds, test_abiSurface_noAdminFunction, NoUpgrade.t.sol",
    screen: { href: "/money#withdraw", label: "Withdraw my money" },
  },
  {
    quote: "who controls the allow list, how fast can it change and what happens to LPs already in a strategy that gets removed",
    answer: "A Safe controls it. A change waits 48 hours in public. A removed strategy puts its pools in close-only, and withdraw and migrate keep working.",
    status: "built",
    proof: "test_delistedStrategyClosesPoolButExitsStayOpen",
  },
  {
    quote: "curated LP networks where depositors follow professional managers who direct liquidity on their behalf",
    answer: "Providers hold shares in a curator's pool and follow its record on chain.",
    status: "built",
    proof: "testFuzz_recordEqualsSumOfMoves",
    screen: { href: "/curators", label: "Curators" },
  },
  {
    quote: "a genuine integration with a real curator is close to automatic differentiation",
    answer: "An Arrakis fork test is the plan.",
    status: "not built",
    proof: "",
  },
  {
    quote: "Shadow mode back testing runs a candidate strategy against live swaps without real capital",
    answer: "The on-chain record is what a backtest would be checked against. A shadow mode is not built.",
    status: "not built",
    proof: "",
  },
];

/** Built from the Ethereum Foundation's Mumbai prizes (CROPS). Shown as "beyond the brief"; this is not an entry in an Ethereum Foundation prize. */
export const beyond: readonly { title: string; body: string; proof: string }[] = [
  {
    title: "Private reads",
    body: "Every chain read on these screens goes over Tor with Anon-RPC, so the network provider sees a Tor exit, not you. If it cannot start, nothing is read and nothing goes out directly. The line at the top of every screen says which it is.",
    proof: "app/scripts/e2e-anon.mjs, src/lib/transport.test.ts",
  },
  {
    title: "A one-time owner, proven human",
    body: "A provider can join with a brand-new account proven human by World ID, with no link to their main account. That one account is the person's pseudonym for the year.",
    proof: "test_freshOwnerIsAdmittedWithNoEdgeToTheMainAccount",
  },
  {
    title: "No admin, nothing upgradeable",
    body: "The only state-changing functions are the pool's own actions. No proxy, no owner, no setter for code.",
    proof: "test_abiSurface_noAdminFunction, NoUpgrade.t.sol",
  },
];

export const limits: readonly string[] = [
  "Amounts, timing and the fact that a pool exists are public.",
  "The Tor gateway is the Anon-RPC project's demonstration gateway, with limited capacity.",
  "A new account funded straight from an exchange is linkable; fund it through a private route.",
  "Testnet only: nothing here has a mainnet return.",
];

/** CROPS (the Ethereum Foundation's own words: censorship resistant, open source, private, secure), each answered from this repository, with the file or test that holds it. */
export const crops: readonly { letter: string; word: string; body: string; proof: string }[] = [
  {
    letter: "CR",
    word: "Censorship resistant",
    body: "Nobody can stop a provider leaving: the hook has no remove-liquidity callback, no admin function and nothing upgradeable, so no setting, strategy, registry, curator or missing price can block a withdrawal.",
    proof: "invariant_everyoneCanExitNow, test_abiSurface_noAdminFunction, NoUpgrade.t.sol",
  },
  {
    letter: "O",
    word: "Open source",
    body: "It builds and runs from the repository alone: no .env file, no key, no RPC to configure. Run ./run.sh test and the tests run.",
    proof: "README.md \"Quick start\", run.sh",
  },
  {
    letter: "P",
    word: "Private",
    body: "Reads go over Tor with Anon-RPC and fail closed. A provider can join with a one-time account proven human by World ID, with no link to their main account.",
    proof: "app/scripts/e2e-anon.mjs, test_freshOwnerIsAdmittedWithNoEdgeToTheMainAccount",
  },
  {
    letter: "S",
    word: "Secure",
    body: "Six properties are held under the fuzzer, and each was broken once on purpose and went red. The range is held to bounds fixed when the pool opens, and the price is Chainlink's alone. Reviewed in-house; not audited.",
    proof: "test/INVARIANTS.md, testFuzz_rogueCuratorNeverLeavesTheBounds",
  },
];

/** What each part is for, written for two readers: a provider who puts money in, and a developer who adds their own app to a pool. Every line is in the README. */
export const usedFor: readonly { part: string; forLp: string; forDev: string; proof: string }[] = [
  {
    part: "The range and its curator",
    forLp: "Your money sits in one range that follows Chainlink's price, so it does not drift out of range and stop earning. You see who steers it and their record.",
    forDev: "A curator signs a range (EIP-712, ERC-1271 or a Safe) and anyone submits it. Build your own strategy as a contract the pool's registry lists.",
    proof: "test_intentFromSafeCurator, StrategyRegistry",
  },
  {
    part: "Deposit in any token (Access0x1Deposits)",
    forLp: "One signature in. Pay with the coin you hold and it is swapped into the pool's pair.",
    forDev: "Call depositThrough from your app or router to send your users in; the contract holds nothing between calls.",
    proof: "test/Access0x1Deposits.t.sol",
  },
  {
    part: "Bring a position in (Access0x1Migrate)",
    forLp: "Move a Uniswap v3, PancakeSwap v3 or SushiSwap v3 position into a curated pool in one transfer.",
    forDev: "Send a position NFT with safeTransferFrom and the shares land with the owner.",
    proof: "test/Access0x1Migrate.t.sol, test/fork/Migrate.fork.t.sol",
  },
  {
    part: "Shares as an ERC-20 (Access0x1Share)",
    forLp: "Your pool share shows in wallets and can be used where an ERC-20 is taken.",
    forDev: "Use it for lending, cross-chain tokens and wallets: one for one with the hook's ERC-6909 shares, and a rebalance never changes a balance.",
    proof: "test/Access0x1Share.t.sol",
  },
  {
    part: "Plug-ins (IAccess0x1Plugin)",
    forLp: "A pool can pay you points or rewards from a builder's contract, without anyone touching your money.",
    forDev: "Add your app to a pool with a plain contract, not a hook: no address to mine, no lock, nothing new to audit. It hears deposit, withdraw, migrate and transfer, and can never block an exit. Copy src/examples/ProviderPoints.sol.",
    proof: "test_plugin_hostileNeverBlocks, test_plugin_cannotTakeAnything",
  },
  {
    part: "Routed mode (address bits 0x28C0)",
    forLp: "Uniswap's own routing can send this pool any swap, so your liquidity earns fees from real trades. It also holds limit orders as liquidity.",
    forDev: "This is the mode that routers and aggregators can quote and route through: the pool trades with itself and returns no custom swap delta.",
    proof: "README \"Routed mode: limit orders\", HOOKLIST.md",
  },
  {
    part: "CoW mode (address bits 0x2888)",
    forLp: "A swap can wait and be filled by a later swap the other way, at the pool's price, for half the fee, which goes to the providers.",
    forDev: "Use it for waiting swaps. It sets a return-delta bit, so Uniswap's routing sends swaps to it only after the routing allowlist form is filed.",
    proof: "README \"CoW mode: swaps that wait\"",
  },
  {
    part: "The lens (Access0x1V4Lens)",
    forLp: "Every number on these screens is one read of it, at one named block.",
    forDev: "Read a pool's state, price, holdings, cost of a deposit and a curator's record with one contract, instead of decoding the hook's storage.",
    proof: "src/Access0x1V4Lens.sol, testFuzz_recordEqualsSumOfMoves",
  },
];

/** What earlier designs lacked and what this hook does instead (the README's table of the same name). Where nothing is built the status says so. */
export const fixed: readonly { lacked: string; does: string; proof: string; status: Status }[] = [
  { lacked: "Pooled funds paid on spot-price profit, with no high-water mark and vote capture", does: "A fee only on gain above a high-water mark against holding, at most 20%, no vote anywhere", proof: "invariant_feeNeverAboveItsShareOfTheGain, testFuzz_FeeNeverAboveCap", status: "built" },
  { lacked: "Auction-managed pools: providers cannot choose or fire the manager", does: "Choose a curator by choosing a pool; fire one by moving your shares in one call", proof: "test_migrateMovesSharesInOneCall, test_migrateLeavesOtherLpsWhole", status: "built" },
  { lacked: "Delegated management: one provider to one manager, and an exit that can revert", does: "One curator to many providers, and an exit that is never blocked", proof: "invariant_everyoneCanExitNow, invariant_noExitPaysMoreThanItsShare", status: "built" },
  { lacked: "Tokenized strategy shares with no curator fee, where a redeem can revert", does: "A fee that streams as vesting shares and is clawed back if the gain goes", proof: "testFuzz_ClawbackBounded, test_clawbackInLivePoolKeepsVested", status: "built" },
  { lacked: "Auto rebalancers triggered off the pool's own price, which a swap can move", does: "The range is centred on Chainlink's price and the pool's own price never moves it: no swap, flash loan or sandwich can steer a move", proof: "test_swapsNeverMoveTheRange, test_rangeFollowsChainlink", status: "built" },
  { lacked: "A manager with open-ended power", does: "Bounds fixed when the pool opens; the fuzzer tries to leave them and cannot", proof: "testFuzz_rogueCuratorNeverLeavesTheBounds, invariant_rangeInBounds", status: "built" },
  { lacked: "A strategy list that can change under providers", does: "A Safe holds it, a change waits 48 hours in public, and a removed strategy closes its pools to new money while exits stay open", proof: "test_strategyChangeNeverBefore48Hours, test_delistedStrategyClosesPoolButExitsStayOpen", status: "built" },
  { lacked: "Liquidity stranded on other venues", does: "One transfer moves a Uniswap v3, PancakeSwap v3 or SushiSwap v3 position into a curated pool", proof: "test/Access0x1Migrate.t.sol", status: "built" },
  { lacked: "Builders who want their own logic needed a new hook to audit", does: "A plain-contract plug-in that hears deposit, withdraw, migrate and transfer and can never block an exit", proof: "test_plugin_hostileNeverBlocks", status: "built" },
  { lacked: "A real integration with a curator or ALM such as Arrakis", does: "Not done yet. Arrakis's V4 module refuses pools whose hook has after-add, before-remove or after-remove callbacks; this hook has none of the three. A fork test against Arrakis's real contracts is the next step.", proof: "", status: "not built" },
];
