// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {CurrencySettler} from "@openzeppelin/uniswap-hooks/src/utils/CurrencySettler.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {IERC6909} from "@openzeppelin/contracts/interfaces/IERC6909.sol";
import {ERC6909TokenSupply} from "@openzeppelin/contracts/token/ERC6909/extensions/ERC6909TokenSupply.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {ICredential} from "./interfaces/ICredential.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";
import {CuratorMath} from "./CuratorMath.sol";
import {Access0x1Plugins} from "./Access0x1Plugins.sol";
import {IAccess0x1Plugin} from "./IAccess0x1Plugin.sol";
import {Access0x1Compass} from "./Access0x1Compass.sol";
import {Access0x1Intents} from "./Access0x1Intents.sol";
import {Access0x1Modes} from "./Access0x1Modes.sol";
import {ExactRead} from "./ExactRead.sol";

/// @title Access0x1V4Hook
/// @notice Curated liquidity inside the pool. Many LPs hold ERC-6909 shares of one range the hook owns. A curator steers
///         that range, but only inside hard limits the hook enforces around a price no swap can move; the curator's record
///         is on chain; its pay is a performance fee above a high-water mark, vesting, and clawed back if the gain goes
///         away; and an LP's exit is never blocked.
/// @dev Two modes, one source, chosen once at deploy (`cow`, immutable):
///      - routed, permissions 0x28C0 (0x2880 plus afterSwap): every swap trades with the pool alone, and nothing a
///        swapper sends changes anything, so Uniswap's routing can send any swap here. Anyone may place a one-tick
///        limit order, which is liquidity in the pool until a swap carries the price past it, and is then taken out
///        whole in afterSwap (Access0x1Limits, after Cyfrin's LimitOrder). No delta is ever returned.
///      - CoW, permissions 0x2888 (0x2880 plus beforeSwapReturnDelta): a swap may ask to WAIT, and every later swap the
///        other way is filled first from what waits, at the pool's own price for half its LP fee, donated to the range
///        (Access0x1CoW). Each mode's library never runs in the other mode, and each mode's bit is unset in the other.
///      The callbacks:
///      - beforeInitialize: only this hook opens its pools (openPool fixes each pool's rules first).
///      - beforeAddLiquidity: outside liquidity (an Arrakis vault, a router) obeys the pool's credential gate and
///        close-only. The hook's own adds never reach it (v4 skips a hook's callbacks for its own calls).
///      - beforeSwap: at the first swap of a block, re-centre by the rule on Chainlink's price (never the pool's); in CoW
///        mode, then match and hold.
///      - afterSwap, routed mode only: fill the limit orders the swap carried the price past. It is reached through the
///        fallback (the hook carries no afterSwap function of its own, a byte budget): the word the fallback returns
///        starts with afterSwap's selector, which is all the PoolManager reads when no delta may be returned.
///      No remove callbacks, so nothing the hook does can block an exit, and none of the three flags Arrakis's UniV4
///      module refuses (after-add, before-remove, after-remove) is set; this is read from that module's source and not
///      yet tested against it. Static LP fee.
///      v4 calls only the callbacks an address flags. The hook has three callback functions; afterSwap and the order
///      calls (IAccess0x1Book: order in CoW mode; place, cancel, take in the routed mode) go through the fallback to the
///      mode's library, which refuses any call it does not know and any native ETH except with place.
///      One contract holds all state. Five linked libraries carry code only, to keep it under 24,576 bytes, and run on
///      this contract's storage by DELEGATECALL: Access0x1Compass (where the range goes), Access0x1Intents (curators'
///      signatures), Access0x1CoW (waiting orders) and Access0x1Limits (limit orders), each in its own ERC-7201 slot,
///      and Access0x1Plugins (telling a pool's plug-in, with exactly 100,000 gas). None has state of its own, an owner
///      or a way to change.
contract Access0x1V4Hook is ERC6909TokenSupply, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencySettler for Currency;

    // ── constants ────────────────────────────────────────────────────────────────────────────

    /// @notice Shares locked forever at a pool's first deposit, so the first depositor cannot inflate the share price.
    uint256 public constant MIN_SHARES = 1000;
    address internal constant DEAD = address(0xdead);
    /// @notice The highest performance fee a pool may open with: 20% of the gain above the high-water mark.
    uint16 public constant MAX_FEE_BPS = 2000;
    /// @notice Gas a credential registry may use; past it the address counts as not credentialed.
    uint256 public constant CREDENTIAL_GAS = 60_000;
    /// @notice The capacity grows by this many times the fees the pool has really earned.
    uint256 public constant CAPACITY_GROWTH = 10;
    /// @notice Moves of the value/hold ratio smaller than this (one part per million) earn no fee and claw nothing back.
    ///         Rounding moves the ratio by about 1e-18 on every deposit and withdrawal; without a dead band a clawback
    ///         would answer that noise, burn fee shares, and pay whoever splits an exit into many small ones.
    uint256 public constant RATIO_DEADBAND = 1e12;
    /// @dev Wei of each token a migration keeps back when it sizes its purchase: the holdings are rounded down while
    ///      the payment rounds the range's part up and the idle part up, so the cost can exceed the exact value by 3 wei.
    uint256 internal constant SIZING_SLACK = 3;
    // A four-byte string literal, left-aligned in bytes32: nothing is cut.
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant SALT = bytes32("A0X1");

    // ── types ────────────────────────────────────────────────────────────────────────────────

    /// @notice A pool's money rules, fixed at openPool and never changed after. Where the range may go is the
    ///         pool's Access0x1Compass.Bounds, fixed at the same moment.
    struct Rules {
        address curator; // signs intents (an EOA or a Safe through ERC-1271) and earns the fee
        address credential; // 0 = no LP gate; swaps are never gated
        bytes32 credentialId;
        uint24 minMove; // a re-centre must move an edge by at least this many ticks
        uint16 feeBps; // performance fee, <= MAX_FEE_BPS
        uint32 vestPeriod; // seconds over which fee shares vest
        uint128 capStart; // capacity in token1 value at the centre price
        uint128 capMax;
        address plugin; // its own word. 0 = none; told what LPs did, after, with capped gas, never able to block (IAccess0x1Plugin)
    }

    /// @notice A pool's live state, 12 storage slots. The first holds everything a swap reads and a move writes (the
    ///         range, the two block marks and the move counters, 30 bytes), so a re-centre writes no slot of its own for
    ///         its counters (measured: 6,792 gas less on a later move, 23,892 on the first; test/Gas.t.sol).
    struct State {
        int24 lower; // the managed range
        int24 upper;
        uint64 lastObserved; // block of the last observation of the settled tick
        uint64 lastMoved; // block of the last move
        uint32 moves; // record: range moves (rule and intent)
        uint32 intentMoves;
        uint128 idle0; // tokens not in the range, held as ERC-6909 claims on the PoolManager
        uint128 idle1;
        uint256 hold0; // what the LPs' basket would be if they had just held it (scaled with shares)
        uint256 hold1;
        uint256 hwm; // high-water mark of value / hold, 1e18 = 1.0
        uint256 unvested; // fee shares held by this hook for the curator, not yet vested
        uint256 clawBase; // the high-water mark before the last fee
        uint256 clawLevel; // the ratio at the last fee
        uint64 vestFrom; // linear vesting of `unvested` from vestFrom to vestUntil
        uint64 vestUntil;
        uint256 fees0; // record: fees the range has earned, ever
        uint256 fees1;
        uint256 feesValue; // the same in token1 value at the Chainlink price when collected (0 added while it is stale)
    }

    enum Action {
        Deposit,
        Withdraw,
        Intent,
        Checkpoint,
        Migrate,
        Order
    }

    // ── storage ──────────────────────────────────────────────────────────────────────────────

    IPoolManager public immutable poolManager;

    /// @notice Where every pool's price comes from: Chainlink, through an adapter. It is the only price the hook uses;
    ///         the pool's own price never values, centres or charges anything (its tick is handed to a strategy as information only, and the answer is clamped to the bounds).
    IReferencePrice public immutable referencePrice;

    mapping(PoolId => Rules) internal _rules;
    mapping(PoolId => State) internal _state;
    /// @dev Where the range may go and what the pool has seen; read and written only through Access0x1Compass.
    mapping(PoolId => Access0x1Compass.Bounds) internal _bounds;
    mapping(PoolId => Access0x1Compass.Seen) internal _seen;
    /// @dev The nonce the next signed intent for a pool must carry; used up only through Access0x1Intents.
    mapping(PoolId => uint256) internal _nonces;

    // ── events ───────────────────────────────────────────────────────────────────────────────

    event PoolOpened(PoolId indexed id, address indexed curator, address strategy);
    event Deposited(PoolId indexed id, address indexed owner, uint256 shares, uint256 amount0, uint256 amount1);
    event Withdrawn(PoolId indexed id, address indexed owner, uint256 shares, uint256 amount0, uint256 amount1);
    event Moved(PoolId indexed id, int24 lower, int24 upper, bool byIntent);
    event FeesCollected(PoolId indexed id, uint256 amount0, uint256 amount1);
    event PerformanceFee(PoolId indexed id, uint256 shares, uint256 ratio);
    event Clawback(PoolId indexed id, uint256 shares, uint256 ratio);
    event Vested(PoolId indexed id, address indexed curator, uint256 shares);
    event Migrated(PoolId indexed from, PoolId indexed to, address indexed owner, uint256 sharesIn, uint256 sharesOut);

    // ── errors ───────────────────────────────────────────────────────────────────────────────

    error NotPoolManager();
    error NotThisHook();
    error NotInitializer();
    error NotSelf();
    error NotCurator();
    error BadRules();
    error DynamicFeeNotSupported();
    error UnknownPool();
    error CloseOnly();
    error NotCredentialed();
    error TooFewShares();
    error CapacityReached(uint256 value, uint256 cap);
    error Slippage();
    error OutOfBounds();
    error AlreadyMovedThisBlock();
    error NotSamePair();
    error EthRefundFailed();
    error NoPrice();

    /// @dev Reverts unless this contract's address carries exactly the flags getHookPermissions declares: 0x28C0 in the
    ///      routed mode, 0x2888 in CoW mode. A CoW build at a routed address, or the reverse, never deploys.
    constructor(IPoolManager manager_, IReferencePrice referencePrice_) {
        if (address(referencePrice_) == address(0)) revert NoPrice();
        poolManager = manager_;
        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
        referencePrice = referencePrice_;
    }

    /// @notice What: the callbacks this hook declares: beforeInitialize, beforeAddLiquidity, beforeSwap (0x2880); then
    ///         afterSwap in the routed mode (0x28C0), or in CoW mode the right to return a swap delta from beforeSwap
    ///         (0x2888).
    function getHookPermissions() public pure returns (Hooks.Permissions memory p) {
        p.beforeInitialize = true;
        p.beforeAddLiquidity = true;
        p.beforeSwap = true;
        p.beforeSwapReturnDelta = true;
        p.afterSwap = true;
    }

    receive() external payable {}

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    // ── opening a pool ───────────────────────────────────────────────────────────────────────

    /// @notice What: opens a pool on this hook with its rules, fixed for ever (the curator only), at the live Chainlink
    ///         price. Reverts NoPrice when the price is stale or missing.
    /// @dev Why: an LP must know before depositing exactly what the curator may do; nothing here can change later. No one
    ///      chooses the opening price, so no pool opens away from the market.
    ///      How: checks the rules, stores them, reads the price, initializes the pool (beforeInitialize refuses anyone but
    ///      this hook), and places the first range around that price.
    function openPool(PoolKey calldata key, Rules calldata poolRules, Access0x1Compass.Bounds calldata bounds)
        external
        returns (PoolId id)
    {
        return _open(key, poolRules, bounds, false);
    }

    /// @notice What: opens a CoW pool: the same as openPool, but the pool runs in CoW mode (waiting orders) instead of the
    ///         routed mode (limit orders). The mode is fixed here for the life of the pool.
    function openPoolCow(PoolKey calldata key, Rules calldata poolRules, Access0x1Compass.Bounds calldata bounds)
        external
        returns (PoolId id)
    {
        return _open(key, poolRules, bounds, true);
    }

    function _open(PoolKey calldata key, Rules calldata poolRules, Access0x1Compass.Bounds calldata bounds, bool cow)
        internal
        returns (PoolId id)
    {
        if (address(key.hooks) != address(this)) revert NotThisHook();
        if (LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeNotSupported();
        if (msg.sender != poolRules.curator) revert NotCurator();
        if (
            poolRules.curator == address(0) || poolRules.feeBps > MAX_FEE_BPS || poolRules.capStart == 0
                || poolRules.capStart > poolRules.capMax
                || (poolRules.plugin != address(0) && poolRules.plugin.code.length == 0)
        ) revert BadRules();
        id = key.toId();
        _rules[id] = poolRules;
        if (cow) Access0x1Modes.set(id, true);
        (uint160 sqrtP, int24 tick) = Access0x1Compass.open(
            _bounds[id], _seen[id], bounds, key.currency0, key.currency1, key.tickSpacing, referencePrice
        );
        // The opening tick is already known: it is Chainlink's.
        // forge-lint: disable-next-line(unused-return)
        poolManager.initialize(key, sqrtP);

        State storage s = _state[id];
        // Block numbers and times fit uint64 for billions of years.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.lastObserved = uint64(block.number);
        (s.lower, s.upper) = Access0x1Compass.ruleRange(_bounds[id], _seen[id], id, tick, tick);
        emit PoolOpened(id, poolRules.curator, bounds.strategy);
    }

    // ── hook callbacks ───────────────────────────────────────────────────────────────────────

    /// @dev Only openPool may initialize a pool on this hook, so every pool has its rules before it exists.
    function beforeInitialize(address sender, PoolKey calldata, uint160)
        external
        view
        onlyPoolManager
        returns (bytes4)
    {
        if (sender != address(this)) revert NotInitializer();
        return IHooks.beforeInitialize.selector;
    }

    /// @dev Outside liquidity (not the hook's own: v4 never calls a hook for its own adds) obeys the gate and close-only.
    function beforeAddLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata, bytes calldata)
        external
        view
        onlyPoolManager
        returns (bytes4)
    {
        _admit(key.toId(), sender);
        return IHooks.beforeAddLiquidity.selector;
    }

    /// @dev At the first swap of each block, before it trades: re-centre on the Chainlink price by the rule. Nothing a
    ///      swap does moves the range; only Chainlink does. The re-centre runs as a self-call inside try/catch, so whatever
    ///      happens in it (a stale price, a bad strategy), the swap goes through. In CoW mode the swap then meets what
    ///      waits (Access0x1CoW.onSwap), which reverts only a swap that asked to wait in a malformed way.
    function beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId id = key.toId();
        State storage s = _state[id];
        if (s.lastObserved != block.number) {
            // Block numbers and times fit uint64 for billions of years.
            // forge-lint: disable-next-line(unsafe-typecast)
            s.lastObserved = uint64(block.number);
            if (s.lastMoved != block.number) {
                try this.recentre(key) {} catch {}
            }
        }
        BeforeSwapDelta delta = _orders();
        return (IHooks.beforeSwap.selector, delta, 0);
    }

    /// @notice What: the rule re-centre. Only this hook may call it, from beforeSwap.
    function recentre(PoolKey calldata key) external {
        if (msg.sender != address(this)) revert NotSelf();
        PoolId id = key.toId();
        State storage s = _state[id];
        (bool ok, uint160 sqrtP, int24 tick) = _price(id);
        if (!ok) return;
        Access0x1Compass.observe(_seen[id], tick);
        (int24 lower, int24 upper) = Access0x1Compass.ruleRange(_bounds[id], _seen[id], id, tick, _spot(id));
        uint24 minMove = _rules[id].minMove;
        if (CuratorMath.gap(lower, s.lower) < minMove && CuratorMath.gap(upper, s.upper) < minMove) return;
        _collect(key, s, sqrtP);
        _move(key, s, lower, upper);
        emit Moved(id, lower, upper, false);
    }

    // ── LP actions ───────────────────────────────────────────────────────────────────────────

    /// @notice What: buy `shares` of the pool, paying at most max0 and max1. Approve this hook for each ERC-20 first;
    ///         for native ETH send it with the call (the rest is refunded).
    /// @dev The first deposit sets the share unit: `shares` liquidity, of which MIN_SHARES are locked for ever.
    function deposit(PoolKey calldata key, uint256 shares, uint256 max0, uint256 max1)
        external
        payable
        returns (uint256 amount0, uint256 amount1)
    {
        (amount0, amount1) = abi.decode(
            poolManager.unlock(abi.encode(Action.Deposit, key, abi.encode(msg.sender, shares, max0, max1))),
            (uint256, uint256)
        );
        _refundEth();
        PoolId id = key.toId();
        _tell(id, abi.encodeCall(IAccess0x1Plugin.onDeposit, (id, msg.sender, shares, amount0, amount1)));
    }

    /// @notice What: sell `shares` for their part of the range and of the idle tokens, in kind, to `to`.
    /// @dev Never blocked: no pause, no fee, no gate, works in every state of the pool and of the curator.
    function withdraw(PoolKey calldata key, uint256 shares, uint256 min0, uint256 min1, address to)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        (amount0, amount1) = abi.decode(
            poolManager.unlock(abi.encode(Action.Withdraw, key, abi.encode(msg.sender, shares, min0, min1, to))),
            (uint256, uint256)
        );
        PoolId id = key.toId();
        _tell(id, abi.encodeCall(IAccess0x1Plugin.onWithdraw, (id, msg.sender, shares, amount0, amount1)));
    }

    /// @notice What: move `shares` of pool `from` into pool `to` (same pair) in one call: this is how an LP fires a
    ///         curator. Nothing reaches the wallet in between; what `to` cannot take is paid back to the caller.
    function migrate(PoolKey calldata from, PoolKey calldata to, uint256 shares, uint256 minSharesOut)
        external
        returns (uint256 sharesOut)
    {
        if (
            Currency.unwrap(from.currency0) != Currency.unwrap(to.currency0)
                || Currency.unwrap(from.currency1) != Currency.unwrap(to.currency1)
        ) revert NotSamePair();
        sharesOut = abi.decode(
            poolManager.unlock(abi.encode(Action.Migrate, from, abi.encode(to, msg.sender, shares, minSharesOut))),
            (uint256)
        );
        (PoolId a, PoolId b) = (from.toId(), to.toId());
        bytes memory told = abi.encodeCall(IAccess0x1Plugin.onMigrate, (a, b, msg.sender, shares, sharesOut));
        _tell(a, told);
        if (_rules[b].plugin != _rules[a].plugin) _tell(b, told);
    }

    /// @notice What: crystallise the pool's performance fee, clawback and vesting now. Anyone may call it.
    function checkpoint(PoolKey calldata key) external {
        // A checkpoint returns nothing.
        // forge-lint: disable-next-line(unused-return)
        poolManager.unlock(abi.encode(Action.Checkpoint, key, ""));
    }

    // ── curator: signed intents ──────────────────────────────────────────────────────────────

    /// @notice What: move the range to [tickLower, tickUpper) as the pool's curator signed (EIP-712 for this hook,
    ///         signed by the curator's own key, or approved by a contract curator such as a Safe under ERC-1271; one nonce
    ///         per pool; a deadline). Anyone may submit a signed intent.
    /// @dev It runs in its own call, never inside a trader's swap (the PoolManager refuses to unlock twice), and the range
    ///      is held to the same bounds as the rule (CuratorMath.inBounds) after the signature passes.
    function execute(PoolKey calldata key, int24 tickLower, int24 tickUpper, uint256 deadline, bytes calldata sig)
        external
    {
        PoolId id = key.toId();
        address curator = _rules[id].curator;
        if (curator == address(0)) revert UnknownPool();
        Access0x1Intents.verify(_nonces, id, curator, tickLower, tickUpper, deadline, sig);
        // A move returns nothing; its result is the Moved event.
        // forge-lint: disable-next-line(unused-return)
        poolManager.unlock(abi.encode(Action.Intent, key, abi.encode(tickLower, tickUpper)));
    }

    // ── orders: CoW mode's waits, the routed mode's limit orders ─────────────────────────────

    /// @dev The one call into the mode's order library (a byte budget): Access0x1CoW in CoW mode, Access0x1Limits in the
    ///      routed mode. The library reads which part to run (beforeSwap, afterSwap, unlockCallback, or an order call of
    ///      IAccess0x1Book) from this call's own calldata, passed on whole.
    function _orders() internal returns (BeforeSwapDelta) {
        return Access0x1Modes.run(poolManager, msg.data, uint8(Action.Order));
    }

    /// @notice What: every call the hook has no function for goes to the mode's order library: afterSwap from the
    ///         PoolManager in the routed mode, and the order calls of IAccess0x1Book. The library refuses anything else.
    ///         Returns the library's word as it stands (for afterSwap, the selector the PoolManager checks).
    fallback(bytes calldata) external payable returns (bytes memory) {
        return abi.encode(_orders());
    }

    // ── the PoolManager callback ─────────────────────────────────────────────────────────────

    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        (Action action, PoolKey memory key, bytes memory args) = abi.decode(data, (Action, PoolKey, bytes));
        if (action == Action.Deposit) {
            (address payer, uint256 shares, uint256 max0, uint256 max1) =
                abi.decode(args, (address, uint256, uint256, uint256));
            (uint256 a0, uint256 a1) = _deposit(key, payer, shares, false);
            if (a0 > max0 || a1 > max1) revert Slippage();
            return abi.encode(a0, a1);
        }
        if (action == Action.Withdraw) {
            (address owner, uint256 shares, uint256 min0, uint256 min1, address to) =
                abi.decode(args, (address, uint256, uint256, uint256, address));
            (uint256 a0, uint256 a1) = _withdraw(key, owner, shares);
            if (a0 < min0 || a1 < min1) revert Slippage();
            key.currency0.take(poolManager, to, a0, false);
            key.currency1.take(poolManager, to, a1, false);
            return abi.encode(a0, a1);
        }
        if (action == Action.Intent) {
            (int24 lower, int24 upper) = abi.decode(args, (int24, int24));
            _intent(key, lower, upper);
            return "";
        }
        if (action == Action.Checkpoint) {
            PoolId id = key.toId();
            State storage s = _known(id);
            uint160 sqrtP = _livePrice(id);
            _collect(key, s, sqrtP);
            _checkpoint(id, s, sqrtP);
            return "";
        }
        if (action == Action.Order) {
            _orders();
            return "";
        }
        return abi.encode(_migrate(key, args));
    }

    // ── internals: LP accounting ─────────────────────────────────────────────────────────────

    /// @dev Adds `shares` worth of the range and of the idle tokens, pro rata, rounding against the depositor. Pays from
    ///      `payer` (or, when `fromDelta`, from the hook's open credit in this unlock: migration).
    function _deposit(PoolKey memory key, address owner, uint256 shares, bool fromDelta)
        internal
        returns (uint256 pay0, uint256 pay1)
    {
        PoolId id = key.toId();
        State storage s = _known(id);
        _admit(id, owner);
        uint160 sqrtP = _livePrice(id);
        _collect(key, s, sqrtP);
        uint256 before = _checkpoint(id, s, sqrtP);

        uint256 supply = totalSupply(_shareId(id));
        (pay0, pay1) = _fill(key, s, owner, shares, supply, fromDelta);
        _mintShares(id, s, owner, shares, supply, pay0, pay1);
        (uint256 v, uint256 cap) = _valueAndCap(id, s, sqrtP);
        if (v > cap) revert CapacityReached(v, cap);
        _carryMarks(id, s, sqrtP, before);
        emit Deposited(id, owner, shares, pay0, pay1);
    }

    /// @dev Carries the high-water mark and the clawback marks across a deposit or an exit. Money moves at the pool's
    ///      own ratio, so any change in value / hold across it is rounding (v4 rounds what it takes up, the basket is
    ///      scaled down). It is large only while the basket is tiny, and the next checkpoint would read it as a gain and
    ///      pay the curator a fee out of the depositor. The marks move with the ratio, so rounding never becomes a fee
    ///      or a clawback.
    function _carryMarks(PoolId id, State storage s, uint160 sqrtP, uint256 before) internal {
        uint256 now_ = _ratio(id, s, sqrtP);
        if (now_ == 0) return;
        if (before == 0) {
            // The pool held too little to be valued (rounding left it at zero), so its old mark means nothing: a mark
            // below the ratio it comes back at would be paid out as a gain. Raising a mark never charges anyone.
            if (s.hwm != 0 && now_ > s.hwm) s.hwm = now_;
            return;
        }
        s.hwm = FullMath.mulDiv(s.hwm, now_, before);
        s.clawBase = FullMath.mulDiv(s.clawBase, now_, before);
        s.clawLevel = FullMath.mulDiv(s.clawLevel, now_, before);
    }

    /// @dev Adds the liquidity and the idle part `shares` stand for, collects the payment, and returns what was paid.
    function _fill(PoolKey memory key, State storage s, address payer, uint256 shares, uint256 supply, bool fromDelta)
        internal
        returns (uint256 pay0, uint256 pay1)
    {
        (uint256 dL, uint256 in0, uint256 in1) = _plan(key.toId(), s, shares, supply);
        (pay0, pay1) = _addRange(key, s, dL);
        pay0 += in0;
        pay1 += in1;
        if (!fromDelta) {
            key.currency0.settle(poolManager, key.currency0.isAddressZero() ? address(this) : payer, pay0, false);
            key.currency1.settle(poolManager, payer, pay1, false);
        }
        // The idle part becomes claims, like the rest of the pool's idle tokens.
        _toIdle(key.currency0, in0);
        _toIdle(key.currency1, in1);
        s.idle0 += SafeCast.toUint128(in0);
        s.idle1 += SafeCast.toUint128(in1);
    }

    /// @dev Close-only pools take no new money; a gated pool takes it only from credential holders.
    function _admit(PoolId id, address owner) internal view {
        if (Access0x1Compass.closeOnly(_bounds[id])) revert CloseOnly();
        Rules storage r = _rules[id];
        if (r.credential != address(0) && !_credentialed(r, owner)) revert NotCredentialed();
    }

    /// @dev How much liquidity and idle `shares` stand for: liquidity rounded down, idle rounded up (both favour the pool).
    function _plan(PoolId id, State storage s, uint256 shares, uint256 supply)
        internal
        view
        returns (uint256 dL, uint256 in0, uint256 in1)
    {
        if (supply == 0) {
            if (shares <= MIN_SHARES) revert TooFewShares();
            return (shares, 0, 0);
        }
        dL = FullMath.mulDiv(shares, _liquidity(id, s), supply);
        in0 = FullMath.mulDivRoundingUp(shares, s.idle0, supply);
        in1 = FullMath.mulDivRoundingUp(shares, s.idle1, supply);
    }

    /// @dev Adds dL to the managed range; returns what it owes (v4 rounds it up).
    function _addRange(PoolKey memory key, State storage s, uint256 dL) internal returns (uint256 owe0, uint256 owe1) {
        if (dL == 0) return (0, 0);
        BalanceDelta d = _modify(key, s.lower, s.upper, SafeCast.toInt256(dL));
        owe0 = SafeCast.toUint128(-d.amount0());
        owe1 = SafeCast.toUint128(-d.amount1());
    }

    /// @dev The hold basket grows with the shares (so new money never moves the value/hold ratio); the first deposit
    ///      sets it and locks MIN_SHARES for ever.
    function _mintShares(
        PoolId id,
        State storage s,
        address owner,
        uint256 shares,
        uint256 supply,
        uint256 pay0,
        uint256 pay1
    ) internal {
        uint256 sid = _shareId(id);
        if (supply == 0) {
            s.hold0 = pay0;
            s.hold1 = pay1;
            _mint(DEAD, sid, MIN_SHARES);
            _mint(owner, sid, shares - MIN_SHARES);
        } else {
            s.hold0 += FullMath.mulDiv(s.hold0, shares, supply);
            s.hold1 += FullMath.mulDiv(s.hold1, shares, supply);
            _mint(owner, sid, shares);
        }
    }

    /// @dev Burns `shares` and frees their part of the range and of the idle tokens, rounding against the leaver. The
    ///      amounts are left as the hook's open credit in this unlock; the caller takes or reinvests them.
    function _withdraw(PoolKey memory key, address owner, uint256 shares)
        internal
        returns (uint256 out0, uint256 out1)
    {
        PoolId id = key.toId();
        State storage s = _known(id);
        // An exit never waits for the price: with a stale price the fees are still collected (the leaver gets their
        // part) but nothing is valued, so no performance fee, clawback or vesting runs until the price is live again.
        (bool live, uint160 sqrtP,) = _price(id);
        _collect(key, s, live ? sqrtP : 0);
        uint256 before = live ? _checkpoint(id, s, sqrtP) : 0;
        uint256 supply = totalSupply(_shareId(id));
        _burn(owner, _shareId(id), shares);

        (out0, out1) = _free(key, s, shares, supply);
        s.hold0 -= FullMath.mulDiv(s.hold0, shares, supply);
        s.hold1 -= FullMath.mulDiv(s.hold1, shares, supply);
        if (live) _carryMarks(id, s, sqrtP, before);
        emit Withdrawn(id, owner, shares, out0, out1);
    }

    /// @dev Takes `shares`/`supply` of the range and of the idle claims out, rounded down, as the hook's open credit.
    function _free(PoolKey memory key, State storage s, uint256 shares, uint256 supply)
        internal
        returns (uint256 out0, uint256 out1)
    {
        uint256 dL = FullMath.mulDiv(shares, _liquidity(key.toId(), s), supply);
        if (dL > 0) {
            BalanceDelta d = _modify(key, s.lower, s.upper, -SafeCast.toInt256(dL));
            out0 = SafeCast.toUint128(d.amount0());
            out1 = SafeCast.toUint128(d.amount1());
        }
        uint256 idle0 = FullMath.mulDiv(shares, s.idle0, supply);
        uint256 idle1 = FullMath.mulDiv(shares, s.idle1, supply);
        _fromIdle(key.currency0, idle0);
        _fromIdle(key.currency1, idle1);
        s.idle0 -= SafeCast.toUint128(idle0);
        s.idle1 -= SafeCast.toUint128(idle1);
        out0 += idle0;
        out1 += idle1;
    }

    /// @dev Withdraw from one pool and deposit the proceeds into another in the same unlock. The target takes as many
    ///      shares as the proceeds buy; the rest is paid to the owner.
    function _migrate(PoolKey memory from, bytes memory args) internal returns (uint256 sharesOut) {
        (PoolKey memory to, address owner, uint256 shares, uint256 minOut) =
            abi.decode(args, (PoolKey, address, uint256, uint256));
        (uint256 got0, uint256 got1) = _withdraw(from, owner, shares);
        sharesOut = _sharesFor(to, got0, got1);
        if (sharesOut < minOut || sharesOut == 0) revert Slippage();
        (uint256 used0, uint256 used1) = _deposit(to, owner, sharesOut, true);
        // The purchase was sized on the target after its fees and fee shares were settled, so it fits; if rounding ever
        // made it cost more than the withdrawal paid, refuse by name. The rest goes back to the owner.
        if (used0 > got0 || used1 > got1) revert Slippage();
        to.currency0.take(poolManager, owner, got0 - used0, false);
        to.currency1.take(poolManager, owner, got1 - used1, false);
        emit Migrated(from.toId(), to.toId(), owner, shares, sharesOut);
    }

    /// @dev The most shares of `key` that got0/got1 can pay for. The target's fees are collected and its checkpoint run
    ///      first, as a deposit would: both change what a share costs. The margin covers the three roundings between
    ///      the holdings read here and the payment (the holdings round down, the range's payment up, the idle part up),
    ///      so the purchase never costs more than the withdrawal paid.
    function _sharesFor(PoolKey memory key, uint256 got0, uint256 got1) internal returns (uint256) {
        PoolId id = key.toId();
        State storage s = _state[id];
        if (totalSupply(_shareId(id)) == 0) return 0;
        uint160 live = _livePrice(id);
        _collect(key, s, live);
        _checkpoint(id, s, live);
        uint256 supply = totalSupply(_shareId(id));
        (uint160 sqrtP,,,) = poolManager.getSlot0(id);
        (uint256 t0, uint256 t1) = _holdings(id, s, sqrtP);
        t0 += 1;
        t1 += 1;
        uint256 by0 = FullMath.mulDiv(got0 > SIZING_SLACK ? got0 - SIZING_SLACK : 0, supply, t0);
        uint256 by1 = FullMath.mulDiv(got1 > SIZING_SLACK ? got1 - SIZING_SLACK : 0, supply, t1);
        uint256 n = by0 < by1 ? by0 : by1;
        return n > 1 ? n - 1 : 0;
    }

    // ── internals: the range ─────────────────────────────────────────────────────────────────

    function _intent(PoolKey memory key, int24 lower, int24 upper) internal {
        PoolId id = key.toId();
        State storage s = _known(id);
        if (s.lastMoved == block.number) revert AlreadyMovedThisBlock();
        (bool live, uint160 sqrtP, int24 tick) = _price(id);
        if (!live) revert NoPrice();
        if (!Access0x1Compass.allows(_bounds[id], _seen[id], tick, lower, upper)) revert OutOfBounds();
        _collect(key, s, sqrtP);
        _checkpoint(id, s, sqrtP);
        _move(key, s, lower, upper);
        s.intentMoves++;
        emit Moved(id, lower, upper, true);
    }

    /// @dev Takes the whole range out, puts it back at [lower, upper) with as much liquidity as the tokens allow, and
    ///      keeps the rest idle as claims. Settles the hook's own delta to zero.
    function _move(PoolKey memory key, State storage s, int24 lower, int24 upper) internal {
        PoolId id = key.toId();
        uint128 liq = _liquidity(id, s);
        uint256 have0 = s.idle0;
        uint256 have1 = s.idle1;
        if (liq > 0) {
            BalanceDelta d = _modify(key, s.lower, s.upper, -int256(uint256(liq)));
            have0 += SafeCast.toUint128(d.amount0());
            have1 += SafeCast.toUint128(d.amount1());
        }
        (uint160 sqrtP,,,) = poolManager.getSlot0(id);
        // One wei short of everything, so v4's rounding up of what a new position owes can never ask for more.
        uint128 newL = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP,
            TickMath.getSqrtPriceAtTick(lower),
            TickMath.getSqrtPriceAtTick(upper),
            have0 > 0 ? have0 - 1 : 0,
            have1 > 0 ? have1 - 1 : 0
        );
        uint256 used0 = 0;
        uint256 used1 = 0;
        if (newL > 0) {
            BalanceDelta d = _modify(key, lower, upper, int256(uint256(newL)));
            used0 = SafeCast.toUint128(-d.amount0());
            used1 = SafeCast.toUint128(-d.amount1());
        }
        // The hook's delta is now (have - idle - used) per currency: settle it against its claims.
        _settleIdle(key.currency0, have0 - s.idle0, used0);
        _settleIdle(key.currency1, have1 - s.idle1, used1);
        s.idle0 = SafeCast.toUint128(have0 - used0);
        s.idle1 = SafeCast.toUint128(have1 - used1);
        s.lower = lower;
        s.upper = upper;
        // Block numbers and times fit uint64 for billions of years.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.lastMoved = uint64(block.number);
        s.moves++;
    }

    /// @dev The one place the hook changes its own position: always its range, always its salt, never hook data.
    function _modify(PoolKey memory key, int24 lower, int24 upper, int256 delta) internal returns (BalanceDelta d) {
        // The PoolManager is the trusted caller of every path here, and the fees it returns separately are already
        // inside d (callerDelta includes them), so the second value is not needed.
        // forge-lint: disable-next-item(reentrancy-no-eth, unused-return)
        (d,) = poolManager.modifyLiquidity(key, ModifyLiquidityParams(lower, upper, delta, SALT), "");
    }

    /// @dev Turn the hook's credit in `c` into ERC-6909 claims it holds (idle tokens).
    function _toIdle(Currency c, uint256 amount) internal {
        c.take(poolManager, address(this), amount, true);
    }

    /// @dev Pay the hook's debt in `c` by burning claims it holds (idle tokens).
    function _fromIdle(Currency c, uint256 amount) internal {
        c.settle(poolManager, address(this), amount, true);
    }

    /// @dev freed came out of the range as credit; used went into the new range as debt. Mint or burn the difference.
    function _settleIdle(Currency c, uint256 freed, uint256 used) internal {
        if (freed > used) _toIdle(c, freed - used);
        else if (used > freed) _fromIdle(c, used - freed);
    }

    /// @dev Collects the range's fees into idle claims (a zero liquidity change), and adds them to the record.
    /// @dev sqrtP 0 = no live price: the fees are collected but not valued.
    function _collect(PoolKey memory key, State storage s, uint160 sqrtP) internal {
        PoolId id = key.toId();
        if (_liquidity(id, s) == 0) return;
        BalanceDelta d = _modify(key, s.lower, s.upper, 0);
        uint256 f0 = SafeCast.toUint128(d.amount0());
        uint256 f1 = SafeCast.toUint128(d.amount1());
        if (f0 == 0 && f1 == 0) return;
        _toIdle(key.currency0, f0);
        _toIdle(key.currency1, f1);
        s.idle0 += SafeCast.toUint128(f0);
        s.idle1 += SafeCast.toUint128(f1);
        s.fees0 += f0;
        s.fees1 += f1;
        if (sqrtP != 0) s.feesValue += CuratorMath.value(f0, f1, sqrtP);
        emit FeesCollected(id, f0, f1);
    }

    // ── internals: fee, clawback, vesting, capacity ──────────────────────────────────────────

    /// @dev Clawback first (a gain that went away), then vesting, then a new fee if the ratio is above the high-water mark.
    function _checkpoint(PoolId id, State storage s, uint160 sqrtP) internal returns (uint256 ratio) {
        uint256 sid = _shareId(id);
        uint256 supply = totalSupply(sid);
        if (supply == 0) return 0;
        Rules storage r = _rules[id];
        ratio = _ratio(id, s, sqrtP);
        if (ratio == 0) return ratio;

        uint256 claw =
            ratio + RATIO_DEADBAND < s.clawLevel ? CuratorMath.clawback(s.unvested, ratio, s.clawBase, s.clawLevel) : 0;
        if (claw > 0) {
            s.unvested -= claw;
            // The claw is set by how far the ratio fell, not by how often anyone calls: the level comes down to the
            // ratio, so a second checkpoint at the same ratio burns nothing more, and two dips burn exactly what one
            // dip to the same ratio would.
            s.clawLevel = ratio;
            _burn(address(this), sid, claw);
            emit Clawback(id, claw, ratio);
        }
        if (s.unvested > 0) {
            uint256 release = block.timestamp >= s.vestUntil
                ? s.unvested
                : FullMath.mulDiv(s.unvested, block.timestamp - s.vestFrom, s.vestUntil - s.vestFrom);
            if (release > 0) {
                s.unvested -= release;
                _transfer(address(this), r.curator, sid, release);
                emit Vested(id, r.curator, release);
            }
            // Block numbers and times fit uint64 for billions of years.
            // forge-lint: disable-next-line(unsafe-typecast)
            s.vestFrom = uint64(block.timestamp);
        }
        if (s.hwm == 0) {
            s.hwm = ratio;
            return ratio;
        }
        if (ratio <= s.hwm + RATIO_DEADBAND) return ratio;
        uint256 fee = CuratorMath.feeShares(totalSupply(sid), ratio, s.hwm, r.feeBps);
        s.clawBase = s.hwm;
        s.clawLevel = ratio;
        s.hwm = ratio;
        if (fee > 0) {
            _mint(address(this), sid, fee);
            s.unvested += fee;
            // Block numbers and times fit uint64 for billions of years.
            // forge-lint: disable-next-line(unsafe-typecast)
            s.vestFrom = uint64(block.timestamp);
            // Block numbers and times fit uint64 for billions of years.
            // forge-lint: disable-next-line(unsafe-typecast)
            s.vestUntil = uint64(block.timestamp + r.vestPeriod);
            emit PerformanceFee(id, fee, ratio);
        }
    }

    /// @dev value / hold, both in token1 at the Chainlink price: 1e18 = the LPs have exactly what holding would give.
    function _ratio(PoolId id, State storage s, uint160 sqrtP) internal view returns (uint256) {
        uint256 hold = CuratorMath.value(s.hold0, s.hold1, sqrtP);
        if (hold == 0) return 0;
        return FullMath.mulDiv(_navValue(id, s, sqrtP), CuratorMath.ONE, hold);
    }

    function _navValue(PoolId id, State storage s, uint160 sqrtP) internal view returns (uint256) {
        (uint256 a0, uint256 a1) = _holdings(id, s, sqrtP);
        return CuratorMath.value(a0, a1, sqrtP);
    }

    /// @dev Everything the pool's LPs own at price sqrtP: the range's tokens plus the idle claims.
    function _holdings(PoolId id, State storage s, uint160 sqrtP) internal view returns (uint256 a0, uint256 a1) {
        (a0, a1) = Access0x1Compass.holdings(sqrtP, s.lower, s.upper, _liquidity(id, s));
        a0 += s.idle0;
        a1 += s.idle1;
    }

    function _valueAndCap(PoolId id, State storage s, uint160 sqrtP) internal view returns (uint256 v, uint256 cap) {
        Rules storage r = _rules[id];
        v = _navValue(id, s, sqrtP);
        uint256 grown = uint256(r.capStart) + CAPACITY_GROWTH * s.feesValue;
        cap = grown < r.capMax ? grown : r.capMax;
    }

    // ── internals: small reads ───────────────────────────────────────────────────────────────

    function _known(PoolId id) internal view returns (State storage s) {
        if (_rules[id].curator == address(0)) revert UnknownPool();
        s = _state[id];
    }

    function _liquidity(PoolId id, State storage s) internal view returns (uint128) {
        return
            poolManager.getPositionLiquidity(id, Position.calculatePositionKey(address(this), s.lower, s.upper, SALT));
    }

    function _spot(PoolId id) internal view returns (int24 tick) {
        (, tick,,) = poolManager.getSlot0(id);
    }

    function _shareId(PoolId id) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(id));
    }

    /// @dev The Chainlink price, live or not. It is the only price the hook values anything at, never the spot price.
    function _price(PoolId id) internal view returns (bool ok, uint160 sqrtP, int24 tick) {
        return Access0x1Compass.price(_bounds[id], _seen[id], referencePrice);
    }

    /// @dev The live Chainlink price, or revert NoPrice: nothing that values money runs on a stale price.
    function _livePrice(PoolId id) internal view returns (uint160 sqrtP) {
        bool ok;
        (ok, sqrtP,) = _price(id);
        if (!ok) revert NoPrice();
    }

    /// @dev A credential registry that reverts or answers badly counts as "no credential".
    function _credentialed(Rules storage r, address who) internal view returns (bool) {
        (bool ok, bytes memory ret) = ExactRead.call(
            r.credential, CREDENTIAL_GAS, abi.encodeCall(ICredential.hasValidCredential, (who, r.credentialId)), 32
        );
        return ok && abi.decode(ret, (uint256)) == 1;
    }

    /// @notice What: an ERC-6909 transfer of `amount` shares; the pool's plug-in is told after the shares moved.
    function transfer(address receiver, uint256 id, uint256 amount) public override(ERC6909, IERC6909) returns (bool) {
        // OpenZeppelin's transfer returns true or reverts.
        // forge-lint: disable-next-line(unused-return)
        super.transfer(receiver, id, amount);
        _toldMoved(id, msg.sender, receiver, amount);
        return true;
    }

    /// @notice What: an ERC-6909 transfer by an operator or an allowance; the pool's plug-in is told after.
    function transferFrom(address sender, address receiver, uint256 id, uint256 amount)
        public
        override(ERC6909, IERC6909)
        returns (bool)
    {
        // OpenZeppelin's transferFrom returns true or reverts.
        // forge-lint: disable-next-line(unused-return)
        super.transferFrom(sender, receiver, id, amount);
        _toldMoved(id, sender, receiver, amount);
        return true;
    }

    function _toldMoved(uint256 sid, address from, address to, uint256 amount) internal {
        PoolId id = PoolId.wrap(bytes32(sid));
        _tell(id, abi.encodeCall(IAccess0x1Plugin.onTransfer, (id, from, to, amount)));
    }

    /// @dev The pool's plug-in, if it has one, hears what an LP just did: after the lock, with capped gas, never able
    ///      to block (Access0x1Plugins).
    function _tell(PoolId id, bytes memory data) internal {
        address plugin = _rules[id].plugin;
        if (plugin != address(0)) Access0x1Plugins.tell(plugin, id, data);
    }

    function _refundEth() internal {
        // Only a caller who sent ETH is refunded: a stray wei sent to the hook never makes another caller's deposit revert.
        if (msg.value == 0) return;
        (bool ok,) = msg.sender.call{value: address(this).balance}("");
        if (!ok) revert EthRefundFailed();
    }

    // ── public reads ─────────────────────────────────────────────────────────────────────────

    /// @notice What: raw storage reads, as the PoolManager offers them. Access0x1V4Lens decodes the record from them, so
    ///         the hook carries no view code and stays under the contract size limit.
    function extsload(bytes32[] calldata slots) external view returns (bytes32[] memory values) {
        values = new bytes32[](slots.length);
        for (uint256 i; i < slots.length; i++) {
            bytes32 slot = slots[i];
            bytes32 v;
            assembly ("memory-safe") {
                v := sload(slot)
            }
            values[i] = v;
        }
    }
}
