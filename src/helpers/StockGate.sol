// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IReferencePrice, ISources} from "../interfaces/IReferencePrice.sol";
import {Mandate} from "../Mandate.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {StockDoor} from "./StockDoor.sol";

/// @notice The part of a Chainlink feed (its proxy) that StockGate reads.
interface IChainlinkFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
    function getRoundData(uint80 roundId)
        external
        view
        returns (uint80, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @notice The two reads StockGate makes on a Robinhood Chain stock token (its verified "Stock" code: ERC-8056).
interface IStockToken {
    /// @notice True while the issuer has paused the token's oracle for a corporate action (advisory).
    function oraclePaused() external view returns (bool);
    /// @notice When the last scheduled multiplier change applies, or applied (0: never scheduled).
    function effectiveAt() external view returns (uint256);
}

/// @title StockGate
/// @notice Robinhood Chain's one big contract for Mandate. Two jobs:
///         1. PRICE: the stock-token price kind. It is also the hook's list of sources on Robinhood
///            Chain: it approves itself and nothing else.
///         2. ENTER: a person joins a Mandate stock pool with ANY listed token in one call. The token goes through a
///            PINNED Uniswap v4 route to one of the pool's coins, the arrival must be at least the Chainlink price less
///            a fixed band, and StockDoor joins with it. The shares are minted straight to the person and everything
///            left goes back to the person in kind.
///         3. SWAP: one listed token for another through the same pinned routes, under the same Chainlink minimum.
/// @dev What it never does: hold anything after a call, sit on the exit path (a member leaves through the hook's own
///      `exit`, which needs no price and no helper), take a route the caller supplies, or let its owner remove or pause
///      anything, or change anything at once. The owner (a Safe) can ADD a coin or a route, which counts only after a
///      public wait, and can QUEUE A REPLACEMENT of a coin's feed or a pair's route, which anyone may apply only after
///      the replacement wait (the same wait, and never less than MIN_REPLACE_WAIT); the entry in place serves until
///      then. The hook's sources list is fixed when the hook is deployed and this contract IS that list, so a table
///      fixed at deploy would freeze the stock list, every feed and every route for ever.
///      Prices answer "no price" (a zero) instead of reverting wherever they can; the hook also treats a revert as no
///      price, and its caller checks the age (the OLDER of the two feeds) against the pool's maxAge. A stock coin also
///      has a print limit of its own, far under a day: a closed market's last print stops pricing within hours.
contract StockGate is IReferencePrice, ISources, IUnlockCallback {
    using SafeERC20 for IERC20;

    struct Coin {
        IChainlinkFeed feed;
        uint8 feedDecimals;
        uint8 tokenDecimals;
        bool stock; // answers oraclePaused() and effectiveAt(): read at every price
        uint40 activeAt; // added + wait
        uint32 maxPrint; // no price from a feed answer older than this many seconds (0: no limit of the gate's own)
    }

    struct Route {
        uint64 activeAt; // added + wait
        PoolKey[] hops;
    }

    /// @notice An EIP-2612 permit the person signed for exactly `amountIn` of the token paid in, to this contract.
    struct Permit {
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    /// @notice A stock token's read gets this much gas, and is made only when the full amount is there to give.
    uint256 public constant TOKEN_READ_GAS = 40_000;
    uint256 public constant MAX_HOPS = 3;
    uint256 public constant MAX_BAND_BPS = 1_000;
    uint256 public constant MAX_WINDOW = 1 days;
    /// @notice A replacement of a feed or a route never counts sooner than this after it is queued, whatever `wait` is.
    uint256 public constant MIN_REPLACE_WAIT = 1 days;
    /// @notice The longest a stock coin's print limit may be: half the feeds' one-day heartbeat.
    uint256 public constant MAX_STOCK_PRINT = 12 hours;
    /// @notice A feed's answer is compared with this many rounds before it; a jump from any of them is no price. Two,
    ///         not more: each round read costs gas inside the hook's fixed budget for a price (measured on a fork of
    ///         Robinhood Chain), and two already refuse an odd value on its first and on its second print.
    uint256 public constant JUMP_ROUNDS = 2;
    /// @notice SWAP's Chainlink minimum takes no price older than this: the feeds' one-day heartbeat and an hour. (A
    ///         stock's own print limit is far shorter and applies first; ENTER uses the pool's maxAge.)
    uint256 public constant SWAP_MAX_AGE = 90_000;

    /// @dev The basis-point whole.
    uint256 private constant BPS = 10_000;
    /// @dev Native ETH's decimals, and the most a listed coin's feed may have.
    uint8 private constant NATIVE_DECIMALS = 18;
    uint8 private constant MAX_FEED_DECIMALS = 18;
    /// @dev The most a listed token may have: with a feed's 18, every price scale (at most 10^54) stays inside a word.
    uint8 private constant MAX_TOKEN_DECIMALS = 36;
    /// @dev What a capped read costs beyond the gas it is given (the call itself and EIP-150's kept-back 64th).
    uint256 private constant CALL_COST = 5_000;
    /// @dev The answer of a capped read is one word, copied into scratch space only.
    uint256 private constant WORD = 32;
    /// @dev A raw price at or above this has no price here: price x 2^192 must stay inside a word.
    uint256 private constant MAX_RATIO = 2 ** 63;
    /// @dev sqrtPriceX96 squared is a raw price x 2^192.
    uint256 private constant Q192 = 2 ** 192;

    /// @notice The only account that may add a coin or a route, or queue a replacement of one. It can do nothing else.
    address public immutable owner;
    /// @notice The public wait between adding a coin or a route and it counting.
    uint256 public immutable wait;
    /// @notice No price within this many seconds of a stock token's multiplier change, before or after it.
    uint256 public immutable window;
    /// @notice No price when a feed's answer moved more than this, in basis points, from any of the JUMP_ROUNDS rounds before.
    uint256 public immutable jumpBps;
    /// @notice ENTER refuses a route that delivers less than the Chainlink price less this band, in basis points.
    uint256 public immutable bandBps;
    StockDoor public immutable door;
    Mandate public immutable hook;
    IPoolManager public immutable manager;

    mapping(Currency => Coin) public coins;
    /// @notice A coin's queued replacement (activeAt 0: none). It prices nothing until `applyCoin` moves it in.
    mapping(Currency => Coin) public queuedCoins;
    mapping(bytes32 => Route) private _routes;
    mapping(bytes32 => Route) private _queuedRoutes;

    bool private transient _entered;

    event CoinAdded(Currency indexed coin, address feed, bool stock, uint256 maxPrint, uint256 activeAt);
    event RouteAdded(bytes32 indexed routeId, Currency indexed tokenIn, Currency indexed tokenOut, uint256 hops, uint256 activeAt);
    event CoinQueued(Currency indexed coin, address feed, bool stock, uint256 maxPrint, uint256 activeAt);
    event CoinReplaced(Currency indexed coin, address feed);
    event RouteQueued(bytes32 indexed routeId, Currency indexed tokenIn, Currency indexed tokenOut, uint256 hops, uint256 activeAt);
    event RouteReplaced(bytes32 indexed routeId);
    event Entered(address indexed person, PoolId indexed id, Currency tokenIn, uint256 amountIn, uint256 shares);
    event Swapped(
        address indexed person, Currency indexed tokenIn, Currency indexed tokenOut, uint256 amountIn, uint256 amountOut, address to
    );

    error NotOwner();
    error AlreadyAdded();
    /// @notice Only a coin or a route that was added can be replaced.
    error NotAdded();
    error NothingQueued();
    /// @notice The replacement's wait has not passed.
    error TooEarly();
    error BadFeed();
    error BadSetting();
    error BadRoute();
    error NoRoute();
    /// @notice A price this contract needs is missing, stale for the pool, or held back by a stock token's guard.
    error NoPrice();
    /// @notice The route delivered less than the Chainlink price less the band.
    error BelowFeed();
    /// @notice SWAP delivered less than the caller's own minimum.
    error TooLittle();
    error NotMandatePool();
    error NotForNative();
    error NothingIn();
    error BadValue();
    error ShortArrival();
    error PartFilled();
    error NotManager();
    error Busy();
    /// @notice The permit did not give this contract the amount paid in, and no approval already did.
    error PermitFailed();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier once() {
        if (_entered) revert Busy();
        _entered = true;
        _;
        _entered = false;
    }

    /// @dev The hook and the PoolManager come from the door, so the three can never disagree.
    constructor(address owner_, uint256 wait_, StockDoor door_, uint256 window_, uint256 jumpBps_, uint256 bandBps_) {
        if (owner_ == address(0)) revert NotOwner();
        if (
            wait_ > type(uint32).max || window_ > MAX_WINDOW || jumpBps_ == 0 || jumpBps_ > BPS
                || bandBps_ > MAX_BAND_BPS
        ) revert BadSetting();
        owner = owner_;
        wait = wait_;
        window = window_;
        jumpBps = jumpBps_;
        bandBps = bandBps_;
        door = door_;
        hook = door_.hook();
        manager = door_.manager();
    }

    // ---------------------------------------------------------------- the tables (add, and replace after the wait)

    /// @notice ADD COIN: the feed must answer right now with a positive price and sane decimals. A token that answers
    ///         both stock reads now is marked a stock and read at every price; native ETH and dollar tokens are not.
    /// @param maxPrint the coin's print limit in seconds: an answer older than this gives no price, whatever age the
    ///        pool allows. A STOCK must name one, at most MAX_STOCK_PRINT: its feed stops printing when its market
    ///        closes, and the pool's maxAge has to be longer than the feed's one-day heartbeat, so without this limit
    ///        Friday's last print would price joins, waiting swaps and standing orders through the weekend. Any other
    ///        coin may pass 0 (no limit of the gate's own).
    function addCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external onlyOwner {
        if (address(coins[coin].feed) != address(0)) revert AlreadyAdded();
        Coin memory k = _checked(coin, feed, maxPrint, block.timestamp + wait);
        coins[coin] = k;
        emit CoinAdded(coin, address(feed), k.stock, maxPrint, k.activeAt);
    }

    /// @notice QUEUE A REPLACEMENT of a listed coin's feed, checked like a new coin. Nothing changes now: the coin keeps
    ///         its feed and its print limit until the replacement wait has passed AND someone calls `applyCoin`. Queuing again replaces what
    ///         was queued and starts the wait again.
    function replaceCoin(Currency coin, IChainlinkFeed feed, uint256 maxPrint) external onlyOwner {
        if (address(coins[coin].feed) == address(0)) revert NotAdded();
        Coin memory k = _checked(coin, feed, maxPrint, block.timestamp + replaceWait());
        queuedCoins[coin] = k;
        emit CoinQueued(coin, address(feed), k.stock, maxPrint, k.activeAt);
    }

    /// @notice Anyone: move a coin's queued replacement in, once its wait has passed.
    function applyCoin(Currency coin) external {
        Coin memory k = queuedCoins[coin];
        if (k.activeAt == 0) revert NothingQueued();
        if (block.timestamp < k.activeAt) revert TooEarly();
        coins[coin] = k;
        delete queuedCoins[coin];
        emit CoinReplaced(coin, address(k.feed));
    }

    /// @notice The wait of a replacement: `wait`, and never less than MIN_REPLACE_WAIT.
    function replaceWait() public view returns (uint256) {
        return wait < MIN_REPLACE_WAIT ? MIN_REPLACE_WAIT : wait;
    }

    function _checked(Currency coin, IChainlinkFeed feed, uint256 maxPrint, uint256 activeAt)
        private
        view
        returns (Coin memory)
    {
        uint8 feedDecimals = feed.decimals();
        uint8 tokenDecimals = NATIVE_DECIMALS;
        if (!coin.isAddressZero()) tokenDecimals = IERC20Decimals(Currency.unwrap(coin)).decimals();
        (uint80 roundId, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();
        if (
            roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp || feedDecimals > MAX_FEED_DECIMALS
                || tokenDecimals > MAX_TOKEN_DECIMALS
        ) revert BadFeed();
        bool stock = !coin.isAddressZero() && _answers(coin, IStockToken.oraclePaused.selector)
            && _answers(coin, IStockToken.effectiveAt.selector);
        if (stock ? (maxPrint == 0 || maxPrint > MAX_STOCK_PRINT) : maxPrint > type(uint32).max) revert BadSetting();
        return Coin(feed, feedDecimals, tokenDecimals, stock, uint40(activeAt), uint32(maxPrint));
    }

    /// @notice ADD ROUTE: one to three v4 pools from `tokenIn` to the last pool's other coin. Checked now: every pool
    ///         is initialized, the coins chain, every pool's hook is none or the Mandate hook, and both ends are listed
    ///         coins (the Chainlink minimum needs their prices). A pair has one route at a time.
    function addRoute(Currency tokenIn, PoolKey[] calldata hops) external onlyOwner returns (bytes32 id) {
        Currency tokenOut = _checkedRoute(tokenIn, hops);
        id = routeId(tokenIn, tokenOut);
        Route storage r = _routes[id];
        if (r.activeAt != 0) revert AlreadyAdded();
        _write(r, hops, block.timestamp + wait);
        emit RouteAdded(id, tokenIn, tokenOut, hops.length, r.activeAt);
    }

    /// @notice QUEUE A REPLACEMENT of a pair's route, checked like a new route. The route in place is taken until the
    ///         replacement wait has passed AND someone calls `applyRoute`. Queuing again replaces what was queued and
    ///         starts the wait again.
    function replaceRoute(Currency tokenIn, PoolKey[] calldata hops) external onlyOwner returns (bytes32 id) {
        Currency tokenOut = _checkedRoute(tokenIn, hops);
        id = routeId(tokenIn, tokenOut);
        if (_routes[id].activeAt == 0) revert NotAdded();
        Route storage q = _queuedRoutes[id];
        _write(q, hops, block.timestamp + replaceWait());
        emit RouteQueued(id, tokenIn, tokenOut, hops.length, q.activeAt);
    }

    /// @notice Anyone: move a pair's queued route in, once its wait has passed.
    function applyRoute(Currency tokenIn, Currency tokenOut) external {
        bytes32 id = routeId(tokenIn, tokenOut);
        Route storage q = _queuedRoutes[id];
        if (q.activeAt == 0) revert NothingQueued();
        if (block.timestamp < q.activeAt) revert TooEarly();
        Route storage r = _routes[id];
        delete r.hops;
        uint256 n = q.hops.length;
        for (uint256 i; i < n; ++i) {
            r.hops.push(q.hops[i]);
        }
        r.activeAt = q.activeAt;
        delete _queuedRoutes[id];
        emit RouteReplaced(id);
    }

    /// @dev The checks of a route, and the coin it ends at.
    function _checkedRoute(Currency tokenIn, PoolKey[] calldata hops) private view returns (Currency cur) {
        uint256 n = hops.length;
        if (n == 0 || n > MAX_HOPS) revert BadRoute();
        cur = tokenIn;
        for (uint256 i; i < n; ++i) {
            PoolKey calldata k = hops[i];
            if (address(k.hooks) != address(0) && address(k.hooks) != address(hook)) revert BadRoute();
            if (k.currency0 == cur) cur = k.currency1;
            else if (k.currency1 == cur) cur = k.currency0;
            else revert BadRoute();
            (uint160 sqrtPriceX96,,,) = StateLibrary.getSlot0(manager, k.toId());
            if (sqrtPriceX96 == 0) revert BadRoute();
        }
        if (cur == tokenIn) revert BadRoute();
        if (address(coins[tokenIn].feed) == address(0) || address(coins[cur].feed) == address(0)) revert BadRoute();
    }

    function _write(Route storage r, PoolKey[] calldata hops, uint256 activeAt) private {
        delete r.hops;
        r.activeAt = uint64(activeAt);
        uint256 n = hops.length;
        for (uint256 i; i < n; ++i) {
            r.hops.push(hops[i]);
        }
    }

    function routeId(Currency tokenIn, Currency tokenOut) public pure returns (bytes32) {
        return keccak256(abi.encode(tokenIn, tokenOut));
    }

    /// @notice The pinned route from `tokenIn` to `tokenOut` and when it counts (0: none).
    function routeOf(Currency tokenIn, Currency tokenOut) external view returns (uint64 activeAt, PoolKey[] memory hops) {
        Route storage r = _routes[routeId(tokenIn, tokenOut)];
        return (r.activeAt, r.hops);
    }

    /// @notice The pair's queued replacement route and when it may be applied (0: none).
    function queuedRouteOf(Currency tokenIn, Currency tokenOut) external view returns (uint64 activeAt, PoolKey[] memory hops) {
        Route storage r = _queuedRoutes[routeId(tokenIn, tokenOut)];
        return (r.activeAt, r.hops);
    }

    // ---------------------------------------------------------------- PRICE

    /// @notice This contract vouches only for itself: a hook built with it as its list accepts it and nothing else.
    function isApproved(address source) external view returns (bool) {
        return source == address(this);
    }

    /// @inheritdoc IReferencePrice
    function price(Currency currency0, Currency currency1) external view returns (uint160, uint256) {
        (bool ok, uint256 usd0, uint256 usd1, uint256 oldest, Coin memory k0, Coin memory k1) = _pair(currency0, currency1);
        if (!ok) return (0, 0);
        // raw token1 per raw token0 = (usd0 / 10^feed0) / (usd1 / 10^feed1) x 10^token1 / 10^token0
        uint256 numerator = usd0 * _scale(k1);
        uint256 denominator = usd1 * _scale(k0);
        // sqrtPriceX96 = sqrt(price x 2^192); a pair too far apart for this has no price
        if (numerator / denominator >= MAX_RATIO) return (0, 0);
        return (uint160(Math.sqrt(FullMath.mulDiv(numerator, Q192, denominator))), oldest);
    }

    /// @notice The least ENTER accepts from the route: `amountIn` of `tokenIn` in `tokenOut` at the Chainlink price,
    ///         less the band. Reverts `NoPrice` when either price is missing, guarded, or older than `maxAge`.
    function minOut(Currency tokenIn, Currency tokenOut, uint256 amountIn, uint256 maxAge) public view returns (uint256) {
        (bool ok, uint256 usdIn, uint256 usdOut, uint256 oldest, Coin memory kIn, Coin memory kOut) = _pair(tokenIn, tokenOut);
        if (!ok || maxAge == 0 || block.timestamp - oldest > maxAge) revert NoPrice();
        uint256 out = FullMath.mulDiv(amountIn, usdIn * _scale(kOut), usdOut * _scale(kIn));
        return FullMath.mulDiv(out, BPS - bandBps, BPS);
    }

    /// @dev 10^(feed decimals + token decimals): a raw amount of the coin times its feed's answer, over this, is dollars.
    function _scale(Coin memory k) private pure returns (uint256) {
        return 10 ** (uint256(k.feedDecimals) + k.tokenDecimals);
    }

    /// @dev Both coins' USD answers and the older time, or not ok: both coins counting, both clear of their stock guards,
    ///      then both feeds.
    function _pair(Currency a, Currency b)
        private
        view
        returns (bool ok, uint256 usdA, uint256 usdB, uint256 oldest, Coin memory ka, Coin memory kb)
    {
        ka = coins[a];
        kb = coins[b];
        if (!_active(ka.activeAt) || !_active(kb.activeAt)) return (false, 0, 0, 0, ka, kb);
        (bool clearA, uint256 effA) = _clear(a, ka.stock);
        if (!clearA) return (false, 0, 0, 0, ka, kb);
        (bool clearB, uint256 effB) = _clear(b, kb.stock);
        if (!clearB) return (false, 0, 0, 0, ka, kb);
        uint256 atA;
        uint256 atB;
        (ok, usdA, atA) = _feed(ka.feed, effA, ka.maxPrint);
        if (!ok) return (false, 0, 0, 0, ka, kb);
        (ok, usdB, atB) = _feed(kb.feed, effB, kb.maxPrint);
        if (!ok) return (false, 0, 0, 0, ka, kb);
        oldest = atA < atB ? atA : atB;
    }

    function _active(uint256 activeAt) private view returns (bool) {
        return activeAt != 0 && block.timestamp >= activeAt;
    }

    /// @dev A stock token's guards: no price while its oracle is paused, or within `window` of a
    ///      multiplier change, before or after. A read that reverts counts as "not paused" and "no change", as the docs
    ///      say (the feed's age stays the main guard). A read is made only when the full TOKEN_READ_GAS can be given:
    ///      otherwise this answers "not clear", so starving the call fails closed.
    function _clear(Currency coin, bool stock) private view returns (bool clear, uint256 effective) {
        if (!stock) return (true, 0);
        (bool ok, uint256 paused) = _read(coin, IStockToken.oraclePaused.selector);
        if (!ok) return (false, 0);
        if (paused != 0) return (false, 0);
        (ok, effective) = _read(coin, IStockToken.effectiveAt.selector);
        if (!ok) return (false, 0);
        if (effective != 0) {
            uint256 apart = effective > block.timestamp ? effective - block.timestamp : block.timestamp - effective;
            if (apart <= window) return (false, effective);
        }
        return (true, effective);
    }

    /// @dev One word from the token, capped. `ok` false only when the gas to give the read in full is not there; a
    ///      read that reverts or answers short is a zero.
    function _read(Currency coin, bytes4 selector) private view returns (bool ok, uint256 word) {
        // 64/63 for what a call may forward (EIP-150), plus the call's own cost
        if (gasleft() < TOKEN_READ_GAS * 64 / 63 + CALL_COST) return (false, 0);
        (, word) = _word(coin, selector);
        return (true, word);
    }

    function _answers(Currency coin, bytes4 selector) private view returns (bool answered) {
        (answered,) = _word(coin, selector);
    }

    /// @dev The token's answer to `selector` under TOKEN_READ_GAS, copied into scratch space only, so a huge answer
    ///      costs the gate no memory: `answered` only for a call that succeeds with at least one word, `word` 0 otherwise.
    function _word(Currency coin, bytes4 selector) private view returns (bool answered, uint256 word) {
        address token = Currency.unwrap(coin);
        uint256 gasCap = TOKEN_READ_GAS;
        bool done;
        uint256 size;
        assembly ("memory-safe") {
            mstore(0x00, selector)
            done := staticcall(gasCap, token, 0x00, 0x04, 0x00, 0x20)
            size := returndatasize()
            word := mload(0x00)
        }
        answered = done && size >= WORD;
        if (!answered) word = 0;
    }

    /// @dev The feed's answer, or not ok: an unanswered round, a non-positive answer, a time from the future, an
    ///      answer older than the coin's print limit (a closed market), a last update older than a multiplier change
    ///      that has applied (the answer still carries the old multiplier), or a move of more than `jumpBps` from ANY of
    ///      the JUMP_ROUNDS rounds before it (a round that does not answer is no comparison). One round back is not
    ///      enough: an odd value printed twice would be accepted on its second print.
    function _feed(IChainlinkFeed feed, uint256 effective, uint256 maxPrint) private view returns (bool, uint256, uint256) {
        (uint80 roundId, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();
        if (roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp) return (false, 0, 0);
        if (maxPrint != 0 && block.timestamp - updatedAt > maxPrint) return (false, 0, 0);
        if (effective != 0 && effective <= block.timestamp && updatedAt < effective) return (false, 0, 0);
        uint256 a = uint256(answer);
        for (uint80 i = 1; i <= JUMP_ROUNDS && i <= roundId; ++i) {
            try feed.getRoundData(roundId - i) returns (uint80, int256 before, uint256, uint256 beforeAt, uint80) {
                if (before > 0 && beforeAt != 0) {
                    uint256 b = uint256(before);
                    if ((a > b ? a - b : b - a) * BPS > jumpBps * b) return (false, 0, 0);
                }
            } catch {}
        }
        return (true, a, updatedAt);
    }

    // ---------------------------------------------------------------- ENTER

    /// @notice Join `key`'s Mandate pool paying `amountIn` of `tokenIn` (native ETH: address 0, sent as value). The token
    ///         goes through the pinned route to the pool's currency0 (`payIn0`) or currency1, StockDoor joins with what
    ///         arrives, the shares go to the caller, and everything left comes back to the caller in kind.
    /// @dev Refused: a pool that is not the Mandate hook's, a native-ETH pool (the door takes two
    ///      ERC-20 tokens), no route or one still waiting (`NoRoute`), a stale or guarded price (`NoPrice`), a route that
    ///      delivers less than the Chainlink price less the band (`BelowFeed`), and everything the door and the hook
    ///      refuse (an expired deadline, fewer shares than `minShares`, a pool price too far from Chainlink's, ...).
    /// @return shares the shares the caller now holds from this call
    function enter(PoolKey calldata key, bool payIn0, Currency tokenIn, uint256 amountIn, uint256 minShares, uint256 deadline)
        external
        payable
        once
        returns (uint256 shares)
    {
        return _enter(key, payIn0, tokenIn, amountIn, minShares, deadline);
    }

    /// @notice ENTER WITH PERMIT: ENTER for a token that answers EIP-2612, with the person's signed permit for exactly
    ///         `amountIn` to this contract instead of an approval sent before. A wallet that cannot send calls together
    ///         then asks for a free signature and ONE transaction, never an approval transaction.
    /// @dev The permit is tried, not trusted to land: anyone who saw it may submit it first (EIP-2612's known front-run),
    ///      and then the approval it made is already there, so ENTER goes on if the allowance covers `amountIn`
    ///      (`PermitFailed` otherwise). Not for native ETH (`NotForNative`), not payable. Everything else is ENTER.
    function enterWithPermit(
        PoolKey calldata key,
        bool payIn0,
        Currency tokenIn,
        uint256 amountIn,
        uint256 minShares,
        uint256 deadline,
        Permit calldata permit
    ) external once returns (uint256 shares) {
        if (tokenIn.isAddressZero()) revert NotForNative();
        address token = Currency.unwrap(tokenIn);
        try IERC20Permit(token).permit(msg.sender, address(this), amountIn, permit.deadline, permit.v, permit.r, permit.s) {}
        catch {
            if (IERC20(token).allowance(msg.sender, address(this)) < amountIn) revert PermitFailed();
        }
        return _enter(key, payIn0, tokenIn, amountIn, minShares, deadline);
    }

    function _enter(PoolKey calldata key, bool payIn0, Currency tokenIn, uint256 amountIn, uint256 minShares, uint256 deadline)
        private
        returns (uint256 shares)
    {
        if (address(key.hooks) != address(hook)) revert NotMandatePool();
        if (key.currency0.isAddressZero()) revert NotForNative();
        if (amountIn == 0) revert NothingIn();
        Currency target = payIn0 ? key.currency0 : key.currency1;

        _take(tokenIn, amountIn);
        uint256 got = tokenIn == target
            ? amountIn
            : _route(tokenIn, target, amountIn, hook.settingsOf(key.toId()).maxAge);
        shares = _join(key, payIn0, target, got, minShares, deadline);
        emit Entered(msg.sender, key.toId(), tokenIn, amountIn, shares);
    }

    // ---------------------------------------------------------------- SWAP

    /// @notice Swap `amountIn` of one listed token (native ETH: address 0, sent as value) for another through the pair's
    ///         pinned route, and send what arrives to `to`. Every pool on a route is hookless or a Mandate pool, so a
    ///         Mandate pool on the way first fills the swap from sales waiting there at Chainlink's price.
    /// @dev Refused: an expired deadline, native ETH as the token out, a zero amount, no route or one still waiting
    ///      (`NoRoute`), a price that is missing, guarded or older than SWAP_MAX_AGE (`NoPrice`), a route that delivers
    ///      less than the Chainlink price less the band (`BelowFeed`) or less than `minAmountOut` (`TooLittle`), and a
    ///      pool that cannot take the whole amount (`PartFilled`). Nothing stays here after the call.
    function swap(Currency tokenIn, Currency tokenOut, uint256 amountIn, uint256 minAmountOut, address to, uint256 deadline)
        external
        payable
        once
        returns (uint256 amountOut)
    {
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (tokenOut.isAddressZero()) revert NotForNative();
        if (amountIn == 0) revert NothingIn();
        _take(tokenIn, amountIn);
        amountOut = _route(tokenIn, tokenOut, amountIn, SWAP_MAX_AGE);
        if (amountOut < minAmountOut) revert TooLittle();
        _send(tokenOut, to, amountOut);
        emit Swapped(msg.sender, tokenIn, tokenOut, amountIn, amountOut, to);
    }

    /// @dev What the caller pays in: native ETH is the call's value, exactly; a token is pulled and measured.
    function _take(Currency tokenIn, uint256 amountIn) private {
        if (tokenIn.isAddressZero()) {
            if (msg.value != amountIn) revert BadValue();
        } else {
            if (msg.value != 0) revert BadValue();
            _pull(IERC20(Currency.unwrap(tokenIn)), amountIn);
        }
    }

    /// @dev The pinned route, under the Chainlink minimum. Every pool takes the whole amount (`PartFilled` otherwise),
    ///      so nothing paid in is left over.
    function _route(Currency tokenIn, Currency target, uint256 amountIn, uint256 maxAge) private returns (uint256 got) {
        bytes32 id = routeId(tokenIn, target);
        if (!_active(_routes[id].activeAt)) revert NoRoute();
        uint256 floor = minOut(tokenIn, target, amountIn, maxAge);
        got = abi.decode(manager.unlock(abi.encode(id, tokenIn, amountIn)), (uint256));
        if (got < floor) revert BelowFeed();
    }

    /// @dev The door's one-sided join with what arrived: the shares to the caller and the rest back to the caller. The
    ///      door pulls exactly `got`, so the approval is spent in full.
    function _join(PoolKey calldata key, bool payIn0, Currency target, uint256 got, uint256 minShares, uint256 deadline)
        private
        returns (uint256 shares)
    {
        IERC20 token = IERC20(Currency.unwrap(target));
        token.forceApprove(address(door), got);
        uint256 back0;
        uint256 back1;
        (shares, back0, back1) = door.joinOne(key, payIn0, got, minShares, msg.sender, deadline);
        _send(key.currency0, msg.sender, back0);
        _send(key.currency1, msg.sender, back1);
    }

    /// @notice The PoolManager's call back for ENTER's route: exact input through every pinned pool in order, each one
    ///         taking the whole amount, the first pool paid and the last one taken here; nothing in between is left owed.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert NotManager();
        (bytes32 id, Currency tokenIn, uint256 amountIn) = abi.decode(data, (bytes32, Currency, uint256));
        PoolKey[] storage hops = _routes[id].hops;
        Currency cur = tokenIn;
        uint256 amount = amountIn;
        uint256 n = hops.length;
        for (uint256 i; i < n; ++i) {
            PoolKey memory k = hops[i];
            bool zeroForOne = k.currency0 == cur;
            BalanceDelta delta = manager.swap(
                k,
                SwapParams({
                    zeroForOne: zeroForOne,
                    amountSpecified: -SafeCast.toInt256(amount),
                    sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                ""
            );
            uint256 paid = uint256(uint128(-(zeroForOne ? delta.amount0() : delta.amount1())));
            uint256 out = uint256(uint128(zeroForOne ? delta.amount1() : delta.amount0()));
            // a pool that cannot take it all (it ran out of liquidity before the price limit) ends the entry
            if (paid != amount) revert PartFilled();
            cur = zeroForOne ? k.currency1 : k.currency0;
            amount = out;
        }
        if (tokenIn.isAddressZero()) {
            manager.sync(CurrencyLibrary.ADDRESS_ZERO);
            manager.settle{value: amountIn}();
        } else {
            manager.sync(tokenIn);
            IERC20(Currency.unwrap(tokenIn)).safeTransfer(address(manager), amountIn);
            manager.settle();
        }
        if (amount != 0) manager.take(cur, address(this), amount);
        return abi.encode(amount);
    }

    function _pull(IERC20 token, uint256 amount) private {
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();
    }

    /// @dev Only ever an ERC-20: SWAP refuses native ETH as the token out, and ENTER refuses a native-ETH pool, so the
    ///      gate never sends ETH (what comes in as value is settled to the PoolManager in the same call).
    function _send(Currency coin, address to, uint256 amount) private {
        if (amount != 0) IERC20(Currency.unwrap(coin)).safeTransfer(to, amount);
    }
}

interface IERC20Decimals {
    function decimals() external view returns (uint8);
}
