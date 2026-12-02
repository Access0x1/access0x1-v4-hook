# Arrakis on Robinhood Chain

These facts were read from the chain on 2026-11-30 at Robinhood Chain block 126255667. Source names come from Sourcify. Nothing was sent.

## What Arrakis has there

| What | Address | Read |
|---|---|---|
| ArrakisMetaVaultFactory | `0x820FB8127a689327C863de8433278d6181123982` | 21832 bytes of code. Its owner is `0x8c758f3CdAE675e0c90A2e2ec1f391276d0649e4`, a Safe that needs 4 of its 8 owners to sign |
| Arrakis manager | `0x2e6E879648293e939aA68bA4c6c129A1Be733bDA` | the only address that may call `setPool` and `rebalance` on a vault's module |
| ArrakisPrivateHook | `0xA4e6f5500E88691fDCB289Aa0E99067481434880` | verified on Sourcify (`src/hooks/ArrakisPrivateHook.sol`). Flags `0x880`: before-add (only the vault may add) and before-swap (sets the fee). Created at block 17372094 by `0x81a1…9d4d` |
| Module implementation | `0x2b0747Ec0a369146dEbb3B42e46B511f106aD36A` | `UniV4StandardModuleV2Private`, run behind the beacon `0xd668…0637` |

The factory lists 17 private vaults. Two of them hold coins:

- syrupUSDG/USDG, `0x89F5…63Bb`, on a pool with no hook.
- IXS/ETH, `0x23a6…4370`.

## The stock vaults are empty

| Vault | Pair | Pool (ArrakisPrivateHook, changing fee) | Pool liquidity | Vault holds |
|---|---|---|---|---|
| `0x93cbda560C5fca6eCa31994b2EC3282621e31D25` | USDG/NVDA, spacing 1 | `0x98dbe868…f35e` (opened) | 0 | 0 / 0 |
| `0x7e33FFf276d7719F926D2b971DBDB837F6AA938e` | TSLA/USDG, spacing 10 | `0x92186dd5…32ed` (opened) | 0 | 0 / 0 |

The two vault owners, `0xcc7a…e6f9` and `0xeE4b…6a67`, are wallets with an EIP-7702 delegation: each has 23 bytes of code and no Safe owners. Arrakis has opened both stock pools, but nobody has put money in either.

On 2026-11-30 Arrakis had no stock liquidity on Robinhood Chain that the hook could use: the machinery was in place and the vaults held no money.

## Can an Arrakis vault run liquidity on a pool of the hook?

Yes. Two checks show it:

1. **Arrakis accepts the hook.** The module's `setPool` and `initialize` refuse only a hook that has before-remove, after-remove or after-add permissions (`UniswapV4V2._checkPermissions`). The hook's flags are `0x28c8`: before-initialize, before-add, before-swap, after-swap and before-swap-returns-delta. None of the three refused ones is set.
2. **The hook accepts Arrakis.** `Opening.outside` lets anyone add liquidity to a pool that has no access gate and whose registry still lists its curator. The Robinhood stock pools in `script/RobinhoodChain.s.sol` set no access gate.

Arrakis's vault would then hold its own range beside the hook's range. The hook's re-centring moves only the hook's own position.

The Base fork test ("Proven on forks of the live networks" in the README) already ran a private Arrakis vault against the hook. That test ran on a fork of Base. No Arrakis vault uses the hook on a main network.

## How the hook's stock pools get liquidity on mainnet without our own stock

1. A holder of a stock, USDG or another listed coin such as WETH opens the stock's pool on the hook with that one coin through StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01), in one transaction; native ETH is refused. No pool of the hook is open on Robinhood Chain today, and opening one needs no stock of ours.
2. A private Arrakis vault for a pair is created through the factory, with the hook's pool as the module's pool key and Arrakis as manager. Arrakis's Safe controls which module beacons a vault may use, so Arrakis takes part in this step.
3. The depositor is whoever holds the stock: Arrakis's partners, a market maker, or the owners of the two empty stock vaults above. Their coins earn the pool's fees through Arrakis's management. None of it is our money.

Steps 2 and 3 depend on Arrakis. No Arrakis vault holds liquidity in a pool of the hook on a main network on 2026-12-01; a vault counts once a depositor's coins are in it and the pool's liquidity reads above zero.

## Reproduce

```bash
R=https://rpc.mainnet.chain.robinhood.com
cast call 0xe2F57F59C42406fB8005524cBA3Bf4D9177AC4fa 'poolKey()(address,address,uint24,int24,address)' --rpc-url $R
cast call 0xe2F57F59C42406fB8005524cBA3Bf4D9177AC4fa 'totalUnderlying()(uint256,uint256)' --rpc-url $R
cast call 0x8c758f3CdAE675e0c90A2e2ec1f391276d0649e4 'getThreshold()(uint256)' --rpc-url $R
```

The pool's liquidity is the PoolManager slot `keccak256(abi.encode(poolId, 6)) + 3`. Read it with `extsload` on `0x8366a39CC670B4001A1121B8F6A443A643e40951`.
