// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title IMandate
/// @notice Every event and error of the hook and of its libraries, in one place. The libraries run by
///         DELEGATECALL, so their logs come from the hook's address; a front end or a subgraph decodes
///         them with this interface.
interface IMandate {
    // ---- the share ledger (ERC-6909 shapes; the id of a pool's shares is its pool id) ----
    /// @param caller the account that acted (never the PoolManager, also for a mint or burn inside an unlock)
    event Transfer(address caller, address indexed from, address indexed to, uint256 indexed id, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 indexed id, uint256 amount);
    event OperatorSet(address indexed owner, address indexed operator, bool approved);

    error InsufficientBalance();
    error InsufficientAllowance();
    /// @notice An action of the hook is running: transfers and value views wait until it is over.
    error Locked();

    // ---- OPEN ----
    /// @notice A pool was opened at Chainlink's price with its first range. Its settings never change.
    event PoolOpened(
        PoolId indexed id, address indexed curator, address source, uint160 sqrtPriceX96, int24 lower, int24 upper
    );

    /// @notice The pool's fee split: who shares its released curator fee, in basis points of that fee. Set at OPEN, for ever.
    event SplitSet(PoolId indexed id, address[] to, uint16[] bps);
    /// @notice A split list is not allowed (more than eight, a zero address, the hook itself, a zero share, or a total above 10,000).
    error BadSplit();

    /// @notice The pool key names another hook.
    error WrongHook();
    error AlreadyOpen();
    /// @notice Only the curator named in the settings may open the pool.
    error NotCurator();
    /// @notice The curator fee cap is above 20%.
    error FeeCapTooHigh();
    /// @notice A pool with a curator fee must vest it over at least one day.
    error VestTooShort();
    /// @notice maxAge must be between 1 second and 259,200 seconds.
    error BadMaxAge();
    /// @notice The capacity must be above the shares the first deposit locks.
    error BadCapacity();
    /// @notice The price source is not on the hook's approved list.
    error SourceNotApproved();
    /// @notice The source has no live Chainlink price for the pair.
    error NoPrice();
    /// @notice The range is not inside the pool's bounds around Chainlink's price.
    error OutOfBounds();
    /// @notice A changing-fee pool needs a curve with base <= cap <= 1%; a fixed-fee pool must have none.
    error BadCurve();
    /// @notice A pool on this hook starts through OPEN only, never by a direct call to the PoolManager.
    error NotThroughOpen();

    // ---- JOIN ----
    /// @notice `payer` paid `amount0` and `amount1` and `to` received `shares` of the pool.
    event Joined(
        PoolId indexed id, address indexed payer, address indexed to, uint256 shares, uint256 amount0, uint256 amount1
    );
    /// @notice Swap fees the range earned were moved into idle, where every share owns its slice.
    event FeesCollected(PoolId indexed id, uint256 amount0, uint256 amount1);

    /// @notice No pool with this exact key was opened on this hook.
    error UnknownPool();
    /// @notice The caller's deadline has passed.
    error Expired();
    /// @notice The shares would go to the zero address.
    error BadRecipient();
    /// @notice The price moved past the caller's limit (the most to pay on a JOIN, the least to get on an exit).
    error Slippage();
    /// @notice The action would move no tokens: a share is never free.
    error NothingPaid();
    /// @notice The first deposit must be more than the 1,000 shares it locks, and fit in 128 bits.
    error BadFirstDeposit();
    /// @notice The pool is at its capacity.
    error OverCapacity();
    /// @notice Less arrived than was asked: a token that keeps a fee on transfer is refused.
    error ShortPayment();
    /// @notice The caller would not take back the ETH it sent and the verb did not spend.
    error RefundFailed();
    error BadAction();

    // ---- SETTLE UP ----
    /// @notice Unreleased curator fee shares were burned because the value ratio fell: they go back to the providers.
    event Clawback(PoolId indexed id, uint256 shares, uint256 ratio);
    /// @notice Curator fee shares that time has earned were released to the curator.
    event Vested(PoolId indexed id, address indexed curator, uint256 shares);
    /// @notice New curator fee shares were minted for a gain above the high-water mark. They are unreleased.
    event CuratorFee(PoolId indexed id, uint256 shares, uint256 ratio);

    // ---- the exit (LEAVE) ----
    /// @notice `owner` burned `shares` and `to` received their slice of the range and of idle, in kind.
    event Exited(
        PoolId indexed id, address indexed owner, address indexed to, uint256 shares, uint256 amount0, uint256 amount1
    );
    /// @notice An exit went through although SETTLE UP failed inside it. Nothing may stop an exit; this says it happened.
    event SettleSkipped(PoolId indexed id);

    // ---- STEER ----
    /// @notice The range moved, by the rule (from the first swap of a block, when the price had left it) or by the
    ///         curator's signed width; the hook placed it by what the pool holds.
    event Moved(PoolId indexed id, int24 lower, int24 upper, bool bySignature);
    /// @notice The rule could not move the range; the swap went on with the old one. `reason` is the error's selector.
    event RecentreSkipped(PoolId indexed id, bytes4 reason);

    /// @notice The pool's own price is too far from Chainlink's to move the range safely, or the hook's own swap to
    ///         Chainlink's price for a floating pool would have moved a coin.
    error PoolPriceOff();
    /// @notice The range already moved in this block.
    error AlreadyMoved();
    /// @notice The signature is not the curator's over this pool, width, sender, nonce and deadline.
    error BadSignature();
    /// @notice A signed width names another sender (audit A6).
    error NotSender();

    // ---- limit orders ----
    event OrderPlaced(PoolId indexed id, address indexed owner, int24 tick, bool zeroForOne, uint256 epoch, uint128 liquidity);
    event OrderCancelled(PoolId indexed id, address indexed owner, int24 tick, bool zeroForOne, uint256 epoch);
    event OrderFilled(PoolId indexed id, int24 tick, bool zeroForOne, uint256 epoch, uint256 amount0, uint256 amount1);
    event OrderTaken(
        PoolId indexed id, address indexed owner, int24 tick, bool zeroForOne, uint256 epoch, uint256 amount0, uint256 amount1
    );
    /// @notice Filling the orders a swap crossed failed; the swap went through and the orders stay cancellable.
    event FillSkipped(PoolId indexed id, bytes4 reason);

    /// @notice An order must be on the tick grid, on the far side of the price, and not empty.
    error BadOrder();
    /// @notice The caller has no order there (or, for a take, the bucket is not filled).
    error NoOrder();

    // ---- waiting swaps ----
    event Waiting(PoolId indexed id, uint256 indexed number, address indexed owner, bool zeroForOne, uint256 amount);
    /// @notice The limit and the expiry of a wait parked with either (emitted after its Waiting).
    event WaitTerms(PoolId indexed id, uint256 indexed number, uint160 limit, uint40 expiry);
    event TakenBack(PoolId indexed id, uint256 indexed number, address indexed owner, uint256 left, uint256 got);
    /// @notice URC-2 (the shape of OpenZeppelin uniswap-hooks' IHookEvents): a swap, or part of one, that the
    ///         hook filled itself from waiting swaps. The amounts are the swapper's; the fee went to the providers.
    event HookSwap(
        bytes32 indexed poolId,
        address indexed sender,
        int128 amount0,
        int128 amount1,
        uint128 hookLPfeeAmount0,
        uint128 hookLPfeeAmount1
    );
    /// @notice Matching against waiting swaps failed; the swap went on against the pool alone.
    event MatchSkipped(PoolId indexed id, bytes4 reason);

    // ---- RECEIPTS ----
    /// @notice A swap named `payee` and `orderRef`: one receipt, with the swapper's whole delta (negative = paid in).
    event Receipt(
        bytes32 indexed receiptId,
        PoolId indexed id,
        address indexed payee,
        bytes32 orderRef,
        address payer,
        address sender,
        int128 amount0,
        int128 amount1
    );
    /// @notice Receipt data came and no receipt was written; the swap went through. 1 malformed, 2 the payee rule
    ///         said no, 3 already written.
    event ReceiptRefused(PoolId indexed id, address indexed sender, uint8 reason);
    /// @notice The receipt settings at OPEN do not hang together.
    error BadReceipts();

    // ---- SWITCH ----
    /// @notice `owner` left pool `from` and joined pool `to` in one go; `back0` and `back1` came back to them.
    event Switched(PoolId indexed from, PoolId indexed to, address indexed owner, uint256 back0, uint256 back1);

    /// @notice SWITCH works between two pools of the same pair only.
    error NotSamePair();

    // ---- swap-fee share ----
    /// @notice A pool's swap-fee share list, set once at OPEN: `slice` bps of every fee, divided by `bps` (of the slice).
    event ShareSet(PoolId indexed id, uint16 slice, address[] to, uint16[] bps);
    /// @notice A collect credited `recipient` its part of the slice. Nothing was sent.
    event ShareCredited(PoolId indexed id, address indexed recipient, uint256 amount0, uint256 amount1);
    /// @notice `recipient` took what it was owed.
    event ShareClaimed(PoolId indexed id, address indexed recipient, uint256 amount0, uint256 amount1);

    // ---- standing orders ----
    /// @notice A provider's standing order ran: `shares` withdrawn, the keeper paid the tip.
    event OrderRun(
        PoolId indexed id, address indexed owner, bytes32 orderHash, uint8 kind, uint256 shares, uint256 tip0, uint256 tip1, address indexed keeper
    );
    /// @notice Every order `owner` signed before `epoch` is dead.
    event OrdersCancelled(address indexed owner, uint64 epoch);
    /// @notice The pool does not take standing orders, or OPEN was given a value other than 0 or 1.
    error StandingOff();
    /// @notice The order was cancelled, killed by a transfer, or already ran.
    error StaleOrder();
    /// @notice The tip is above 20 basis points.
    error TipTooHigh();
    /// @notice Chainlink's price has not crossed the trigger.
    error NotTriggered();

    // ---- strategy registry and plug-in ----
    /// @notice OPEN: the pool's registry does not list its curator (or is not a registry at all).
    error NotListed();
    /// @notice JOIN: the registry no longer lists the curator; the pool takes no new money. Exits are untouched.
    error CloseOnly();
    /// @notice OPEN: the plug-in has no code.
    error BadPlugin();
    /// @notice The caller sent too little gas for the plug-in's full allowance; send more and the action goes through.
    error PluginGas();
    /// @notice The plug-in reverted, ran out of its gas or tried to re-enter; the action went through without it.
    event PluginSkipped(PoolId indexed id, uint8 what);

    // ---- the gate ----
    /// @notice A LIST pool admitted an account (it may now hold new shares).
    event Admitted(PoolId indexed id, address indexed account);
    /// @notice OPEN: a gate kind above 2, or the fields that kind needs missing or extra. ADMIT: the pool has no LIST gate.
    error BadGate();
    /// @notice ADMIT: the proof does not show this account under the root, or holds a zero element.
    error BadProof();
    /// @notice JOIN: the account that would hold the shares is not let in by the pool's gate.
    error NotAllowed();
    /// @notice A gated or close-only pool takes liquidity only through JOIN.
    error OutsideLiquidity();
}
