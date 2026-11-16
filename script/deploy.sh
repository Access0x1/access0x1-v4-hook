#!/usr/bin/env bash
# Rehearse the deployment against a fork, or print the one command the owner runs to send and verify it.
# This script never broadcasts and never touches a key.
#
#   RPC_URL=<a public RPC of the chain> POOL_MANAGER=0x... SOURCE_OWNER=0x... SOURCE_WAIT=600 \
#     script/deploy.sh rehearse
#   script/deploy.sh handoff <keystore-name>
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
  rehearse)
    : "${RPC_URL:?set RPC_URL to a public RPC of the chain}" "${POOL_MANAGER:?set POOL_MANAGER}"
    # no --broadcast: forge forks the chain at RPC_URL, runs the script on the fork and sends nothing
    # with SENDER (an address that holds gas money on that chain) forge also replays the transactions on the
    # fork; without it that second stage is skipped, because the default sender holds nothing there
    if [ -n "${SENDER:-}" ]; then
      forge script script/Deploy.s.sol:Deploy --fork-url "$RPC_URL" --sender "$SENDER" -vv
    else
      forge script script/Deploy.s.sol:Deploy --fork-url "$RPC_URL" --skip-simulation -vv
    fi
    ;;
  handoff)
    name="${2:?give the name of the Foundry keystore account (cast wallet list)}"
    echo "After a clean rehearsal, the owner runs this ONE command (it deploys and verifies in the same run):"
    echo
    echo "  forge script script/Deploy.s.sol:Deploy --rpc-url \"\$RPC_URL\" --account $name --broadcast --verify -vv"
    echo
    echo "with RPC_URL, POOL_MANAGER, SOURCE_OWNER, SOURCE_WAIT (and SEQUENCER, SOURCES if used) in the environment,"
    echo "and the explorer settings forge needs for --verify on that chain. Nothing was sent by this script."
    if [ -n "${BUILDER_CODE:-}" ]; then
      echo
      echo "Attribution (ERC-8021, BUILDER_CODE=$BUILDER_CODE): forge script cannot append bytes to the transactions it"
      echo "builds, so the deployment itself carries no suffix. Calls made with cast do: data = calldata + suffix."
      echo "  suffix: $(script/suffix.sh)"
      echo "  cast send \"\$HOOK\" \"\$(cast calldata '<signature>' <arguments>)\$(script/suffix.sh)\" --account $name --rpc-url \"\$RPC_URL\""
    fi
    ;;
  *)
    echo "usage: script/deploy.sh rehearse | handoff <keystore-name>" >&2
    exit 2
    ;;
esac
