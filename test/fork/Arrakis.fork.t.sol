// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {ChainlinkSource, IAggregator} from "../../src/price/ChainlinkSource.sol";
import {MainnetKit} from "../../script/MainnetKit.s.sol";
import {RangeDesk, IArrakisExecutorSource} from "../../src/helpers/RangeDesk.sol";

// Arrakis Modular, as far as this test meets it. Every signature below was copied from the source Etherscan holds verified
// for the live contracts (read 2026-11-21): ArrakisMetaVaultFactory 0x820F…3982, ArrakisStandardManager (implementation
// 0xd6a0…7f9c behind the proxy 0x2e6E…3bDA), ArrakisMetaVaultPrivate, and UniV4StandardModuleV2Private 0x2b07…D36A, the
// implementation both chains' V4 beacons point at.
interface IArrakisFactory {
    function deployPrivateVault(
        bytes32 salt_,
        address token0_,
        address token1_,
        address owner_,
        address beacon_,
        bytes calldata moduleCreationPayload_,
        bytes calldata initManagementPayload_
    ) external returns (address vault);
    function moduleRegistryPrivate() external view returns (address);
    function isPrivateVault(address vault_) external view returns (bool);
}

interface IArrakisPrivateVault {
    function module() external view returns (address);
    function manager() external view returns (address);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function owner() external view returns (address);
    function deposit(uint256 amount0_, uint256 amount1_) external payable;
    function withdraw(uint256 proportion_, address receiver_) external returns (uint256 amount0, uint256 amount1);
    function whitelistDepositors(address[] calldata depositors_) external;
}

interface IArrakisManager {
    function rebalance(address vault_, bytes[] calldata payloads_) external;
    function universalExecutor() external view returns (address);
    function isManaged(address vault_) external view returns (bool);
}

interface IArrakisV4Module {
    struct Range {
        int24 tickLower;
        int24 tickUpper;
    }

    struct LiquidityRange {
        Range range;
        int128 liquidity;
    }

    struct SwapPayload {
        bytes payload;
        address router;
        uint256 amountIn;
        uint256 expectedMinReturn;
        bool zeroForOne;
    }

    /// @dev The V2 initialize. The factory appends the vault's address as the last word, so it is left out of the payload.
    function initialize(
        bool isInversed_,
        PoolKey calldata poolKey_,
        address oracle_,
        uint24 maxSlippage_,
        bool feeClaim_,
        bool pcActive_,
        uint24 pcTolerance_,
        address metaVault_
    ) external;
    function rebalance(
        LiquidityRange[] memory liquidityRanges_,
        SwapPayload memory swapPayload_,
        uint256 minBurn0_,
        uint256 minBurn1_,
        uint256 minDeposit0_,
        uint256 minDeposit1_
    ) external returns (uint256 amount0Minted, uint256 amount1Minted, uint256 amount0Burned, uint256 amount1Burned);
    function id() external view returns (bytes32);
    function poolManager() external view returns (address);
    function isInversed() external view returns (bool);
}

interface IBeacon {
    function implementation() external view returns (address);
}

interface IModuleRegistry {
    function beacons() external view returns (address[] memory);
}

/// @notice Arrakis's oracle shape (IOracleWrapper: getPrice0, getPrice1) over the same two Chainlink feeds Mandate prices the
///         pool from. The vault is "inversed": its token0 is the dollar coin and its token1 is ETH (Arrakis names native ETH
///         0xEeee…EEeE and needs token0 < token1), while the pool's currency0 is ETH.
/// @dev getPrice1: ETH in the dollar coin's raw units per 1e18 wei (what the module compares with the pool's price).
///      getPrice0: the dollar coin in wei per one whole coin (what the manager values the vault with).
contract ChainlinkPairOracle {
    IAggregator public immutable ethUsd;
    IAggregator public immutable dollarUsd;
    uint256 public immutable dollarUnit; // 10 ** the dollar coin's decimals

    constructor(IAggregator ethUsd_, IAggregator dollarUsd_, uint256 dollarUnit_) {
        ethUsd = ethUsd_;
        dollarUsd = dollarUsd_;
        dollarUnit = dollarUnit_;
    }

    function getPrice1() external view returns (uint256) {
        (uint256 e, uint256 d) = _answers();
        return FullMath.mulDiv(e, dollarUnit, d);
    }

    function getPrice0() external view returns (uint256) {
        (uint256 e, uint256 d) = _answers();
        return FullMath.mulDiv(d, 1e18, e);
    }

    /// @dev Both answers at one scale (each feed's own decimals taken out).
    function _answers() private view returns (uint256 e, uint256 d) {
        (, int256 a,,,) = ethUsd.latestRoundData();
        (, int256 b,,,) = dollarUsd.latestRoundData();
        e = uint256(a) * 10 ** (18 - ethUsd.decimals());
        d = uint256(b) * 10 ** (18 - dollarUsd.decimals());
    }
}

/// Gate G-R6 (plan 08 part R6): an Arrakis vault holds a position beside the hook's own in a Mandate pool. On Ethereum and
/// Base forks, against the real contracts: Arrakis's factory deploys a private vault on its whitelisted V4 beacon, pointed
/// at the Mandate ETH/USDC pool the mainnet kit opens (script/MainnetKit.s.sol: its addresses, key and settings, read from
/// the kit on the fork); the vault's owner deposits; Arrakis's universal executor places the vault's range through
/// Arrakis's manager; a swap pays the vault and the hook's providers the same fee per unit of liquidity; the owner
/// withdraws everything. Neither the add nor the remove moves the hook's books, shares or own position, and the hook's
/// providers still exit in full afterwards. Mandate needs no change for it: the kit's pools have no gate and no registry,
/// so beforeAddLiquidity (Opening.outside) lets anyone's position in, and the hook has no remove-liquidity bit, so nothing
/// stands in the way of the vault's exit. Arrakis's V2 module refuses only pools whose hook has a remove-liquidity or an
/// after-add bit (UniswapV4V2._checkPermissions); 0x28C8 has neither. Sends nothing. Each test runs only when its endpoint
/// is set:
///   ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org \
///     forge test --match-path test/fork/Arrakis.fork.t.sol -vv
contract ArrakisForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // Arrakis Modular's address book, https://docs.arrakis.finance (deployments, read 2026-11-12 and 2026-11-21): the core
    // contracts sit at one address on every chain; the V4 beacons differ per chain. The test reads that each beacon is
    // whitelisted in the private module registry the factory names, and which module it serves.
    IArrakisFactory constant FACTORY = IArrakisFactory(0x820FB8127a689327C863de8433278d6181123982);
    IArrakisManager constant MANAGER = IArrakisManager(0x2e6E879648293e939aA68bA4c6c129A1Be733bDA);
    address constant BEACON_ETHEREUM = 0x022a0C7dc85Fc3fF81f9f8Ef65Ae2813A062F556;
    address constant BEACON_BASE = 0x97d42db1B71B1c9a811a73ce3505Ac00f9f6e5fB;
    address constant NATIVE_COIN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE; // CArrakis.NATIVE_COIN
    /// @dev keccak256(abi.encode("UniV4StandardModuleV2Private")), the module's own `id`
    bytes32 constant V2_PRIVATE_ID = 0xf789094e415598100fe2eafd0c5eaf4f260ae9761939303ed4a2aa448f90feb1;

    uint24 constant ONE_PERCENT_PIPS = 10_000;

    // Labels no one uses on chain: makeAddr("alice") is an EIP-7702 account on Ethereum and Base mainnet whose code
    // forwards every wei it receives elsewhere (seen 2026-11-21: an exit's ETH arrived and left in the same call).
    // _noCode refuses any actor that holds code on the fork.
    address curator = makeAddr("mandate-arrakis-curator");
    address alice = makeAddr("mandate-arrakis-provider"); // the hook's provider
    address vaultOwner = makeAddr("mandate-arrakis-vault-owner"); // the Arrakis vault's owner
    address trader = makeAddr("mandate-arrakis-trader");

    struct Run {
        MainnetKit kit;
        MainnetKit.Net n;
        Mandate hook;
        PoolKey key;
        PoolId id;
        IERC20 usdc;
        IArrakisPrivateVault vault;
        ChainlinkPairOracle oracle;
        address module;
        int24 lower;
        int24 upper;
        uint128 vaultLiquidity;
        uint256 depositEth;
        uint256 depositUsd;
    }

    /// The hook's side of the pool: its books, its shares, and its own position in the PoolManager.
    struct HookSide {
        bytes32 book;
        uint256 supply;
        uint256 aliceShares;
        uint128 liquidity;
        uint256 growthLast0;
        uint256 growthLast1;
    }

    function test_fork_ethereum_anArrakisVault_besideTheHook_inAMandatePool() public {
        string memory rpc = vm.envOr("ETHEREUM_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _run(rpc, 1, BEACON_ETHEREUM);
    }

    function test_fork_base_anArrakisVault_besideTheHook_inAMandatePool() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _run(rpc, 8453, BEACON_BASE);
    }

    /// Gate for the live demo (owner 11-30, "show in demo of mainnet"), measured on a Base fork at block 64472918: a vault
    /// that names its OWN executor (its owner's wallet) is refused at deploy. Arrakis's manager reverts
    /// ExecutorNotWhitelisted(owner) and the factory surfaces CallFailed(). So on mainnet only an executor Arrakis has
    /// whitelisted (its universal executor) places a vault's range in a Mandate pool: anyone may deploy a private vault
    /// with no executor and deposit, and Arrakis places the range. This test holds that refusal.
    function test_fork_base_aVaultsOwnExecutor_isRefused_soArrakisPlacesTheRange() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        vm.createSelectFork(rpc);
        require(block.chainid == 8453, "not Base");
        _noCode(vaultOwner);
        Run memory r = _openMandatePool();
        _checkArrakis(r, BEACON_BASE);
        ownExecutor = true;
        _deployVault(r, BEACON_BASE);
    }

    /// Set by the gate above: the vault names its owner as its executor, and its deploy must be refused.
    bool ownExecutor;

    /// Owner 11-30, "make it that arrakis can also choose the range": a Mandate pool opened through a RangeDesk names the
    /// desk its curator, and the desk lets Arrakis's live universal executor (read from Arrakis's manager on the fork) choose
    /// the pool's width. The hook still places the range at Chainlink's price inside the pool's bounds; a stranger is
    /// refused; the hook's provider still leaves in full. Sends nothing.
    function test_fork_ethereum_arrakisExecutor_choosesTheMandateRange_throughARangeDesk() public {
        string memory rpc = vm.envOr("ETHEREUM_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _desk(rpc, 1);
    }

    function test_fork_base_arrakisExecutor_choosesTheMandateRange_throughARangeDesk() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _desk(rpc, 8453);
    }

    function _desk(string memory rpc, uint256 chainId) internal {
        vm.createSelectFork(rpc);
        require(block.chainid == chainId, "wrong network");
        console.log("forked at block", block.number);
        _noCode(curator);
        _noCode(alice);
        viaDesk = true;
        Run memory r = _openMandatePool();
        assertEq(r.hook.settingsOf(r.id).curator, address(desk), "the desk is not the curator");
        assertEq(r.upper - r.lower, 1200);

        address executor = MANAGER.universalExecutor();
        require(executor != address(0), "Arrakis names no executor");
        console.log("Arrakis universal executor", executor);
        assertTrue(desk.isChooser(executor), "the desk does not follow Arrakis's executor");
        assertFalse(desk.isChooser(trader), "a stranger may choose");

        vm.roll(block.number + 1);
        vm.prank(trader);
        vm.expectRevert(RangeDesk.NotChooser.selector);
        desk.choose(r.key, 600, block.timestamp + 1 hours);

        vm.prank(executor);
        desk.choose(r.key, 600, block.timestamp + 1 hours);
        Store.Book memory b = r.hook.bookOf(r.id);
        assertEq(b.upper - b.lower, 600, "Arrakis's width was not placed");
        assertEq(b.nonce, 1);
        console.log("range after Arrakis chose 600: lower", b.lower);
        console.log("range after Arrakis chose 600: upper", b.upper);

        vm.roll(block.number + 1);
        vm.prank(executor);
        vm.expectRevert(); // outside the pool's bounds (widthMax 6000): the hook refuses whoever chooses
        desk.choose(r.key, 12_000, block.timestamp + 1 hours);

        _providerExits(r, r.hook.balanceOf(alice, uint256(PoolId.unwrap(r.id))));
        assertEq(address(desk).balance, 0, "the desk holds ETH");
        assertEq(r.usdc.balanceOf(address(desk)), 0, "the desk holds dollars");
    }

    /// Set by the desk test: the pool opens through a RangeDesk, where Arrakis's executor chooses.
    bool viaDesk;
    RangeDesk desk;

    function _run(string memory rpc, uint256 chainId, address beacon) internal {
        vm.createSelectFork(rpc);
        require(block.chainid == chainId, "not the chain asked for");
        console.log("forked at block", block.number);
        _noCode(curator);
        _noCode(alice);
        _noCode(vaultOwner);
        _noCode(trader);
        Run memory r = _openMandatePool();
        _checkArrakis(r, beacon);
        _deployVault(r, beacon);

        // 1. the vault's owner deposits about 5 ETH and its worth in dollars
        HookSide memory h0 = _hookSide(r);
        _deposit(r, 5 ether);
        assertEq(keccak256(abi.encode(_hookSide(r))), keccak256(abi.encode(h0)), "the deposit moved the hook");

        // 2. Arrakis's executor places the vault's position in the hook's own range
        _place(r);
        (uint128 placed,,) = r.n.manager.getPositionInfo(r.id, r.module, r.lower, r.upper, bytes32(0));
        assertEq(placed, r.vaultLiquidity, "the vault's position is not in the pool");
        assertGt(placed, 0, "no position");
        assertEq(keccak256(abi.encode(_hookSide(r))), keccak256(abi.encode(h0)), "the vault's add moved the hook");

        // 3. a swap pays both at one rate per unit of liquidity
        _swapAndCheckBothEarn(r);

        // 4. the owner withdraws everything; the hook does not move
        HookSide memory h1 = _hookSide(r);
        _withdrawAll(r);
        assertEq(keccak256(abi.encode(_hookSide(r))), keccak256(abi.encode(h1)), "the vault's remove moved the hook");

        // 5. the hook's provider still exits in full
        _providerExits(r, h1.aliceShares);
    }

    function _withdrawAll(Run memory r) internal {
        uint256 eth0 = vaultOwner.balance;
        uint256 usd0 = r.usdc.balanceOf(vaultOwner);
        vm.prank(vaultOwner);
        (uint256 outUsd, uint256 outEth) = r.vault.withdraw(1e18, vaultOwner); // the vault's token order: USDC, then ETH
        (uint128 left,,) = r.n.manager.getPositionInfo(r.id, r.module, r.lower, r.upper, bytes32(0));
        assertEq(left, 0, "the vault's position is still in the pool");
        // Arrakis returns what it burned from the ranges; what it held unplaced goes to the receiver beside it
        uint256 gotEth = vaultOwner.balance - eth0;
        uint256 gotUsd = r.usdc.balanceOf(vaultOwner) - usd0;
        assertGe(gotEth, outEth, "the owner got less ETH than Arrakis reports");
        assertGe(gotUsd, outUsd, "the owner got fewer dollars than Arrakis reports");
        assertGt(outEth, 0, "no ETH back from the range");
        assertGt(outUsd, 0, "no dollars back from the range");
        assertEq(r.module.balance, 0, "the module kept ETH after a full withdraw");
        assertEq(r.usdc.balanceOf(r.module), 0, "the module kept dollars after a full withdraw");
        // what came back is the deposit's worth at Chainlink's price, within 1% (one swap moved the pool)
        uint256 p = r.oracle.getPrice1();
        uint256 back = gotUsd + FullMath.mulDiv(gotEth, p, 1e18);
        uint256 put = r.depositUsd + FullMath.mulDiv(r.depositEth, p, 1e18);
        assertApproxEqRel(back, put, 1e16, "the vault did not get its deposit's worth back");
        console.log("withdrawn from the range: wei", outEth);
        console.log("withdrawn from the range: raw USDC", outUsd);
        console.log("received in all: wei", gotEth);
        console.log("received in all: raw USDC", gotUsd);
        console.log("deposit worth (raw USDC)", put);
        console.log("received worth (raw USDC)", back);
    }

    function _providerExits(Run memory r, uint256 shares) internal {
        uint256 aEth = alice.balance;
        uint256 aUsd = r.usdc.balanceOf(alice);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = r.hook.exit(r.key, shares, 0, 0, alice, block.timestamp);
        assertEq(r.hook.balanceOf(alice, uint256(PoolId.unwrap(r.id))), 0, "shares left after the exit");
        assertGt(out0, 0, "the provider got no ETH");
        assertGt(out1, 0, "the provider got no dollars");
        assertEq(alice.balance - aEth, out0, "the ETH the exit names did not arrive");
        assertEq(r.usdc.balanceOf(alice) - aUsd, out1, "the dollars the exit names did not arrive");
        console.log("provider's exit: wei", out0);
        console.log("provider's exit: raw USDC", out1);
    }

    /// @dev The Mandate pool, as the kit opens it, seeded by alice (as in test/fork/FloorToDollars.fork.t.sol).
    function _openMandatePool() internal returns (Run memory r) {
        r.kit = new MainnetKit();
        r.n = r.kit.net();
        require(r.n.coin0 == address(0), "the kit's pool is not a native ETH pool");
        r.usdc = IERC20(r.n.coin1);
        ChainlinkSource source = new ChainlinkSource(address(this), 0, r.n.sequencer);
        source.addCoin(Currency.wrap(address(0)), r.n.feed0, r.n.limit0);
        source.addCoin(Currency.wrap(r.n.coin1), r.n.feed1, r.n.limit1);
        (, bytes32 salt) =
            HookMiner.find(address(this), 0x28C8, type(Mandate).creationCode, abi.encode(r.n.manager, source));
        r.hook = new Mandate{salt: salt}(r.n.manager, source);
        r.key = r.kit.key(address(r.hook));
        r.id = r.key.toId();
        Store.Settings memory s = r.kit.poolSettings(curator, address(source), 0); // read first: a prank is spent on the next call
        if (viaDesk) {
            // Arrakis chooses; no workflow door on this fork; what the curator's fee leaves at the desk goes to the payee
            desk = new RangeDesk(
                r.hook,
                curator,
                IArrakisExecutorSource(address(MANAGER)),
                address(0),
                address(0),
                bytes10(0),
                makeAddr("payee")
            );
            s.curator = address(desk);
            vm.prank(curator);
            desk.open(r.key, s, 1200, Store.Lists(new address[](0), new uint16[](0), new address[](0), new uint16[](0)));
        } else {
            vm.prank(curator);
            r.hook.open(r.key, s, 1200);
        }
        vm.deal(alice, 100 ether);
        _give(r.n.manager, r.n.coin1, alice, 200_000e6);
        vm.startPrank(alice);
        r.usdc.approve(address(r.hook), type(uint256).max);
        r.hook.join{value: 100 ether}(r.key, 1e16, 100 ether, 200_000e6, alice, block.timestamp);
        vm.stopPrank();
        Store.Book memory b = r.hook.bookOf(r.id);
        r.lower = b.lower;
        r.upper = b.upper;
    }

    /// @dev Arrakis on this chain is the Arrakis the test means: the beacon is whitelisted in the private registry the
    ///      factory names, it serves the V2 private module, and that module works on the kit's PoolManager.
    function _checkArrakis(Run memory r, address beacon) internal view {
        address registry = FACTORY.moduleRegistryPrivate();
        address[] memory beacons = IModuleRegistry(registry).beacons();
        bool listed;
        for (uint256 i; i < beacons.length; i++) {
            if (beacons[i] == beacon) listed = true;
        }
        require(listed, "the V4 beacon is not whitelisted in Arrakis's private registry");
        address impl = IBeacon(beacon).implementation();
        require(IArrakisV4Module(impl).id() == V2_PRIVATE_ID, "the beacon does not serve the V2 private module");
        require(
            IArrakisV4Module(impl).poolManager() == address(r.n.manager), "Arrakis's module is on another PoolManager"
        );
        console.log("Arrakis V4 module implementation", impl);
    }

    /// @dev Arrakis's factory deploys the vault and its module and hands the vault to Arrakis's manager. The universal
    ///      executor (executor left zero) is the one that may place the vault's ranges.
    function _deployVault(Run memory r, address beacon) internal {
        ChainlinkPairOracle oracle = new ChainlinkPairOracle(r.n.feed0, r.n.feed1, 1e6);
        r.oracle = oracle;
        bytes memory moduleInit = abi.encodeWithSelector(
            IArrakisV4Module.initialize.selector,
            true, // inversed: the vault's token0 (USDC) is the pool's currency1
            r.key,
            address(oracle),
            ONE_PERCENT_PIPS, // maxSlippage
            false, // feeClaim
            false, // price convergence off, so every rebalance is checked against the oracle
            ONE_PERCENT_PIPS // pcTolerance (must not be zero)
        );
        bytes memory management = abi.encode(
            address(oracle),
            ONE_PERCENT_PIPS,
            uint256(60),
            ownExecutor ? vaultOwner : address(0),
            vaultOwner,
            ONE_PERCENT_PIPS
        ); // SetupParams after the vault: oracle, maxDeviation, cooldownPeriod, executor, stratAnnouncer, maxSlippagePIPS
        if (ownExecutor) vm.expectRevert(bytes4(keccak256("CallFailed()"))); // ExecutorNotWhitelisted inside
        vm.prank(vaultOwner);
        address v = FACTORY.deployPrivateVault(
            keccak256("mandate-arrakis-fork"), r.n.coin1, NATIVE_COIN, vaultOwner, beacon, moduleInit, management
        );
        if (ownExecutor) return;
        r.vault = IArrakisPrivateVault(v);
        r.module = r.vault.module();
        require(FACTORY.isPrivateVault(v), "not a private vault of the factory");
        require(MANAGER.isManaged(v), "Arrakis's manager does not manage the vault");
        require(r.vault.owner() == vaultOwner, "the vault has another owner");
        require(IArrakisV4Module(r.module).isInversed(), "the module is not inversed");
        console.log("vault", v);
        console.log("module", r.module);
    }

    function _deposit(Run memory r, uint256 eth) internal {
        uint256 usd = r.oracle.getPrice1() * eth / 1e18 + 1; // the ETH's worth in raw USDC
        vm.deal(vaultOwner, eth + 1 ether);
        _give(r.n.manager, r.n.coin1, vaultOwner, usd);
        address[] memory who = new address[](1);
        who[0] = vaultOwner;
        vm.startPrank(vaultOwner);
        r.vault.whitelistDepositors(who);
        r.usdc.approve(r.module, usd); // the module pulls the dollars
        r.vault.deposit{value: eth}(usd, eth); // the vault's token order: USDC, then ETH
        vm.stopPrank();
        assertEq(r.module.balance, eth, "the module did not get the ETH");
        assertEq(r.usdc.balanceOf(r.module), usd, "the module did not get the dollars");
        r.depositEth = eth;
        r.depositUsd = usd;
    }

    /// @dev The range the executor places is the hook's own, so both positions earn from the same ticks.
    function _place(Run memory r) internal {
        (uint160 sqrtP,,,) = r.n.manager.getSlot0(r.id);
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP,
            TickMath.getSqrtPriceAtTick(r.lower),
            TickMath.getSqrtPriceAtTick(r.upper),
            r.module.balance,
            r.usdc.balanceOf(r.module)
        );
        r.vaultLiquidity = l * 999 / 1000; // a hair under the balances, for rounding
        IArrakisV4Module.LiquidityRange[] memory ranges = new IArrakisV4Module.LiquidityRange[](1);
        ranges[0] = IArrakisV4Module.LiquidityRange(IArrakisV4Module.Range(r.lower, r.upper), int128(r.vaultLiquidity));
        IArrakisV4Module.SwapPayload memory noSwap;
        bytes[] memory calls = new bytes[](1);
        calls[0] = abi.encodeCall(IArrakisV4Module.rebalance, (ranges, noSwap, 0, 0, 0, 0));
        vm.prank(MANAGER.universalExecutor());
        MANAGER.rebalance(address(r.vault), calls);
    }

    function _swapAndCheckBothEarn(Run memory r) internal {
        PoolSwapTest router = new PoolSwapTest(r.n.manager);
        vm.deal(trader, 2 ether);
        vm.prank(trader);
        router.swap{value: 1 ether}(
            r.key,
            SwapParams({zeroForOne: true, amountSpecified: -1 ether, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        Store.Book memory b = r.hook.bookOf(r.id);
        require(b.lower == r.lower && b.upper == r.upper, "the swap re-centred the hook; this test measures one range");

        (uint256 g0,) = r.n.manager.getFeeGrowthInside(r.id, r.lower, r.upper);
        (uint128 lv, uint256 lastV,) = r.n.manager.getPositionInfo(r.id, r.module, r.lower, r.upper, bytes32(0));
        (uint128 lh, uint256 lastH,) = r.n.manager.getPositionInfo(r.id, address(r.hook), r.lower, r.upper, bytes32(0));
        uint256 vaultFees = FullMath.mulDiv(g0 - lastV, lv, FixedPoint128.Q128);
        uint256 hookFees = FullMath.mulDiv(g0 - lastH, lh, FixedPoint128.Q128);
        assertGt(vaultFees, 0, "the swap paid the vault nothing");
        assertGt(hookFees, 0, "the swap paid the hook's providers nothing");
        // one rate per unit of liquidity: vaultFees / lv == hookFees / lh, to the wei of rounding
        assertApproxEqAbs(vaultFees * lh, hookFees * lv, uint256(lh) + uint256(lv), "the two earn at different rates");
        console.log("swap fee to the vault (wei)", vaultFees);
        console.log("swap fee to the hook's providers (wei)", hookFees);
        console.log("vault liquidity", lv);
        console.log("hook liquidity", lh);
    }

    function _hookSide(Run memory r) internal view returns (HookSide memory s) {
        s.book = keccak256(abi.encode(r.hook.bookOf(r.id)));
        s.supply = r.hook.totalSupply(uint256(PoolId.unwrap(r.id)));
        s.aliceShares = r.hook.balanceOf(alice, uint256(PoolId.unwrap(r.id)));
        (s.liquidity, s.growthLast0, s.growthLast1) =
            r.n.manager.getPositionInfo(r.id, address(r.hook), r.lower, r.upper, bytes32(0));
    }

    /// @dev An actor with code on the fork (a contract, or an EIP-7702 delegation) could move what it receives.
    function _noCode(address who) internal view {
        require(who.code.length == 0, "a test actor holds code on this chain");
    }

    function _give(IPoolManager manager, address token, address to, uint256 amount) internal {
        vm.prank(address(manager));
        require(IERC20(token).transfer(to, amount), "transfer refused");
    }
}
