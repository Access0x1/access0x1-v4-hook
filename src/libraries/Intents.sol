// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title Intents
/// @notice What a curator signs to move a range (EIP-712). The chain id, the hook and the pool are in the
///         signed data, so a signed range cannot be used on another chain, hook or pool; the nonce makes it
///         usable once.
library Intents {
    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant RANGE_TYPEHASH =
        keccak256("Range(bytes32 pool,int24 lower,int24 upper,address sender,uint256 nonce,uint256 deadline)");

    /// @param hook the hook the range is for (the verifying contract)
    /// @param sender the only account that may send it, or address zero for anyone (audit A6)
    function digest(address hook, PoolId id, int24 lower, int24 upper, address sender, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        bytes32 domain =
            keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, hook));
        bytes32 range = keccak256(abi.encode(RANGE_TYPEHASH, PoolId.unwrap(id), lower, upper, sender, nonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domain, range));
    }
}
