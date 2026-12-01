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
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Mandate} from "../../src/Mandate.sol";
import {MandateFill} from "../../src/helpers/MandateFill.sol";
import {IWETH9, SignedOrder} from "../../src/interfaces/IUniswapX.sol";

// UniswapX V2 Dutch order types, from Uniswap/UniswapX at eb7ce07 (src/lib/V2DutchOrderLib.sol, DutchOrderLib.sol,
// OrderInfoLib.sol). Written out here so the test signs exactly what a swapper's wallet signs; the live reactor is the judge.
struct XOrderInfo {
    address reactor;
    address swapper;
    uint256 nonce;
    uint256 deadline;
    address additionalValidationContract;
    bytes additionalValidationData;
}

struct XDutchInput {
    address token;
    uint256 startAmount;
    uint256 endAmount;
}

struct XDutchOutput {
    address token;
    uint256 startAmount;
    uint256 endAmount;
    address recipient;
}

struct XCosignerData {
    uint256 decayStartTime;
    uint256 decayEndTime;
    address exclusiveFiller;
    uint256 exclusivityOverrideBps;
    uint256 inputAmount;
    uint256[] outputAmounts;
}

struct XV2DutchOrder {
    XOrderInfo info;
    address cosigner;
    XDutchInput baseInput;
    XDutchOutput[] baseOutputs;
    XCosignerData cosignerData;
    bytes cosignature;
}

interface IAggregatorV3 {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IPermit2Domain {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

interface IReactorFill {
    event Fill(bytes32 indexed orderHash, address indexed filler, address indexed swapper, uint256 nonce);
}

/// A UniswapX order for $600, signed the way a swapper's wallet signs it, filled through the LIVE V2 Dutch reactor on
/// Ethereum out of the LIVE Mandate ETH/USDC pool (Mandate 0x0e35…28c8, pool 0x3690…8fba). Sends nothing. Runs when
///   ETHEREUM_RPC=<an Ethereum endpoint> forge test --match-path test/fork/MandateFill.fork.t.sol -vv
contract MandateFillForkTest is Test, IReactorFill {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    Mandate constant HOOK = Mandate(payable(0x0e35514B94E46FBd75Db57606173f72B3E0628c8));
    address constant REACTOR = 0x00000011F84B9aa48e5f8aA8B9897600006289Be; // V2 Dutch, Ethereum
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant ETH_USD = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419; // Chainlink ETH/USD, Ethereum
    bytes32 constant POOL_ID = 0x3690a121f1b83b01bfc50ed3bd68507976439231938a78a0cd95b906dcbc8fba;

    bytes constant DUTCH_OUTPUT_TYPE =
        "DutchOutput(address token,uint256 startAmount,uint256 endAmount,address recipient)";
    bytes constant ORDER_INFO_TYPE =
        "OrderInfo(address reactor,address swapper,uint256 nonce,uint256 deadline,address additionalValidationContract,bytes additionalValidationData)";
    bytes constant TOKEN_PERMISSIONS_TYPE = "TokenPermissions(address token,uint256 amount)";
    bytes constant V2_DUTCH_ORDER_TYPE =
        "V2DutchOrder(OrderInfo info,address cosigner,address baseInputToken,uint256 baseInputStartAmount,uint256 baseInputEndAmount,DutchOutput[] baseOutputs)";

    MandateFill f;
    PoolKey key;
    uint256 swapperKey = 0x5A11;
    uint256 cosignerKey = 0xC051;
    address swapper;
    address keeper = makeAddr("keeper");

    function _setUp() internal returns (bool) {
        string memory rpc = vm.envOr("ETHEREUM_RPC", string(""));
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

    function _orderHash(XV2DutchOrder memory o) internal pure returns (bytes32) {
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
        bytes memory packed;
        for (uint256 i; i < o.baseOutputs.length; ++i) {
            XDutchOutput memory out = o.baseOutputs[i];
            packed = abi.encodePacked(
                packed,
                keccak256(
                    abi.encode(keccak256(DUTCH_OUTPUT_TYPE), out.token, out.startAmount, out.endAmount, out.recipient)
                )
            );
        }
        return keccak256(
            abi.encode(
                keccak256(abi.encodePacked(V2_DUTCH_ORDER_TYPE, DUTCH_OUTPUT_TYPE, ORDER_INFO_TYPE)),
                infoHash,
                o.cosigner,
                o.baseInput.token,
                o.baseInput.startAmount,
                o.baseInput.endAmount,
                keccak256(packed)
            )
        );
    }

    function _permitSig(XV2DutchOrder memory o, bytes32 orderHash) internal view returns (bytes memory) {
        string memory witnessType = string(
            abi.encodePacked(
                "V2DutchOrder witness)", DUTCH_OUTPUT_TYPE, ORDER_INFO_TYPE, TOKEN_PERMISSIONS_TYPE, V2_DUTCH_ORDER_TYPE
            )
        );
        bytes32 typeHash = keccak256(
            abi.encodePacked(
                "PermitWitnessTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline,",
                witnessType
            )
        );
        bytes32 permitted =
            keccak256(abi.encode(keccak256(TOKEN_PERMISSIONS_TYPE), o.baseInput.token, o.baseInput.startAmount));
        bytes32 structHash =
            keccak256(abi.encode(typeHash, permitted, REACTOR, o.info.nonce, o.info.deadline, orderHash));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", IPermit2Domain(PERMIT2).DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(swapperKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function _signed(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut, uint256 nonce)
        internal
        returns (SignedOrder memory signed, bytes32 orderHash)
    {
        XV2DutchOrder memory o;
        o.info = XOrderInfo(REACTOR, swapper, nonce, block.timestamp + 120, address(0), "");
        o.cosigner = vm.addr(cosignerKey);
        o.baseInput = XDutchInput(tokenIn, amountIn, amountIn);
        o.baseOutputs = new XDutchOutput[](1);
        o.baseOutputs[0] = XDutchOutput(tokenOut, minOut, minOut, swapper);
        o.cosignerData = XCosignerData(block.timestamp, block.timestamp + 60, address(0), 0, 0, new uint256[](1));
        orderHash = _orderHash(o);
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(cosignerKey, keccak256(abi.encodePacked(orderHash, abi.encode(o.cosignerData))));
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

    // ---- the fills ----

    /// $600 of USDC to ETH: the swapper gets its ETH from the reactor, the keeper keeps the rest, the reactor logs the fill.
    function test_fork_ethereum_aSixHundredDollarOrder_isFilledFromTheMandatePool() public {
        if (!_setUp()) return;
        uint256 amountIn = 600e6;
        uint256 out = _quote(false, amountIn);
        assertGt(out, 0, "the live pool quotes");
        uint256 minOut = out * 9_990 / 10_000; // the swapper's order leaves 0.1% for whoever fills it
        deal(USDC, swapper, amountIn);
        vm.prank(swapper);
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed, bytes32 orderHash) = _signed(USDC, amountIn, address(0), minOut, 1);

        uint256 swapperEth = swapper.balance;
        // the reactor sends its caller any ETH it holds after a fill (BaseReactor's refund), and the fill contract sends
        // its caller whatever it holds (Foundry's deploy address already holds ETH on mainnet): read both first
        uint256 keeperEth = keeper.balance + REACTOR.balance + address(f).balance;
        vm.expectEmit(true, true, true, true, REACTOR);
        emit Fill(orderHash, address(f), swapper, 1);
        vm.prank(keeper);
        f.fill(REACTOR, signed, _one(), out - minOut);

        assertEq(IERC20(USDC).balanceOf(swapper), 0, "the swapper's USDC went in");
        assertEq(swapper.balance - swapperEth, minOut, "the swapper got exactly its ETH");
        assertEq(keeper.balance - keeperEth, out - minOut, "the keeper kept the rest");
        // the live pool is shallow: it sold only part of the $600, and the filler holds the rest of the input, as in
        // every UniswapX fill (the swapper signed for its output, which it got)
        assertGt(IERC20(USDC).balanceOf(keeper), 0, "the input the pool did not take went to the filler");
        assertEq(address(f).balance, 0, "nothing stays");
        assertEq(IERC20(USDC).balanceOf(address(f)), 0, "nothing stays");
        assertEq(IERC20(USDC).allowance(address(f), REACTOR), 0, "no standing approval");

        // the same signed order cannot be filled twice: Permit2 spent its nonce
        vm.prank(keeper);
        vm.expectRevert();
        f.fill(REACTOR, signed, _one(), 0);
    }

    /// $600 of WETH to USDC: WETH is unwrapped into the pool's native ETH.
    function test_fork_ethereum_aWethOrder_sellsThroughThePoolsNativeEth() public {
        if (!_setUp()) return;
        uint256 amountIn = 0.2 ether;
        uint256 out = _quote(true, amountIn);
        uint256 minOut = out * 9_990 / 10_000;
        deal(WETH, swapper, amountIn);
        vm.prank(swapper);
        IERC20(WETH).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(WETH, amountIn, USDC, minOut, 2);

        vm.prank(keeper);
        f.fill(REACTOR, signed, _one(), 0);
        assertEq(IERC20(USDC).balanceOf(swapper), minOut, "the swapper got exactly its USDC");
        assertEq(IERC20(USDC).balanceOf(keeper), out - minOut, "the keeper kept the rest");
        assertEq(IERC20(WETH).balanceOf(address(f)), 0, "nothing stays");
        assertEq(IERC20(USDC).balanceOf(address(f)), 0, "nothing stays");
    }

    /// An order the pool cannot pay is not filled, and the swapper keeps everything.
    function test_fork_ethereum_anOrderThePoolCannotPay_isNotFilled() public {
        if (!_setUp()) return;
        uint256 amountIn = 600e6;
        uint256 out = _quote(false, amountIn);
        deal(USDC, swapper, amountIn);
        vm.prank(swapper);
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(USDC, amountIn, address(0), out + 1, 3);
        vm.prank(keeper);
        vm.expectRevert(MandateFill.KeepTooSmall.selector);
        f.fill(REACTOR, signed, _one(), 0);
        assertEq(IERC20(USDC).balanceOf(swapper), amountIn, "the swapper kept its USDC");
    }

    /// The pool made deep (an LP joins 100000 times the live shares, at the live pool's own proportions): a $600 order is
    /// filled at the pool's price, within 3% of Chainlink's ETH/USD, and the keeper keeps a fair 0.1%.
    function test_fork_ethereum_aDeepPool_fillsSixHundredDollarsNearChainlink() public {
        if (!_setUp()) return;
        uint256 supply = HOOK.totalSupply(uint256(POOL_ID));
        assertGt(supply, 0, "the live pool has shares");
        (, int256 answer,,,) = IAggregatorV3(ETH_USD).latestRoundData();
        // first an arbitrage brings the pool to Chainlink's price (the hook takes new money only near it)
        uint160 sqrtRef = uint160(Math.sqrt(uint256(answer) * (uint256(1) << 192) / 1e20));
        _arb(sqrtRef);
        address lp = makeAddr("deep-lp");
        vm.deal(lp, 10_000 ether);
        deal(USDC, lp, 50_000_000e6);
        vm.startPrank(lp);
        IERC20(USDC).approve(address(HOOK), type(uint256).max);
        (uint256 paid0, uint256 paid1) =
            HOOK.join{value: 10_000 ether}(key, supply * 100_000, 10_000 ether, 50_000_000e6, lp, block.timestamp);
        vm.stopPrank();
        assertGt(paid0 + paid1, 0, "the LP paid in");

        uint256 worth = 600e6 * 1e20 / uint256(answer); // $600 of ETH at Chainlink's price (feed has 8 decimals)
        uint256 out = _quote(false, 600e6);
        assertApproxEqRel(out, worth, 3e16, "the deep pool pays near Chainlink's price");

        uint256 minOut = out * 9_990 / 10_000;
        deal(USDC, swapper, 600e6);
        vm.prank(swapper);
        IERC20(USDC).approve(PERMIT2, type(uint256).max);
        (SignedOrder memory signed,) = _signed(USDC, 600e6, address(0), minOut, 4);
        uint256 swapperEth = swapper.balance;
        uint256 keeperEth = keeper.balance + REACTOR.balance + address(f).balance;
        vm.prank(keeper);
        f.fill(REACTOR, signed, _one(), out - minOut);
        assertEq(swapper.balance - swapperEth, minOut, "the swapper got its ETH");
        assertEq(keeper.balance - keeperEth, out - minOut, "the keeper kept 0.1%");
        emit log_named_uint("chainlink worth (wei)", worth);
        emit log_named_uint("pool pays (wei)", out);
    }

    /// Moves the live pool to `sqrtTarget` by a swap with that price as its limit (whoever arbitrages it does this).
    function _arb(uint160 sqrtTarget) internal {
        (uint160 spot,,,) = HOOK.poolManager().getSlot0(key.toId());
        bool zeroForOne = spot > sqrtTarget;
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
                sqrtPriceLimitX96: sqrtTarget
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
    }

    function _one() internal view returns (PoolKey[] memory p) {
        p = new PoolKey[](1);
        p[0] = key;
    }
}
