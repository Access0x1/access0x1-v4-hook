// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";

/// The gas of every path a person pays for, one call each, written to snapshots/mandate.json.
/// Run it with --isolate so every call is its own transaction (cold storage, as on a chain):
///     forge test --match-contract MandateGasTest --isolate
/// script/gas.sh runs it at two optimizer settings and prints both, so a change of `optimizer_runs` is measured.
contract MandateGasTest is Fixture {
    address swapper = makeAddr("swapper");

    function test_gas_everyPathOnce() public {
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);

        vm.prank(curator);
        hook.open(key, _settings(), 1200);
        vm.snapshotGasLastFrame("mandate", "open");

        vm.prank(alice);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.snapshotGasLastFrame("mandate", "join_first");

        vm.prank(bob);
        hook.join(key, 1e17, type(uint256).max, type(uint256).max, bob, block.timestamp);
        vm.snapshotGasLastFrame("mandate", "join");

        _swap(swapper, true, 1e15);
        vm.snapshotGasLastFrame("mandate", "swap_zeroForOne");

        _swap(swapper, false, 1e15);
        vm.snapshotGasLastFrame("mandate", "swap_oneForZero");

        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, 0, 0);
        vm.snapshotGasLastFrame("mandate", "park");

        _swap(swapper, true, 4e14); // filled entirely by the wait: the hook's delta path
        vm.snapshotGasLastFrame("mandate", "swap_filledByAWait");

        vm.prank(bob);
        hook.takeBack(key, number);
        vm.snapshotGasLastFrame("mandate", "takeBack");

        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        vm.snapshotGasLastFrame("mandate", "place");

        vm.prank(bob);
        hook.cancel(key, 120, true);
        vm.snapshotGasLastFrame("mandate", "cancel");

        vm.prank(bob);
        hook.exit(key, 1e17, 0, 0, bob, block.timestamp);
        vm.snapshotGasLastFrame("mandate", "exit");

        // Chainlink moves 900 ticks, the market follows it out of the range, a new block: its first swap moves the range
        // next to the price with everything the pool holds (plan 16, D2; before, 300 ticks inside the range moved it)
        _chainlinkAt(900);
        _arbitrage(swapper);
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12);
        vm.snapshotGasLastFrame("mandate", "swap_recentre");
        assertTrue(hook.bookOf(id).lower != -600, "the range moved, so the snapshot is of a move");
    }
}
