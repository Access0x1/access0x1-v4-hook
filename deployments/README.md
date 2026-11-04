# Deployment records

`00_DeployHook` writes `<chainId>.json` here and every later script reads it. Runs against anvil write
`anvil-<chainId>.json`, which git ignores.
