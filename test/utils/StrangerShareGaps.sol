// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1Share} from "src/Access0x1Share.sol";
import {StrangerPeripheryBase} from "./StrangerPeriphery.sol";

/// @dev A contract with no way to receive anything: no payable function, a reverting fallback.
contract StrangerShareGapsDeaf {
    fallback() external {
        revert("deaf");
    }
}

/// @notice A pool with no plug-in, a wrapper bound to it, and four accounts (three holders and a stranger) that every
///         stranger test of the wrapper starts from. Index order everywhere: alice 0, bob 1, carol 2, mallory 3.
abstract contract StrangerShareGapsBase is StrangerPeripheryBase {
    using PoolIdLibrary for PoolKey;

    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    PoolKey internal keyG;
    uint256 internal sid;
    Access0x1Share internal share;
    StrangerShareGapsDeaf internal deaf;
    address internal alice;
    uint256 internal aliceKey;
    address internal bob = address(uint160(0x5B0B));
    address internal carol = address(uint160(0x5CA401));
    address internal mallory;
    uint256 internal malloryKey;
    address[4] internal who;

    /// @dev What a change of state is made of: one bit per balance, share balance, allowance, nonce, and the two totals.
    ///      Bit layout: erc20 0..3, hook shares 4..7, allowance[i][j] 8 + 4i + j (8..23), nonce 24..27, supply 28,
    ///      the wrapper's own shares 29.
    struct Snap {
        uint256[4] erc20;
        uint256[4] held;
        uint256[16] allow;
        uint256[4] nonce;
        uint256 supply;
        uint256 wrapperShares;
    }

    function _gapsSetUp() internal {
        _baseSetUp();
        (alice, aliceKey) = makeAddrAndKey("shareGapsAlice");
        (mallory, malloryKey) = makeAddrAndKey("shareGapsMallory");
        who = [alice, bob, carol, mallory];
        vm.label(bob, "shareGapsBob");
        vm.label(carol, "shareGapsCarol");
        keyG = PoolKey(currency0, currency1, 2500, TICK_SPACING, IHooks(address(hook)));
        _open(keyG, curator, address(0));
        sid = _sid(keyG);
        share = new Access0x1Share(hook, keyG.toId(), "Share gaps", "SGP");
        deaf = new StrangerShareGapsDeaf();
        _token(currency0).mint(alice, 1e24);
        _token(currency1).mint(alice, 1e24);
        vm.startPrank(alice);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(keyG, 3e21, type(uint256).max, type(uint256).max);
        hook.transfer(bob, sid, 3e20);
        hook.transfer(carol, sid, 3e20);
        hook.transfer(mallory, sid, 3e20);
        vm.stopPrank();
    }

    /// @dev Lets `holder` wrap: the wrapper may pull its shares from the hook.
    function _approveWrapper(address holder) internal {
        vm.prank(holder);
        hook.approve(address(share), sid, type(uint256).max);
    }

    function _snap() internal view returns (Snap memory s) {
        for (uint256 i; i < 4; i++) {
            s.erc20[i] = share.balanceOf(who[i]);
            s.held[i] = hook.balanceOf(who[i], sid);
            s.nonce[i] = share.nonces(who[i]);
            for (uint256 j; j < 4; j++) {
                s.allow[4 * i + j] = share.allowance(who[i], who[j]);
            }
        }
        s.supply = share.totalSupply();
        s.wrapperShares = hook.balanceOf(address(share), sid);
    }

    /// @dev Which parts of the state differ between two snapshots, as the bit layout of `Snap` describes.
    function _changed(Snap memory a, Snap memory b) internal pure returns (uint256 mask) {
        for (uint256 i; i < 4; i++) {
            if (a.erc20[i] != b.erc20[i]) mask |= 1 << i;
            if (a.held[i] != b.held[i]) mask |= 1 << (4 + i);
            if (a.nonce[i] != b.nonce[i]) mask |= 1 << (24 + i);
        }
        for (uint256 k; k < 16; k++) {
            if (a.allow[k] != b.allow[k]) mask |= 1 << (8 + k);
        }
        if (a.supply != b.supply) mask |= 1 << 28;
        if (a.wrapperShares != b.wrapperShares) mask |= 1 << 29;
    }

    function _bitErc20(uint256 i) internal pure returns (uint256) {
        return 1 << i;
    }

    function _bitHeld(uint256 i) internal pure returns (uint256) {
        return 1 << (4 + i);
    }

    function _bitAllow(uint256 owner, uint256 spender) internal pure returns (uint256) {
        return 1 << (8 + 4 * owner + spender);
    }

    function _bitNonce(uint256 i) internal pure returns (uint256) {
        return 1 << (24 + i);
    }

    uint256 internal constant BIT_SUPPLY = 1 << 28;
    uint256 internal constant BIT_WRAPPER = 1 << 29;

    function _digest(address owner, address spender, uint256 value, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", share.DOMAIN_SEPARATOR(), structHash));
    }

    function _sign(uint256 pk, address owner, address spender, uint256 value, uint256 nonce, uint256 deadline)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        (v, r, s) = vm.sign(pk, _digest(owner, spender, value, nonce, deadline));
    }
}
