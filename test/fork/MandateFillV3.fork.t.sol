// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Mandate} from "../../src/Mandate.sol";
import {MandateFill} from "../../src/helpers/MandateFill.sol";
import {IWETH9, SignedOrder} from "../../src/interfaces/IUniswapX.sol";

// UniswapX V3 Dutch order types, from Uniswap/UniswapX main (src/lib/V3DutchOrderLib.sol, read 2026-12-01): the order type of
// Base, Unichain and Robinhood Chain. Written out here so the test signs exactly what a swapper's wallet signs.
struct YOrderInfo {
    address reactor;
    address swapper;
    uint256 nonce;
    uint256 deadline;
    address additionalValidationContract;
    bytes additionalValidationData;
}

struct YCurve {
    uint256 relativeBlocks;
    int256[] relativeAmounts;
}

struct YInput {
    address token;
    uint256 startAmount;
    YCurve curve;
    uint256 maxAmount;
    uint256 adjustmentPerGweiBaseFee;
}

struct YOutput {
    address token;
    uint256 startAmount;
    YCurve curve;
    address recipient;
    uint256 minAmount;
    uint256 adjustmentPerGweiBaseFee;
}

struct YCosignerData {
    uint256 decayStartBlock;
    address exclusiveFiller;
    uint256 exclusivityOverrideBps;
    uint256 inputAmount;
    uint256[] outputAmounts;
}

struct YV3DutchOrder {
    YOrderInfo info;
    address cosigner;
    uint256 startingBaseFee;
    YInput baseInput;
    YOutput[] baseOutputs;
    YCosignerData cosignerData;
    bytes cosignature;
}

interface IAggregatorV3Base {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IPermit2DomainBase {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

/// UniswapX V3 Dutch orders on Base, filled through the LIVE V3 Dutch reactor out of the LIVE Mandate ETH/USDC pool (Mandate
/// 0x0e35…28c8, pool 0x3821…ebe9). Sends nothing. Runs when
///   BASE_RPC=<a Base endpoint> forge test --match-path test/fork/MandateFillV3.fork.t.sol -vv
contract MandateFillV3ForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    Mandate constant HOOK = Mandate(payable(0x0e35514B94E46FBd75Db57606173f72B3E0628c8));
    address constant REACTOR = 0x000000008a8330B5d1F43A62Bf4C673A49f27ba0; // V3 Dutch, Base
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant ETH_USD = 0x50015f8b17fb2C290Dde41fDc246ed0dcEE93a8b; // Chainlink ETH/USD (shared SVR), Base
    bytes32 constant POOL_ID = 0x382133c248f2906089a0034a88e702f5bdf46824d5aa27272e16b12ca022ebe9;

    bytes constant ORDER_INFO_TYPE =
        "OrderInfo(address reactor,address swapper,uint256 nonce,uint256 deadline,address additionalValidationContract,bytes additionalValidationData)";
    bytes constant TOKEN_PERMISSIONS_TYPE = "TokenPermissions(address token,uint256 amount)";
    bytes constant CURVE_TYPE = "NonlinearDutchDecay(uint256 relativeBlocks,int256[] relativeAmounts)";
    bytes constant INPUT_TYPE =
        "V3DutchInput(address token,uint256 startAmount,NonlinearDutchDecay curve,uint256 maxAmount,uint256 adjustmentPerGweiBaseFee)";
    bytes constant OUTPUT_TYPE =
        "V3DutchOutput(address token,uint256 startAmount,NonlinearDutchDecay curve,address recipient,uint256 minAmount,uint256 adjustmentPerGweiBaseFee)";
    bytes constant ORDER_TYPE =
        "V3DutchOrder(OrderInfo info,address cosigner,uint256 startingBaseFee,V3DutchInput baseInput,V3DutchOutput[] baseOutputs)";

    MandateFill f;
    PoolKey key;
    uint256 swapperKey = 0x5A11;
    uint256 cosignerKey = 0xC051;
    address swapper;
    address keeper = makeAddr("keeper");

    function _setUp() internal returns (bool) {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return false; // offline
        vm.createSelectFork(rpc);
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(USDC),
            fee: 0x800000,
            tickSpacing: 10,
            hooks: IHooks(address(HOOK))
        });
        assertEq(PoolId.unwrap(key.toId()), POOL_ID, "the live pool's key");
        address[] memory rs = new address[](1);
        rs[0] = REACTOR;
        f = new MandateFill(HOOK, rs, IWETH9(WETH));
        swapper = vm.addr(swapperKey);
        return true;
    }

    // ---- the order, signed as a wallet signs it ----

    function _curveHash(YCurve memory c) internal pure returns (bytes32) {
        return keccak256(abi.encode(keccak256(CURVE_TYPE), c.relativeBlocks, keccak256(abi.encodePacked(c.relativeAmounts))));
    }

    function _orderHash(YV3DutchOrder memory o) internal pure returns (bytes32) {
        bytes32 infoHash = keccak256(
            abi.encode(
                keccak256(ORDER_INFO_TYPE),
                o.info.reactor,
                o.info.swapper,
                o.info.nonce,
                o.info.deadline,
                o.info.additionalValidationContract,
                keccak256(o.info.additionalValidationData)
            )
        );
        bytes32 inputHash = keccak256(
            abi.encode(
                keccak256(abi.encodePacked(INPUT_TYPE, CURVE_TYPE)),
                o.baseInput.token,
                o.baseInput.startAmount,
                _curveHash(o.baseInput.curve),
                o.baseInput.maxAmount,
                o.baseInput.adjustmentPerGweiBaseFee
            )
        );
        bytes memory packed;
        for (uint256 i; i < o.baseOutputs.length; ++i) {
            YOutput memory out = o.baseOutputs[i];
            packed = abi.encodePacked(
                packed,
                keccak256(
                    abi.encode(
                        keccak256(abi.encodePacked(OUTPUT_TYPE, CURVE_TYPE)),
                        out.token,
                        out.startAmount,
                        _curveHash(out.curve),
                        out.recipient,
                        out.minAmount,
                        out.adjustmentPerGweiBaseFee
                    )
                )
            );
        }
        return keccak256(
            abi.encode(
                keccak256(abi.encodePacked(ORDER_TYPE, CURVE_TYPE, ORDER_INFO_TYPE, INPUT_TYPE, OUTPUT_TYPE)),
                infoHash,
                o.cosigner,
                o.startingBaseFee,
                inputHash,
                keccak256(packed)
            )
        );
    }

    function _permitSig(YV3DutchOrder memory o, bytes32 orderHash) internal view returns (bytes memory) {
        string memory witnessType = string(
            abi.encodePacked(
                "V3DutchOrder witness)", CURVE_TYPE, ORDER_INFO_TYPE, TOKEN_PERMISSIONS_TYPE, INPUT_TYPE, ORDER_TYPE, OUTPUT_TYPE
            )
        );
        bytes32 typeHash = keccak256(
            abi.encodePacked(
                "PermitWitnessTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline,",
                witnessType
            )
        );
        bytes32 permitted = keccak256(abi.encode(keccak256(TOKEN_PERMISSIONS_TYPE), o.baseInput.token, o.baseInput.maxAmount));
        bytes32 structHash = keccak256(abi.encode(typeHash, permitted, REACTOR, o.info.nonce, o.info.deadline, orderHash));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", IPermit2DomainBase(PERMIT2).DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(swapperKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function _signed(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut, uint256 nonce)
        internal
        view
        returns (SignedOrder memory signed, bytes32 orderHash)
    {
        YV3DutchOrder memory o;
        o.info = YOrderInfo(REACTOR, swapper, nonce, block.timestamp + 120, address(0), "");
        o.cosigner = vm.addr(cosignerKey);
        o.startingBaseFee = block.basefee;
        o.baseInput = YInput(tokenIn, amountIn, YCurve(0, new int256[](0)), amountIn, 0);
        o.baseOutputs = new YOutput[](1);
        o.baseOutputs[0] = YOutput(tokenOut, minOut, YCurve(0, new int256[](0)), swapper, minOut, 0);
        o.cosignerData = YCosignerData(block.number, address(0), 0, 0, new uint256[](1));
        orderHash = _orderHash(o);
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(cosignerKey, keccak256(abi.encodePacked(orderHash, block.chainid, abi.encode(o.cosignerData))));
        o.cosignature = abi.encodePacked(r, s, v);
        signed = SignedOrder({order: abi.encode(o), sig: _permitSig(o, orderHash)});
    }

    /// What the live pool gives for `amountIn`, read by doing it and undoing it.
    function _quote(bool zeroForOne, uint256 amountIn) internal returns (uint256) {
        uint256 snap = vm.snapshotState();
        PoolSwapTest router = new PoolSwapTest(HOOK.poolManager());
        address q = makeAddr("quoter");
        deal(USDC, q, amountIn);
        vm.deal(q, amountIn);
        vm.startPrank(q);
        IERC20(USDC).approve(address(router), type(uint256).max);
        BalanceDelta d = router.swap{value: zeroForOne ? amountIn : 0}(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
        vm.revertToState(snap);
        return uint256(int256(zeroForOne ? d.amount1() : d.amount0()));
    }

    /// The live pool made deep at Chainlink's price: an arbitrage brings it there, then an LP joins 100000 times its shares.
    function _deepen() internal returns (uint256 sharesPaid) {
        (, int256 answer,,,) = IAggregatorV3Base(ETH_USD).latestRoundData();
        uint160 target = uint160(Math.sqrt(uint256(answer) * (uint256(1) << 192) / 1e20));
        (uint160 spot,,,) = HOOK.poolManager().getSlot0(key.toId());
        bool zeroForOne = spot > target;
        PoolSwapTest router = new PoolSwapTest(HOOK.poolManager());
        address a = makeAddr("arb");
        deal(USDC, a, 1_000_000e6);
        vm.deal(a, 1_000 ether);
        vm.startPrank(a);
        IERC20(USDC).approve(address(router), type(uint256).max);
        router.swap{value: zeroForOne ? 1_000 ether : 0}(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: zeroForOne ? -int256(1_000 ether) : -int256(1_000_000e6),
                sqrtPriceLimitX96: target
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
        uint256 supply = HOOK.totalSupply(uint256(POOL_ID));
        address lp = makeAddr("deep-lp");
        vm.deal(lp, 10_000 ether);
        deal(USDC, lp, 50_000_000e6);
        vm.startPrank(lp);
        IERC20(USDC).approve(address(HOOK), type(uint256).max);
        (uint256 p0, uint256 p1) =
            HOOK.join{value: 10_000 ether}(key, supply * 100_000, 10_000 ether, 50_000_000e6, lp, block.timestamp);
        vm.stopPrank();
        sharesPaid = p0 + p1;
    }

    // ---- the fills ----

    /// $600 of USDC to ETH on Base's V3 Dutch reactor, from the deepened Mandate pool, near Chainlink's price.
    function test_fork_base_aV3DutchOrder_isFilledNearChainlink() public {
        if (!_setUp()) return;
        assertGt(_deepen(), 0, "the LP paid in");
        (, int256 answer,,,) = IAggregatorV3Base(ETH_USD).latestRoundData();
        uint256 worth = 600e6 * 1e20 / uint256(answer);
        uint256 out = _quote(false, 600e6);
        assertApproxEqRel(out, worth, 3e16, "the deep pool pays near Chainlink's price");

        uint256 minOut = out * 9_990 / 10_000;
        deal(USDC, swapper, 600e6);
        vm.prank(swapper);
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(USDC, 600e6, address(0), minOut, 1);
        uint256 swapperEth = swapper.balance;
        uint256 keeperEth = keeper.balance + REACTOR.balance + address(f).balance;
        vm.prank(keeper);
        f.fill(REACTOR, signed, _one(), out - minOut);
        assertEq(IERC20(USDC).balanceOf(swapper), 0, "the swapper's USDC went in");
        assertEq(swapper.balance - swapperEth, minOut, "the swapper got its ETH");
        assertEq(keeper.balance - keeperEth, out - minOut, "the keeper kept 0.1%");
        assertEq(address(f).balance, 0, "nothing stays");
        assertEq(IERC20(USDC).balanceOf(address(f)), 0, "nothing stays");
        assertEq(IERC20(USDC).allowance(address(f), REACTOR), 0, "no standing approval");

        vm.prank(keeper);
        vm.expectRevert();
        f.fill(REACTOR, signed, _one(), 0); // Permit2 spent the nonce
        emit log_named_uint("chainlink worth (wei)", worth);
        emit log_named_uint("pool pays (wei)", out);
    }

    /// WETH to USDC on the V3 reactor: WETH is unwrapped into the pool's native ETH.
    function test_fork_base_aV3WethOrder_sellsThroughThePoolsNativeEth() public {
        if (!_setUp()) return;
        _deepen();
        uint256 amountIn = 0.2 ether;
        uint256 out = _quote(true, amountIn);
        uint256 minOut = out * 9_990 / 10_000;
        deal(WETH, swapper, amountIn);
        vm.prank(swapper);
        IERC20(WETH).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(WETH, amountIn, USDC, minOut, 2);
        uint256 keeperUsdc = IERC20(USDC).balanceOf(keeper);
        vm.prank(keeper);
        f.fill(REACTOR, signed, _one(), out - minOut);
        assertEq(IERC20(USDC).balanceOf(swapper), minOut, "the swapper got exactly its USDC");
        assertEq(IERC20(USDC).balanceOf(keeper) - keeperUsdc, out - minOut, "the keeper kept the rest");
        assertEq(IERC20(WETH).balanceOf(address(f)), 0, "nothing stays");
        assertEq(IERC20(USDC).balanceOf(address(f)), 0, "nothing stays");
    }

    /// An order the pool cannot pay is not filled, and the swapper keeps everything.
    function test_fork_base_anOrderThePoolCannotPay_isNotFilled() public {
        if (!_setUp()) return;
        _deepen();
        uint256 out = _quote(false, 600e6);
        deal(USDC, swapper, 600e6);
        vm.prank(swapper);
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(USDC, 600e6, address(0), out + 1, 3);
        vm.prank(keeper);
        vm.expectRevert(MandateFill.KeepTooSmall.selector);
        f.fill(REACTOR, signed, _one(), 0);
        assertEq(IERC20(USDC).balanceOf(swapper), 600e6, "the swapper kept its USDC");
    }

    function _one() internal view returns (PoolKey[] memory p) {
        p = new PoolKey[](1);
        p[0] = key;
    }
}
