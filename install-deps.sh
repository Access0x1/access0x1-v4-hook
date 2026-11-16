#!/usr/bin/env bash
# Installs the libraries at the exact commits this repo was built and tested against. Needs network once.
set -euo pipefail
cd "$(dirname "$0")"
get() { # name url sha
  [ -d "lib/$1/.git" ] || git clone --quiet "$2" "lib/$1"
  git -C "lib/$1" fetch --quiet origin && git -C "lib/$1" checkout --quiet "$3"
  git -C "lib/$1" submodule update --init --recursive --quiet
}
mkdir -p lib
get forge-std https://github.com/foundry-rs/forge-std f3dae6e6ee381f25eb6a246f7da9b85c91a68219
get hookmate https://github.com/akshatmittal/hookmate ef3e9845e0b2bc9cd5810644d7d337b00c47bc75
get openzeppelin-contracts https://github.com/OpenZeppelin/openzeppelin-contracts cab19933c33c2ad1d4c7a84864a3601dddfd16f3
get uniswap-hooks https://github.com/OpenZeppelin/uniswap-hooks bd5287c4a9f5c22c2393f7587a9b357662916115
echo "libraries installed at their pinned commits"
