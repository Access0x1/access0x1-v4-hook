// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {ChainlinkSource, IAggregator} from "../../src/price/ChainlinkSource.sol";
import {FloorToDollars, IFlEth} from "../../src/helpers/FloorToDollars.sol";
import {MainnetKit} from "../../script/MainnetKit.s.sol";

interface INFTXV4Hook {
    function poolManager() external view returns (address);
    function getCollectionPoolKey(address collection) external view returns (bytes memory);
}

/// Gate G-R5 (plan 08 part R5): a real collection floor token, in its real NFTX v4 pool, sold to USDC in ONE transaction
/// through FloorToDollars and a Mandate ETH/USDC pool, the quote equal to the execution. Against the real chains: their
/// PoolManagers, NFTX's hook and flETH, the floor tokens, Chainlink's feeds and USDC. The Mandate pool is the one the mainnet
/// kit opens (script/MainnetKit.s.sol: its addresses, key and settings, read from the kit on the fork, none typed here),
/// opened and seeded on the fork at Chainlink's price; the floor tokens and USDC a person holds are moved to them from the
/// PoolManager's own balance on the fork. Sends nothing. Each test runs only when its endpoint is set:
///   ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org \
///     forge test --match-path test/fork/FloorToDollars.fork.t.sol -vv
/// The collections are, on each chain, the floor pool holding the most flETH (poolTvlEth) in NFTX's own list
/// (https://nftx-v4-api-production.up.railway.app/v1/{1,8453}/collections?sort=liquidity&order=desc, read 2026-11-21): a
/// sale needs flETH in the pool, and NFTX's own "liquidity" figure does not say which side it is on (Base's top entry by it,
/// ARTISAN, held 0 flETH, and a sale there filled nothing and was refused as PartFilled). The test reads each pool's key
/// from NFTXV4Hook.getCollectionPoolKey and checks it hashes to the pool id that list gives.
contract FloorToDollarsForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // NFTX's address book, https://docs.nftx.io/contracts/addresses.md (read 2026-11-21), as in script/nftx-check.sh
    INFTXV4Hook constant NFTX_HOOK = INFTXV4Hook(0xaa49ADaDD33c5E953b645567AFb10CBbba63afC4);
    // flETH is the kit's own (MainnetKit.flEth(), from the same address book), so this proves the helper stage 1 deploys
    // Ethereum: the CryptoPunks collection and its canonical flETH pool
    address constant PUNKS = 0xb47e3cd837dDF8e4c57F05d70Ab865de6e193BBB;
    bytes32 constant PUNKS_POOL = 0x0e660964910a5c4af75309dba8f547a5a4303ac416a3ea54c1a3388cc5f32c91;
    // Base: the 151 Booster Packs collection and its canonical flETH pool
    address constant BOOSTERS = 0x475860c8ea74dec7eeF49cea32565e71ad90d0aB;
    bytes32 constant BOOSTERS_POOL = 0xe8df48aa83c51f5c28fb97ad0ecd500ca091102195152d3e100e334623de7bfe;

    // labels of their own: makeAddr("alice") is an EIP-7702 delegated account on Ethereum and Base that forwards the ETH it
    // receives, so a fork test checks every actor holds no code (_noCode) before it uses one
    address curator = makeAddr("mandate-f2d-curator");
    address alice = makeAddr("mandate-f2d-provider");
    address seller = makeAddr("mandate-f2d-seller");
    address carol = makeAddr("mandate-f2d-recipient");

    struct Run {
        MainnetKit kit;
        MainnetKit.Net n;
        Mandate hook;
        PoolKey key; // the Mandate ETH/USDC pool
        PoolKey fk; // the NFTX floor pool
        FloorToDollars f2d;
        IERC20 floor;
        IERC20 usdc;
    }

    function test_fork_ethereum_aPunksFloorToken_toUsdc_inOneTransaction_atTheQuote() public {
        string memory rpc = vm.envOr("ETHEREUM_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _sellOnFork(rpc, 1, PUNKS, PUNKS_POOL, 1e16); // a hundredth of one floor token
    }

    function test_fork_base_aBoosterPacksFloorToken_toUsdc_inOneTransaction_atTheQuote() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _sellOnFork(rpc, 8453, BOOSTERS, BOOSTERS_POOL, 1e17); // a tenth of one floor token
    }

    function _sellOnFork(
        string memory rpc,
        uint256 chainId,
        address collection,
        bytes32 poolId,
        uint256 amountIn
    ) internal {
        vm.createSelectFork(rpc);
        require(block.chainid == chainId, "not the chain asked for");
        console.log("forked at block", block.number);
        _noCode(curator);
        _noCode(alice);
        _noCode(seller);
        _noCode(carol);
        Run memory r = _setUp(collection, poolId);
        address flEth = address(r.kit.flEth());

        // the quote, then the sale, in the same state
        vm.prank(seller);
        (uint256 qOut, uint256 qEth) = r.f2d.quote(r.fk, r.key, amountIn);
        assertGt(qOut, 0, "a quote of nothing");
        uint256 floorBefore = r.floor.balanceOf(seller);
        (uint256 g0Before,) = r.n.manager.getFeeGrowthGlobals(r.key.toId());
        uint256 gas = gasleft();
        vm.prank(seller);
        (uint256 out, uint256 eth) = r.f2d.sell(r.fk, r.key, amountIn, qOut, carol, block.timestamp);
        gas -= gasleft();

        assertEq(out, qOut, "the sale is not the quote");
        assertEq(eth, qEth, "the ETH between the pools is not the quote's");
        assertEq(r.usdc.balanceOf(carol), out, "the recipient did not get the dollars");
        assertEq(floorBefore - r.floor.balanceOf(seller), amountIn, "the seller paid other than amountIn");
        (uint256 g0After,) = r.n.manager.getFeeGrowthGlobals(r.key.toId());
        assertGt(g0After, g0Before, "the Mandate pool's providers earned nothing");
        assertEq(address(r.f2d).balance, 0, "the helper kept ETH");
        assertEq(IERC20(flEth).balanceOf(address(r.f2d)), 0, "the helper kept flETH");
        assertEq(r.floor.balanceOf(address(r.f2d)), 0, "the helper kept floor tokens");
        assertEq(r.usdc.balanceOf(address(r.f2d)), 0, "the helper kept dollars");

        // the dollars are the ETH's worth at Chainlink's price, less the pool's fee: within 1% of it
        (, int256 ethUsd,,,) = r.n.feed0.latestRoundData();
        (, int256 usdcUsd,,,) = r.n.feed1.latestRoundData();
        uint256 worth = FullMath.mulDiv(eth, uint256(ethUsd) * 1e6, uint256(usdcUsd) * 1e18); // in USDC's 6 decimals
        assertApproxEqRel(out, worth, 1e16, "the dollars are not the ETH's Chainlink worth");
        console.log("floor tokens in (raw)", amountIn);
        console.log("ETH from the unwrap (wei)", eth);
        console.log("USDC out (raw)", out);
        console.log("Chainlink worth of that ETH (raw USDC)", worth);
        console.log("gas of the sale", gas);
    }

    function _setUp(address collection, bytes32 poolId) internal returns (Run memory r) {
        r.kit = new MainnetKit();
        r.n = r.kit.net();
        address flEth = address(r.kit.flEth());
        require(flEth != address(0), "the kit has no flETH on this chain");
        require(r.n.coin0 == address(0), "the kit's pool is not a native ETH pool");
        require(NFTX_HOOK.poolManager() == address(r.n.manager), "NFTX is not on the kit's PoolManager");
        r.usdc = IERC20(r.n.coin1);

        // the Mandate pool, as the kit opens it (no public wait on the source here: the coins count at once)
        ChainlinkSource source = new ChainlinkSource(address(this), 0, r.n.sequencer);
        source.addCoin(Currency.wrap(address(0)), r.n.feed0, r.n.limit0);
        source.addCoin(Currency.wrap(r.n.coin1), r.n.feed1, r.n.limit1);
        (, bytes32 salt) =
            HookMiner.find(address(this), 0x28C8, type(Mandate).creationCode, abi.encode(r.n.manager, source));
        r.hook = new Mandate{salt: salt}(r.n.manager, source);
        r.key = r.kit.key(address(r.hook));
        Store.Settings memory s = r.kit.poolSettings(curator, address(source), 0); // read first: a prank is spent on the next call
        vm.prank(curator);
        r.hook.open(r.key, s, 1200);
        vm.deal(alice, 100 ether);
        _give(r.n.manager, r.n.coin1, alice, 200_000e6);
        vm.startPrank(alice);
        r.usdc.approve(address(r.hook), type(uint256).max);
        r.hook.join{value: 100 ether}(r.key, 1e16, 100 ether, 200_000e6, alice, block.timestamp);
        vm.stopPrank();

        // the floor pool, as NFTX keys it
        r.fk = abi.decode(NFTX_HOOK.getCollectionPoolKey(collection), (PoolKey));
        require(PoolId.unwrap(r.fk.toId()) == poolId, "not the pool NFTX's list gives");
        require(Currency.unwrap(r.fk.currency0) == flEth, "flETH is not the floor pool's currency0");
        require(address(r.fk.hooks) == address(NFTX_HOOK), "not NFTX's hook");
        (uint160 sqrtFloor,,,) = r.n.manager.getSlot0(r.fk.toId());
        require(sqrtFloor != 0, "the floor pool is not initialized");
        r.floor = IERC20(Currency.unwrap(r.fk.currency1));

        r.f2d = new FloorToDollars(r.hook, IFlEth(flEth));
        _give(r.n.manager, address(r.floor), seller, 1e18);
        vm.prank(seller);
        r.floor.approve(address(r.f2d), type(uint256).max);
    }

    function _noCode(address who) internal view {
        require(who.code.length == 0, "a test actor holds code on this chain");
    }

    function _give(IPoolManager manager, address token, address to, uint256 amount) internal {
        vm.prank(address(manager));
        require(IERC20(token).transfer(to, amount), "transfer refused");
    }
}
