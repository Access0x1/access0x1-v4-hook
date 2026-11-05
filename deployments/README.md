# Deployment records

`00_DeployHook` writes `<chainId>.json` here and every later script reads it. Runs against anvil write
`anvil-<chainId>.json`, which git ignores.

`script/deploy.sh send` also writes `<chainId>.deploy.json`: the public half of forge's record of the deploy (the
libraries, every contract created with its transaction, every receipt), with no RPC URL and nothing from `cache/`.
Commit it with `<chainId>.json`. forge's own `broadcast/` is gitignored, and on 2026-11-05 a local cleanup in
`run.sh` deleted the Unichain Sepolia copy; `1301.deploy.json` was rebuilt that day from Sourcify and the chain, as its
`source` says. `deploy.sh verify` reads this file first.
