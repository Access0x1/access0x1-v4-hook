// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IReceiver} from "@chainlink/contracts/cre/src/v1/interfaces/IReceiver.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Mandate} from "../Mandate.sol";
import {Store} from "../libraries/Store.sol";
import {Intents} from "../libraries/Intents.sol";

/// @notice The one read RangeDesk needs from Arrakis's manager: the executor Arrakis uses to place its vaults' ranges.
interface IArrakisExecutorSource {
    function universalExecutor() external view returns (address);
}

/// @title RangeDesk
/// @notice A Mandate pool's CURATOR that lets someone else choose the range's width. Mandate checks a curator's signed
///         width with ERC-1271 when the curator is a contract, so this desk can be a pool's curator and approve exactly
///         the width it is sending, in the same call. A width gets in by two doors:
///           1 `choose`    the chooser fixed at deployment, or the executor Arrakis uses to place its vaults' ranges
///                         (read live from Arrakis's manager), so Arrakis chooses the range with the key it already runs;
///           2 `onReport`  a report of ONE Chainlink CRE workflow, delivered by the chain's forwarder. The workflow runs
///                         in a confidential enclave, so the strategy that picks the width (its inputs and settings) stays
///                         private; the width itself is public once it is on chain.
///         Whoever chooses, the hook still decides the rest: the width must sit inside the bounds fixed when the pool
///         opened, the range is placed by what the pool holds around Chainlink's price, one move per block, and every
///         provider can leave at any time. Nobody who chooses can take a coin.
/// @dev Immutable, no owner. The desk opens its pools itself (Mandate makes the opener the curator), only for its
///      opener and only with no curator fee, so it never holds money: no coin, no pool share, nothing to sweep.
contract RangeDesk is IReceiver {
    using PoolIdLibrary for PoolKey;

    /// @notice ERC-1271's answer for a signature the desk stands behind.
    bytes4 internal constant MAGIC = 0x1626ba7e;

    Mandate public immutable hook;
    /// @notice The only account that may open pools with this desk as their curator.
    address public immutable opener;
    /// @notice An account that may choose widths (zero: none).
    address public immutable chooser;
    /// @notice Arrakis's manager: its `universalExecutor()` may choose widths too (zero: Arrakis's door closed).
    IArrakisExecutorSource public immutable arrakis;
    /// @notice The CRE forwarder allowed to deliver reports (KeystoneForwarder on a live chain). Zero: door closed.
    address public immutable forwarder;
    /// @notice The one workflow whose reports count, and the account that owns it.
    bytes32 public immutable workflowId;
    address public immutable workflowOwner;

    /// @dev The one digest the desk stands behind, set and cleared around its own steer call.
    bytes32 private transient pending;

    event Opened(PoolId indexed id, int24 width);
    /// @param by the account that chose, or the forwarder for a workflow's report
    event Chosen(PoolId indexed id, int24 width, address indexed by);

    error NotOpener();
    error PaysTheCurator();
    error NotChooser();
    error NotForwarder();
    error WrongWorkflow();

    constructor(
        Mandate hook_,
        address opener_,
        address chooser_,
        IArrakisExecutorSource arrakis_,
        address forwarder_,
        bytes32 workflowId_,
        address workflowOwner_
    ) {
        hook = hook_;
        opener = opener_;
        chooser = chooser_;
        arrakis = arrakis_;
        forwarder = forwarder_;
        workflowId = workflowId_;
        workflowOwner = workflowOwner_;
    }

    // ---- opening ----

    /// @notice OPEN a Mandate pool whose curator is this desk. Only the opener; the settings must name this desk and
    ///         pay the curator nothing, so the desk never holds money.
    function open(PoolKey calldata key, Store.Settings calldata settings, int24 width) external returns (PoolId id) {
        if (msg.sender != opener) revert NotOpener();
        if (settings.feeCapBps != 0) revert PaysTheCurator();
        id = hook.open(key, settings, width);
        emit Opened(id, width);
    }

    // ---- choosing ----

    /// @notice CHOOSE the pool's width: the chooser, or Arrakis's executor. The hook refuses a width outside the pool's
    ///         bounds, a second move in one block and a pool with no live Chainlink price.
    function choose(PoolKey calldata key, int24 width, uint256 deadline) external {
        if (!isChooser(msg.sender)) revert NotChooser();
        _steer(key, width, deadline, msg.sender);
    }

    /// @notice Whether `who` may choose: the fixed chooser, or the executor Arrakis's manager names now.
    function isChooser(address who) public view returns (bool) {
        if (who == address(0)) return false;
        if (who == chooser) return true;
        return address(arrakis) != address(0) && who == arrakis.universalExecutor();
    }

    /// @notice A CRE report, `abi.encode(PoolKey key, int24 width, uint256 deadline)`. Only from the forwarder, and only
    ///         for the one workflow id and owner fixed at deployment.
    function onReport(bytes calldata metadata, bytes calldata report) external override {
        if (forwarder == address(0) || msg.sender != forwarder) revert NotForwarder();
        // KeystoneForwarder's metadata (chainlink-evm cre/src/v1/KeystoneForwarder.sol, rawReport[45:109], 64 bytes):
        // the workflow id (32), the workflow name (10), the workflow owner (20), the report id (2).
        if (metadata.length != 64) revert WrongWorkflow();
        if (bytes32(metadata[0:32]) != workflowId || address(bytes20(metadata[42:62])) != workflowOwner) {
            revert WrongWorkflow();
        }
        (PoolKey memory key, int24 width, uint256 deadline) = abi.decode(report, (PoolKey, int24, uint256));
        _steer(key, width, deadline, msg.sender);
    }

    /// @notice ERC-1271: the desk stands behind one digest only, the one it is sending this moment, and nothing else.
    function isValidSignature(bytes32 digest, bytes calldata) external view returns (bytes4) {
        bytes32 p = pending;
        return p != bytes32(0) && digest == p ? MAGIC : bytes4(0xffffffff);
    }

    /// @notice ERC-165: the forwarder asks whether this contract takes reports.
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IReceiver).interfaceId || interfaceId == 0x01ffc9a7;
    }

    /// @dev The digest Mandate will check (Intents: hook, chain, pool, width, sender = this desk, the pool's nonce,
    ///      deadline), held for exactly the steer call and cleared after it.
    function _steer(PoolKey memory key, int24 width, uint256 deadline, address by) private {
        PoolId id = key.toId();
        uint256 nonce = hook.bookOf(id).nonce;
        pending = Intents.digest(address(hook), id, width, address(this), nonce, deadline);
        hook.steer(key, width, address(this), deadline, "");
        pending = bytes32(0);
        emit Chosen(id, width, by);
    }
}
