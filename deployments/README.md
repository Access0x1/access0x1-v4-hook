# Deployment records

`00_DeployHook` writes `<chainId>.json` here and every later script reads it. Runs against anvil write
`anvil-<chainId>.json`, which git ignores.

`script/deploy.sh send` also writes `<chainId>.deploy.json`: the public half of forge's record of the deploy (the
libraries, every contract created with its transaction, every receipt), with no RPC URL and nothing from `cache/`.
Commit it with `<chainId>.json`. forge's own `broadcast/` is gitignored, and on 2026-11-05 a local cleanup in
`run.sh` deleted the Unichain Sepolia copy; that `1301.deploy.json` was rebuilt the same day from Sourcify and the
chain. `deploy.sh verify` reads this file first.

A chain is deployed to once per kit: `send` refuses while `<chainId>.json` exists. To replace a testnet's kit, its two
records are removed in a commit of their own (git keeps them; the README says at which commit), then rehearse and send.
Unichain Sepolia's kits were replaced this way on 2026-11-05: the routed-only kit's records are at commit `3393b33`,
the two-hook kit's (sent at `edd1bd1`) at commit `88dda71`.

The records of Unichain Sepolia (`1301.json`, `1301.deploy.json` and the two pool-life files) are of that two-hook kit, a
routed hook at 0x28C0 and a CoW hook at 0x2888, and stay as history. The kit now makes ONE hook at 0x28C8 whose pools
choose their mode when they open; a new deploy to a chain whose records are the two-hook kit's replaces them as above,
and needs the owner's signature.

`<chainId>.pool-life.<routed|cow>.json` is the public half of a pool's life sent live with `script/pool-life.sh`: the pool, every
transaction (step, nonce, hash, block, receipt figures) and the lens state after, all read back from the node. `<chainId>.json`
is rewritten by each life (the pair, the fee, the tick spacing and the hook the pair was opened on), so the second life on a chain
moves its pointer: the first life's facts stay in its own file. `1301.pool-life.routed.json` and `1301.pool-life.cow.json` are the routed and the CoW life of 2026-11-06.
