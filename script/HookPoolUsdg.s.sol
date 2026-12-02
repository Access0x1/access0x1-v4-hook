// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {ISafe} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";
import {KitPool} from "./utils/KitPool.sol";
import {RobinhoodChain} from "./RobinhoodChain.s.sol";

interface IPrice {
    function price(Currency currency0, Currency currency1) external view returns (uint160, uint256);
    function owner() external view returns (address);
}

/// The first pool of the build named Hook on Robinhood Chain: ETH / USDG (Paxos's dollar) at a FIXED 0.05%, tick spacing 10,
/// priced by the kit's own gate (Chainlink's ETH / USD and USDG / USD feeds), with the switches the kit's ETH / USDG pool has
/// (receipts, standing exits, the swap-fee share and its lists, a pot of its own with the human check and terms) and no fee
/// curve. Opened with its first deposit in the same run. Run only through script/hook-pool-usdg.sh.
contract HookPoolUsdg is RobinhoodChain {
    using PoolIdLibrary for PoolKey;

    function usdgKey(address hook) public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(address(0)), Currency.wrap(USDG), 500, ETH_SPACING, IHooks(hook));
    }

    function usdgSettings(address curator, address source, uint16 shareBps) public view returns (Store.Settings memory s) {
        s = ethPoolSettings(curator, source, shareBps);
        s.feeBase = 0;
        s.feeCap = 0;
        s.gapSlope = 0;
        s.moveSlope = 0;
        s.flow = 0;
        uint256 fee = vm.envUint("MANAGER_FEE_BPS");
        require(fee <= 2000, "MANAGER_FEE_BPS: at most 2,000");
        s.feeCapBps = uint16(fee);
    }

    function _usdgHook() internal view returns (Mandate hook) {
        require(block.chainid == 4663, "Robinhood Chain only");
        hook = Mandate(vm.envAddress("HOOK"));
        require(uint160(address(hook)) & 0x3FFF == 0x28C0, "HOOK is not the build named Hook (bits 0x28C0)");
    }

    function _usdgPlan(Mandate hook) internal view returns (uint160 sqrtP, KitPool.Plan memory p) {
        PoolKey memory k = usdgKey(address(hook));
        (sqrtP,) = IPrice(address(hook.sources())).price(k.currency0, k.currency1);
        require(sqrtP != 0, "no price for ETH / USDG from the gate");
        p = KitPool.plan(sqrtP, WIDTH, ETH_SPACING, true, vm.envUint("SEED1"));
    }

    function _logUsdg(KitPool.Plan memory p) internal pure {
        console2.log("SHARES", p.shares);
        console2.log("MAX0", p.max0);
        console2.log("MAX1", p.max1);
    }

    /// Sends nothing: the first deposit usdgPool() would make now.
    function usdgSeed() external view {
        (, KitPool.Plan memory p) = _usdgPlan(_usdgHook());
        _logUsdg(p);
    }

    /// Six transactions: the pot's creation, OPEN with the lists, the USDG approval, the first deposit, the Safe's two calls on the pot.
    function usdgPool() external returns (PoolId id) {
        Mandate hook = _usdgHook();
        address source = address(hook.sources());
        address safe = IPrice(source).owner();
        PoolKey memory k = usdgKey(address(hook));
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        Store.Settings memory s = usdgSettings(msg.sender, source, uint16(share));
        KitPool.checkKey(k, s);
        require(hook.settingsOf(k.toId()).curator == address(0), "this pool is already open");
        (uint160 sqrtP, KitPool.Plan memory p) = _usdgPlan(hook);
        require(IERC20(USDG).balanceOf(msg.sender) >= p.max1 && msg.sender.balance > p.max0, "the sender does not hold the first deposit");
        HumanRebate pot = _usdgOpen(hook, k, s, p, safe);
        _usdgTerms(pot, k, safe, s.maxAge);
        id = k.toId();
        KitPool.checkSeeded(hook, k, s, sqrtP, p, msg.sender);
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.feeCap == 0 && got.feeBase == 0 && got.feeCapBps == s.feeCapBps && got.shareBps == s.shareBps
                && got.receipts == 1 && got.standing == 1 && got.source == source,
            "settings readback"
        );
        PotLists.check(hook.shareOf(id), vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), address(pot));
        _logUsdg(p);
        console2.log("POT", address(pot));
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
    }

    function _usdgOpen(Mandate hook, PoolKey memory k, Store.Settings memory s, KitPool.Plan memory p, address safe)
        internal
        returns (HumanRebate pot)
    {
        IHuman check = IHuman(vm.envAddress("HUMAN_CHECK"));
        uint256 calls = ISafe(safe).nonce();
        vm.startBroadcast();
        pot = new HumanRebate(hook, safe);
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), address(pot));
        (, uint256 paid0, uint256 paid1) = KitPool.openAndSeed(hook, k, s, WIDTH, Store.Lists(to, bps, to, bps), p, msg.sender);
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setHuman, (check)));
        vm.stopBroadcast();
        require(address(pot.hook()) == address(hook) && pot.safe() == safe && address(pot.human()) == address(check), "the pot");
        _checkSafe(safe, calls + 1);
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }

    function _usdgTerms(HumanRebate pot, PoolKey memory k, address safe, uint256 maxAge) internal {
        uint112 cap0 = PotLists.dailyCap(address(0), ETH_USD, maxAge);
        uint112 cap1 = PotLists.dailyCap(USDG, USDG_USD, maxAge);
        uint16 rate = uint16(pot.MAX_RATE_BPS());
        vm.startBroadcast();
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setTerms, (k, rate, cap0, cap1)));
        vm.stopBroadcast();
        (uint16 gotRate, uint112 got0, uint112 got1) = pot.termsOf(k.toId());
        require(gotRate == rate && got0 == cap0 && got1 == cap1, "the pot's terms");
    }

    /// FORK ONLY: a swap each way through a plain test router with no hookData, then half the shares out.
    function usdgProve() external {
        Mandate hook = _usdgHook();
        PoolKey memory k = usdgKey(address(hook));
        uint256 ethIn = vm.envUint("SWAP_WEI");
        PoolSwapTest.TestSettings memory plain = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        vm.startBroadcast();
        PoolSwapTest router = new PoolSwapTest(hook.poolManager());
        uint256 before1 = IERC20(USDG).balanceOf(msg.sender);
        router.swap{value: ethIn}(
            k, SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}), plain, ""
        );
        uint256 got = IERC20(USDG).balanceOf(msg.sender) - before1;
        require(got != 0, "ETH to USDG paid nothing");
        IERC20(USDG).approve(address(router), got);
        BalanceDelta d = router.swap(
            k, SwapParams({zeroForOne: false, amountSpecified: -int256(got), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}), plain, ""
        );
        require(d.amount0() > 0, "USDG to ETH");
        uint256 half = hook.balanceOf(msg.sender, uint256(PoolId.unwrap(k.toId()))) / 2;
        (uint256 out0, uint256 out1) = hook.exit(k, half, 0, 0, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(out0 != 0 && out1 != 0, "the exit did not pay both coins");
        console2.log("SWAP_OUT_USDG", got);
        console2.log("EXIT0", out0);
        console2.log("EXIT1", out1);
    }
}
