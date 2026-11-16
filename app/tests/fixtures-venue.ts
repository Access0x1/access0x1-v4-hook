// WHAT SEPOLIA SAID, ALL AT ONE BLOCK (12141801, time 1794764844): a real permissioned pool (a dollar issuer's test token against USDC, behind Uniswap's PermissionedHooks) and two of
// the adapters that wrap such tokens, with who each allows. Captured read-only with `cast call --block N` on 2026-11-15 (scratch script capture-venue.sh). The numbers are exact and true together.

export const VENUE_SNAPSHOT = {
  block: 12141801,
  timestamp: 1794764844,
  hookFactory: "0xE6B0d96919334C33d06266d1420F97f6f434fA2B",
  usdcVerifiedAdapterOf: "0x0000000000000000000000000000000000000000",
  pool: {
    id: "0x4ad1a14c0a4052e2a7ef9b8d2adeda041aafcfb32ae652c4bb167be4f7e3f1cd",
    currency0: "0x0A374b6c2E9748bfEB17837E273e6325d16450DD",
    currency1: "0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238",
    fee: 3000,
    tickSpacing: 60,
    hooks: "0x51247E2291d290d17C08813A175AC86465EdE8c0",
    stateSlot: "0xd8776314aa3f9449c4a1f76d30f10777f6f13aa09a07dccb95233d97f3bb2961",
    liquiditySlot: "0xd8776314aa3f9449c4a1f76d30f10777f6f13aa09a07dccb95233d97f3bb2964",
    slot0: "0x000000000bb80000000167d30000000000000064090d7d6af246a6a494be875c",
    liquidity: "0x00000000000000000000000000000000000000000000000000000000daff1470",
  },
  adapters: {
    first: {
    adapter: "0x0A374b6c2E9748bfEB17837E273e6325d16450DD",
    name: "Uniswap v4 N3XT Digital Dollar", symbol: "v4NDD", decimals: 2,
    token: "0xb400395f68c72A6ce3a461AA02C4FAF41a322332", tokenName: "N3XT Digital Dollar", tokenSymbol: "NDD", tokenDecimals: 2,
    swappingEnabled: true, checker: "0x7F8175A6D2e192FD3E021b515492f3aacfd7d225", owner: "0xB43A4343C87aBA9d14E12531616A587f1D0b04ac",
    wrappers: { universalRouter: true, v4Quoter: false, positionManager: true },
    verifiedAs: "0xb400395f68c72A6ce3a461AA02C4FAF41a322332",
    isAllowed: { owner: { swap: true, liquidity: false }, dead: { swap: false, liquidity: false } },
  },
    second: {
    adapter: "0x680BB5Ec2507A3789c145C3Fc16b695a1F319b0D",
    name: "Uniswap v4 N3XT Digital Dollar", symbol: "v4NDD", decimals: 2,
    token: "0x9826B76A8D4bD7ae3Bc4506b97f38b1d05E6BBE6", tokenName: "N3XT Digital Dollar", tokenSymbol: "NDD", tokenDecimals: 2,
    swappingEnabled: true, checker: "0x51AC8272256419aA17DaEf84c653706Ce0fAF89A", owner: "0x2d8a6DDe9F29C8341FA713BBd6b7c68F1af627a5",
    wrappers: { universalRouter: true, v4Quoter: true, positionManager: true },
    verifiedAs: "0x9826B76A8D4bD7ae3Bc4506b97f38b1d05E6BBE6",
    isAllowed: { owner: { swap: true, liquidity: false }, dead: { swap: false, liquidity: false } },
  },
  },
} as const;
