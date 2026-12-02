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
import {ChainlinkSource} from "../src/price/ChainlinkSource.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {ISafe} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";
import {KitPool} from "./utils/KitPool.sol";
import {MainnetKit} from "./MainnetKit.s.sol";

/// The first pool of the build named Hook (src/Hook.sol, bits 0x28C0): the kit's own pool (script/MainnetKit.s.sol, stage 2) with
/// every switch the live pool has (receipts, signed standing exits, the swap-fee share and its two lists, a pot of its own
/// with the human check and its terms), opened at Chainlink's price with its first deposit in the same run. ONE difference:
/// the fee is FIXED in the key (0.05%), because this build refuses a changing-fee key, so the settings carry no curve.
/// Run only through script/hook-pool.sh.
contract HookPool is MainnetKit {
    using PoolIdLibrary for PoolKey;

    uint24 internal constant FIXED_FEE = 500; // 0.05%, the live pool's base fee, here the whole fee
    int24 internal constant FIXED_SPACING = 10;

    function hookKey(address hook) public view returns (PoolKey memory) {
        Net memory n = net();
        return PoolKey(Currency.wrap(n.coin0), Currency.wrap(n.coin1), FIXED_FEE, FIXED_SPACING, IHooks(hook));
    }

    /// The kit's pool settings without the curve. MANAGER_FEE_BPS is the curator's share of gain (the hook's limit is 2,000).
    function hookSettings(address curator, address source, uint16 shareBps) public view returns (Store.Settings memory s) {
        s = poolSettings(curator, source, shareBps);
        s.feeBase = 0;
        s.feeCap = 0;
        s.gapSlope = 0;
        s.moveSlope = 0;
        s.flow = 0;
        uint256 fee = vm.envUint("MANAGER_FEE_BPS");
        require(fee <= 2000, "MANAGER_FEE_BPS: at most 2,000");
        s.feeCapBps = uint16(fee);
    }

    function _hook() internal view returns (Mandate hook) {
        hook = Mandate(vm.envAddress("HOOK"));
        require(uint160(address(hook)) & 0x3FFF == 0x28C0, "HOOK is not the build named Hook (bits 0x28C0)");
        require(address(hook.poolManager()) == address(net().manager), "HOOK is not this chain's hook");
    }

    /// Sends nothing: the first deposit hookPool() would make now.
    function hookSeed() external view {
        Mandate hook = _hook();
        (, KitPool.Plan memory p) = _plan(hook, hookKey(address(hook)));
        _logPlan(p);
    }

    /// Six transactions: the pot's creation, OPEN with the lists, the coin1 approval, the first deposit, and the Safe's two
    /// calls on the pot (the human check, the pool's terms).
    function hookPool() external returns (PoolId id) {
        Net memory n = net();
        _checkChain(n);
        Mandate hook = _hook();
        address source = address(hook.sources());
        address safe = ChainlinkSource(source).owner();
        PoolKey memory k = hookKey(address(hook));
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        Store.Settings memory s = hookSettings(msg.sender, source, uint16(share));
        KitPool.checkKey(k, s);
        require(hook.settingsOf(k.toId()).curator == address(0), "this pool is already open");
        (uint160 sqrtP, KitPool.Plan memory p) = _plan(hook, k);
        require(IERC20(n.coin1).balanceOf(msg.sender) >= p.max1 && msg.sender.balance > p.max0, "the sender does not hold the first deposit");
        HumanRebate pot = _open(hook, k, s, p, safe);
        id = k.toId();
        KitPool.checkSeeded(hook, k, s, sqrtP, p, msg.sender);
        _checkHookPool(hook, id, s, address(pot));
        _potTerms(n, k, pot, safe);
        _logPlan(p);
        console2.log("POT", address(pot));
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
    }

    function _open(Mandate hook, PoolKey memory k, Store.Settings memory s, KitPool.Plan memory p, address safe)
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
        _checkPot(pot, hook, safe);
        require(address(pot.human()) == address(check), "the pot's human check");
        _checkSafe(safe, calls + 1);
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }

    function _checkHookPool(Mandate hook, PoolId id, Store.Settings memory s, address pot) internal view {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.source == s.source && got.curator == msg.sender && got.feeBase == 0 && got.feeCap == 0 && got.flow == 0
                && got.receipts == 1 && got.standing == 1 && got.shareBps == s.shareBps && got.feeCapBps == s.feeCapBps
                && got.maxAge == MAX_AGE && got.registry == address(0),
            "settings readback"
        );
        address[] memory owners = vm.envAddress("SPLIT_TO", ",");
        uint256[] memory fileBps = vm.envUint("SPLIT_BPS", ",");
        PotLists.check(hook.splitOf(id), owners, fileBps, pot);
        PotLists.check(hook.shareOf(id), owners, fileBps, pot);
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    /// FORK ONLY (the wrapper runs it on a local anvil, never on a network): a swap each way through a plain test router
    /// with no hookData, what the hook then owes the pot from the swap-fee share, and the depositor taking half of its
    /// shares out. Proves the fixed-fee pool trades, shares its fees and pays out with no swap delta from the hook.
    function hookProve() external {
        Mandate hook = _hook();
        PoolKey memory k = hookKey(address(hook));
        PoolId id = k.toId();
        uint256 ethIn = vm.envUint("SWAP_WEI");
        address usdc = Currency.unwrap(k.currency1);
        PoolSwapTest.TestSettings memory plain = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        vm.startBroadcast();
        PoolSwapTest router = new PoolSwapTest(hook.poolManager());
        uint256 before1 = IERC20(usdc).balanceOf(msg.sender);
        router.swap{value: ethIn}(
            k, SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}), plain, ""
        );
        uint256 got = IERC20(usdc).balanceOf(msg.sender) - before1;
        require(got != 0, "ETH to USDC paid nothing");
        IERC20(usdc).approve(address(router), got);
        BalanceDelta d = router.swap(
            k, SwapParams({zeroForOne: false, amountSpecified: -int256(got), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}), plain, ""
        );
        require(d.amount1() == -int256(uint256(got)) && d.amount0() > 0, "USDC to ETH");
        uint256 half = hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) / 2;
        (uint256 out0, uint256 out1) = hook.exit(k, half, 0, 0, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(out0 != 0 && out1 != 0, "the exit did not pay both coins");
        (uint256 owed0, uint256 owed1) = hook.owedOf(id, vm.envAddress("POT"));
        console2.log("SWAP_OUT_USDC", got);
        console2.log("SWAP_BACK_WEI", uint256(uint128(d.amount0())));
        console2.log("EXIT0", out0);
        console2.log("EXIT1", out1);
        console2.log("POT_OWED0", owed0);
        console2.log("POT_OWED1", owed1);
    }
}
