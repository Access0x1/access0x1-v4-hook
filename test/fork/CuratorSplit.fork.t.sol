// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Intents} from "src/Access0x1Intents.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";
import {ISafe, ISafeMessages, SafeSignatures} from "script/base/Safe.sol";
import {BaseScript} from "script/base/BaseScript.sol";
import {KitReader} from "test/utils/KitReader.sol";

interface ISafeProxyFactoryForSplit {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

/// @title CuratorSplitForkTest
/// @notice The curator split owned by a Safe running Safe's own deployed code on a fork of Unichain mainnet (the
///         canonical SafeL2 1.5.0, its proxy factory and CompatibilityFallbackHandler, the Treasury Safe's code): the
///         Safe opens the pool through the split by a Safe transaction, and a range two owners sign as a SafeMessage of
///         the hook's digest, exactly as they sign it for a pool the Safe curates directly, is accepted through the
///         split's ERC-1271. Run with `./run.sh fork`.
contract CuratorSplitForkTest is Test {
    using PoolIdLibrary for PoolKey;

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;
    address internal constant SAFE_L2 = 0xEdd160fEBBD92E350D4D398fb636302fccd67C7e;
    address internal constant SAFE_FACTORY = 0x14F2982D601c9458F93bd70B218933A6f8165e7b;
    address internal constant SAFE_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;
    bytes32 internal constant SAFE_L2_HASH = 0x180193227186ccb85316c94db1f0d156ed932b14712cfaac78901899178572dc;
    bytes32 internal constant SAFE_HANDLER_HASH = 0x3c6a85bcf7b563daa624b884b4e9a1b9fa5371edde7be945d998071a48f28bbc;

    IPoolManager internal manager;
    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    CuratorSplit internal split;
    PoolKey internal key;
    PoolId internal id;
    address internal usdc;
    bytes internal openData;

    ISafe internal safe;
    address internal ownerA;
    uint256 internal keyA;
    uint256 internal keyB;
    uint256 internal keyC;
    address[] internal who;
    address internal lp = makeAddr("lp");

    function setUp() public {
        vm.createSelectFork("unichain");
        assertEq(block.chainid, 130, "not Unichain mainnet");
        assertEq(SAFE_L2.codehash, SAFE_L2_HASH, "SafeL2 1.5.0 is not the canonical code");
        assertEq(SAFE_HANDLER.codehash, SAFE_HANDLER_HASH, "the fallback handler is not the canonical code");
        string memory list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/130.json"));
        manager = IPoolManager(AddressConstants.getPoolManagerAddress(block.chainid));

        ChainlinkReferencePrice price = _price(list);
        bytes memory args = abi.encode(manager, price);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, args);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Access0x1V4Hook).creationCode, args));
        require(ok, "CREATE2 failed");
        hook = Access0x1V4Hook(payable(predicted));
        lens = new Access0x1V4Lens();
        KitReader reader = new KitReader();
        BaseScript.Kit memory k = reader.read();
        VolatilityStrategy strategy = new VolatilityStrategy(k.strategyBase, k.strategyK);

        usdc = vm.parseJsonAddress(list, ".tokens[3].token");
        assertEq(vm.parseJsonString(list, ".tokens[3].symbol"), "USDC", "the list moved: tokens[3] is not USDC");
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(usdc), k.fee, k.tickSpacing, IHooks(address(hook)));
        id = key.toId();
        uint32 maxAge = uint32(vm.parseJsonUint(list, ".tokens[3].heartbeat") + k.priceAgeMargin);

        _makeSafe();

        // Five made-up recipients, 20% each.
        uint16[] memory bps = new uint16[](5);
        for (uint256 i; i < 5; i++) {
            who.push(makeAddr(string.concat("recipient ", vm.toString(i + 1))));
            bps[i] = 2000;
        }
        split = new CuratorSplit(hook, address(safe), who, bps);
        openData = abi.encodeCall(
            CuratorSplit.openPool,
            (key, reader.rulesFrom(k, hook, address(split)), reader.boundsFrom(k, address(strategy), maxAge))
        );
    }

    /// @notice The Safe opens the pool through the split: the split is the curator for ever.
    function test_fork_safeOpensThePoolThroughTheSplit() public {
        _openBySafe();
        assertEq(lens.rules(hook, id).curator, address(split), "the split is not the curator");
        assertEq(split.owner(), address(safe));
    }

    /// @notice Two owners sign the Safe's message hash of the hook's digest; anyone submits; the range moves.
    function test_fork_safeSignedRangeRunsThroughTheSplit() public {
        _openBySafe();
        _deposit(lp, 1 ether, 4_000e6);
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        bytes32 m = _message(lo, hi, deadline);
        vm.prank(makeAddr("anyone"));
        hook.execute(key, lo, hi, deadline, _sortedSigs(m, keyA, keyB));
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(s.lower, lo, "the range did not move");
        assertEq(s.upper, hi, "the range did not move");
    }

    /// @notice One owner's key is not the Safe's signature, through the split as directly.
    function test_fork_oneKeyIsNotTheSafesSignatureThroughTheSplit() public {
        _openBySafe();
        _deposit(lp, 1 ether, 4_000e6);
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        bytes32 m = _message(lo, hi, deadline);
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, lo, hi, deadline, _sign(keyA, m));
    }

    /// @notice The Safe's approval is of the exact hash the hook asks: the split forwards it unchanged.
    function test_fork_theSplitAnswersAsTheSafeDoes() public {
        bytes32 h = keccak256("a range digest");
        bytes32 m = ISafeMessages(SAFE_HANDLER).getMessageHashForSafe(address(safe), abi.encode(h));
        bytes memory sigs = _sortedSigs(m, keyB, keyC);
        (bool ok, bytes memory ret) =
            address(safe).staticcall(abi.encodeWithSignature("isValidSignature(bytes32,bytes)", h, sigs));
        assertTrue(ok, "the Safe did not answer");
        assertEq(bytes4(ret), bytes4(0x1626ba7e), "the Safe itself refused");
        assertEq(split.isValidSignature(h, sigs), bytes4(0x1626ba7e), "the split answered other than the Safe");
        assertEq(split.isValidSignature(keccak256("another"), sigs), bytes4(0xffffffff), "another hash accepted");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _price(string memory list) internal returns (ChainlinkReferencePrice price) {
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
    }

    function _makeSafe() internal {
        address ownerB;
        address ownerC;
        (ownerA, keyA) = makeAddrAndKey("owner a");
        (ownerB, keyB) = makeAddrAndKey("owner b");
        (ownerC, keyC) = makeAddrAndKey("owner c");
        address[] memory owners = new address[](3);
        (owners[0], owners[1], owners[2]) = (ownerA, ownerB, ownerC);
        bytes memory init = abi.encodeWithSignature(
            "setup(address[],uint256,address,bytes,address,address,uint256,address)",
            owners,
            2,
            address(0),
            "",
            SAFE_HANDLER,
            address(0),
            0,
            address(0)
        );
        safe = ISafe(ISafeProxyFactoryForSplit(SAFE_FACTORY).createProxyWithNonce(SAFE_L2, init, 7));
    }

    function _openBySafe() internal {
        bytes32 h =
            safe.getTransactionHash(address(split), 0, openData, 0, 0, 0, 0, address(0), address(0), safe.nonce());
        (address[] memory w, bytes[] memory each) = SafeSignatures.signers(h, _sign(keyB, h));
        address[] memory all = new address[](2);
        bytes[] memory sig = new bytes[](2);
        (all[0], sig[0]) = (w[0], each[0]);
        (all[1], sig[1]) = (ownerA, SafeSignatures.approved(ownerA));
        bytes memory sigs = SafeSignatures.sorted(address(safe), all, sig);
        vm.prank(ownerA);
        assertTrue(safe.execTransaction(address(split), 0, openData, 0, 0, 0, 0, address(0), payable(address(0)), sigs));
    }

    function _message(int24 lo, int24 hi, uint256 deadline) internal view returns (bytes32) {
        bytes32 digest = lens.digest(hook, id, lo, hi, lens.nonce(hook, id), deadline);
        return ISafeMessages(SAFE_HANDLER).getMessageHashForSafe(address(safe), abi.encode(digest));
    }

    function _sortedSigs(bytes32 h, uint256 k1, uint256 k2) internal view returns (bytes memory) {
        (address[] memory w, bytes[] memory each) =
            SafeSignatures.signers(h, abi.encodePacked(_sign(k1, h), _sign(k2, h)));
        return SafeSignatures.sorted(address(safe), w, each);
    }

    function _sign(uint256 k, bytes32 h) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(k, h);
        return abi.encodePacked(r, s, v);
    }

    function _nextRange() internal view returns (int24 lo, int24 hi, uint256 deadline) {
        (bool live,, int24 centre) = lens.price(hook, id);
        require(live, "no live price on the fork");
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        int24 c = centre >= 0 ? (centre / 60) * 60 : ((centre - 59) / 60) * 60;
        int24 half = (s.upper - s.lower) / 2 == 600 ? int24(1200) : int24(600);
        (lo, hi, deadline) = (c - half, c + half, block.timestamp + 1 days);
    }

    function _deposit(address a, uint256 eth, uint256 dollars) internal {
        vm.deal(a, a.balance + eth);
        deal(usdc, a, IERC20(usdc).balanceOf(a) + dollars);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (, uint160 sqrtP,) = lens.price(hook, id);
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), eth, dollars
        );
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        uint256 total = lens.liquidity(hook, id);
        uint256 shares = (supply == 0 || total == 0 ? l : uint256(l) * supply / total) * 99 / 100;
        vm.startPrank(a);
        IERC20(usdc).approve(address(hook), type(uint256).max);
        hook.deposit{value: eth}(key, shares, eth, dollars);
        vm.stopPrank();
    }
}
