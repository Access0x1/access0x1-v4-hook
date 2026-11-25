// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";
import {StockDoor} from "./StockDoor.sol";
import {StockGate} from "./StockGate.sol";
import {FloatBook} from "./FloatBook.sol";

/// @title AgentFloat
/// @notice An AI agent's money, kept by its owner and moved only inside limits the owner set, checked here on chain.
///         The agent pays for APIs, data and compute in a dollar token (USDG on Robinhood Chain); the dollars it does not
///         need soon may go into Robinhood Chain stocks and Mandate stock pools, and come back to dollars when it needs
///         them. Every coin and every share stays in the OWNER'S wallet: this contract moves them from the owner to the
///         owner (dollars to a stock, a stock to dollars, dollars to pool shares, shares to dollars) or from the owner to
///         a payee, and holds nothing after a call. The agent's key holds nothing at all.
/// @dev What the agent may do, and nothing else:
///      - `pay`: dollars from the owner to a payee the owner allowed, at most `spendCap` per period.
///      - `buy` / `sell`: dollars to a stock the owner allowed and back, through StockGate's pinned Uniswap routes, never
///        under Chainlink's price less the owner's `slipBps` (nor less StockGate's own band).
///      - `joinPool` / `leavePool`: dollars into a Mandate pool of dollars and an allowed coin and back, only while
///        that pool's price sits within `slipBps` of Chainlink's.
///      Trades count against `tradeCap` per period and no one trade moves more than `tradeMax`; `buy` and `joinPool`
///      must leave the owner at least `buffer` dollars.
///      The loss stop: the float keeps a book of the dollars its trades put in and brought back and of the positions they
///      opened, marked at Chainlink's price. No trade runs while the book shows a loss over `lossCap`; anyone may `trip`
///      the stop so it stays, and only the owner `resume`s it. Paying is not trading and stays inside its own caps.
///      After `expiry`, or once the owner closes the float, the agent can do nothing. The owner needs no one's leave to
///      stop it: `close` here, or take back the approvals given to this contract. The owner's own exits from a pool go
///      straight through the hook and never through this contract.
///      `leavePool` moves the owner's shares here for one call. The hook counts shares that leave a wallet and ends
///      every standing order that wallet signed, so a float's owner is a wallet kept for the float.
contract AgentFloat {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;

    /// @notice The most an owner may let a trade give up against Chainlink's price.
    uint256 public constant MAX_SLIP_BPS = 1_000;
    uint256 private constant BPS = 10_000;
    uint256 private constant WAD = 1e18;

    /// @notice What the owner sets when opening a float. The terms never change; to change them, close and open again.
    /// @param agent the key that may act for the owner
    /// @param cash the dollar token every payment is made in
    /// @param expiry the moment the agent's power ends
    /// @param period the length of one spending period, in seconds
    /// @param spendCap the most `pay` sends in one period
    /// @param burstWindow a short window, in seconds, at most the period (for example 60)
    /// @param burstCap the most `pay` sends in one burst window, at most the spend cap: an agent stuck in a loop
    ///        cannot send the period's whole cap in seconds. Windows are fixed and counted from `open`, so across
    ///        the edge of two windows at most twice the burst cap goes out in one window's length.
    /// @param tradeCap the most dollars `buy`, `sell`, `joinPool` and `leavePool` move in one period
    /// @param tradeMax the most dollars one of those trades moves (at most `tradeCap`; 0 only when `tradeCap` is 0)
    /// @param lossCap the most the float's trades may lose, marked at Chainlink's price, since it opened or the owner last
    ///        resumed it (0 only when `tradeCap` is 0)
    /// @param buffer the dollars `buy` and `joinPool` must leave in the owner's wallet
    /// @param slipBps the most a trade, a join or a leave may stand off Chainlink's price
    /// @param anyPayee true lets `pay` reach any address but the agent; false only the payees the owner named
    struct Terms {
        address agent;
        Currency cash;
        uint40 expiry;
        uint32 period;
        uint104 spendCap;
        uint32 burstWindow;
        uint104 burstCap;
        uint104 tradeCap;
        uint104 tradeMax;
        uint104 lossCap;
        uint128 buffer;
        uint16 slipBps;
        bool anyPayee;
    }

    struct Float {
        Terms terms;
        address owner;
        uint40 start;
        bool closed;
    }

    /// @dev What one period has used. `window` is the period's number counted from `start`.
    struct Used {
        uint40 window;
        uint104 spent;
        uint104 traded;
    }

    /// @dev What one burst window has paid. `window` is the burst window's number counted from `start`.
    struct Burst {
        uint40 window;
        uint104 spent;
    }

    /// @dev The loss book since the float opened or the owner last resumed it: the dollars its trades put in (buys, and
    ///      joins less the dollars that came back) and brought back (sells and leaves, counting only what came from units
    ///      the float itself bought), and whether the stop was tripped.
    struct Book {
        uint256 putIn;
        uint256 tookOut;
        bool stopped;
    }

    /// @notice The most positions (coins and pools together) one float's book keeps, so marking them stays cheap.
    uint256 public constant MAX_HELD = 8;

    Mandate public immutable hook;
    IPoolManager public immutable manager;
    StockDoor public immutable door;
    StockGate public immutable gate;

    /// @notice The number the next float gets; the first is 1.
    uint256 public next = 1;

    mapping(uint256 => Float) private _floats;
    mapping(uint256 => Used) private _used;
    mapping(uint256 => Burst) private _burst;
    mapping(uint256 => mapping(address => bool)) public payeeOf;
    mapping(uint256 => mapping(Currency => bool)) public coinOf;
    mapping(uint256 => Book) private _books;
    mapping(uint256 => address[]) private _coinsHeld;
    mapping(uint256 => PoolKey[]) private _poolsHeld;
    /// @notice Units of a coin (key: the coin's address) or shares of a pool (key: the pool's id) that the float's own
    ///         trades bought and that still count in its book.
    mapping(uint256 => mapping(bytes32 => uint256)) public unitsOf;
    bool private _busy;
    /// @dev The loss the guard read before the trade that is running: the trade's own check adds its shortfall to it,
    ///      so the book is marked once per trade. Transient: it lives for one transaction, and `once` keeps a second
    ///      trade from starting inside the first.
    uint256 private transient _lossBefore;

    event Opened(uint256 indexed id, address indexed owner, address indexed agent, Terms terms);
    event Closed(uint256 indexed id);
    event PayeeSet(uint256 indexed id, address indexed payee, bool allowed);
    event CoinSet(uint256 indexed id, Currency indexed coin, bool allowed);
    event Paid(uint256 indexed id, address indexed to, uint256 amount, bytes32 ref);
    event Bought(uint256 indexed id, Currency indexed coin, uint256 cashIn, uint256 amountOut);
    event Sold(uint256 indexed id, Currency indexed coin, uint256 amountIn, uint256 cashOut);
    event Joined(uint256 indexed id, PoolId indexed pool, uint256 cashIn, uint256 shares);
    event Left(uint256 indexed id, PoolId indexed pool, uint256 shares, uint256 cashOut);
    event Tripped(uint256 indexed id, uint256 loss, address by);
    event Resumed(uint256 indexed id, uint256 worth);

    error NotOwner();
    error NotAgent();
    /// @notice The float is closed or past its expiry.
    error Over();
    error BadTerms();
    error NotPayee();
    error NotCoin();
    /// @notice The pool is not a Mandate pool of the float's dollars and an allowed coin.
    error NotCashPool();
    error NotForNative();
    /// @notice No live Chainlink price for the pair.
    error NoPrice();
    /// @notice The pool's price stands further from Chainlink's than the owner allows.
    error Away();
    error OverSpend();
    /// @notice The payment would pass the burst cap in the current burst window.
    error OverBurst();
    error OverTrade();
    /// @notice One trade moves more than the float's `tradeMax`.
    error OverTradeMax();
    /// @notice The book shows a loss over `lossCap`: no trade runs.
    error LossOver();
    /// @notice The stop was tripped: no trade runs until the owner resumes.
    error Stopped();
    /// @notice The loss is not over the cap, so there is nothing to trip.
    error NotOver();
    /// @notice The book already holds MAX_HELD positions.
    error TooMany();
    /// @notice The move would leave the owner with fewer dollars than the buffer.
    error UnderBuffer();
    error TooLittle();
    error NothingIn();
    error ShortArrival();
    error Busy();

    modifier once() {
        _enter();
        _;
        _busy = false;
    }

    constructor(StockGate gate_) {
        gate = gate_;
        door = gate_.door();
        hook = gate_.hook();
        manager = gate_.manager();
    }

    // ---------------------------------------------------------------- the owner

    /// @notice OPEN a float: the caller is its owner. Before the agent can move anything the owner approves this
    ///         contract for the dollars (and, for `sell` and `leavePool`, for the coins and the pool shares).
    function open(Terms calldata t) external returns (uint256 id) {
        if (
            t.agent == address(0) || t.agent == msg.sender || t.cash.isAddressZero() || t.expiry <= block.timestamp
                || t.period == 0 || t.slipBps > MAX_SLIP_BPS || t.burstWindow == 0 || t.burstWindow > t.period
                || t.burstCap == 0 || t.burstCap > t.spendCap || t.tradeMax > t.tradeCap
                || (t.tradeCap != 0 && (t.tradeMax == 0 || t.lossCap == 0))
        ) revert BadTerms();
        id = next++;
        // forge-lint: disable-next-line(unsafe-typecast)
        _floats[id] = Float({terms: t, owner: msg.sender, start: uint40(block.timestamp), closed: false}); // until year 36,812
        emit Opened(id, msg.sender, t.agent, t);
    }

    /// @notice CLOSE: the agent's power ends at once. Nothing is held here, so nothing needs paying out.
    function close(uint256 id) external {
        _ownerOnly(id);
        _floats[id].closed = true;
        emit Closed(id);
    }

    /// @notice Allow or stop a payee for `pay`.
    function setPayee(uint256 id, address payee, bool allowed) external {
        _ownerOnly(id);
        if (payee == address(0) || payee == _floats[id].terms.agent) revert NotPayee();
        payeeOf[id][payee] = allowed;
        emit PayeeSet(id, payee, allowed);
    }

    /// @notice Allow or stop a coin (a stock, or another dollar token) for `buy`, `sell`, `joinPool` and `leavePool`.
    function setCoin(uint256 id, Currency coin, bool allowed) external {
        _ownerOnly(id);
        if (coin.isAddressZero() || coin == _floats[id].terms.cash) revert NotCoin();
        coinOf[id][coin] = allowed;
        emit CoinSet(id, coin, allowed);
    }

    /// @notice TRIP the loss stop. Anyone may (a keeper, the owner's app, a watcher), once the book shows a loss over the
    ///         cap; the stop then stays, even if prices come back, until the owner resumes.
    function trip(uint256 id) external once {
        Float storage f = _floats[id];
        Book storage b = _books[id];
        if (b.stopped) revert Stopped();
        uint256 loss = _loss(id, f);
        if (loss <= f.terms.lossCap) revert NotOver();
        b.stopped = true;
        emit Tripped(id, loss, msg.sender);
    }

    /// @notice RESUME: the stop is lifted and the book starts again at what its positions are worth now, so the loss is
    ///         counted from here.
    function resume(uint256 id) external once {
        _ownerOnly(id);
        uint256 worth = _worth(id, _floats[id]);
        _books[id] = Book({putIn: worth, tookOut: 0, stopped: false});
        emit Resumed(id, worth);
    }

    // ---------------------------------------------------------------- the agent

    /// @notice PAY `amount` dollars from the owner to `to`, with the caller's own `ref` (for example the hash of the
    ///         request it pays for). The money goes straight from the owner's wallet to `to`.
    function pay(uint256 id, address to, uint256 amount, bytes32 ref) external once {
        Float storage f = _agentOnly(id);
        if (amount == 0) revert NothingIn();
        if (to == address(0) || to == f.terms.agent || (!f.terms.anyPayee && !payeeOf[id][to])) revert NotPayee();
        _count(id, f, amount, 0);
        _countBurst(id, f, amount);
        IERC20(Currency.unwrap(f.terms.cash)).safeTransferFrom(f.owner, to, amount);
        emit Paid(id, to, amount, ref);
    }

    /// @notice BUY: `cashIn` of the owner's dollars into `coin`, through StockGate's pinned route; the coin goes to
    ///         the owner. The least it takes is the larger of `minOut` and Chainlink's price less the owner's slip.
    function buy(uint256 id, Currency coin, uint256 cashIn, uint256 minOut, uint256 deadline)
        external
        once
        returns (uint256 amountOut)
    {
        Float storage f = _agentOnly(id);
        if (!coinOf[id][coin]) revert NotCoin();
        _guard(id, f);
        Currency cash = f.terms.cash;
        uint256 got = _pull(cash, f.owner, cashIn);
        _keepBuffer(f);
        _count(id, f, 0, got);
        uint256 floor = _floor(f.terms.slipBps, cash, coin, got);
        IERC20(Currency.unwrap(cash)).forceApprove(address(gate), got);
        uint256 had = coin.balanceOf(f.owner);
        amountOut = gate.swap(cash, coin, got, floor > minOut ? floor : minOut, f.owner, deadline);
        _bought(id, f, coin, got, amountOut, had);
        emit Bought(id, coin, got, amountOut);
    }

    /// @notice SELL: `amountIn` of the owner's `coin` into dollars, through StockGate's pinned route; the dollars go to
    ///         the owner. The least it takes is the larger of `minCash` and Chainlink's price less the owner's slip.
    function sell(uint256 id, Currency coin, uint256 amountIn, uint256 minCash, uint256 deadline)
        external
        once
        returns (uint256 cashOut)
    {
        Float storage f = _agentOnly(id);
        if (!coinOf[id][coin]) revert NotCoin();
        _guard(id, f);
        Currency cash = f.terms.cash;
        uint256 got = _pull(coin, f.owner, amountIn);
        uint256 floor = _floor(f.terms.slipBps, coin, cash, got);
        IERC20(Currency.unwrap(coin)).forceApprove(address(gate), got);
        cashOut = gate.swap(coin, cash, got, floor > minCash ? floor : minCash, f.owner, deadline);
        _count(id, f, 0, cashOut);
        _sold(id, f, coin, got, cashOut);
        if (_credit(id, _coinKey(coin), got, cashOut)) _dropCoin(id, coin);
        emit Sold(id, coin, got, cashOut);
    }

    /// @notice JOIN: `cashIn` of the owner's dollars into `key`'s Mandate pool (dollars and an allowed coin), through
    ///         the door's one-sided join; the shares and whatever comes back go to the owner. Only while the pool's price
    ///         sits within the owner's slip of Chainlink's.
    function joinPool(uint256 id, PoolKey calldata key, uint256 cashIn, uint256 minShares, uint256 deadline)
        external
        once
        returns (uint256 shares)
    {
        Float storage f = _agentOnly(id);
        Currency cash = f.terms.cash;
        bool cashIs0 = _cashPool(id, key, cash);
        _near(key, f.terms.slipBps);
        _guard(id, f);
        uint256 got = _pull(cash, f.owner, cashIn);
        IERC20(Currency.unwrap(cash)).forceApprove(address(door), got);
        uint256 back0;
        uint256 back1;
        (shares, back0, back1) = _joinOne(f, key, cashIs0, got, minShares, deadline);
        _send(key.currency0, f.owner, back0);
        _send(key.currency1, f.owner, back1);
        _keepBuffer(f);
        emit Joined(id, key.toId(), got, shares);
        got -= cashIs0 ? back0 : back1; // the dollars that stayed in the pool
        _count(id, f, 0, got);
        _joined(f, key, got, shares);
        _books[id].putIn += got;
        _addPool(id, key, shares);
    }

    /// @notice LEAVE: `shares` of the owner's `key` pool back to dollars. The hook pays the shares' slice in kind here;
    ///         the coin's part is sold to dollars through StockGate under the Chainlink floor; every dollar goes to the
    ///         owner, at least `minCash`. Only while the pool's price sits within the owner's slip of Chainlink's.
    function leavePool(uint256 id, PoolKey calldata key, uint256 shares, uint256 minCash, uint256 deadline)
        external
        once
        returns (uint256 cashOut)
    {
        Float storage f = _agentOnly(id);
        Currency cash = f.terms.cash;
        bool cashIs0 = _cashPool(id, key, cash);
        _near(key, f.terms.slipBps);
        if (shares == 0) revert NothingIn();
        _guard(id, f);
        (uint256 worthAll, uint256 worthOwn) = _leaveWorth(id, f, key, shares);
        hook.transferFrom(f.owner, address(this), uint256(PoolId.unwrap(key.toId())), shares);
        cashOut = _exitToCash(f, key, shares, cashIs0 ? key.currency1 : key.currency0, deadline);
        if (cashOut < minCash) revert TooLittle();
        IERC20 cashToken = IERC20(Currency.unwrap(cash));
        cashToken.safeTransfer(f.owner, cashOut);
        _left(id, f, key, shares, cashOut, worthAll, worthOwn);
        emit Left(id, key.toId(), shares, cashOut);
    }

    /// @dev A leave's booking: the trade cap, the leave's own check and the owner's own part (`_out`), the credit.
    function _left(
        uint256 id,
        Float storage f,
        PoolKey calldata key,
        uint256 shares,
        uint256 cashOut,
        uint256 worthAll,
        uint256 worthOwn
    ) private {
        _count(id, f, 0, cashOut);
        _out(id, f, _own(id, PoolId.unwrap(key.toId()), shares), shares, cashOut, worthAll, worthOwn);
        if (_credit(id, PoolId.unwrap(key.toId()), shares, cashOut)) _dropPool(id, key.toId());
    }

    /// @dev Exits `shares` of `key` (already held here) and sells the `coin` part to dollars through StockGate under the
    ///      owner's Chainlink floor. Returns the dollars that arrived here; the caller pays them to the owner.
    function _exitToCash(Float storage f, PoolKey calldata key, uint256 shares, Currency coin, uint256 deadline)
        private
        returns (uint256 cashOut)
    {
        Currency cash = f.terms.cash;
        uint256 cashBefore = cash.balanceOfSelf();
        uint256 coinPart = coin.balanceOfSelf(); // the coin held before the exit, then what the exit paid
        hook.exit(key, shares, 0, 0, address(this), deadline);
        coinPart = coin.balanceOfSelf() - coinPart;
        if (coinPart != 0) {
            IERC20(Currency.unwrap(coin)).forceApprove(address(gate), coinPart);
            gate.swap(coin, cash, coinPart, _floor(f.terms.slipBps, coin, cash, coinPart), address(this), deadline);
        }
        cashOut = cash.balanceOfSelf() - cashBefore;
    }

    // ---------------------------------------------------------------- reads

    /// @notice The float's terms, owner, start and whether it is closed.
    function floatOf(uint256 id) external view returns (Float memory) {
        return _floats[id];
    }

    /// @notice What the agent may still pay and trade in the current period, and when the period ends.
    function left(uint256 id) external view returns (uint256 spendLeft, uint256 tradeLeft, uint256 periodEnds) {
        Float storage f = _floats[id];
        if (f.owner == address(0) || f.terms.period == 0) return (0, 0, 0);
        uint256 w = (block.timestamp - f.start) / f.terms.period;
        Used memory u = _used[id];
        (uint256 spent, uint256 traded) = u.window == w ? (uint256(u.spent), uint256(u.traded)) : (0, 0);
        spendLeft = f.terms.spendCap - spent;
        tradeLeft = f.terms.tradeCap - traded;
        periodEnds = f.start + (w + 1) * f.terms.period;
    }

    /// @notice What the agent may still pay in the current burst window, and when that window ends.
    function burstLeft(uint256 id) external view returns (uint256 payLeft, uint256 windowEnds) {
        Float storage f = _floats[id];
        if (f.owner == address(0)) return (0, 0);
        uint256 w = (block.timestamp - f.start) / f.terms.burstWindow;
        Burst memory b = _burst[id];
        payLeft = f.terms.burstCap - (b.window == w ? uint256(b.spent) : 0);
        windowEnds = f.start + (w + 1) * f.terms.burstWindow;
    }

    /// @notice The float rule, for the agent to follow: the dollars it can use now, how many to bring back from stocks
    ///         and pools (when under the buffer: up to one and a half buffers), and how many it may put into them (when
    ///         over two buffers: down to one and a half). Between one and two buffers it does nothing, so a float does
    ///         not go in and out on every payment.
    function plan(uint256 id) external view returns (uint256 cashNow, uint256 raise, uint256 spare) {
        Float storage f = _floats[id];
        if (f.owner == address(0)) return (0, 0, 0);
        IERC20 cash = IERC20(Currency.unwrap(f.terms.cash));
        uint256 held = cash.balanceOf(f.owner);
        uint256 allowed = cash.allowance(f.owner, address(this));
        cashNow = held < allowed ? held : allowed;
        uint256 buffer = f.terms.buffer;
        uint256 target = buffer + buffer / 2;
        if (cashNow < buffer) raise = target - cashNow;
        else if (cashNow > 2 * buffer) spare = cashNow - target;
    }

    /// @notice The float's trading loss now, in dollars: what its trades put in, less what they brought back and what the
    ///         positions they opened are worth at Chainlink's price. Reverts `NoPrice` while a held position has no fresh price.
    function lossOf(uint256 id) external view returns (uint256) {
        return _lossNow(id, _floats[id]);
    }

    /// @notice The loss book: dollars put in and brought back, whether the stop is tripped, and the positions it holds.
    function bookOf(uint256 id) external view returns (uint256 putIn, uint256 tookOut, bool stopped, uint256 positions) {
        Book memory b = _books[id];
        return (b.putIn, b.tookOut, b.stopped, _coinsHeld[id].length + _poolsHeld[id].length);
    }

    // ---------------------------------------------------------------- inside

    function _enter() private {
        if (_busy) revert Busy();
        _busy = true;
    }

    function _ownerOnly(uint256 id) private view {
        if (_floats[id].owner != msg.sender || msg.sender == address(0)) revert NotOwner();
    }

    function _agentOnly(uint256 id) private view returns (Float storage f) {
        f = _floats[id];
        if (f.owner == address(0) || msg.sender != f.terms.agent) revert NotAgent();
        if (f.closed || block.timestamp > f.terms.expiry) revert Over();
    }

    /// @dev Count a payment and a trade against the current period's caps; a new period starts from zero.
    function _count(uint256 id, Float storage f, uint256 spend, uint256 trade) private {
        // forge-lint: disable-next-line(unsafe-typecast)
        uint40 w = uint40((block.timestamp - f.start) / f.terms.period); // at most the seconds since start
        Used memory u = _used[id];
        if (u.window != w) u = Used({window: w, spent: 0, traded: 0});
        uint256 spent = uint256(u.spent) + spend;
        uint256 traded = uint256(u.traded) + trade;
        if (trade > f.terms.tradeMax) revert OverTradeMax();
        if (spent > f.terms.spendCap) revert OverSpend();
        if (traded > f.terms.tradeCap) revert OverTrade();
        // both are at most their caps, which are uint104
        // forge-lint: disable-next-line(unsafe-typecast)
        _used[id] = Used({window: w, spent: uint104(spent), traded: uint104(traded)});
    }

    /// @dev Count a payment against the current burst window's cap; a new window starts from zero.
    function _countBurst(uint256 id, Float storage f, uint256 spend) private {
        // forge-lint: disable-next-line(unsafe-typecast)
        uint40 w = uint40((block.timestamp - f.start) / f.terms.burstWindow); // at most the seconds since start
        Burst memory b = _burst[id];
        uint256 spent = (b.window == w ? uint256(b.spent) : 0) + spend;
        if (spent > f.terms.burstCap) revert OverBurst();
        // at most the burst cap, which is uint104
        // forge-lint: disable-next-line(unsafe-typecast)
        _burst[id] = Burst({window: w, spent: uint104(spent)});
    }

    function _keepBuffer(Float storage f) private view {
        if (IERC20(Currency.unwrap(f.terms.cash)).balanceOf(f.owner) < f.terms.buffer) revert UnderBuffer();
    }

    /// @dev The pool is the hook's, of ERC-20 tokens, one of them the float's dollars and the other an allowed coin.
    function _cashPool(uint256 id, PoolKey calldata key, Currency cash) private view returns (bool cashIs0) {
        if (address(key.hooks) != address(hook)) revert NotCashPool();
        if (key.currency0.isAddressZero()) revert NotForNative();
        cashIs0 = key.currency0 == cash;
        if (!cashIs0 && !(key.currency1 == cash)) revert NotCashPool();
        if (!coinOf[id][cashIs0 ? key.currency1 : key.currency0]) revert NotCoin();
    }

    /// @dev The least a trade of `amountIn` may give: Chainlink's price less the owner's slip, and never less than
    ///      StockGate's own floor (its price less its band), which the swap enforces as well. StockGate gives its floor;
    ///      the price before the band is taken back from it, rounded down, so this floor errs by at most a unit low.
    function _floor(uint256 slipBps, Currency tokenIn, Currency tokenOut, uint256 amountIn) private view returns (uint256) {
        uint256 gateFloor = gate.minOut(tokenIn, tokenOut, amountIn, gate.SWAP_MAX_AGE());
        uint256 band = gate.bandBps();
        if (slipBps >= band) return gateFloor;
        uint256 fair = FullMath.mulDiv(gateFloor, BPS, BPS - band);
        return FullMath.mulDiv(fair, BPS - slipBps, BPS);
    }

    /// @dev The pool's price stands within `slipBps` of Chainlink's live price for the pair (live: no older than the
    ///      pool's own maxAge).
    function _near(PoolKey calldata key, uint256 slipBps) private view {
        (uint160 chain, uint256 oldest) = gate.price(key.currency0, key.currency1);
        if (chain == 0 || block.timestamp - oldest > hook.settingsOf(key.toId()).maxAge) revert NoPrice();
        (uint160 pool,,,) = manager.getSlot0(key.toId());
        // within a factor of two in the square root (four in the price) before the 1e18 ratio, so nothing overflows
        if (pool > uint256(chain) * 2 || uint256(pool) * 2 < chain) revert Away();
        // (pool / chain)^2, the ratio of the prices, in WAD; at most 4 WAD here, so ratio x BPS cannot overflow
        uint256 ratio = FullMath.mulDiv(FullMath.mulDiv(pool, WAD, chain), pool, chain);
        if (ratio * BPS > WAD * (BPS + slipBps) || ratio * BPS < WAD * (BPS - slipBps)) revert Away();
    }

    /// @dev No trade while the stop is tripped or the book shows a loss over the cap. Returns the loss it read, which the
    ///      trade's own check (`_hold`) also reads: the book is marked once per trade.
    function _guard(uint256 id, Float storage f) private returns (uint256) {
        if (_books[id].stopped) revert Stopped();
        if (_loss(id, f) > f.terms.lossCap) revert LossOver();
        return _lossBefore;
    }

    /// @dev The loss now, kept for the running trade's own check.
    function _loss(uint256 id, Float storage f) private returns (uint256 loss) {
        loss = _lossNow(id, f);
        _lossBefore = loss;
    }

    function _lossNow(uint256 id, Float storage f) private view returns (uint256) {
        Book memory b = _books[id];
        uint256 back = b.tookOut + _worth(id, f);
        return b.putIn > back ? b.putIn - back : 0;
    }

    /// @dev One trade cannot end over the cap: `worthIn` went in and `worthOut` came out, both at Chainlink's price and
    ///      rounded toward a larger shortfall; the loss the guard read plus that shortfall must stay within `lossCap`.
    function _hold(Float storage f, uint256 worthIn, uint256 worthOut) private view {
        if (worthIn > worthOut && _lossBefore + (worthIn - worthOut) > f.terms.lossCap) revert LossOver();
    }

    /// @dev A buy's own check (the dollars in against the units that reached the owner, at Chainlink), and its booking.
    ///      The units booked are the lower of the route's output and the owner's balance increase over `had`: a coin
    ///      that takes a fee on its way counts after the fee.
    function _bought(uint256 id, Float storage f, Currency coin, uint256 got, uint256 amountOut, uint256 had) private {
        uint256 units = _min(amountOut, coin.balanceOf(f.owner) - had);
        (uint256 worth,) = _coinOut(f, coin, units, 0, false);
        _hold(f, got, worth);
        _books[id].putIn += got;
        bytes32 k = _coinKey(coin);
        if (unitsOf[id][k] == 0 && units != 0) {
            _room(id);
            _coinsHeld[id].push(Currency.unwrap(coin));
        }
        unitsOf[id][k] += units;
    }

    /// @dev A sale's own check and the owner's own part of it (`_out`), its worth at Chainlink rounded up.
    function _sold(uint256 id, Float storage f, Currency coin, uint256 got, uint256 cashOut) private {
        uint256 own = _own(id, _coinKey(coin), got);
        (uint256 worthAll, uint256 worthOwn) = _coinOut(f, coin, got, own, true);
        _out(id, f, own, got, cashOut, worthAll, worthOwn);
    }

    /// @dev What `shares` of `key` (all of them, and the owner's own part beyond the float's units) are worth at
    ///      Chainlink's price before a leave, rounded up.
    function _leaveWorth(uint256 id, Float storage f, PoolKey calldata key, uint256 shares)
        private
        view
        returns (uint256 worthAll, uint256 worthOwn)
    {
        return _poolOut(f, key, shares, _own(id, PoolId.unwrap(key.toId()), shares), true);
    }

    /// @dev A sale or a leave of `amountIn` (units or shares) that brought `cashOut` back: the trade's own check, and the
    ///      part beyond the float's own units (the owner's own) books its shortfall against Chainlink into putIn. That
    ///      part earns no credit either way (`_credit`).
    function _out(
        uint256 id,
        Float storage f,
        uint256 own,
        uint256 amountIn,
        uint256 cashOut,
        uint256 worthAll,
        uint256 worthOwn
    ) private {
        _hold(f, worthAll, cashOut);
        if (own == 0) return;
        uint256 back = FullMath.mulDiv(cashOut, own, amountIn);
        if (worthOwn > back) _books[id].putIn += worthOwn - back;
    }

    /// @dev The door's one-sided join for the owner. The shares booked are the lower of the door's word and what reached
    ///      the owner.
    function _joinOne(
        Float storage f,
        PoolKey calldata key,
        bool cashIs0,
        uint256 got,
        uint256 minShares,
        uint256 deadline
    ) private returns (uint256 shares, uint256 back0, uint256 back1) {
        uint256 had = _sharesOf(f.owner, key);
        (shares, back0, back1) = door.joinOne(key, cashIs0, got, minShares, f.owner, deadline);
        shares = _min(shares, _sharesOf(f.owner, key) - had);
    }

    /// @dev A join's own check: the dollars kept in the pool against the shares that reached the owner, at Chainlink.
    function _joined(Float storage f, PoolKey calldata key, uint256 kept, uint256 shares) private view {
        (uint256 worth,) = _poolOut(f, key, shares, 0, false);
        _hold(f, kept, worth);
    }

    /// @dev The part of `amount` beyond the float's own units of `k`: the owner's own.
    function _own(uint256 id, bytes32 k, uint256 amount) private view returns (uint256) {
        return amount - _min(amount, unitsOf[id][k]);
    }

    function _sharesOf(address who, PoolKey calldata key) private view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(key.toId())));
    }

    /// @dev `amount` of `coin`, and `own` of them, at Chainlink's price (`FloatBook.coinOut`).
    function _coinOut(Float storage f, Currency coin, uint256 amount, uint256 own, bool up)
        private
        view
        returns (uint256, uint256)
    {
        return FloatBook.coinOut(gate, coin, f.terms.cash, amount, own, up);
    }

    /// @dev `shares` of `key`, and `own` of them, at Chainlink's price (`FloatBook.poolOut`).
    function _poolOut(Float storage f, PoolKey calldata key, uint256 shares, uint256 own, bool up)
        private
        view
        returns (uint256, uint256)
    {
        return FloatBook.poolOut(gate, f.terms.cash, f.owner, key, shares, own, up);
    }

    /// @dev What the book's positions are worth now, marked by the linked FloatBook (Chainlink's price, never a pool's).
    function _worth(uint256 id, Float storage f) private view returns (uint256) {
        return FloatBook.worth(gate, f.terms.cash, f.owner, _coinsHeld[id], _poolsHeld[id], unitsOf[id]);
    }

    /// @dev Book the dollars a sale or a leave brought back, counting only the part that came from units the float itself
    ///      bought: selling the owner's earlier coins earns the book nothing. True once none of the float's units are left.
    function _credit(uint256 id, bytes32 k, uint256 amountIn, uint256 cashOut) private returns (bool emptied) {
        uint256 units = unitsOf[id][k];
        uint256 used = _min(amountIn, units);
        _books[id].tookOut += used == amountIn ? cashOut : FullMath.mulDiv(cashOut, used, amountIn);
        unitsOf[id][k] = units - used;
        emptied = units != 0 && used == units;
    }

    function _addPool(uint256 id, PoolKey calldata key, uint256 shares) private {
        bytes32 k = PoolId.unwrap(key.toId());
        if (unitsOf[id][k] == 0 && shares != 0) {
            _room(id);
            _poolsHeld[id].push(key);
        }
        unitsOf[id][k] += shares;
    }

    /// @dev Room for one more position: a full book first drops the positions the owner holds none of.
    function _room(uint256 id) private {
        FloatBook.prune(_floats[id].owner, hook, _coinsHeld[id], _poolsHeld[id], unitsOf[id], MAX_HELD);
        if (_coinsHeld[id].length + _poolsHeld[id].length >= MAX_HELD) revert TooMany();
    }

    function _dropCoin(uint256 id, Currency coin) private {
        FloatBook.dropCoin(_coinsHeld[id], Currency.unwrap(coin));
    }

    function _dropPool(uint256 id, PoolId pid) private {
        FloatBook.dropPool(_poolsHeld[id], PoolId.unwrap(pid));
    }

    function _coinKey(Currency coin) private pure returns (bytes32) {
        return bytes32(uint256(uint160(Currency.unwrap(coin))));
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }

    /// @dev Pull exactly `amount` of `coin` from `from`; a token that delivers less is refused.
    function _pull(Currency coin, address from, uint256 amount) private returns (uint256) {
        if (amount == 0) revert NothingIn();
        IERC20 token = IERC20(Currency.unwrap(coin));
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(from, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();
        return amount;
    }

    function _send(Currency coin, address to, uint256 amount) private {
        if (amount != 0) IERC20(Currency.unwrap(coin)).safeTransfer(to, amount);
    }
}
