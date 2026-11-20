// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";

/// @notice What a VERIFIER gate is asked. A World credential registry is one such contract.
interface IGateVerifier {
    function allowed(address account) external view returns (bool);
}

/// @title Gate
/// @notice M8: who may put money IN to a pool, fixed at OPEN (02 M8). Asked only by JOIN (and SWITCH's join side)
///         about the account that will HOLD the shares (decision D2), never by anything that takes money out.
library Gate {
    uint8 internal constant NONE = 0;
    /// @notice A Merkle root of allowed accounts; an account is admitted once with ADMIT and a proof.
    uint8 internal constant LIST = 1;
    /// @notice An outside contract asked allowed(account) on every JOIN.
    uint8 internal constant VERIFIER = 2;
    /// @notice The verifier's allowance for its one answer.
    uint256 internal constant VERIFY_GAS = 30_000;

    /// @notice OPEN's checks: the kind and exactly the fields that kind needs.
    function check(Store.Settings calldata s) internal view {
        bool ok = false; // a kind other than these three stays false
        if (s.gate == NONE) ok = s.gateRoot == bytes32(0) && s.gateVerifier == address(0);
        else if (s.gate == LIST) ok = s.gateRoot != bytes32(0) && s.gateVerifier == address(0);
        else if (s.gate == VERIFIER) ok = s.gateRoot == bytes32(0) && s.gateVerifier.code.length != 0;
        if (!ok) revert IMandate.BadGate();
    }

    /// @notice May `holder` receive new shares of the pool? NONE: yes. LIST: admitted. VERIFIER: asked now.
    function allows(PoolId id, Store.Settings storage s, address holder) internal view returns (bool) {
        uint8 kind = s.gate;
        if (kind == NONE) return true;
        if (kind == LIST) return Store.store().admitted[id][holder];
        return verified(s.gateVerifier, holder);
    }

    /// @notice ADMIT: records `account` for a LIST pool when `proof` shows its leaf under the root. Anyone may send
    ///         it: a valid proof only admits the account it proves. The leaf is a hash of a hash of the account, so
    ///         an inner node of the tree can never pass for a leaf; a proof with a zero element is refused.
    function admit(PoolId id, address account, bytes32[] calldata proof) internal {
        Store.Settings storage s = Store.store().settings[id];
        if (s.curator == address(0)) revert IMandate.UnknownPool();
        if (s.gate != LIST) revert IMandate.BadGate();
        for (uint256 i; i < proof.length; ++i) {
            if (proof[i] == bytes32(0)) revert IMandate.BadProof();
        }
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(account))));
        if (!MerkleProof.verifyCalldata(proof, s.gateRoot, leaf)) revert IMandate.BadProof();
        Store.store().admitted[id][account] = true;
        emit IMandate.Admitted(id, account);
    }

    /// @notice A capped STATICCALL; only the exact 32-byte word 1 is a yes. A revert, a burn of the allowance, a
    ///         wrong length or any other word is a no.
    function verified(address verifier, address account) internal view returns (bool yes) {
        bytes memory data = abi.encodeCall(IGateVerifier.allowed, (account));
        uint256 gasCap = VERIFY_GAS;
        assembly ("memory-safe") {
            let ok := staticcall(gasCap, verifier, add(data, 0x20), mload(data), 0, 0)
            if and(ok, eq(returndatasize(), 0x20)) {
                returndatacopy(0, 0, 0x20)
                yes := eq(mload(0), 1)
            }
        }
    }
}
