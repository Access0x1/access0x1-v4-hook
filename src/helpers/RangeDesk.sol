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
/// @notice A Mandate pool's CURATOR that lets Arrakis choose the range's width. Mandate checks a curator's signed width with
///         ERC-1271 when the curator is a contract, so this desk can be a pool's curator and approve exactly the width it is
///         sending, in the same call. A width gets in by two doors, and only these two:
///           1 `choose`    the executor Arrakis uses to place its vaults' ranges, read live from Arrakis's manager on every call,
///                         so Arrakis chooses with the key it already runs, and a new executor Arrakis names takes over at once;
///           2 `onReport`  a report of ONE Chainlink CRE workflow (its owner and name, fixed here), delivered by the chain's
///                         forwarder. The workflow runs in a confidential enclave and follows Arrakis's published rules, so the
///                         strategy's settings stay private; the width itself is public once it is on chain.
///         Whoever chooses, the hook still decides the rest: the width must sit inside the bounds fixed when the pool opened,
///         the range is placed by what the pool holds around Chainlink's price, one move per block, and every provider can
///         leave at any time. Nobody who chooses can take a coin.
/// @dev Immutable, no owner. The desk opens its pools itself (Mandate makes the opener the curator), only for its opener, with
///      the pool's payout lists fixed at open (Mandate pays listed recipients directly). What a pool's curator fee leaves to the
///      curator after its list (rounding, or a list under the whole) arrives here as pool shares; anyone may `forward` them to
///      the payee fixed at deployment. The desk keeps no coin and no share.
contract RangeDesk is IReceiver {
    using PoolIdLibrary for PoolKey;

    /// @notice ERC-1271's answer for a signature the desk stands behind.
    bytes4 internal constant MAGIC = 0x1626ba7e;

    Mandate public immutable hook;
    /// @notice The only account that may open pools with this desk as their curator.
    address public immutable opener;
    /// @notice Arrakis's manager: its `universalExecutor()` may choose widths (zero: Arrakis's door closed).
    IArrakisExecutorSource public immutable arrakis;
    /// @notice The CRE forwarder allowed to deliver reports (KeystoneForwarder on a live chain). Zero: the workflow's door closed.
    address public immutable forwarder;
    /// @notice The workflow whose reports count: its owner and the 10 bytes of its name the forwarder writes.
    address public immutable workflowOwner;
    bytes10 public immutable workflowName;
    /// @notice Where pool shares the desk receives as curator go.
    address public immutable payee;

    /// @dev The one digest the desk stands behind, set and cleared around its own steer call.
    bytes32 private transient pending;

    event Opened(PoolId indexed id, int24 width);
    /// @param by the Arrakis executor that chose, or the forwarder for a workflow's report
    event Chosen(PoolId indexed id, int24 width, address indexed by);
    event Forwarded(PoolId indexed id, address indexed payee, uint256 shares);

    error NotOpener();
    error ListsNameTheDesk();
    error NotChooser();
    error NotForwarder();
    error WrongWorkflow();
    error NoPayee();

    constructor(
        Mandate hook_,
        address opener_,
        IArrakisExecutorSource arrakis_,
        address forwarder_,
        address workflowOwner_,
        bytes10 workflowName_,
        address payee_
    ) {
        if (payee_ == address(0) || payee_ == address(this)) revert NoPayee();
        hook = hook_;
        opener = opener_;
        arrakis = arrakis_;
        forwarder = forwarder_;
        workflowOwner = workflowOwner_;
        workflowName = workflowName_;
        payee = payee_;
    }

    // ---- opening and paying ----

    /// @notice OPEN a Mandate pool whose curator is this desk, with its payout lists. Only the opener. The lists may not name
    ///         the desk: what the lists pay goes straight to the people on them.
    function open(PoolKey calldata key, Store.Settings calldata settings, int24 width, Store.Lists calldata lists)
        external
        returns (PoolId id)
    {
        if (msg.sender != opener) revert NotOpener();
        if (_names(lists.splitTo) || _names(lists.shareTo)) revert ListsNameTheDesk();
        id = hook.openWith(key, settings, width, lists);
        emit Opened(id, width);
    }

    /// @notice FORWARD every share of `key`'s pool the desk holds to the payee. Anyone may call.
    function forward(PoolKey calldata key) external returns (uint256 shares) {
        PoolId id = key.toId();
        uint256 shareId = uint256(PoolId.unwrap(id));
        shares = hook.balanceOf(address(this), shareId);
        if (shares != 0) hook.transfer(payee, shareId, shares);
        emit Forwarded(id, payee, shares);
    }

    // ---- choosing ----

    /// @notice CHOOSE the pool's width: Arrakis's executor only. The hook refuses a width outside the pool's bounds, a second
    ///         move in one block and a pool with no live Chainlink price.
    function choose(PoolKey calldata key, int24 width, uint256 deadline) external {
        if (!isChooser(msg.sender)) revert NotChooser();
        _steer(key, width, deadline, msg.sender);
    }

    /// @notice Whether `who` may choose: the executor Arrakis's manager names now.
    function isChooser(address who) public view returns (bool) {
        if (who == address(0) || address(arrakis) == address(0)) return false;
        return who == arrakis.universalExecutor();
    }

    /// @notice A CRE report, `abi.encode(PoolKey key, int24 width, uint256 deadline)`. Only from the forwarder, and only from
    ///         the one workflow owner and name fixed at deployment.
    function onReport(bytes calldata metadata, bytes calldata report) external override {
        if (forwarder == address(0) || msg.sender != forwarder) revert NotForwarder();
        // KeystoneForwarder's metadata (chainlink-evm cre/src/v1/KeystoneForwarder.sol, rawReport[45:109], 64 bytes):
        // the workflow id (32), the workflow name (10), the workflow owner (20), the report id (2). The id changes with every
        // new build of the workflow; its owner (only the owner's CRE account deploys under it) and its name do not.
        if (metadata.length != 64) revert WrongWorkflow();
        if (bytes10(metadata[32:42]) != workflowName || address(bytes20(metadata[42:62])) != workflowOwner) {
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

    function _names(address[] calldata to) private view returns (bool) {
        for (uint256 i; i < to.length; ++i) {
            if (to[i] == address(this)) return true;
        }
        return false;
    }
}
