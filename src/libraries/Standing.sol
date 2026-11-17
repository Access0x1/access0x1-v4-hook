// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Price} from "./Price.sol";

/// @title Standing
/// @notice M14, standing orders: what a provider signs about their OWN shares, and the checks before anyone may
///         run it (02 M14). A keeper runs it; the provider signed the trigger, the size, the least they accept and
///         the keeper's tip. The provider's own exit never needs an order: this is an extra door, never the only one.
library Standing {
    using PoolIdLibrary for PoolKey;

    /// @notice Withdraw when Chainlink's price is at or below the trigger (a stop-loss).
    uint8 internal constant EXIT_BELOW = 1;
    /// @notice Withdraw when Chainlink's price is at or above the trigger (a take-profit).
    uint8 internal constant EXIT_ABOVE = 2;
    /// @notice The most a keeper can be paid: 20 basis points (0.2%) of each token the order withdraws.
    uint16 internal constant MAX_TIP_BPS = 20;

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant ORDER_TYPEHASH = keccak256(
        "StandingOrder(bytes32 pool,address owner,uint8 kind,uint160 trigger,uint256 shares,uint256 min0,uint256 min1,uint16 tipBps,uint64 epoch,uint256 deadline)"
    );

    /// @param owner whose shares are withdrawn, and who receives what they pay (less the tip)
    /// @param trigger Chainlink's price for the pair as sqrtPriceX96
    /// @param min0 the least token0 the OWNER must receive, after the tip
    /// @param epoch the owner's order epoch when signing: cancelOrders or a transfer out raises it and kills the order
    struct Order {
        PoolKey key;
        address owner;
        uint8 kind;
        uint160 trigger;
        uint256 shares;
        uint256 min0;
        uint256 min1;
        uint16 tipBps;
        uint64 epoch;
        uint256 deadline;
    }

    /// @notice The EIP-712 digest the owner signs. The chain, the hook, the pool and the owner are inside it: no replay
    ///         elsewhere, and no order of one owner can use up another's (two owners' identical orders differ here).
    function digest(address hook, Order memory o) internal view returns (bytes32) {
        bytes32 domain =
            keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("Mandate"), keccak256("1"), block.chainid, hook));
        bytes32 body = keccak256(
            abi.encode(
                ORDER_TYPEHASH,
                PoolId.unwrap(o.key.toId()),
                o.owner,
                o.kind,
                o.trigger,
                o.shares,
                o.min0,
                o.min1,
                o.tipBps,
                o.epoch,
                o.deadline
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, body));
    }

    /// @notice Every check before an order may run; marks it used. Reverts with the reason otherwise.
    /// @return hash the order's digest (its id in OrderRun)
    function check(Order memory o, bytes memory signature) internal returns (bytes32 hash) {
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[o.key.toId()];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        if (set.standing == 0) revert IMandate.StandingOff();
        if (block.timestamp > o.deadline) revert IMandate.Expired();
        if (o.tipBps > MAX_TIP_BPS) revert IMandate.TipTooHigh();
        if (o.epoch != s.standingEpoch[o.owner]) revert IMandate.StaleOrder();
        hash = digest(address(this), o);
        if (s.standingUsed[hash]) revert IMandate.StaleOrder();
        if (!SignatureChecker.isValidSignatureNow(o.owner, hash, signature)) revert IMandate.BadSignature();
        // the trigger is Chainlink's price only; a stale or missing price means the order waits
        (bool live, uint160 ref) = Price.read(set.source, o.key.currency0, o.key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
        bool hit = o.kind == EXIT_BELOW ? ref <= o.trigger : o.kind == EXIT_ABOVE && ref >= o.trigger;
        if (!hit) revert IMandate.NotTriggered();
        s.standingUsed[hash] = true;
    }

    /// @notice CANCEL every order the caller signed so far: raises the caller's epoch.
    function cancelAll(address owner) internal {
        uint64 epoch = ++Store.store().standingEpoch[owner];
        emit IMandate.OrdersCancelled(owner, epoch);
    }
}
