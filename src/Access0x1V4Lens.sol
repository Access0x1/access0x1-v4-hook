// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";
import {CuratorMath} from "./CuratorMath.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";
import {Access0x1Compass} from "./Access0x1Compass.sol";
import {Access0x1Intents} from "./Access0x1Intents.sol";
import {IStrategyRegistry} from "./IStrategy.sol";
import {ExactRead} from "./ExactRead.sol";

/// @title Access0x1V4Lens
/// @notice Every read of Access0x1V4Hook in one place: a pool's rules, bounds and live state, its Chainlink price and
///         volatility, the LPs' holdings, the value/hold ratio the performance fee is paid on, the capacity, and the
///         digest a curator signs. It holds nothing and writes nothing; nothing on chain depends on it.
/// @dev The hook has no views of its own (it would not fit the 24,576-byte limit); it offers its raw storage through
///      extsload, and this contract decodes it. The slots below are the hook's storage layout
///      (`forge inspect Access0x1V4Hook storageLayout`); Access0x1V4Hook.t.sol checks the decoding against the hook's
///      behaviour, so a layout change that breaks the lens fails the tests.
contract Access0x1V4Lens {
    using StateLibrary for IPoolManager;

    /// @dev ERC6909 takes slots 0-2, ERC6909TokenSupply slot 3; then the hook's two mappings.
    uint256 internal constant RULES_SLOT = 4;
    uint256 internal constant STATE_SLOT = 5;
    uint256 internal constant BOUNDS_SLOT = 6;
    uint256 internal constant SEEN_SLOT = 7;
    uint256 internal constant NONCES_SLOT = 8;
    uint256 internal constant RULES_WORDS = 6;
    uint256 internal constant STATE_WORDS = 13;
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant SALT = bytes32("A0X1");

    /// @notice What: a pool's money rules, as fixed at openPool.
    function rules(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1V4Hook.Rules memory r) {
        bytes32[] memory w = hook.extsload(_slots(id, RULES_SLOT, RULES_WORDS));
        // Each field is read at its offset and width in the packed word, so every narrowing cast is exact.
        // forge-lint: disable-start(unsafe-typecast)
        r.curator = address(uint160(uint256(w[0])));
        r.credential = address(uint160(uint256(w[1])));
        r.credentialId = w[2];
        uint256 p = uint256(w[3]);
        r.minMove = uint24(p);
        r.feeBps = uint16(p >> 24);
        r.vestPeriod = uint32(p >> 40);
        r.capStart = uint128(p >> 72);
        r.capMax = uint128(uint256(w[4]));
        r.plugin = address(uint160(uint256(w[5])));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: a pool's live state: the range, the idle claims, the hold basket, the fee and vesting state, the
    ///         record.
    function state(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1V4Hook.State memory s) {
        bytes32[] memory w = hook.extsload(_slots(id, STATE_SLOT, STATE_WORDS));
        // forge-lint: disable-start(unsafe-typecast)
        uint256 p = uint256(w[0]);
        s.lower = int24(uint24(p));
        s.upper = int24(uint24(p >> 24));
        s.lastObserved = uint64(p >> 48);
        s.lastMoved = uint64(p >> 112);
        p = uint256(w[1]);
        s.idle0 = uint128(p);
        s.idle1 = uint128(p >> 128);
        s.hold0 = uint256(w[2]);
        s.hold1 = uint256(w[3]);
        s.hwm = uint256(w[4]);
        s.unvested = uint256(w[5]);
        s.clawBase = uint256(w[6]);
        s.clawLevel = uint256(w[7]);
        p = uint256(w[8]);
        s.vestFrom = uint64(p);
        s.vestUntil = uint64(p >> 64);
        s.fees0 = uint256(w[9]);
        s.fees1 = uint256(w[10]);
        s.feesValue = uint256(w[11]);
        p = uint256(w[12]);
        s.moves = uint32(p);
        s.intentMoves = uint32(p >> 32);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: where a pool's range may go, as fixed at openPool.
    function bounds(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1Compass.Bounds memory b) {
        bytes32[] memory w = hook.extsload(_slots(id, BOUNDS_SLOT, 3));
        // forge-lint: disable-start(unsafe-typecast)
        b.strategy = address(uint160(uint256(w[0])));
        uint256 p = uint256(w[1]);
        b.registry = address(uint160(p));
        b.wMin = uint24(p >> 160);
        b.wMax = uint24(p >> 184);
        b.oMax = uint24(p >> 208);
        b.maxAge = uint32(uint256(w[2]));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: the pool's Chainlink price now, by the hook's own rule: live only when the source answers exactly,
    ///         inside the protocol's price range, and no older than the pool's maxAge. The hook values everything at this
    ///         price and nothing else.
    function price(Access0x1V4Hook hook, PoolId id) public view returns (bool live, uint160 sqrtP, int24 tick) {
        (bool ok, uint256 p, uint256 updatedAt) = _answer(hook, id);
        if (ok) {
            (live, sqrtP) = Access0x1Compass.live(p, updatedAt, bounds(hook, id).maxAge);
            if (live) tick = TickMath.getTickAtSqrtPrice(sqrtP);
        }
    }

    /// @dev The price source's raw answer for the pool's pair, read the hook's way (gas cap, exact size).
    function _answer(Access0x1V4Hook hook, PoolId id) internal view returns (bool ok, uint256 p, uint256 updatedAt) {
        bytes32[] memory slots = new bytes32[](2);
        uint256 base = uint256(keccak256(abi.encode(PoolId.unwrap(id), SEEN_SLOT)));
        slots[0] = bytes32(base + 1);
        slots[1] = bytes32(base + 2);
        bytes32[] memory w = hook.extsload(slots);
        bytes memory ret;
        (ok, ret) = ExactRead.call(
            address(hook.referencePrice()),
            Access0x1Compass.PRICE_GAS,
            abi.encodeCall(
                IReferencePrice.referencePrice,
                // forge-lint: disable-next-line(unsafe-typecast)
                (Currency.wrap(address(uint160(uint256(w[0])))), Currency.wrap(address(uint160(uint256(w[1])))))
            ),
            64
        );
        if (ok) (p, updatedAt) = abi.decode(ret, (uint256, uint256));
    }

    /// @notice What: the Chainlink price's tick at the pool's last re-centre.
    function priceTick(Access0x1V4Hook hook, PoolId id) public view returns (int24) {
        (int24 t,) = _seen(hook, id);
        return t;
    }

    function volatility(Access0x1V4Hook hook, PoolId id) external view returns (uint24) {
        (, uint24 vol) = _seen(hook, id);
        return vol;
    }

    /// @notice What: whether the pool takes no new money (its strategy was removed from its registry). Same rule as the
    ///         hook: a registry that reverts or answers badly counts as "not listed".
    function closeOnly(Access0x1V4Hook hook, PoolId id) external view returns (bool) {
        Access0x1Compass.Bounds memory b = bounds(hook, id);
        if (b.registry == address(0)) return false;
        (bool ok, bytes memory ret) = ExactRead.call(
            b.registry, Access0x1Compass.READ_GAS, abi.encodeCall(IStrategyRegistry.isListed, (b.strategy)), 32
        );
        return !(ok && abi.decode(ret, (uint256)) == 1);
    }

    /// @notice What: the nonce the pool's next signed intent must carry.
    function nonce(Access0x1V4Hook hook, PoolId id) public view returns (uint256) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = keccak256(abi.encode(PoolId.unwrap(id), NONCES_SLOT));
        return uint256(hook.extsload(slots)[0]);
    }

    /// @notice What: the EIP-712 digest a curator signs to move `hook`'s range for pool `id` (domain: name
    ///         "Access0x1V4Hook", version "1", this chain, the hook's address).
    function digest(Access0x1V4Hook hook, PoolId id, int24 tickLower, int24 tickUpper, uint256 n, uint256 deadline)
        external
        view
        returns (bytes32)
    {
        return Access0x1Intents.digest(address(hook), id, tickLower, tickUpper, n, deadline);
    }

    /// @notice What: the liquidity in the hook's range now.
    function liquidity(Access0x1V4Hook hook, PoolId id) public view returns (uint128) {
        Access0x1V4Hook.State memory s = state(hook, id);
        return hook.poolManager()
            .getPositionLiquidity(id, Position.calculatePositionKey(address(hook), s.lower, s.upper, SALT));
    }

    /// @notice What: everything the pool's LPs own at the current pool price (range tokens plus idle claims), without
    ///         the fees not yet collected.
    function holdings(Access0x1V4Hook hook, PoolId id) external view returns (uint256 a0, uint256 a1) {
        (uint160 sqrtP,,,) = hook.poolManager().getSlot0(id);
        return _holdings(hook, id, sqrtP);
    }

    /// @notice What: the pool's value against holding, at the live Chainlink price (reverts NoPrice when stale): 1e18 = exactly what holding would give. The
    ///         performance fee is paid only on rises of this above its high-water mark.
    function ratio(Access0x1V4Hook hook, PoolId id) public view returns (uint256) {
        Access0x1V4Hook.State memory s = state(hook, id);
        uint160 sqrtP = _livePrice(hook, id);
        uint256 hold = CuratorMath.value(s.hold0, s.hold1, sqrtP);
        if (hold == 0) return 0;
        (uint256 a0, uint256 a1) = _holdings(hook, id, sqrtP);
        return FullMath.mulDiv(CuratorMath.value(a0, a1, sqrtP), CuratorMath.ONE, hold);
    }

    /// @notice What: the pool's value in token1 at the live Chainlink price and the capacity it may grow to now.
    function valueAndCap(Access0x1V4Hook hook, PoolId id) external view returns (uint256 v, uint256 cap) {
        Access0x1V4Hook.Rules memory r = rules(hook, id);
        Access0x1V4Hook.State memory s = state(hook, id);
        uint160 sqrtP = _livePrice(hook, id);
        (uint256 a0, uint256 a1) = _holdings(hook, id, sqrtP);
        v = CuratorMath.value(a0, a1, sqrtP);
        uint256 grown = uint256(r.capStart) + hook.CAPACITY_GROWTH() * s.feesValue;
        cap = grown < r.capMax ? grown : r.capMax;
    }

    function _holdings(Access0x1V4Hook hook, PoolId id, uint160 sqrtP) internal view returns (uint256 a0, uint256 a1) {
        Access0x1V4Hook.State memory s = state(hook, id);
        (a0, a1) = CuratorMath.amountsFor(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), liquidity(hook, id)
        );
        a0 += s.idle0;
        a1 += s.idle1;
    }

    function _livePrice(Access0x1V4Hook hook, PoolId id) internal view returns (uint160 sqrtP) {
        bool live;
        (live, sqrtP,) = price(hook, id);
        if (!live) revert Access0x1Compass.NoPrice();
    }

    /// @dev Seen's third word packs currency1 (20 bytes), spacing, priceTick, vol and goodWidth (3 bytes each).
    function _seen(Access0x1V4Hook hook, PoolId id) internal view returns (int24 tick, uint24 vol) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = bytes32(uint256(keccak256(abi.encode(PoolId.unwrap(id), SEEN_SLOT))) + 2);
        uint256 p = uint256(hook.extsload(slots)[0]);
        // forge-lint: disable-start(unsafe-typecast)
        tick = int24(uint24(p >> 184));
        vol = uint24(p >> 208);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @dev `n` consecutive slots of a mapping's struct value: keccak256(id . mappingSlot) + i.
    function _slots(PoolId id, uint256 mappingSlot, uint256 n) internal pure returns (bytes32[] memory slots) {
        bytes32 base = keccak256(abi.encode(PoolId.unwrap(id), mappingSlot));
        slots = new bytes32[](n);
        for (uint256 i; i < n; i++) {
            slots[i] = bytes32(uint256(base) + i);
        }
    }
}
