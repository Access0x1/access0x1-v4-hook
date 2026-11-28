#!/usr/bin/env bash
# The name and keccak256 of every contract and library built from src/, read from .forge/out (run forge build first).
# A change that touches only comments must leave every line identical (bytecode_hash = "none" in foundry.toml):
#   bash script/bytecode-hashes.sh > before.txt
#   ... edit comments only ...
#   bash script/bytecode-hashes.sh > after.txt && diff before.txt after.txt     (no output = the same code)
# One line per contract: `<source>:<Name> creation=<keccak256> runtime=<keccak256>`, sorted; a linked library's
# placeholder is hashed as twenty zero bytes. The work is script/utils/build_hashes.py's; this is its one entry point.
# Sends nothing, writes nothing. Exits 1 if no artifact is found.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec python3 script/utils/build_hashes.py
