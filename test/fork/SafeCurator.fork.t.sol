// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {IUniswapV4Router04} from "hookmate/interfaces/router/IUniswapV4Router04.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Intents} from "src/Access0x1Intents.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {ISafe, ISafeMessages, SafeSignatures} from "script/base/Safe.sol";
import {BaseScript} from "script/base/BaseScript.sol";
import {KitReader} from "test/utils/KitReader.sol";

interface ISafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

/// @title SafeCuratorForkTest
/// @notice A Safe as a pool's curator, on a fork of Unichain mainnet, against Safe's own deployed code: the canonical
///         SafeL2 1.5.0, its proxy factory and its CompatibilityFallbackHandler, the very code the Treasury Safe runs
///         (checked first). A fresh Safe of three test owners, two to sign, opens a pool, signs ranges, and earns its fee;
///         the signature bytes are built by the kit's own SafeSignatures, as script/safe-curator.sh builds them live
///         (one owner executes, the others sign the raw hash: `cast wallet sign --no-hash`).
///         And the owner's rule, "the v4 hook holds the coins, not us": through the pool's whole life the Safe never
///         holds a coin, the hook holds none outside the PoolManager, and what the hook holds there is what it owes.
///         Run with `./run.sh fork` (FOUNDRY_PROFILE=fork).
contract SafeCuratorForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    /// @dev The routed mode, 0x28C8, as 00_DeployHook mines it.
    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    // Safe 1.5.0, canonical (safe-global/safe-deployments, src/assets/v1.5.0; each listed for chain 130).
    address internal constant SAFE_L2 = 0xEdd160fEBBD92E350D4D398fb636302fccd67C7e;
    bytes32 internal constant SAFE_L2_HASH = 0x180193227186ccb85316c94db1f0d156ed932b14712cfaac78901899178572dc;
    address internal constant SAFE_FACTORY = 0x14F2982D601c9458F93bd70B218933A6f8165e7b;
    bytes32 internal constant SAFE_FACTORY_HASH = 0x967dae4cda22b0c9ef7f31b010bdc1ceb0af9904b0c3dc060b5302e4c18a4529;
    address internal constant SAFE_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;
    bytes32 internal constant SAFE_HANDLER_HASH = 0x3c6a85bcf7b563daa624b884b4e9a1b9fa5371edde7be945d998071a48f28bbc;
    /// @dev The Access0x1 Treasury Safe, config.toml's owner and curator on chain 130.
    address internal constant TREASURY = 0xF025EC0bB828dbFD896c22142a323dD8606F9A91;

    string internal list;
    IPoolManager internal manager;
    IUniswapV4Router04 internal router;
    ChainlinkReferencePrice internal price;
    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    VolatilityStrategy internal strategy;
    address internal usdc;
    PoolKey internal key;
    PoolId internal id;
    uint32 internal maxAge;
    /// @dev openPool's calldata, from config.toml's chain 130 settings through the scripts' own helper.
    bytes internal openData;

    ISafe internal safe;
    address internal ownerA;
    address internal ownerB;
    address internal ownerC;
    uint256 internal keyA;
    uint256 internal keyB;
    uint256 internal keyC;
    address internal lp = makeAddr("lp");
    address internal trader = makeAddr("trader");

    function setUp() public {
        vm.createSelectFork("unichain");
        assertEq(block.chainid, 130, "not Unichain mainnet");
        list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/130.json"));
        manager = IPoolManager(AddressConstants.getPoolManagerAddress(block.chainid));
        router = IUniswapV4Router04(payable(AddressConstants.getV4SwapRouterAddress(block.chainid)));

        // Born pricing the chain's list as 00_DeployHook makes it: native ETH first, by the ETH/USD feed, then the list.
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
        // Every pool setting from config.toml's [130] tables, read by the scripts' own helper, as safe-curator.sh reads it.
        KitReader reader = new KitReader();
        BaseScript.Kit memory k = reader.read();
        strategy = new VolatilityStrategy(k.strategyBase, k.strategyK);

        usdc = vm.parseJsonAddress(list, ".tokens[3].token");
        assertEq(vm.parseJsonString(list, ".tokens[3].symbol"), "USDC", "the list moved: tokens[3] is not USDC");
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(usdc), k.fee, k.tickSpacing, IHooks(address(hook)));
        id = key.toId();
        maxAge = uint32(vm.parseJsonUint(list, ".tokens[3].heartbeat") + k.priceAgeMargin);

        // A fresh Safe on Safe's own deployed code: three owners, two to sign, the canonical fallback handler.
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
        safe = ISafe(ISafeProxyFactory(SAFE_FACTORY).createProxyWithNonce(SAFE_L2, init, 1));
        vm.label(address(safe), "safe");
        openData = abi.encodeCall(
            Access0x1V4Hook.openPool,
            (key, reader.rulesFrom(k, hook, address(safe)), reader.boundsFrom(k, address(strategy), maxAge))
        );
    }

    // ── the Safe tested is the Treasury's code ──────────────────────────────────────────────

    /// @notice The fresh Safe runs exactly the Treasury Safe's code: the same singleton and the same fallback handler,
    ///         each the canonical 1.5.0 deployment by code hash.
    function test_fork_theSafeIsTheTreasurysCode() public view {
        assertEq(SAFE_L2.codehash, SAFE_L2_HASH, "SafeL2 1.5.0 is not the canonical code");
        assertEq(SAFE_FACTORY.codehash, SAFE_FACTORY_HASH, "the proxy factory is not the canonical code");
        assertEq(SAFE_HANDLER.codehash, SAFE_HANDLER_HASH, "the fallback handler is not the canonical code");
        assertEq(_singleton(TREASURY), SAFE_L2, "the Treasury Safe runs another singleton");
        assertEq(_handler(TREASURY), SAFE_HANDLER, "the Treasury Safe has another fallback handler");
        assertEq(_singleton(address(safe)), SAFE_L2, "the test Safe runs another singleton");
        assertEq(_handler(address(safe)), SAFE_HANDLER, "the test Safe has another fallback handler");
        assertEq(ISafe(TREASURY).getThreshold(), 2, "the Treasury's threshold moved");
        assertEq(ISafe(TREASURY).getOwners().length, 3, "the Treasury's owners moved");
    }

    // ── opening ──────────────────────────────────────────────────────────────────────────────

    /// @notice As safe-curator.sh sends it live: owner A executes (its approval is being the executor), owner B's key
    ///         signs the Safe's hash with no prefix. The pool opens with the Safe as curator.
    function test_fork_safeOpensThePool() public {
        _openBySafe();
        (uint160 sqrtP,,,) = manager.getSlot0(id);
        assertGt(sqrtP, 0, "the pool did not open");
        assertEq(lens.rules(hook, id).curator, address(safe), "the curator is not the Safe");
        assertEq(safe.nonce(), 1, "the Safe's nonce did not move");
    }

    /// @notice An owner alone cannot open: the executor's own approval is one of two.
    function test_fork_oneOwnerCannotOpen() public {
        (bytes memory data,) = _openTx();
        bytes memory sigs = SafeSignatures.approved(ownerA);
        vm.prank(ownerA);
        vm.expectRevert(bytes("GS020"));
        safe.execTransaction(address(hook), 0, data, 0, 0, 0, 0, address(0), payable(address(0)), sigs);
    }

    /// @notice Signatures out of owner order are refused by the Safe; the kit's sort is what makes them pass.
    function test_fork_unsortedSignaturesAreRefused() public {
        (bytes memory data, bytes32 h) = _openTx();
        bytes memory a = _sign(keyA, h);
        bytes memory b = _sign(keyB, h);
        bytes memory wrong = ownerA < ownerB ? abi.encodePacked(b, a) : abi.encodePacked(a, b);
        vm.expectRevert(bytes("GS026"));
        safe.execTransaction(address(hook), 0, data, 0, 0, 0, 0, address(0), payable(address(0)), wrong);
        (address[] memory who, bytes[] memory each) = SafeSignatures.signers(h, wrong);
        bytes memory right = SafeSignatures.sorted(address(safe), who, each);
        assertTrue(safe.execTransaction(address(hook), 0, data, 0, 0, 0, 0, address(0), payable(address(0)), right));
    }

    /// @notice A key that is not an owner's is caught by the kit before anything is sent.
    function test_fork_aStrangersKeyIsCaughtBeforeSending() public {
        (, bytes32 h) = _openTx();
        (address stranger, uint256 k) = makeAddrAndKey("stranger");
        (address[] memory who, bytes[] memory each) = SafeSignatures.signers(h, _sign(k, h));
        assertEq(who[0], stranger, "recovered someone else");
        vm.expectRevert(abi.encodeWithSelector(SafeSignatures.NotAnOwner.selector, stranger));
        this.sortedFor(who, each);
    }

    function sortedFor(address[] memory who, bytes[] memory each) external view returns (bytes memory) {
        return SafeSignatures.sorted(address(safe), who, each);
    }

    // ── ranges the Safe signs (ERC-1271) ─────────────────────────────────────────────────────

    /// @notice Two owners' keys sign the Safe's message hash over the hook's digest; anyone submits; the range moves.
    function test_fork_safeSignsARange() public {
        _openBySafe();
        _deposit(lp, 1 ether, 4_000e6);
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        bytes32 m = _message(lo, hi, deadline);
        bytes memory sigs = _sortedSigs(m, keyA, keyB);
        vm.prank(makeAddr("anyone"));
        hook.execute(key, lo, hi, deadline, sigs);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(s.lower, lo, "the range did not move");
        assertEq(s.upper, hi, "the range did not move");
    }

    /// @notice One owner's key is not the Safe's signature: the hook refuses the range.
    function test_fork_oneKeyIsNotTheSafesSignature() public {
        _openBySafe();
        _deposit(lp, 1 ether, 4_000e6);
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        bytes memory one = _sign(keyA, _message(lo, hi, deadline));
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, lo, hi, deadline, one);
    }

    /// @notice A transaction approval is not a message approval: owners who signed the opening's hash have not signed
    ///         a range.
    function test_fork_anOpeningSignatureIsNotARange() public {
        (, bytes32 h) = _openTx();
        bytes memory forOpening = _sortedSigs(h, keyA, keyB);
        _openBySafe();
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        vm.expectRevert(Access0x1Intents.BadSignature.selector);
        hook.execute(key, lo, hi, deadline, forOpening);
    }

    // ── the hook holds the coins, not us ─────────────────────────────────────────────────────

    /// @notice Through the pool's whole life (an LP's deposits, swaps both ways, the rule's moves, a range the Safe
    ///         signs, its fee crystallising and vesting), the Safe never holds a coin; the hook holds none outside the
    ///         PoolManager; the hook's claims there are exactly the pool's idle coins; and the LP's coins come back to the
    ///         LP alone. The Safe's pay is shares of the hook, and only its own withdraw could turn them into coins.
    function testFuzz_fork_theHookHoldsTheCoinsNotTheSafe(uint256 eth, uint256 dollars, uint8 rounds) public {
        eth = bound(eth, 0.1 ether, 20 ether);
        dollars = bound(dollars, 500e6, 60_000e6);
        rounds = uint8(bound(rounds, 2, 6));
        uint256 sid = uint256(PoolId.unwrap(id));
        _openBySafe();
        _custody("opened");
        _deposit(lp, eth, dollars);
        _custody("deposited");
        hook.checkpoint(key); // the high-water mark
        for (uint256 i; i < rounds; i++) {
            _swap(true, eth / 20);
            _custody("swapped ETH in");
            _nextBlock();
            _swap(false, dollars / 20);
            _custody("swapped USDC in");
            _nextBlock();
        }
        (int24 lo, int24 hi, uint256 deadline) = _nextRange();
        hook.execute(key, lo, hi, deadline, _sortedSigs(_message(lo, hi, deadline), keyA, keyC));
        _custody("the Safe's range");
        hook.checkpoint(key); // any fee is crystallised as shares the hook itself holds, unvested
        _custody("checkpoint");
        assertEq(
            hook.balanceOf(address(hook), sid), lens.state(hook, id).unvested, "unvested shares are not the hook's"
        );
        vm.warp(block.timestamp + _freshFor() / 2); // part of it vests, inside the price's freshness
        hook.checkpoint(key);
        _custody("vesting");
        uint256 safeShares = hook.balanceOf(address(safe), sid);
        // Every share the LP holds sells, in kind, to the LP: coins leave the hook only to whoever owns the shares.
        uint256 held = hook.balanceOf(lp, sid);
        uint256 e0 = lp.balance;
        uint256 u0 = IERC20(usdc).balanceOf(lp);
        vm.prank(lp);
        (uint256 out0, uint256 out1) = hook.withdraw(key, held, 0, 0, lp);
        assertGt(out0 + out1, 0, "the LP got nothing back");
        assertEq(lp.balance - e0, out0, "the LP's ETH went elsewhere");
        assertEq(IERC20(usdc).balanceOf(lp) - u0, out1, "the LP's USDC went elsewhere");
        _custody("the LP left");
        assertEq(hook.balanceOf(address(safe), sid), safeShares, "the LP's exit moved the Safe's shares");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    /// @dev The rule's three checks, at every step of the life.
    function _custody(string memory step) internal view {
        assertEq(address(safe).balance, 0, string.concat("the Safe holds ETH after: ", step));
        assertEq(IERC20(usdc).balanceOf(address(safe)), 0, string.concat("the Safe holds USDC after: ", step));
        assertEq(address(hook).balance, 0, string.concat("the hook holds ETH outside the PoolManager after: ", step));
        assertEq(IERC20(usdc).balanceOf(address(hook)), 0, string.concat("the hook holds USDC outside after: ", step));
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(manager.balanceOf(address(hook), 0), s.idle0, string.concat("ETH claims are not the idle, ", step));
        assertEq(
            manager.balanceOf(address(hook), uint256(uint160(usdc))),
            s.idle1,
            string.concat("USDC claims are not the idle, ", step)
        );
    }

    function _openTx() internal view returns (bytes memory data, bytes32 h) {
        data = openData;
        h = safe.getTransactionHash(address(hook), 0, data, 0, 0, 0, 0, address(0), address(0), safe.nonce());
    }

    /// @dev Owner A executes; owner B's key signs the raw hash. Built exactly as SafeCuratorScript.open builds it.
    function _openBySafe() internal {
        (bytes memory data, bytes32 h) = _openTx();
        (address[] memory who, bytes[] memory each) = SafeSignatures.signers(h, _sign(keyB, h));
        address[] memory all = new address[](2);
        bytes[] memory sig = new bytes[](2);
        (all[0], sig[0]) = (who[0], each[0]);
        (all[1], sig[1]) = (ownerA, SafeSignatures.approved(ownerA));
        bytes memory sigs = SafeSignatures.sorted(address(safe), all, sig);
        safe.checkSignatures(ownerA, h, sigs);
        vm.prank(ownerA);
        assertTrue(safe.execTransaction(address(hook), 0, data, 0, 0, 0, 0, address(0), payable(address(0)), sigs));
    }

    function _message(int24 lo, int24 hi, uint256 deadline) internal view returns (bytes32) {
        bytes32 digest = lens.digest(hook, id, lo, hi, lens.nonce(hook, id), deadline);
        return ISafeMessages(SAFE_HANDLER).getMessageHashForSafe(address(safe), abi.encode(digest));
    }

    function _sortedSigs(bytes32 h, uint256 k1, uint256 k2) internal view returns (bytes memory) {
        (address[] memory who, bytes[] memory each) =
            SafeSignatures.signers(h, abi.encodePacked(_sign(k1, h), _sign(k2, h)));
        return SafeSignatures.sorted(address(safe), who, each);
    }

    /// @dev The raw 32-byte hash signed with no prefix, as `cast wallet sign --no-hash` signs it.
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

    function _deposit(address who, uint256 eth, uint256 dollars) internal {
        vm.deal(who, who.balance + eth);
        deal(usdc, who, IERC20(usdc).balanceOf(who) + dollars);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (, uint160 sqrtP,) = lens.price(hook, id);
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), eth, dollars
        );
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        uint256 total = lens.liquidity(hook, id);
        uint256 shares = (supply == 0 || total == 0 ? l : uint256(l) * supply / total) * 99 / 100;
        vm.startPrank(who);
        IERC20(usdc).approve(address(hook), type(uint256).max);
        hook.deposit{value: eth}(key, shares, eth, dollars);
        vm.stopPrank();
    }

    function _swap(bool ethIn, uint256 amount) internal {
        vm.startPrank(trader);
        if (ethIn) {
            vm.deal(trader, trader.balance + amount);
        } else {
            deal(usdc, trader, IERC20(usdc).balanceOf(trader) + amount);
            IERC20(usdc).approve(address(router), type(uint256).max);
        }
        router.swapExactTokensForTokens{value: ethIn ? amount : 0}({
            amountIn: amount,
            amountOutMin: 0,
            zeroForOne: ethIn,
            poolKey: key,
            hookData: "",
            receiver: trader,
            deadline: block.timestamp + 300
        });
        vm.stopPrank();
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 1);
    }

    /// @dev Seconds until the older of the pair's two Chainlink answers passes the pool's maxAge: a fork's feeds stand
    ///      still, so the test never warps a live price into a stale one.
    function _freshFor() internal view returns (uint256) {
        uint256 oldest = type(uint256).max;
        for (uint256 i; i < 2; i++) {
            (IChainlinkFeed f,,) = price.feeds(i == 0 ? key.currency0 : key.currency1);
            (,,, uint256 updatedAt,) = f.latestRoundData();
            if (updatedAt < oldest) oldest = updatedAt;
        }
        uint256 age = block.timestamp - oldest;
        return age >= maxAge ? 0 : maxAge - age;
    }

    function _singleton(address s) internal view returns (address) {
        return address(uint160(uint256(vm.load(s, bytes32(0)))));
    }

    function _handler(address s) internal view returns (address) {
        return address(uint160(uint256(vm.load(s, SafeSignatures.FALLBACK_HANDLER_SLOT))));
    }
}
