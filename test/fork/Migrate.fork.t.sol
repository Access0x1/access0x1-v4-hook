// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

interface IV3Mint {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    function mint(MintParams calldata params)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
}

interface IV3PoolSlot0 {
    function slot0() external view returns (uint160 sqrtPriceX96, int24 tick);
}

/// @title MigrateForkTest
/// @notice Liquidity comes back to Uniswap from a real venue, on a fork of the real chain: a position minted on the
///         live PancakeSwap v3 (Base) and on the live Uniswap v3 (Unichain) is moved into a curated ETH/USDC pool of
///         Access0x1V4Hook in one safe transfer, WETH becoming ETH, the dust back, the NFT burned. Nothing is mocked:
///         the venues' own position managers and pools, Chainlink's live feeds, the official PoolManager.
contract MigrateForkTest is Test {
    using PoolIdLibrary for PoolKey;

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;

    IPoolManager internal manager;
    ChainlinkReferencePrice internal price;
    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    Access0x1Migrate internal migrate;
    PoolKey internal key;
    address internal usdc;
    uint256 internal wethAfterMint;
    address internal curator = makeAddr("curator");
    /// @dev A label of its own: on Base and Unichain, makeAddr("alice") is a deployed contract that forwards ETH.
    address internal alice = makeAddr("the holder who brings a v3 position to Access0x1V4Hook");

    receive() external payable {}

    /// @notice PancakeSwap v3 on Base (its NonfungiblePositionManager 0x46A1…4364, the WETH/USDC 0.05% pool).
    function test_base_pancakeV3PositionComesToTheHook() public {
        vm.createSelectFork("base");
        assertEq(block.chainid, 8453, "not Base");
        usdc = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
        _kit("8453");
        _migrateFrom(
            IV3PositionManager(0x46A15B0b27311cedF172AB29E4f4766fbE7F4364),
            IV3PoolSlot0(0xB775272E537cc670C65DC852908aD47015244EaF),
            500,
            10
        );
    }

    /// @notice Uniswap v3 on Unichain (its NonfungiblePositionManager 0x943e…46e9, the WETH/USDC 0.05% pool).
    function test_unichain_uniswapV3PositionComesToTheHook() public {
        vm.createSelectFork("unichain");
        assertEq(block.chainid, 130, "not Unichain");
        usdc = 0x078D782b760474a361dDA0AF3839290b0EF57AD6;
        _kit("130");
        _migrateFrom(
            IV3PositionManager(0x943e6e07a7E8E791dAFC44083e54041D743C46E9),
            IV3PoolSlot0(0x65081CB48d74A32e9CCfED75164b8c09972DBcF1),
            500,
            10
        );
    }

    // ── the kit on the fork: the chain's Chainlink list, the hook at a mined address, an ETH/USDC pool ──────────

    function _kit(string memory chain) internal {
        string memory list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/", chain, ".json"));
        manager = IPoolManager(AddressConstants.getPoolManagerAddress(block.chainid));
        assertGt(address(manager).code.length, 0, "no official PoolManager");
        address[] memory t = vm.parseJsonAddressArray(list, ".register.tokens");
        address[] memory f = vm.parseJsonAddressArray(list, ".register.feeds");
        bool[] memory e = vm.parseJsonBoolArray(list, ".register.inEth");
        IChainlinkFeed ethUsd = IChainlinkFeed(vm.parseJsonAddress(list, ".ethUsd"));
        Currency[] memory tokens = new Currency[](t.length + 1);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](t.length + 1);
        bool[] memory inEth = new bool[](t.length + 1);
        (tokens[0], feeds[0]) = (Currency.wrap(address(0)), ethUsd);
        for (uint256 i; i < t.length; i++) {
            (tokens[i + 1], feeds[i + 1], inEth[i + 1]) = (Currency.wrap(t[i]), IChainlinkFeed(f[i]), e[i]);
        }
        price = new ChainlinkReferencePrice(
            address(this), IChainlinkFeed(vm.parseJsonAddress(list, ".sequencer")), ethUsd, tokens, feeds, inEth
        );
        bytes memory args = abi.encode(manager, price);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, args);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Access0x1V4Hook).creationCode, args));
        require(ok, "CREATE2 failed");
        hook = Access0x1V4Hook(payable(predicted));
        lens = new Access0x1V4Lens();
        migrate = new Access0x1Migrate(lens);
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(usdc), 500, 10, IHooks(address(hook)));
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        Access0x1Compass.Bounds memory b;
        b.strategy = address(new VolatilityStrategy(600, 2));
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 2 days;
        vm.prank(curator);
        hook.openPool(key, r, b);
        (bool live,,) = lens.price(hook, key.toId());
        assertTrue(live, "Chainlink's ETH/USD or USDC/USD is not live on this fork");
    }

    // ── a real v3 position of alice's, then the move ──────────────────────────────────────────────

    function _migrateFrom(IV3PositionManager nfpm, IV3PoolSlot0 pool, uint24 fee, int24 spacing) internal {
        uint256 tokenId = _mintOnTheVenue(nfpm, pool, fee, spacing);
        wethAfterMint = IERC20(WETH).balanceOf(alice); // the venue takes what the range needs; the rest stays hers
        uint256 ethBefore = alice.balance;
        uint256 usdcBefore = IERC20(usdc).balanceOf(alice);
        bytes memory plan = abi.encode(Access0x1Migrate.Plan(hook, key, 1, block.timestamp + 300, address(0)));
        vm.recordLogs();
        uint256 gasBefore = gasleft();
        vm.prank(alice);
        nfpm.safeTransferFrom(alice, address(migrate), tokenId, plan);
        emit log_named_uint(
            "gas for the whole move (take out, unwrap, most shares, deposit, dust back)", gasBefore - gasleft()
        );
        _assertMoved(nfpm, tokenId, ethBefore, usdcBefore);
    }

    /// @dev A real position of alice's on the venue: 2 ETH as WETH and 6,000 USDC around the pool's current tick.
    function _mintOnTheVenue(IV3PositionManager nfpm, IV3PoolSlot0 pool, uint24 fee, int24 spacing)
        internal
        returns (uint256 tokenId)
    {
        assertGt(address(nfpm).code.length, 0, "no position manager here");
        assertEq(alice.code.length, 0, "the holder must be a plain account on this fork");
        assertEq(nfpm.WETH9(), WETH, "the venue's WETH is not the chain's");
        (, int24 tick) = pool.slot0();
        (address t0, address t1) = WETH < usdc ? (WETH, usdc) : (usdc, WETH);
        deal(WETH, alice, 2 ether);
        deal(usdc, alice, 6000e6);
        vm.startPrank(alice);
        IERC20(WETH).approve(address(nfpm), type(uint256).max);
        IERC20(usdc).approve(address(nfpm), type(uint256).max);
        uint128 liquidity;
        (tokenId, liquidity,,) = IV3Mint(address(nfpm))
            .mint(
                IV3Mint.MintParams(
                    t0,
                    t1,
                    fee,
                    (tick / spacing - 60) * spacing,
                    (tick / spacing + 60) * spacing,
                    t0 == WETH ? 2 ether : 6000e6,
                    t0 == WETH ? 6000e6 : 2 ether,
                    0,
                    0,
                    alice,
                    block.timestamp + 300
                )
            );
        vm.stopPrank();
        assertGt(liquidity, 0, "the venue minted no liquidity");
        assertEq(nfpm.ownerOf(tokenId), alice);
    }

    /// @dev The move's own record against the chain: shares, what the pool took, what came back, nothing left.
    function _assertMoved(IV3PositionManager nfpm, uint256 tokenId, uint256 ethBefore, uint256 usdcBefore) internal {
        uint256 wethKept = wethAfterMint;
        uint256[5] memory r; // shares, used0, used1, back0, back1
        address to;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(migrate) && logs[i].topics[0] == Access0x1Migrate.Migrated.selector) {
                (to, r[0], r[1], r[2], r[3], r[4]) =
                    abi.decode(logs[i].data, (address, uint256, uint256, uint256, uint256, uint256));
            }
        }
        assertEq(to, alice, "the shares and the dust went to someone else");
        emit log_named_uint("alice ETH now", alice.balance);
        emit log_named_uint("migrate ETH now", address(migrate).balance);
        uint256 sid = uint256(PoolId.unwrap(key.toId()));
        assertGt(r[0], 0, "no shares");
        assertEq(hook.balanceOf(alice, sid), r[0] - hook.MIN_SHARES(), "alice's shares (the first deposit locks 1,000)");
        assertGt(r[1], 0, "no ETH went into the pool");
        assertGt(r[2], 0, "no USDC went into the pool");
        assertEq(alice.balance - ethBefore, r[3], "the ETH dust did not come back as ETH");
        assertEq(IERC20(usdc).balanceOf(alice) - usdcBefore, r[4], "the USDC dust did not come back");
        assertEq(IERC20(WETH).balanceOf(alice), wethKept, "the move touched the WETH the mint left with alice");
        assertEq(IERC20(WETH).balanceOf(address(migrate)), 0, "WETH stayed in the migrator");
        assertEq(address(migrate).balance, 0, "ETH stayed in the migrator");
        assertEq(IERC20(usdc).balanceOf(address(migrate)), 0, "USDC stayed in the migrator");
        vm.expectRevert();
        nfpm.ownerOf(tokenId);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), r[0]);
        assertEq(c0, r[1], "what the pool took is not the shares' cost");
        assertEq(c1, r[2], "what the pool took is not the shares' cost");
        emit log_named_uint("shares", r[0]);
        emit log_named_uint("ETH into the pool (wei)", r[1]);
        emit log_named_uint("USDC into the pool (units)", r[2]);
    }
}
