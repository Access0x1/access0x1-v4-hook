#!/usr/bin/env bash
# Puts the libraries in lib/ at the exact commits this repository was built and tested with.
# lib/ is not tracked. Needs git and the network.
set -eu
cd "$(dirname "$0")"
get() { # get <dir> <url> <commit>
  if [ ! -d "lib/$1/.git" ]; then git clone --quiet "$2" "lib/$1"; fi
  git -C "lib/$1" fetch --quiet origin "$3" 2>/dev/null || git -C "lib/$1" fetch --quiet origin
  git -C "lib/$1" checkout --quiet "$3"
}
mkdir -p lib
get forge-std https://github.com/foundry-rs/forge-std f3dae6e6ee381f25eb6a246f7da9b85c91a68219
get hookmate https://github.com/akshatmittal/hookmate ef3e9845e0b2bc9cd5810644d7d337b00c47bc75
get openzeppelin-contracts https://github.com/OpenZeppelin/openzeppelin-contracts cab19933c33c2ad1d4c7a84864a3601dddfd16f3
get uniswap-hooks https://github.com/OpenZeppelin/uniswap-hooks bd5287c4a9f5c22c2393f7587a9b357662916115
# Chainlink's own contracts: the CCIP interfaces and the CRE receiver interface are imported from these
get chainlink-ccip https://github.com/smartcontractkit/chainlink-ccip f560834e0bb4ca24428d637b0f98e76f26443008
get chainlink-evm https://github.com/smartcontractkit/chainlink-evm e640e1c12078eef3838b151ac8af7abc707824a6
# v4-core and v4-periphery come with uniswap-hooks, at the commits it pins
git -C lib/uniswap-hooks submodule update --init --recursive --quiet
for d in forge-std hookmate openzeppelin-contracts chainlink-ccip chainlink-evm uniswap-hooks uniswap-hooks/lib/v4-core uniswap-hooks/lib/v4-periphery; do
  echo "$d $(git -C "lib/$d" rev-parse HEAD)"
done
