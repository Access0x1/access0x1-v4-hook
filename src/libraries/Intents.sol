// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title Intents
/// @notice What a curator signs to set a range's width (EIP-712; the hook places the range, plan 16 D2). The chain
///         id, the hook and the pool are in the signed data, so a signed width cannot be used on another chain, hook or
///         pool; the nonce makes it usable once.
library Intents {
    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant WIDTH_TYPEHASH =
        keccak256("Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)");

    /// @param hook the hook the width is for (the verifying contract)
    /// @param sender the only account that may send it, or address zero for anyone (audit A6)
    function digest(address hook, PoolId id, int24 width, address sender, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        bytes32 domain =
            keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, hook));
        bytes32 signed = keccak256(abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(id), width, sender, nonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domain, signed));
    }
}
