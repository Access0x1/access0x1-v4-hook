// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {ForkApprover} from "./base/ForkApprover.sol";

/// @title RebalanceScript
/// @notice The curator's rebalance: sign a new range for the pool (EIP-712, the pool's next nonce, a deadline) and
///         submit it through the hook's `execute`. One password, one transaction: the keystore that runs the script
///         signs the range and sends it. The new range is centred on Chainlink's price, at the other of two widths
///         (each side 600 or 1200 ticks), so every run really moves it.
/// @dev Any address could submit the signature and pay the gas; here the curator does both. Before signing it checks
///      the range against the pool's own bounds (CuratorMath.inBounds), so an intent the hook would refuse is never
///      signed. On anvil the fork has no key for the curator: the rehearsal puts a stand-in ERC-1271 approver at the
///      curator's address on the fork only, so everything after the signature check runs as it will live.
contract RebalanceScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    struct Plan {
        PoolKey key;
        PoolId id;
        Access0x1V4Hook hook;
        Access0x1V4Lens lens;
        int24 lower;
        int24 upper;
        uint256 deadline;
    }

    function run() external {
        Plan memory p = _plan();
        bytes32 digest = p.lens.digest(p.hook, p.id, p.lower, p.upper, p.lens.nonce(p.hook, p.id), p.deadline);
        bytes memory sig = _sign(digest, msg.sender);
        vm.broadcast();
        p.hook.execute(p.key, p.lower, p.upper, p.deadline, sig);
        Access0x1V4Hook.State memory a = p.lens.state(p.hook, p.id);
        require(a.lower == p.lower && a.upper == p.upper, "the range did not move");
        console.log("range after   ", vm.toString(a.lower), vm.toString(a.upper));
        console.log("liquidity     ", p.lens.liquidity(p.hook, p.id));
    }

    /// @dev The pool, the curator check, and a new range the pool's own bounds accept.
    function _plan() internal returns (Plan memory p) {
        Deployment memory d = _load();
        p.key = _key(d);
        p.id = p.key.toId();
        p.hook = Access0x1V4Hook(payable(d.poolHook));
        p.lens = Access0x1V4Lens(d.lens);
        require(
            p.lens.rules(p.hook, p.id).curator == msg.sender,
            "only the pool's curator signs its range: run this with the curator's keystore"
        );
        Access0x1V4Hook.State memory s = p.lens.state(p.hook, p.id);
        (bool live,, int24 centre) = p.lens.price(p.hook, p.id);
        require(live, "no live Chainlink price: a range is never moved on a stale price");
        (p.lower, p.upper) = _nextRange(centre, p.key.tickSpacing, s.lower, s.upper);
        Access0x1Compass.Bounds memory b = p.lens.bounds(p.hook, p.id);
        require(
            CuratorMath.inBounds(centre, p.lower, p.upper, p.key.tickSpacing, b.wMin, b.wMax, b.oMax),
            "the new range is outside the pool's bounds"
        );
        p.deadline = block.timestamp + 10 minutes;
        console.log("range before  ", vm.toString(s.lower), vm.toString(s.upper));
        console.log("chainlink tick", vm.toString(centre));
    }

    /// @dev Centred on the price's tick floored to the grid, each side 600 or 1200 ticks: the width the range does not
    ///      have now.
    function _nextRange(int24 centre, int24 spacing, int24 lo, int24 hi) internal pure returns (int24, int24) {
        int24 c = centre >= 0 ? (centre / spacing) * spacing : ((centre - spacing + 1) / spacing) * spacing;
        int24 half = (hi - lo) / 2 == 600 ? int24(1200) : int24(600);
        return (c - half, c + half);
    }

    /// @dev The script's own wallet signs (the keystore given with --account). A fork run has no key: it stands an
    ///      ERC-1271 approver in for the curator on that fork, and nowhere else.
    function _sign(bytes32 digest, address curator) internal returns (bytes memory) {
        try vm.sign(digest) returns (uint8 v, bytes32 r, bytes32 s) {
            return abi.encodePacked(r, s, v);
        } catch {
            require(_isAnvil(), "no key to sign with: run with --account <keystore>");
            bytes memory code = type(ForkApprover).runtimeCode;
            vm.etch(curator, code);
            vm.rpc("anvil_setCode", string.concat('["', vm.toString(curator), '","', vm.toString(code), '"]'));
            console.log("rehearsal: a stand-in ERC-1271 approver signs for the curator on this fork only");
            return new bytes(65);
        }
    }
}
