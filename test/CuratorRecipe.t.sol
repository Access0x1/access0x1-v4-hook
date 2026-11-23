// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Intents} from "../src/libraries/Intents.sol";

/// @notice THE CURATOR'S BROWSER-FREE RECIPE (docs/INTEGRATING.md, "Sign a range without a browser") is the typed data
///         built here, signed with `cast wallet sign --data --from-file range.json`. This test holds that exact JSON to the
///         digest the hook verifies (Intents.digest), so the recipe cannot drift from the code; the controls prove a change
///         of one word or one number in the JSON is caught.
contract CuratorRecipeTest is Test {
    function json(string memory name, address hook, bytes32 pool, int24 lower, int24 upper, address sender, uint256 nonce, uint256 deadline)
        internal
        view
        returns (string memory)
    {
        // the same text as the doc's range.json, with the values filled in
        return string.concat(
            '{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},',
            '{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],',
            '"Range":[{"name":"pool","type":"bytes32"},{"name":"lower","type":"int24"},{"name":"upper","type":"int24"},',
            '{"name":"sender","type":"address"},{"name":"nonce","type":"uint256"},{"name":"deadline","type":"uint256"}]},',
            '"primaryType":"Range",',
            '"domain":{"name":"', name, '","version":"1","chainId":', vm.toString(block.chainid),
            ',"verifyingContract":"', vm.toString(hook), '"},',
            '"message":{"pool":"', vm.toString(pool), '","lower":', vm.toString(lower), ',"upper":', vm.toString(upper),
            ',"sender":"', vm.toString(sender), '","nonce":', vm.toString(nonce), ',"deadline":', vm.toString(deadline), "}}"
        );
    }

    function test_recipeJsonIsTheDigestTheHookVerifies() public {
        vm.chainId(1301);
        address hook = makeAddr("hook");
        bytes32 pool = keccak256("a pool id");
        address sender = makeAddr("sender");
        bytes32 want = Intents.digest(hook, PoolId.wrap(pool), -600, 600, sender, 7, 1_800_000_000);
        assertEq(vm.eip712HashTypedData(json("Mandate", hook, pool, -600, 600, sender, 7, 1_800_000_000)), want);
        // anyone may send it: sender is the zero address
        bytes32 open = Intents.digest(hook, PoolId.wrap(pool), -1200, -60, address(0), 0, 1_800_000_000);
        assertEq(vm.eip712HashTypedData(json("Mandate", hook, pool, -1200, -60, address(0), 0, 1_800_000_000)), open);
    }

    function test_control_oneWordOrNumberOffIsADifferentDigest() public {
        vm.chainId(1301);
        address hook = makeAddr("hook");
        bytes32 pool = keccak256("a pool id");
        bytes32 want = Intents.digest(hook, PoolId.wrap(pool), -600, 600, address(0), 7, 1_800_000_000);
        assertNotEq(vm.eip712HashTypedData(json("mandate", hook, pool, -600, 600, address(0), 7, 1_800_000_000)), want);
        assertNotEq(vm.eip712HashTypedData(json("Mandate", hook, pool, -600, 600, address(0), 8, 1_800_000_000)), want);
        assertNotEq(vm.eip712HashTypedData(json("Mandate", hook, pool, 600, -600, address(0), 7, 1_800_000_000)), want);
    }

    /// @notice the signature cast makes from that JSON is the curator's: recover it from the hook's digest
    function test_signatureOverTheRecipeRecoversToTheCurator() public {
        vm.chainId(1301);
        (address curator, uint256 key) = makeAddrAndKey("curator");
        address hook = makeAddr("hook");
        bytes32 pool = keccak256("a pool id");
        bytes32 d = vm.eip712HashTypedData(json("Mandate", hook, pool, -600, 600, address(0), 0, 1_800_000_000));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, d);
        assertEq(ecrecover(Intents.digest(hook, PoolId.wrap(pool), -600, 600, address(0), 0, 1_800_000_000), v, r, s), curator);
    }
}
