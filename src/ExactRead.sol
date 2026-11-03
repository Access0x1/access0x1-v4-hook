// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

/// @title ExactRead
/// @notice A gas-capped staticcall that accepts exactly one answer size and copies nothing else.
/// @dev Why: a plain `(bool ok, bytes memory ret) = target.staticcall{gas: g}(data)` copies the whole answer into the
///      caller's memory, so an outside contract (a strategy, a price source, a registry) could return a large blob and
///      make the caller pay to copy it. Here the answer is read only when its size is exactly `size`; any other size,
///      or a revert, is "no answer".
library ExactRead {
    /// @notice What: call `target` with `data` and at most `gasLimit` gas; `ok` only when the call succeeded and
    ///         returned exactly `size` bytes, which are then in `ret`.
    function call(address target, uint256 gasLimit, bytes memory data, uint256 size)
        internal
        view
        returns (bool ok, bytes memory ret)
    {
        assembly ("memory-safe") {
            // Output buffer of `size` bytes is reserved first; nothing beyond it is ever copied.
            ret := mload(0x40)
            mstore(0x40, add(add(ret, 0x20), size))
            mstore(ret, size)
            ok := staticcall(gasLimit, target, add(data, 0x20), mload(data), add(ret, 0x20), size)
            ok := and(ok, eq(returndatasize(), size))
        }
    }
}
