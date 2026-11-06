// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {ProtocolFeeLibrary} from "@uniswap/v4-core/src/libraries/ProtocolFeeLibrary.sol";
import {Access0x1V4Hook} from "../src/Access0x1V4Hook.sol";
import {IAccess0x1Book} from "../src/interfaces/IAccess0x1Book.sol";
import {Access0x1V4Lens} from "../src/Access0x1V4Lens.sol";
import {Access0x1Limits} from "../src/Access0x1Limits.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title LimitScript
/// @notice A limit order on the routed hook (0x28C0), live, one transaction per step, each read back from the chain
///         through the lens. The recorded pool must be on the routed hook (01_OpenPoolAndDeposit, `open(bool)` false).
///           place()   an ask: run_limit_bps of the sender's token0, sold for token1 in the one-tick bucket
///                     run_limit_spacings spacings above the price's own bucket. Native ETH goes with the call (one
///                     transaction, no approval); the hook refunds what the buckets did not take. An order more than its
///                     bucket has room for goes on into the next buckets up, each part an order of its own. The parts
///                     are written to deployments/<chainId>-limit.json, which the later steps read.
///           cross()   the sender sells token1 with NO hook data, as any router or bot would, exactly enough to carry the
///                     price to the middle of the spacing above the order's last bucket: worked out from the pool's own
///                     liquidity, spacing by spacing, with the pool's fee, as v4's swap does. Stops unless every part
///                     filled.
///           take()    the owner takes every filled part: its token1 and the fees it earned. The hook's order claims fall
///                     by exactly what was paid.
///           cancel()  the owner takes back every part still waiting, as it stands.
/// @dev The hook holds the orders' liquidity in the pool and, once filled, their proceeds as the PoolManager's ERC-6909
///      claims (`limitHeld`), apart from the pool's idle claims. No step moves the fund's range: only Chainlink's price
///      does. cross() works the amount out before it is sent; if the fund's range re-centres in that same swap (a new
///      Chainlink price, in the swap's beforeSwap), the liquidity changes under it and the fill check stops the run.
contract LimitScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using ProtocolFeeLibrary for uint24;
    using ProtocolFeeLibrary for uint16;

    struct Ctx {
        Deployment d;
        PoolKey key;
        PoolId id;
        Access0x1V4Hook hook;
        Access0x1V4Lens lens;
    }

    /// @notice The order on record: part i is in bucket tickLower + i * spacing, in epoch epochs[i].
    struct Order {
        address owner;
        int24 tickLower;
        uint64[] epochs;
    }

    /// @dev The most parts an order has: the library's MAX_BUCKETS_PER_ORDER.
    uint256 internal constant PARTS = 4;

    function _ctx() internal returns (Ctx memory c) {
        c.d = _load();
        require(
            c.d.poolHook == c.d.hook,
            "the recorded pool is not on the routed hook: open it with 01_OpenPoolAndDeposit open(bool) false"
        );
        c.key = _key(c.d);
        c.id = c.key.toId();
        c.hook = Access0x1V4Hook(payable(c.d.poolHook));
        c.lens = Access0x1V4Lens(c.d.lens);
        require(!c.lens.cow(c.hook), "the hook is in CoW mode: limit orders are the routed mode's");
    }

    // ── the steps ────────────────────────────────────────────────────────────────────────────

    /// @notice An ask: part of the sender's token0, for token1, run_limit_spacings spacings above the price's bucket.
    function place() external {
        Ctx memory c = _ctx();
        require(!vm.exists(_orderPath()), "an order is on record: cross() and take() it, or cancel() it, first");
        (, int24 tick,,) = _manager(c.d).getSlot0(c.id);
        // run_limit_spacings was checked to fit inside pool_width_min (at most MAX_TICK), so it fits int24.
        // forge-lint: disable-next-line(unsafe-typecast)
        int24 lower = _floor(tick, c.key.tickSpacing) + int24(_kit().limitSpacings) * c.key.tickSpacing;
        uint256 amount = _part(_spendable(c.d.token0, msg.sender), _kit().limitBps);
        require(amount > 0, "hold some token0 first");
        (uint64[PARTS] memory e, uint128[PARTS] memory before) = _sizes(c, lower);
        uint256 held0 = c.lens.limitHeld(c.hook, c.key.currency0);
        uint32 asks = c.lens.limitSides(c.hook, c.id).asks;

        vm.startBroadcast();
        _approve(c.d.token0, address(c.hook));
        IAccess0x1Book(address(c.hook)).place{value: c.d.token0 == address(0) ? amount : 0}(c.key, lower, true, amount);
        vm.stopBroadcast();

        (Order memory o, uint256 paid) = _parts(c, lower, e, before);
        require(paid <= amount, "the parts cost more than the order's amount");
        // An order's token0 sits in the pool as liquidity: the hook's order claims do not grow by it.
        require(c.lens.limitHeld(c.hook, c.key.currency0) == held0, "the hook's token0 order claims moved");
        uint32 asksAfter = c.lens.limitSides(c.hook, c.id).asks;
        require(asksAfter >= asks && asksAfter <= asks + o.epochs.length, "the side's count of asks is wrong");
        console.log("limit amount  ", amount);
        console.log("limit paid    ", paid);
        console.log("limit parts   ", o.epochs.length);
        console.log("limit at tick ", vm.toString(tick), "asks", uint256(asksAfter));
        _saveOrder(c, o);
    }

    /// @notice A swap the other way, no hook data, exactly enough to carry the price past the order's last bucket.
    function cross() external {
        Ctx memory c = _ctx();
        Order memory o = _readOrder(c);
        int24 target = _target(c, o);
        uint256 amountIn = _toReach(c, target);
        uint256 have = _spendable(c.d.token1, msg.sender);
        require(
            amountIn <= have,
            string.concat("the cross needs ", vm.toString(amountIn), " token1; the sender holds ", vm.toString(have))
        );
        uint256 held1 = c.lens.limitHeld(c.hook, c.key.currency1);

        BalanceDelta delta = _swap(c, amountIn);

        (, int24 tick,,) = _manager(c.d).getSlot0(c.id);
        uint256 out = _filled(c, o, tick);
        // The fill minted each part's token1 to the hook as order claims (other orders crossed may add to it).
        require(c.lens.limitHeld(c.hook, c.key.currency1) >= held1 + out, "the hook's order claims did not grow");
        console.log("limit crossed in", amountIn);
        console.log("limit taker got ", uint256(int256(delta.amount0())));
        console.log("limit tick      ", vm.toString(tick), "target", vm.toString(target));
    }

    /// @notice The owner takes every filled part: its token1 and the fees it earned.
    function take() external {
        Ctx memory c = _ctx();
        Order memory o = _readOrder(c);
        require(o.owner == msg.sender, "the order on record is not the sender's");
        uint256 taken;
        for (uint256 i; i < o.epochs.length; i++) {
            if (_takePart(c, o, i)) taken++;
        }
        require(taken > 0, "no part of the order has filled: run cross() first");
        _endIfDone(c, o);
    }

    /// @notice The owner takes back every part still waiting, as it stands.
    function cancel() external {
        Ctx memory c = _ctx();
        Order memory o = _readOrder(c);
        require(o.owner == msg.sender, "the order on record is not the sender's");
        uint256 cancelled;
        for (uint256 i; i < o.epochs.length; i++) {
            if (_cancelPart(c, o, i)) cancelled++;
        }
        require(cancelled > 0, "no part of the order is waiting: run take() for the filled ones");
        _endIfDone(c, o);
    }

    // ── one part ─────────────────────────────────────────────────────────────────────────────

    /// @dev The open epoch of each bucket the order may reach, and the sender's size in it.
    function _sizes(Ctx memory c, int24 lower)
        internal
        view
        returns (uint64[PARTS] memory e, uint128[PARTS] memory size)
    {
        for (uint256 i; i < PARTS; i++) {
            int24 b = _bucket(lower, c.key.tickSpacing, i);
            e[i] = _open(c, b);
            size[i] = _size(c, b, e[i], msg.sender);
        }
    }

    /// @dev The parts placed: every bucket, from the first up, in which the sender's size grew, still in the epoch it
    ///      was in before; and what they paid.
    function _parts(Ctx memory c, int24 lower, uint64[PARTS] memory e, uint128[PARTS] memory before)
        internal
        view
        returns (Order memory o, uint256 paid)
    {
        o.owner = msg.sender;
        o.tickLower = lower;
        uint256 n;
        for (; n < PARTS; n++) {
            int24 b = _bucket(lower, c.key.tickSpacing, n);
            uint128 size = _size(c, b, e[n], msg.sender);
            if (size == before[n]) break;
            require(_open(c, b) == e[n], "a bucket moved to a new epoch while the order was placed");
            paid += _partPays(c, b, e[n], size - before[n]);
        }
        require(n > 0, "the order was not placed: no bucket holds a part of it");
        o.epochs = new uint64[](n);
        for (uint256 i; i < n; i++) {
            o.epochs[i] = e[i];
        }
    }

    /// @dev One part, marked in the side's bitmap; what it pays is the token0 of its liquidity over its bucket, rounded
    ///      up as the PoolManager charges it.
    function _partPays(Ctx memory c, int24 b, uint64 e, uint128 l) internal view returns (uint256 pays) {
        int24 s = c.key.tickSpacing;
        require(c.lens.limitLive(c.hook, c.id, true, b, s), "a part's bucket is not marked in the side's bitmap");
        pays =
            SqrtPriceMath.getAmount0Delta(TickMath.getSqrtPriceAtTick(b), TickMath.getSqrtPriceAtTick(b + s), l, true);
        console.log("limit bucket  ", vm.toString(b), vm.toString(b + s));
        console.log("limit epoch   ", uint256(e));
        console.log("limit liq     ", uint256(l));
        console.log("limit pays    ", pays);
    }

    /// @dev Where cross() carries the price: the middle of the spacing above the order's last bucket, past the whole
    ///      bucket with half a spacing of room. Every part must still be waiting, and the target inside the fund's range:
    ///      past it the pool has no liquidity of its own, and a swap there would run the price to the end of the ticks.
    function _target(Ctx memory c, Order memory o) internal view returns (int24 target) {
        int24 s = c.key.tickSpacing;
        for (uint256 i; i < o.epochs.length; i++) {
            require(
                _open(c, _bucket(o.tickLower, s, i)) == o.epochs[i],
                "a part of the order has already filled: run take()"
            );
        }
        target = _bucket(o.tickLower, s, o.epochs.length - 1) + s + s / 2;
        int24 upper = c.lens.state(c.hook, c.id).upper;
        require(
            target < upper,
            string.concat(
                "the order's last bucket is not a spacing inside the fund's range (upper ",
                vm.toString(upper),
                "): cancel() it"
            )
        );
    }

    /// @dev After the cross: every part's bucket moved to a new epoch, and what each filled epoch kept for its orders.
    function _filled(Ctx memory c, Order memory o, int24 tick) internal view returns (uint256 out) {
        for (uint256 i; i < o.epochs.length; i++) {
            int24 b = _bucket(o.tickLower, c.key.tickSpacing, i);
            require(
                _open(c, b) > o.epochs[i],
                string.concat("part ", vm.toString(i), " did not fill: the price is at tick ", vm.toString(tick))
            );
            uint128 got = c.lens.limitEpoch(c.hook, c.id, true, b, o.epochs[i]).out;
            out += got;
            console.log("limit filled  ", vm.toString(b), "token1", uint256(got));
        }
    }

    /// @dev Takes part i if it filled and is still the owner's: paid exactly what the lens said, out of the claims.
    function _takePart(Ctx memory c, Order memory o, uint256 i) internal returns (bool) {
        int24 b = _bucket(o.tickLower, c.key.tickSpacing, i);
        uint64 e = o.epochs[i];
        if (_open(c, b) <= e || _size(c, b, e, o.owner) == 0) return false;
        (uint256 a0, uint256 a1) = c.lens.limitOwed(c.hook, c.id, true, b, e, o.owner);
        (uint256 h0, uint256 h1) = _held(c);
        vm.startBroadcast();
        IAccess0x1Book(address(c.hook)).take(c.key, b, true, e);
        vm.stopBroadcast();
        require(_size(c, b, e, o.owner) == 0, "the part is still there");
        (uint256 h0After, uint256 h1After) = _held(c);
        require(h0 - h0After == a0 && h1 - h1After == a1, "the hook's order claims did not fall by the payout");
        console.log("limit took    ", vm.toString(b), "epoch", uint256(e));
        console.log("limit owed token0", a0);
        console.log("limit owed token1", a1);
        return true;
    }

    /// @dev Cancels part i if it is still waiting: its bucket falls by exactly its liquidity, and the last out unmarks it.
    function _cancelPart(Ctx memory c, Order memory o, uint256 i) internal returns (bool) {
        int24 b = _bucket(o.tickLower, c.key.tickSpacing, i);
        uint64 e = o.epochs[i];
        uint128 size = _size(c, b, e, o.owner);
        if (_open(c, b) != e || size == 0) return false;
        uint128 l = c.lens.limitEpoch(c.hook, c.id, true, b, e).liquidity;
        vm.startBroadcast();
        IAccess0x1Book(address(c.hook)).cancel(c.key, b, true);
        vm.stopBroadcast();
        require(_size(c, b, e, o.owner) == 0, "the part is still there");
        require(
            c.lens.limitEpoch(c.hook, c.id, true, b, e).liquidity == l - size,
            "the bucket did not fall by the part's liquidity"
        );
        require(
            c.lens.limitLive(c.hook, c.id, true, b, c.key.tickSpacing) == (l != size),
            "the bucket's bitmap bit is wrong"
        );
        console.log("limit cancelled", vm.toString(b), "liq", uint256(size));
        return true;
    }

    /// @dev The ask bucket's open epoch (0 for a bucket never used).
    function _open(Ctx memory c, int24 b) internal view returns (uint64 e) {
        (e,) = c.lens.limitOpenEpoch(c.hook, c.id, true, b);
    }

    /// @dev An owner's ask in one epoch of a bucket, as liquidity.
    function _size(Ctx memory c, int24 b, uint64 e, address owner) internal view returns (uint128) {
        return c.lens.limitSize(c.hook, c.id, true, b, e, owner);
    }

    /// @dev The PoolManager claims the hook holds for limit orders, in token0 and token1.
    function _held(Ctx memory c) internal view returns (uint256, uint256) {
        return (c.lens.limitHeld(c.hook, c.key.currency0), c.lens.limitHeld(c.hook, c.key.currency1));
    }

    // ── the swap ─────────────────────────────────────────────────────────────────────────────

    /// @notice What: the token1 a swap selling token1 needs, fee included, to carry the price from where it is to
    ///         `target`, read from the pool's own state.
    /// @dev How: as v4's Pool.swap does it, spacing by spacing: over each stretch, SqrtPriceMath's token1 for the
    ///      active liquidity (rounded up), plus the fee on it (rounded up, as SwapMath charges a step that reaches its
    ///      end); at each tick crossed upwards, its net liquidity is added. Exact input then ends at or just past the
    ///      target: what is left after a step's fee is never less than the step's input.
    function _toReach(Ctx memory c, int24 target) internal view returns (uint256 amountIn) {
        IPoolManager pm = _manager(c.d);
        (uint160 sqrtP, int24 tick,,) = pm.getSlot0(c.id);
        uint160 sqrtTarget = TickMath.getSqrtPriceAtTick(target);
        require(sqrtP < sqrtTarget, "the price is already past the order");
        uint24 fee = _swapFee(pm, c.id);
        uint128 l = pm.getLiquidity(c.id);
        int24 s = c.key.tickSpacing;
        for (int24 next = _floor(tick, s) + s; sqrtP < sqrtTarget; next += s) {
            uint160 sqrtNext = next < target ? TickMath.getSqrtPriceAtTick(next) : sqrtTarget;
            uint256 step = SqrtPriceMath.getAmount1Delta(sqrtP, sqrtNext, l, true);
            amountIn += step + FullMath.mulDivRoundingUp(step, fee, ProtocolFeeLibrary.PIPS_DENOMINATOR - fee);
            sqrtP = sqrtNext;
            if (next < target) l = _crossUp(pm, c.id, next, l);
        }
    }

    /// @dev The fee a swap selling token1 pays: the pool's LP fee, with the protocol's one-for-zero share folded in
    ///      where it is set (Pool.swap's own rule).
    function _swapFee(IPoolManager pm, PoolId id) internal view returns (uint24) {
        (,, uint24 protocolFee, uint24 lpFee) = pm.getSlot0(id);
        uint16 pf = protocolFee.getOneForZeroFee();
        return pf == 0 ? lpFee : pf.calculateSwapFee(lpFee);
    }

    /// @dev The active liquidity once the price crosses `tick` upwards.
    function _crossUp(IPoolManager pm, PoolId id, int24 tick, uint128 l) internal view returns (uint128) {
        (, int128 net) = pm.getTickLiquidity(id, tick);
        // forge-lint: disable-next-line(unsafe-typecast)
        l = net < 0 ? l - uint128(-net) : l + uint128(net);
        require(l != 0, "the pool has no liquidity on the way to the order");
        return l;
    }

    /// @dev One swap selling token1 through the chain's own v4 router, exact input, no hook data, minimum 0 (a
    ///      demonstration: the amount was worked out to the unit just before).
    function _swap(Ctx memory c, uint256 amountIn) internal returns (BalanceDelta delta) {
        vm.startBroadcast();
        _approve(c.d.token1, c.d.swapRouter);
        // The gas limit is set, not left to forge: forge sizes a transaction from the gas its simulation used, and a
        // swap that fills must still have FILL_GAS_NEEDED at afterSwap or it reverts FillOutOfGas (measured 2026-11-05:
        // forge's own limit, 488,572 for the whole script, reverted on chain).
        delta = _router(c.d).swapExactTokensForTokens{gas: _kit().limitCrossGas}({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: false,
            poolKey: c.key,
            hookData: "",
            receiver: msg.sender,
            deadline: block.timestamp + _kit().swapDeadline
        });
        vm.stopBroadcast();
    }

    // ── the record ───────────────────────────────────────────────────────────────────────────

    /// @dev Beside the deployment record, and like it named anvil-<chainId> on a local node or a fork.
    function _orderPath() internal returns (string memory) {
        string memory name = string.concat(_isAnvil() ? "anvil-" : "", vm.toString(block.chainid), "-limit.json");
        return string.concat(vm.projectRoot(), "/deployments/", name);
    }

    function _readOrder(Ctx memory c) internal returns (Order memory o) {
        string memory path = _orderPath();
        require(vm.exists(path), "no limit order on record: run place() first");
        string memory j = vm.readFile(path);
        require(
            vm.parseJsonBytes32(j, ".poolId") == PoolId.unwrap(c.id),
            "the order on record is for another pool: take or cancel it there, or remove the record"
        );
        o.owner = vm.parseJsonAddress(j, ".owner");
        // place() wrote a usable tick, so it fits int24.
        // forge-lint: disable-next-line(unsafe-typecast)
        o.tickLower = int24(vm.parseJsonInt(j, ".tickLower"));
        uint256[] memory e = vm.parseJsonUintArray(j, ".epochs");
        require(e.length != 0 && e.length <= PARTS, "the order on record is malformed");
        o.epochs = new uint64[](e.length);
        for (uint256 i; i < e.length; i++) {
            // place() wrote epochs read as uint64.
            // forge-lint: disable-next-line(unsafe-typecast)
            o.epochs[i] = uint64(e[i]);
        }
    }

    /// @dev A dry run (no --broadcast) writes nothing, as with the deployment record.
    function _saveOrder(Ctx memory c, Order memory o) internal {
        if (!_sending()) return;
        uint256[] memory e = new uint256[](o.epochs.length);
        for (uint256 i; i < e.length; i++) {
            e[i] = o.epochs[i];
        }
        string memory k = "limit";
        vm.serializeBytes32(k, "poolId", PoolId.unwrap(c.id));
        vm.serializeAddress(k, "owner", o.owner);
        vm.serializeInt(k, "tickLower", o.tickLower);
        string memory j = vm.serializeUint(k, "epochs", e);
        vm.writeJson(j, _orderPath());
    }

    /// @dev Once no part is left with the owner, filled or waiting, the record goes.
    function _endIfDone(Ctx memory c, Order memory o) internal {
        for (uint256 i; i < o.epochs.length; i++) {
            int24 b = _bucket(o.tickLower, c.key.tickSpacing, i);
            if (_size(c, b, o.epochs[i], o.owner) != 0) {
                console.log("limit parts left on record");
                return;
            }
        }
        if (_sending()) vm.removeFile(_orderPath());
        console.log("limit order done, record removed");
    }

    function _sending() internal view returns (bool) {
        return vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
    }

    // ── ticks ────────────────────────────────────────────────────────────────────────────────

    /// @dev Bucket i of an order: an ask's parts go up from its first.
    function _bucket(int24 lower, int24 s, uint256 i) internal pure returns (int24) {
        // i is below PARTS.
        // forge-lint: disable-next-line(unsafe-typecast)
        return lower + int24(int256(i)) * s;
    }

    /// @dev The lower tick of the bucket holding `tick`, rounded towards minus infinity.
    function _floor(int24 tick, int24 s) internal pure returns (int24) {
        int24 q = tick / s;
        if (tick < 0 && tick % s != 0) q--;
        return q * s;
    }
}
