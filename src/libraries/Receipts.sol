// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";

/// @notice What a pool's credential registry answers: does `payee` hold the registry's one credential.
interface IPayeeRegistry {
    function holds(address payee) external view returns (bool);
}

/// @notice What a pool's named router answers: who sent the swap to it.
interface IMsgSender {
    function msgSender() external view returns (address);
}

/// @title Receipts
/// @notice A swap whose hookData is abi.encode(bytes32 payee, bytes32 orderRef) leaves one receipt. Nothing here can
///         refuse a swap, move money, return a delta or change a price: bad data only means no receipt.
library Receipts {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant OFF = 0;
    uint8 internal constant ANY = 1;
    uint8 internal constant CREDENTIAL = 2;
    uint8 internal constant WINDOW = 3;

    uint8 internal constant MALFORMED = 1;
    uint8 internal constant NOT_ALLOWED = 2;
    uint8 internal constant REPEATED = 3;

    /// @notice The gas a registry or a router may use for its one answer.
    uint256 internal constant READ_GAS = 30_000;

    /// @notice OPEN's check: each rule carries exactly the fields it uses.
    function check(Store.Settings calldata s) internal view {
        uint8 r = s.receipts;
        bool ok = r <= WINDOW && (r == CREDENTIAL) == (s.payeeRegistry != address(0))
            && (r == WINDOW ? s.windowStart < s.windowEnd : (s.windowStart | s.windowEnd) == 0)
            && (r != OFF || s.router == address(0));
        if (ok && r == CREDENTIAL) ok = s.payeeRegistry.code.length != 0;
        if (ok && s.router != address(0)) ok = s.router.code.length != 0;
        if (!ok) revert IMandate.BadReceipts();
    }

    /// @notice After a swap: write the receipt the hookData asks for, or say why not. `swapped` is the swapper's whole delta.
    function write(PoolKey calldata key, address sender, BalanceDelta swapped, bytes calldata hookData) internal {
        if (hookData.length == 0) return;
        PoolId id = key.toId();
        Store.Settings storage set = Store.store().settings[id];
        if (set.receipts == OFF) return;
        if (hookData.length != 64) return _refuse(id, sender, MALFORMED);
        (bytes32 rawPayee, bytes32 orderRef) = abi.decode(hookData, (bytes32, bytes32));
        if (uint256(rawPayee) >> 160 != 0) return _refuse(id, sender, MALFORMED);
        address payee = address(uint160(uint256(rawPayee)));
        if (!_allowed(set, payee)) return _refuse(id, sender, NOT_ALLOWED);
        _record(id, payee, orderRef, sender == set.router ? set.router : address(0), sender, swapped);
    }

    /// @dev `router` is the pool's router when it sent this swap (zero otherwise): it is asked who the payer is.
    function _record(PoolId id, address payee, bytes32 orderRef, address router, address sender, BalanceDelta swapped)
        private
    {
        address payer = router == address(0) ? address(0) : _read(router, abi.encodeCall(IMsgSender.msgSender, ()));
        bytes32 receiptId = keccak256(abi.encode(id, payee, orderRef, payer));
        Store.Layout storage st = Store.store();
        if (st.receipts[receiptId]) return _refuse(id, sender, REPEATED);
        st.receipts[receiptId] = true;
        emit IMandate.Receipt(receiptId, id, payee, orderRef, payer, sender, swapped.amount0(), swapped.amount1());
    }

    function _allowed(Store.Settings storage set, address payee) private view returns (bool) {
        uint8 r = set.receipts;
        if (r == ANY) return true;
        if (r == WINDOW) return block.timestamp >= set.windowStart && block.timestamp < set.windowEnd;
        // CREDENTIAL: a yes is exactly the 32-byte word 1; anything else, a revert or too much gas is a no
        return _read(set.payeeRegistry, abi.encodeCall(IPayeeRegistry.holds, (payee))) == address(1);
    }

    /// @dev One capped staticcall whose answer must be exactly one 32-byte word; it is returned as an address-sized
    ///      value, and zero when the call failed, ran out of gas or answered anything else. Never copies more than 32 bytes.
    function _read(address target, bytes memory data) private view returns (address out) {
        uint256 gasCap = READ_GAS;
        assembly ("memory-safe") {
            let ok := staticcall(gasCap, target, add(data, 0x20), mload(data), 0, 0)
            if and(ok, eq(returndatasize(), 0x20)) {
                returndatacopy(0, 0, 0x20)
                let word := mload(0)
                if iszero(shr(160, word)) { out := word }
            }
        }
    }

    function _refuse(PoolId id, address sender, uint8 reason) private {
        emit IMandate.ReceiptRefused(id, sender, reason);
    }
}
