// WHAT BASE SEPOLIA SAID, ALL AT ONE BLOCK: the four standard ETH/USDC pools of Uniswap v4 (no hook), what the recorded V4Quoter answered for $1, $10 and $100 out,
// and Chainlink's ETH/USD. Captured read-only with `cast call --block N` on 2026-11-15 (scratch script capture-basesepolia.sh); the numbers are exact and true together.
// A quote that reverts is `null`: that is what the quoter does when a pool cannot give the amount.

export const SNAPSHOT = {
  block: 59212560,
  timestamp: 1794764380,
  feed: { roundId: 18446744073709845509n, answer: 180690423387n, startedAt: 1794764163n, updatedAt: 1794764163n, answeredInRound: 18446744073709845509n, decimals: 8, description: "ETH / USD" },
  poolManagerOwner: "0x5b73C5498c1E3b4dbA84de0F1833c4a029d90519",
  codeHashes: { poolManager: "0x03c45db6d09b14da7c1f7239a5a49697f976d395277e6d2acb6fbed3f9e0249f", quoter: "0x146bee3fc52c77af0dea3bb02e5d733841cd7e682e359c9b08b6ab2b36797c7f", usdc: "0xedc5281a85c0efecd49999a1ef668390c59b88702f2d4a07029d7f5d63059d6c" },
  shapes: [
    { fee: 100, tickSpacing: 1, id: "0x1361260a91dfa1b59ee2d9df273830bacc671aeb30f37d1a1313594e9cfb5bb1", slot0: "0x000000000064000000fcf9030000000000000000000339a833b7f47af15e1595", liquidity: "0x0000000000000000000000000000000000000000000000000000000000000000", quotes: { 1000000: null, 10000000: null, 100000000: null } },
    { fee: 500, tickSpacing: 10, id: "0x32d1cea8e825dbdafdb17d5f556606e1ac0a1a4477744baba03d9fc0b62d4eb2", slot0: "0x0000000001f4000000fcf38d0000000000000000000301f1e2fd02180b60d6f2", liquidity: "0x00000000000000000000000000000000000000000000000000000038bb213ff7", quotes: { 1000000: { amountIn: 521703912593220n, gas: 36610n }, 10000000: { amountIn: 44940764292986007n, gas: 125574n }, 100000000: null } },
    { fee: 3000, tickSpacing: 60, id: "0x1792d76ebc5d4ef5be93fa88187adb41689e79deb99975694e4dd9c22d85b643", slot0: "0x000000000bb8000000fce6b4000000000000000000028d2e90797b9583d864f3", liquidity: "0x0000000000000000000000000000000000000000000000000000000448fdb62e", quotes: { 1000000: null, 10000000: null, 100000000: null } },
    { fee: 10000, tickSpacing: 200, id: "0x1261a3218baa8834eb3b5fcb56112fa5a81bed1e0a13b9f8b2eb5c3543e7d2d2", slot0: "0x000000002710000000fcf29800000000000000000002f88ee624615207a17095", liquidity: "0x000000000000000000000000000000000000000000000000000000682001eb6b", quotes: { 1000000: { amountIn: 517020658371963n, gas: 36546n }, 10000000: { amountIn: 9699540747186410n, gas: 41738n }, 100000000: null } },
  ],
} as const;
