// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title Access0x1Intents
/// @notice A curator's signed range intent: EIP-712, signed by the curator's own key or approved by its contract
///         (ERC-1271, for a Safe), one nonce per pool, a deadline.
/// @dev A linked library, called by DELEGATECALL: `address(this)` is the hook, so a curator signs for the hook's own
///      address on this chain, and the nonces live in the hook's storage. The hook still holds the range to the pool's
///      bounds after the signature passes: a valid signature on an out-of-bounds range reverts there.
library Access0x1Intents {
    bytes32 public constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant INTENT_TYPEHASH =
        keccak256("RangeIntent(bytes32 poolId,int24 tickLower,int24 tickUpper,uint256 nonce,uint256 deadline)");
    bytes32 internal constant NAME_HASH = keccak256("Access0x1V4Hook");
    bytes32 internal constant VERSION_HASH = keccak256("1");

    event IntentExecuted(PoolId indexed id, address indexed curator, uint256 nonce, int24 tickLower, int24 tickUpper);

    error IntentExpired();
    error BadSignature();

    /// @notice What: check `curator`'s signature on the range and use up the pool's nonce.
    function verify(
        mapping(PoolId => uint256) storage nonces,
        PoolId id,
        address curator,
        int24 tickLower,
        int24 tickUpper,
        uint256 deadline,
        bytes calldata sig
    ) public {
        if (block.timestamp > deadline) revert IntentExpired();
        uint256 nonce = nonces[id]++;
        bytes32 d = digest(address(this), id, tickLower, tickUpper, nonce, deadline);
        // The curator's own key is accepted first, even when the curator's address carries code: an EIP-7702 account
        // is still controlled by its key, and its delegate need not answer ERC-1271. A contract curator (a Safe) has no
        // key, so the recovered signer never matches and its own ERC-1271 answer decides.
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(d, sig);
        if (!(err == ECDSA.RecoverError.NoError && signer == curator)) {
            if (!SignatureChecker.isValidERC1271SignatureNow(curator, d, sig)) revert BadSignature();
        }
        emit IntentExecuted(id, curator, nonce, tickLower, tickUpper);
    }

    /// @notice What: the EIP-712 digest a curator signs for `hook` on this chain.
    function digest(address hook, PoolId id, int24 tickLower, int24 tickUpper, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        bytes32 domain = keccak256(abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, hook));
        bytes32 structHash =
            keccak256(abi.encode(INTENT_TYPEHASH, PoolId.unwrap(id), tickLower, tickUpper, nonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }
}
