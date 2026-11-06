#!/usr/bin/env bash
# install-deps.sh — put the four libraries (and the five they need) into lib/ at pinned commits, then prove it.
#
#   ./install-deps.sh
#
# lib/ is gitignored in this repo, so THIS FILE is the pin record. Each library is fetched
# by full commit SHA, never by tag or branch name: OpenZeppelin/uniswap-hooks has both a
# tag v1.1.1 (bd5287c) and a branch v1.1.1 (a5f8319), and a name can land on either.
# Pins read from the GitHub API on 2026-10-01; each checked against its latest release on 2026-11-05 (forge-std,
# hookmate and uniswap-hooks were already the latest: uniswap-hooks v1.1.1 is its latest non-prerelease, and its
# commit carries the v1.2.1 code plus three commits that change only package files).
#
# Safe to re-run: a library already at its pin is left alone; one at any other commit
# stops the script instead of being replaced. A library at its pin with edited files fails
# the check too (found 2026-10-01: a changed constant in v4-core passed a HEAD-only check).
set -euo pipefail
cd "$(dirname "$0")"

FORGE_STD_URL="https://github.com/foundry-rs/forge-std"
FORGE_STD_SHA="f3dae6e6ee381f25eb6a246f7da9b85c91a68219"            # v1.17.0

UNISWAP_HOOKS_URL="https://github.com/OpenZeppelin/uniswap-hooks"
UNISWAP_HOOKS_SHA="bd5287c4a9f5c22c2393f7587a9b357662916115"        # tag v1.1.1

HOOKMATE_URL="https://github.com/akshatmittal/hookmate"
HOOKMATE_SHA="ef3e9845e0b2bc9cd5810644d7d337b00c47bc75"             # v0.6.0

# OpenZeppelin Contracts at its latest release, ahead of the 5.5.0 that uniswap-hooks records (checked 2026-11-05):
# 5.6/5.7 add ERC-165 to ERC6909TokenSupply and pad the ERC-1271 call in SignatureChecker. remappings.txt points
# @openzeppelin/contracts here, so the 5.5.0 copy nested in uniswap-hooks is not fetched at all: nothing would read it
# (measured 2026-11-05: 23 of the build's 142 source files come from this copy, none from the nested one).
OZ_URL="https://github.com/OpenZeppelin/openzeppelin-contracts"
OZ_SHA="cab19933c33c2ad1d4c7a84864a3601dddfd16f3"                   # v5.7.0

# What uniswap-hooks@bd5287c records for its own submodules. Not chosen here; checked here.
V4_CORE_SHA="d153b048868a60c2403a3ef5b2301bb247884d46"
V4_PERIPHERY_SHA="7ebd04b161745b75ed0c24ba2df3bc7c25f65606"
SOLMATE_SHA="4b47a19038b798b4a33d9749d25e570443520647"              # recorded by v4-core
PERMIT2_SHA="cc56ad0f3439c502c246fc5cfcc3db92bb8b7219"              # recorded by v4-periphery
# Permit2's own copy of OpenZeppelin (4.7.0). Only Permit2's test helpers read it: test/Access0x1Deposits.t.sol imports
# permit2/test/utils/DeployPermit2.sol and PermitSignature.sol, and those import draft-EIP712.sol, which OpenZeppelin 5
# no longer has. Found 2026-11-06 when a fresh clone failed to build (a worktree installed earlier had the copy).
# remappings.txt maps it for permit2's own files: a recursive install makes forge generate that context mapping by itself,
# this minimal one does not, and without it the import falls through to OpenZeppelin 5 above.
PERMIT2_OZ_SHA="d3ff81b37f3c773b44dcaf5fda212c7176eef0e2"           # recorded by permit2

fetch_at() { # <dir> <url> <sha>
  local dir="lib/$1" url="$2" sha="$3"
  if [ -d "$dir/.git" ]; then
    local have; have="$(git -C "$dir" rev-parse HEAD)"
    if [ "$have" = "$sha" ]; then echo "ok    $dir already at ${sha:0:12}"; return 0; fi
    echo "STOP  $dir is at $have, pin is $sha. Remove $dir yourself and re-run." >&2
    exit 1
  fi
  if [ -e "$dir" ]; then
    echo "STOP  $dir exists and is not a git checkout. Remove it yourself and re-run." >&2
    exit 1
  fi
  mkdir -p "$dir"
  git -C "$dir" init --quiet
  git -C "$dir" remote add origin "$url"
  git -C "$dir" fetch --quiet --depth 1 origin "$sha"
  git -C "$dir" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
  echo "new   $dir at ${sha:0:12}"
}

check() { # <dir> <sha>
  local have; have="$(git -C "$1" rev-parse HEAD 2>/dev/null || echo MISSING)"
  if [ "$have" != "$2" ]; then
    printf 'FAIL  %-52s have %s want %s\n' "$1" "$have" "$2" >&2
    FAILED=1
    return 0
  fi
  # The right commit is not enough: a file edited in place leaves HEAD where it was.
  # git status also reports a nested library that has been changed.
  local dirty; dirty="$(git -C "$1" status --porcelain 2>/dev/null | head -3)"
  if [ -n "$dirty" ]; then
    printf 'FAIL  %-52s at its pin, but has local changes:\n%s\n' "$1" "$dirty" >&2
    FAILED=1
    return 0
  fi
  printf 'PASS  %-52s %s\n' "$1" "$have"
}

fetch_at forge-std     "$FORGE_STD_URL"     "$FORGE_STD_SHA"
fetch_at uniswap-hooks "$UNISWAP_HOOKS_URL" "$UNISWAP_HOOKS_SHA"
fetch_at hookmate      "$HOOKMATE_URL"      "$HOOKMATE_SHA"
fetch_at openzeppelin-contracts "$OZ_URL"   "$OZ_SHA"

# Only the five nested libraries the build imports (see remappings.txt), each at the commit its parent
# records. A recursive update would fetch 31, mostly the libraries' own test kits and second copies.
git -C lib/uniswap-hooks submodule update --init --depth 1 --jobs 3 --quiet lib/v4-core lib/v4-periphery
git -C lib/uniswap-hooks/lib/v4-core submodule update --init --depth 1 --quiet lib/solmate
git -C lib/uniswap-hooks/lib/v4-periphery submodule update --init --depth 1 --quiet lib/permit2
git -C lib/uniswap-hooks/lib/v4-periphery/lib/permit2 submodule update --init --depth 1 --quiet lib/openzeppelin-contracts

FAILED=0
check lib/forge-std                                  "$FORGE_STD_SHA"
check lib/uniswap-hooks                              "$UNISWAP_HOOKS_SHA"
check lib/hookmate                                   "$HOOKMATE_SHA"
check lib/openzeppelin-contracts                     "$OZ_SHA"
check lib/uniswap-hooks/lib/v4-core                  "$V4_CORE_SHA"
check lib/uniswap-hooks/lib/v4-periphery             "$V4_PERIPHERY_SHA"
check lib/uniswap-hooks/lib/v4-core/lib/solmate      "$SOLMATE_SHA"
check lib/uniswap-hooks/lib/v4-periphery/lib/permit2 "$PERMIT2_SHA"
check lib/uniswap-hooks/lib/v4-periphery/lib/permit2/lib/openzeppelin-contracts "$PERMIT2_OZ_SHA"

if [ "$FAILED" -ne 0 ]; then echo "pins do not match, or a library was modified; nothing in lib/ is trusted" >&2; exit 1; fi
echo "9 checked, 9 at their pins and unmodified"
