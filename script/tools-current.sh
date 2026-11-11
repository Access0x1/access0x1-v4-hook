#!/usr/bin/env bash
# tools-current.sh — is every library and the compiler still at its latest release? Asked of each source, today.
#
#   script/tools-current.sh [chain id]    ends CURRENT (exit 0) or BEHIND with what moved (exit 1)
#
# Each library pinned in install-deps.sh is compared, by commit, with the commit its project's latest release points
# at (the release from GitHub, its commit from git ls-remote). solc in foundry.toml is compared with the compiler's
# latest release. v4-core and v4-periphery publish no releases: their pins (the ones uniswap-hooks records) are
# compared with main, file by file, for the files the build reads (forge's own record of what it compiled). A file
# changed on main passes only when that exact version was proven to leave every deployed contract byte for byte the
# same (ACCEPTED below); a later change to it is BEHIND again. Chainlink is no library here: with a chain id, that chain's
# feeds/<chain>.json is rebuilt from Chainlink's directory and must come out byte for byte the same.
# Read-only: it asks GitHub (through gh), the libraries' git remotes and, for the list, Chainlink and public RPCs.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v gh >/dev/null || { echo "STOP: gh is needed to read the latest releases" >&2; exit 2; }

BEHIND=0
# Changed on main, proven harmless, by the file's blob on main.
#   Uniswap/v4-periphery src/libraries/LiquidityAmounts.sol: "Fix linting (#504)" braces one line; with it the hook,
#   the lens and Access0x1Compass compile to identical bytecode, and removing that line changes the hook's (control),
#   measured 2026-11-05.
#   Uniswap/v4-periphery src/interfaces/IV4Router.sol and src/libraries/Actions.sol (main at origin/main 0c4e5bd, 2026-11-11): per-hop
#   price limits added to the router's parameter structs, and a deprecation note on INCREASE_LIQUIDITY_FROM_DELTAS. No contract in src/ reads either
#   file (only script/SeedAndEarn.s.sol does, which no longer compiles against the new struct, so the pin stays: it matches the
#   router already deployed). With main's two files, `forge build --skip "script/**" --skip "test/**"` gives the same bytecode for all 19
#   deployed contracts as the pin does, measured 2026-11-11.
ACCEPTED="Uniswap/v4-periphery src/libraries/LiquidityAmounts.sol a06e91fa95c48dfc40b53b0b007a668c5f59c426
Uniswap/v4-periphery src/interfaces/IV4Router.sol 24259bd37e72ac8ace87396c433556d8bc8286d5
Uniswap/v4-periphery src/libraries/Actions.sol 874dee2cc0fcc5463cd23d3362b414b219dbc18d"
pin() { sed -n "s/^$1=\"\\([0-9a-f]\\{40\\}\\)\".*/\\1/p" install-deps.sh; }
say() { printf '  %-7s %-24s %s\n' "$1" "$2" "$3"; }

# The commit a tag names: the peeled commit for an annotated tag, the tag's own target for a light one.
tag_commit() {
  local refs
  refs=$(git ls-remote --tags "https://github.com/$1" "refs/tags/$2" "refs/tags/$2^{}")
  { grep '\^{}$' <<<"$refs" || head -1 <<<"$refs"; } | head -1 | cut -f1
}

# The highest version tag, for a project that tags its versions but publishes no GitHub release (hookmate).
newest_tag() {
  git ls-remote --tags --refs --sort=-v:refname "https://github.com/$1" 'v[0-9]*' | head -1 | sed 's|.*refs/tags/||'
}

# A library with releases (or version tags): its pin must be the commit of the latest one.
release() { # <name> <owner/repo> <pin variable>
  local tag want have
  tag=$(gh api "repos/$2/releases/latest" --jq .tag_name 2>/dev/null) || tag=$(newest_tag "$2")
  [ -n "$tag" ] || { say BEHIND "$1" "no release or version tag could be read"; BEHIND=1; return; }
  want=$(tag_commit "$2" "$tag")
  have=$(pin "$3")
  if [ -n "$have" ] && [ "$have" = "$want" ]; then say ok "$1" "$tag ($have)"
  else say BEHIND "$1" "latest release $tag is $want; pinned $have"; BEHIND=1; fi
}

# The files the build reads from a library under lib/, relative to that library, from forge's record of the build.
read_files() { # <dir under lib/>
  jq -r --arg d "lib/$1/" '.files | keys[] | select(startswith($d)) | ltrimstr($d)' cache/solidity-files-cache.json
}

# A library without releases: no file the build reads may have changed on main since the pin, unless proven harmless.
mainline() { # <name> <owner/repo> <pin variable> <dir under lib/>
  local have changed f blob used n=0 a=0
  have=$(pin "$3")
  changed=$(gh api "repos/$2/compare/$have...main" --jq '.files[]?.filename')
  used=$(read_files "$4")
  [ -n "$used" ] || { say BEHIND "$1" "forge's record lists no file of lib/$4: build first"; BEHIND=1; return; }
  for f in $used; do
    grep -qx "$f" <<<"$changed" || continue
    blob=$(gh api "repos/$2/contents/$f?ref=main" --jq .sha)
    if grep -qx "$2 $f $blob" <<<"$ACCEPTED"; then say ok "$1" "$f changed on main: proven to change no bytecode"; a=$((a + 1))
    else say BEHIND "$1" "$f, read by the build, changed on main since $have"; n=$((n + 1)); fi
  done
  [ $n -gt 0 ] && BEHIND=1 || say ok "$1" "$(wc -w <<<"$used" | tr -d ' ') files read by the build: $a changed and proven, the rest as at $have"
}

echo "tools, $(date -u +%Y-%m-%dT%H:%MZ)"
# The compiler first: an old solc cannot build a source pinned to the new one, so this must not wait for the build.
solc=$(sed -n 's/^solc_version *= *"\([0-9.]*\)".*/\1/p' foundry.toml)
latest=$(gh api repos/argotorg/solidity/releases/latest --jq .tag_name)
if [ "v$solc" = "$latest" ]; then say ok solc "$solc"; else say BEHIND solc "latest release $latest; foundry.toml has $solc"; BEHIND=1; fi

# forge's record of the files the build reads must be today's
forge build >/dev/null 2>&1 || { echo "STOP: forge build fails (run it to see why); nothing past the compiler was checked" >&2; exit 2; }
release forge-std        foundry-rs/forge-std                FORGE_STD_SHA
release uniswap-hooks    OpenZeppelin/uniswap-hooks          UNISWAP_HOOKS_SHA
release openzeppelin     OpenZeppelin/openzeppelin-contracts OZ_SHA
release hookmate         akshatmittal/hookmate               HOOKMATE_SHA
mainline v4-core         Uniswap/v4-core                     V4_CORE_SHA      uniswap-hooks/lib/v4-core
mainline v4-periphery    Uniswap/v4-periphery                V4_PERIPHERY_SHA uniswap-hooks/lib/v4-periphery

if [ $# -ge 1 ]; then
  [[ "$1" =~ ^[0-9]+$ ]] || { echo "STOP: the chain id must be a number" >&2; exit 2; }
  list=feeds/$1.json
  [ -f "$list" ] || { echo "STOP: no list at $list" >&2; exit 2; }
  git diff --quiet -- "$list" || { echo "STOP: $list has changes not committed" >&2; exit 2; }
  python3 -I script/feeds/build.py "$1" >/dev/null
  if git diff --quiet -- "$list"; then say ok chainlink "$list rebuilt from Chainlink's directory: the same"
  else
    say BEHIND chainlink "$list rebuilt differently (git diff $list); review it, commit, rehearse again"
    BEHIND=1
  fi
fi

[ $BEHIND = 0 ] && echo "CURRENT" || { echo "BEHIND"; exit 1; }
