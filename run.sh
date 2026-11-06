#!/usr/bin/env bash
# run.sh — everything this repository does, from one command. Nothing to configure: no .env file, no environment
# variable, no key. Every choice is an argument; every check is a cast call.
#
#   ./run.sh test                 install the pinned libraries if missing, build, run the offline suite (no network)
#   ./run.sh fork                 the fork suite: real Chainlink feeds, the official PoolManager and router, Unichain Sepolia
#   ./run.sh anvil                a plain local chain: deploy v4 itself, then scripts 00 to 04 on each hook mode and 07's limit order, the v4-template way
#   ./run.sh demo                 fork Unichain Sepolia locally, deploy at the real PoolManager, run a pool's whole life
#   ./run.sh container test       the offline suite inside a container with no network and no access to your files
#   ./run.sh container fork|demo  the same inside a container (network on, for the public endpoint only)
#   ./run.sh container shell      a shell in the container, the repository copied in, nothing of yours mounted
#
# Deploying to a real testnet is the one step that signs, and it signs only from an encrypted Foundry keystore:
#   cast wallet import deployer --interactive        (once; the key is typed, never echoed, stored encrypted)
#   script/deploy.sh unichain-sepolia check          (then rehearse, send, read, verify)
# No key is ever written in a file, an environment variable or a command line.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

IMAGE="access0x1-v4-hook"
FORK_URL="https://sepolia.unichain.org"   # keyless public endpoint
PORT=8547                                 # local anvil; not the usual 8545, so it does not collide with yours
# Anvil's first development account. Public, printed by every anvil, and only ever used against the local fork.
ANVIL_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

deps() { [ -f lib/forge-std/src/Test.sol ] || ./install-deps.sh; }

test_all() {
  deps
  forge build --sizes
  forge test
}

# Starts anvil on a free port (talking to some other node already running here would deploy onto the wrong chain),
# checks it is the chain expected, and stops it and removes its records on exit. Sets RPC.
start_anvil() {
  local want="$1"; shift
  local port=$PORT
  while (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; do port=$((port + 1)); done
  RPC="http://127.0.0.1:$port"
  anvil --port "$port" --silent "$@" &
  ANVIL_PID=$! WANT="$want"   # globals: the EXIT trap runs after this function has returned
  # A local chain's forge records go to folders of their own, never the live ones. The demo forks Unichain Sepolia and
  # keeps its chain id (1301), so its records would otherwise land in broadcast/<script>/1301 beside the live deploy's,
  # and this cleanup deleted the live ones with them (measured 2026-11-05). It now removes only the local folders.
  # A fork keeps the live chain's id, and forge caches RPC state by chain id and block number (~/.foundry/cache/rpc),
  # for the local fork too: a second run at a block number the fork reached before, after evm_revert, read an owner's
  # balance from that cache, not the fork (measured 2026-11-05: a Safe owner's approval failed, "Insufficient funds"). No
  # fork run reads or writes that cache.
  export FOUNDRY_BROADCAST=broadcast/local FOUNDRY_CACHE_PATH=cache/local FOUNDRY_NO_STORAGE_CACHING=true
  trap 'kill "$ANVIL_PID" 2>/dev/null || true; rm -rf broadcast/local/*/"$WANT" cache/local/*/"$WANT" deployments/anvil-"$WANT".json deployments/anvil-"$WANT"-limit.json' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 1; done
  kill -0 "$ANVIL_PID" 2>/dev/null || { echo "anvil did not start" >&2; exit 1; }
  [ "$(cast chain-id --rpc-url "$RPC")" = "$want" ] || { echo "the node at $RPC is not chain $want" >&2; exit 1; }
  case "$(cast rpc web3_clientVersion --rpc-url "$RPC")" in *anvil*) ;; *) echo "the node at $RPC is not anvil" >&2; exit 1 ;; esac
}

step() { forge script "script/$1" --rpc-url "$RPC" --broadcast --slow --private-key "$ANVIL_KEY" "${@:2}"; }

fork_tests() {
  deps
  FOUNDRY_PROFILE=fork forge test -vv
}

plain_anvil() {
  deps
  start_anvil 31337
  step 00_DeployHook.s.sol
  step 01_OpenPoolAndDeposit.s.sol
  step 02_Deposit.s.sol
  step 03_Swap.s.sol
  step 03_Swap.s.sol --sig 'swap(bool)' false
  step 04_Withdraw.s.sol --sig 'sell(uint256)' 10000
  # A limit order on the routed hook: placed, crossed by a plain swap, taken; then a second one placed and cancelled.
  step 07_Limit.s.sol --sig 'place()'
  step 07_Limit.s.sol --sig 'cross()'
  step 07_Limit.s.sol --sig 'take()'
  step 07_Limit.s.sol --sig 'place()'
  step 07_Limit.s.sol --sig 'cancel()'
  [ ! -e deployments/anvil-31337-limit.json ] || { echo "FAIL: the limit order's record is still there" >&2; exit 1; }
  # The same pair on the CoW hook: 01 records it, and 02 to 04 follow the record.
  step 01_OpenPoolAndDeposit.s.sol --sig 'open(bool)' true
  step 02_Deposit.s.sol
  step 03_Swap.s.sol
  step 03_Swap.s.sol --sig 'swap(bool)' false
  step 04_Withdraw.s.sol --sig 'sell(uint256)' 10000
  # Read back from the chain, not from the scripts' own logs.
  local hook cow pm
  hook="$(sed -n 's/.*"hook": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' deployments/anvil-31337.json)"
  cow="$(sed -n 's/.*"cowHook": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' deployments/anvil-31337.json)"
  pm="$(sed -n 's/.*"poolManager": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' deployments/anvil-31337.json)"
  [ "$(printf '%x' $(( 0x${hook: -4} & 0x3fff )))" = 28c0 ] || { echo "FAIL: $hook does not carry 0x28C0" >&2; exit 1; }
  [ "$(printf '%x' $(( 0x${cow: -4} & 0x3fff )))" = 2888 ] || { echo "FAIL: $cow does not carry 0x2888" >&2; exit 1; }
  [ "$(cast call "$hook" 'poolManager()(address)' --rpc-url "$RPC")" = "$pm" ] || { echo "FAIL: hook bound elsewhere" >&2; exit 1; }
  [ "$(cast call "$cow" 'poolManager()(address)' --rpc-url "$RPC")" = "$pm" ] || { echo "FAIL: CoW hook bound elsewhere" >&2; exit 1; }
  echo "PASS: hook $hook carries 0x28C0, CoW hook $cow carries 0x2888, both bound to PoolManager $pm"
}

demo() {
  deps
  start_anvil 1301 --fork-url "$FORK_URL"
  step 00_DeployHook.s.sol
  forge script script/Demo.s.sol --tc Demo --rpc-url "$RPC" --broadcast --slow --private-key "$ANVIL_KEY"
}

container() {
  docker build -t "$IMAGE" .
  # No privileges, no new privileges, nothing from your computer mounted. The container gets a copy of the repository
  # (made when the image is built) and loses it when it exits.
  local safe=(--rm --cap-drop ALL --security-opt no-new-privileges --pids-limit 512 --memory 4g)
  case "${1:-test}" in
    test)  docker run "${safe[@]}" --network none "$IMAGE" ./run.sh test ;;
    fork|demo)  docker run "${safe[@]}" "$IMAGE" ./run.sh "$1" ;;
    shell) docker run "${safe[@]}" -it --network none "$IMAGE" bash ;;
    *) echo "usage: ./run.sh container [test|fork|demo|shell]" >&2; exit 2 ;;
  esac
}

case "${1:-test}" in
  test) test_all ;;
  fork) fork_tests ;;
  anvil) plain_anvil ;;
  demo) demo ;;
  container) shift; container "$@" ;;
  *) sed -n '2,18p' "$0" >&2; exit 2 ;;
esac
