// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {BaseScript} from "script/base/BaseScript.sol";
import {KitReader} from "test/utils/KitReader.sol";

/// @notice Every chain's settings in config.toml parse and pass the scripts' checks; the hook itself accepts a pool
///         opened with them; and each check, broken on purpose, stops with its own message.
contract ConfigTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    /// @dev The chains config.toml carries settings for: the five live chains and plain anvil.
    uint256[6] internal CHAINS = [uint256(130), 1301, 84532, 421614, 46630, 31337];

    KitReader internal reader;
    BaseScript.Kit internal good;
    Access0x1V4Hook internal hook;
    MockReference internal ref;

    function setUp() public {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(0x28C0 | (uint160(1) << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false)), where);
        hook = Access0x1V4Hook(payable(where));
        vm.chainId(1301);
        reader = new KitReader();
        good = reader.read();
        assertGt(good.tickSpacing, 1, "the off-grid checks below need a spacing above 1");
    }

    // ── every chain ──────────────────────────────────────────────────────────────────────────

    function test_everyChainHasEverySettingAndPassesTheChecks() public {
        for (uint256 i; i < CHAINS.length; i++) {
            vm.chainId(CHAINS[i]);
            KitReader r = new KitReader();
            BaseScript.Kit memory k = r.read(); // reverts with the key's name if one is missing or out of range
            r.check(k);
            assertLe(k.feeBps, hook.MAX_FEE_BPS(), "pool_fee_bps above the hook's limit");
        }
    }

    /// @dev Unichain mainnet (130): the values the Safe's first pool opens with. A change here changes the mainnet
    ///      calldata the owner signs, so it is pinned.
    function test_unichainMainnetSettingsArePinned() public {
        vm.chainId(130);
        BaseScript.Kit memory k = new KitReader().read();
        assertEq(k.fee, 500, "pool_fee");
        assertEq(k.tickSpacing, 10, "pool_tick_spacing");
        assertEq(k.minMove, 60, "pool_min_move");
        assertEq(k.feeBps, 1000, "pool_fee_bps");
        assertEq(k.vestPeriod, 7 days, "pool_vest_seconds");
        assertEq(k.capStart, uint128(type(uint128).max >> 2), "pool_cap_start");
        assertEq(k.capMax, uint128(type(uint128).max >> 1), "pool_cap_max");
        assertEq(k.credential, address(0), "pool_credential");
        assertEq(k.credentialId, bytes32(0), "pool_credential_id");
        assertEq(k.plugin, address(0), "pool_plugin");
        assertEq(k.wMin, 600, "pool_width_min");
        assertEq(k.wMax, 6000, "pool_width_max");
        assertEq(k.oMax, 300, "pool_offset_max");
        assertEq(k.priceAgeMargin, 1 hours, "pool_price_age_margin");
        assertEq(k.strategyBase, 600, "strategy_base");
        assertEq(k.strategyK, 2, "strategy_k");
        assertEq(k.safeDeadline, 1 days, "run_safe_deadline");
    }

    /// @dev The settings are only right if the hook agrees: a pool opened with them on a real hook and PoolManager.
    function test_theHookOpensAPoolWithEveryChainsSettings() public {
        for (uint256 i; i < CHAINS.length; i++) {
            vm.chainId(CHAINS[i]);
            KitReader r = new KitReader();
            BaseScript.Kit memory k = r.read();
            VolatilityStrategy strategy = new VolatilityStrategy(k.strategyBase, k.strategyK);
            address curator = makeAddr(string.concat("curator", vm.toString(CHAINS[i])));
            PoolKey memory key = PoolKey({
                currency0: currency0,
                currency1: currency1,
                fee: k.fee,
                tickSpacing: k.tickSpacing,
                hooks: IHooks(address(hook))
            });
            if (i > 0) key.fee = k.fee + uint24(i); // one pool per key: same settings, a distinct fee
            Access0x1V4Hook.Rules memory rules = r.rulesFrom(k, hook, curator);
            Access0x1Compass.Bounds memory bounds = r.boundsFrom(k, address(strategy), k.standInPriceAge);
            vm.prank(curator);
            hook.openPool(key, rules, bounds);
            (uint160 sqrtP,,,) = manager.getSlot0(key.toId());
            assertGt(sqrtP, 0, "pool not opened");
        }
    }

    // ── a key missing, a value too large, a chain not in the file ────────────────────────────

    function test_aMissingKeyStopsWithItsName() public {
        vm.expectRevert(bytes("config.toml: chain 1301 has no pool_no_such_key"));
        reader.setting("pool_no_such_key", 1);
    }

    function test_aValueAboveItsLimitStopsWithItsName() public {
        vm.expectRevert(bytes("config.toml: pool_fee_bps is above 999"));
        reader.setting("pool_fee_bps", 999);
    }

    function test_aChainNotInTheFileStops() public {
        vm.chainId(999);
        KitReader r = new KitReader();
        vm.expectRevert(bytes("config.toml: chain 999 has no pool_fee"));
        r.read();
    }

    // ── each check, broken on purpose ────────────────────────────────────────────────────────

    function test_theGoodSettingsPass() public view {
        reader.check(good);
    }

    function test_feeAboveTheHooksLimitStops() public {
        BaseScript.Kit memory k = good;
        k.feeBps = hook.MAX_FEE_BPS() + 1;
        vm.expectRevert(bytes("config.toml: pool_fee_bps is above the hook's MAX_FEE_BPS"));
        reader.rulesFrom(k, hook, address(1));
        k.feeBps = hook.MAX_FEE_BPS();
        reader.rulesFrom(k, hook, address(1)); // the limit itself is allowed
    }

    function test_aCredentialOrPluginWithNoCodeStops() public {
        BaseScript.Kit memory k = good;
        k.credential = address(0xC0DE);
        vm.expectRevert(bytes("config.toml: pool_credential has no code on this chain"));
        reader.rulesFrom(k, hook, address(1));
        k = good;
        k.plugin = address(0xC0DE);
        vm.expectRevert(bytes("config.toml: pool_plugin has no code on this chain"));
        reader.rulesFrom(k, hook, address(1));
    }

    function test_zeroTickSpacingStops() public {
        BaseScript.Kit memory k = good;
        k.tickSpacing = 0;
        _broken(k, "config.toml: pool_tick_spacing must be at least 1");
    }

    function test_badCapsStop() public {
        string memory why = "config.toml: pool_cap_start must be above 0 and at most pool_cap_max";
        BaseScript.Kit memory k = good;
        k.capStart = 0;
        _broken(k, why);
        k = good;
        k.capStart = k.capMax + 1;
        _broken(k, why);
    }

    function test_badWidthsStop() public {
        string memory why =
            "config.toml: pool_width_min and pool_width_max must be multiples of pool_tick_spacing, the min above 0 and at most the max";
        BaseScript.Kit memory k = good;
        k.wMin = 0;
        _broken(k, why);
        k = good;
        k.wMin = k.wMin + 1; // off the tick grid
        _broken(k, why);
        k = good;
        k.wMax = k.wMax + 1;
        _broken(k, why);
        k = good;
        k.wMin = k.wMax + 60;
        _broken(k, why);
    }

    function test_offsetNotBelowTheMinimumWidthStops() public {
        BaseScript.Kit memory k = good;
        k.oMax = k.wMin;
        _broken(k, "config.toml: pool_offset_max must be below pool_width_min");
    }

    function test_zeroPriceAgeOrStrategyBaseStops() public {
        BaseScript.Kit memory k = good;
        k.standInPriceAge = 0;
        _broken(k, "config.toml: pool_stand_in_price_age must be above 0");
        k = good;
        k.strategyBase = 0;
        _broken(k, "config.toml: strategy_base must be above 0");
    }

    function test_zeroRunPartsStop() public {
        string memory why =
            "config.toml: run_deposit_bps, run_swap_bps, run_withdraw_bps, run_cow_wait_bps and run_limit_bps must be 1 to 10000";
        BaseScript.Kit memory k = good;
        k.depositBps = 0;
        _broken(k, why);
        k = good;
        k.swapBps = 0;
        _broken(k, why);
        k = good;
        k.withdrawBps = 0;
        _broken(k, why);
        k = good;
        k.cowWaitBps = 0;
        _broken(k, why);
        k = good;
        k.limitBps = 0;
        _broken(k, why);
    }

    function test_crossGasAtOrBelowTheFillFloorStops() public {
        BaseScript.Kit memory k = good;
        k.limitCrossGas = uint32(Access0x1Limits.FILL_GAS_NEEDED);
        _broken(
            k,
            "config.toml: run_limit_cross_gas must be above Access0x1Limits.FILL_GAS_NEEDED, the gas a fill needs left at afterSwap"
        );
        k.limitCrossGas++;
        reader.check(k);
    }

    function test_badLimitSpacingsStop() public {
        string memory why =
            "config.toml: run_limit_spacings must be above 0, and that many spacings and two more must fit in pool_width_min less pool_offset_max";
        BaseScript.Kit memory k = good;
        k.limitSpacings = 0;
        _broken(k, why);
        // The most that fits, then one more.
        k = good;
        uint256 fit = (k.wMin - k.oMax) / uint24(k.tickSpacing) - 2;
        k.limitSpacings = uint24(fit);
        reader.check(k);
        k.limitSpacings = uint24(fit + 1);
        _broken(k, why);
    }

    function test_zeroDeadlinesStop() public {
        string memory why =
            "config.toml: run_swap_deadline, run_intent_deadline, run_safe_deadline, run_cow_wait_blocks and run_token_batch must be above 0";
        BaseScript.Kit memory k = good;
        k.swapDeadline = 0;
        _broken(k, why);
        k = good;
        k.intentDeadline = 0;
        _broken(k, why);
        k = good;
        k.safeDeadline = 0;
        _broken(k, why);
        k = good;
        k.cowWaitBlocks = 0;
        _broken(k, why);
        k = good;
        k.tokenBatch = 0;
        _broken(k, why);
    }

    function test_badRebalanceWidthsStop() public {
        string memory why =
            "config.toml: run_rebalance_narrow and run_rebalance_wide must differ, be multiples of pool_tick_spacing and lie within the pool's widths";
        BaseScript.Kit memory k = good;
        k.rebalanceWide = k.rebalanceNarrow;
        _broken(k, why);
        k = good;
        k.rebalanceNarrow = k.wMin + 1; // off the tick grid (the settings read here have a spacing above 1)
        _broken(k, why);
        k = good;
        k.rebalanceWide = k.wMax + 60;
        _broken(k, why);
        k = good;
        k.rebalanceNarrow = k.wMin - 60;
        _broken(k, why);
    }

    /// @dev Fuzz: any width pair the checks let through, the hook accepts too (the checks are never looser than the
    ///      hook's own).
    function testFuzz_widthsTheChecksPassTheHookAccepts(uint24 wMin, uint24 wMax, uint24 oMax) public {
        BaseScript.Kit memory k = good;
        k.wMin = uint24(bound(wMin, 1, 200)) * 60;
        k.wMax = uint24(bound(wMax, k.wMin / 60, 300)) * 60;
        k.oMax = uint24(bound(oMax, 0, k.wMin - 1));
        k.rebalanceNarrow = k.wMin;
        k.rebalanceWide = k.wMax;
        if (k.wMin == k.wMax) return; // the rebalance pair must differ; that rule is tested above
        // 07_Limit's order and its cross need three spacings inside wMin less oMax; that rule is tested above.
        k.limitSpacings = 1;
        if (k.wMin - k.oMax < 3 * uint24(k.tickSpacing)) return;
        reader.check(k);
        VolatilityStrategy strategy = new VolatilityStrategy(k.strategyBase, k.strategyK);
        address curator = makeAddr("fuzz curator");
        PoolKey memory key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: k.fee,
            tickSpacing: k.tickSpacing,
            hooks: IHooks(address(hook))
        });
        Access0x1V4Hook.Rules memory rules = reader.rulesFrom(k, hook, curator);
        Access0x1Compass.Bounds memory bounds = reader.boundsFrom(k, address(strategy), k.standInPriceAge);
        vm.prank(curator);
        hook.openPool(key, rules, bounds);
    }

    function _broken(BaseScript.Kit memory k, string memory why) internal {
        vm.expectRevert(bytes(why));
        reader.check(k);
    }
}
