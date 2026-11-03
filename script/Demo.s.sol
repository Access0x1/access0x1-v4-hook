// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @notice A stand-in Chainlink feed for the local demo: 8 decimals, the answer and its time set by whoever deployed it.
contract DemoFeed {
    address internal immutable setter = msg.sender;
    int256 internal answer;
    uint256 internal updatedAt;

    function decimals() external pure returns (uint8) {
        return 8;
    }

    function set(int256 a) external {
        require(msg.sender == setter, "not the setter");
        answer = a;
        updatedAt = block.timestamp;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

/// @title Demo
/// @notice The whole life of a curated pool on a local anvil node, against a hook deployed by Deploy.s.sol: two stand-in
///         Chainlink feeds price the pair, a curator opens a pool at their price, an LP deposits, a trader swaps, the
///         feeds move and the range follows them, the curator signs a range that anyone submits, the LP withdraws.
///         Every step is read back.
/// @dev Local only: it refuses any node that is not anvil, and it signs with anvil's public development accounts.
///      HOOK, LENS, STRATEGY and PRICE are the addresses Deploy.s.sol printed (PRICE owned by anvil's first account).
contract Demo is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    string internal constant ANVIL_MNEMONIC = "test test test test test test test test test test test junk";

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    PoolSwapTest internal router;
    DemoFeed internal feed0;
    DemoFeed internal feed1;
    MockERC20 internal t0;
    MockERC20 internal t1;
    PoolKey internal key;
    PoolId internal id;

    uint256 internal curatorKey;
    uint256 internal lpKey;
    uint256 internal traderKey;

    function run() external {
        string memory client = abi.decode(vm.rpc("web3_clientVersion", "[]"), (string));
        require(vm.contains(client, "anvil"), "Demo runs only against a local anvil node");

        hook = Access0x1V4Hook(payable(vm.envAddress("HOOK")));
        lens = Access0x1V4Lens(vm.envAddress("LENS"));
        curatorKey = vm.deriveKey(ANVIL_MNEMONIC, 1);
        lpKey = vm.deriveKey(ANVIL_MNEMONIC, 2);
        traderKey = vm.deriveKey(ANVIL_MNEMONIC, 3);

        _tokens();
        _feeds(ChainlinkReferencePrice(vm.envAddress("PRICE")));
        _open(vm.envAddress("STRATEGY"));
        _deposit();
        _trade();
        _chainlinkMoves();
        _intent();
        _withdraw();
    }

    /// @dev Two test tokens, the LP and the trader funded, a swap router.
    function _tokens() internal {
        address lp = vm.addr(lpKey);
        address trader = vm.addr(traderKey);
        vm.startBroadcast(traderKey);
        MockERC20 a = new MockERC20("Demo A", "DA", 18);
        MockERC20 b = new MockERC20("Demo B", "DB", 18);
        (t0, t1) = address(a) < address(b) ? (a, b) : (b, a);
        router = new PoolSwapTest(hook.poolManager());
        t0.mint(lp, 1e24);
        t1.mint(lp, 1e24);
        t0.mint(trader, 1e24);
        t1.mint(trader, 1e24);
        t0.approve(address(router), type(uint256).max);
        t1.approve(address(router), type(uint256).max);
        vm.stopBroadcast();
        key = PoolKey({
            currency0: Currency.wrap(address(t0)),
            currency1: Currency.wrap(address(t1)),
            fee: 3000,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        id = key.toId();
    }

    /// @dev Two stand-in USD feeds at $2,000.00 each, so the pair opens at 1:1 (tick 0); the adapter's owner adds both
    ///      tokens, and that alone prices the pair.
    function _feeds(ChainlinkReferencePrice price) internal {
        uint256 ownerKey = vm.deriveKey(ANVIL_MNEMONIC, 0);
        vm.startBroadcast(ownerKey);
        feed0 = new DemoFeed();
        feed1 = new DemoFeed();
        feed0.set(2000e8);
        feed1.set(2000e8);
        Currency[] memory tokens = new Currency[](2);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](2);
        bool[] memory inEth = new bool[](2);
        (tokens[0], tokens[1]) = (key.currency0, key.currency1);
        (feeds[0], feeds[1]) = (IChainlinkFeed(address(feed0)), IChainlinkFeed(address(feed1)));
        price.addTokens(tokens, feeds, inEth);
        vm.stopBroadcast();
    }

    /// @dev Chainlink's price of token0 falls 10% (about 1,054 ticks): the next block's first swap re-centres the range
    ///      on it. No swap moves the range; only the feed does.
    function _chainlinkMoves() internal {
        _nextBlock();
        vm.broadcast(vm.deriveKey(ANVIL_MNEMONIC, 0));
        feed0.set(1800e8);
        _nextBlock();
        vm.broadcast(traderKey);
        router.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -1e15, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        _show("3b Chainlink moved, range followed");
    }

    /// @dev The curator opens the pool with its rules and bounds.
    function _open(address strategy) internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = vm.addr(curatorKey);
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e24;
        r.capMax = 1e27;
        Access0x1Compass.Bounds memory bd;
        bd.strategy = strategy;
        bd.wMin = 600;
        bd.wMax = 6000;
        bd.oMax = 300;
        bd.maxAge = 1 hours;
        vm.broadcast(curatorKey);
        hook.openPool(key, r, bd);
        _show("1 opened");
    }

    /// @dev The LP deposits.
    function _deposit() internal {
        vm.startBroadcast(lpKey);
        t0.approve(address(hook), type(uint256).max);
        t1.approve(address(hook), type(uint256).max);
        (uint256 in0, uint256 in1) = hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
        vm.stopBroadcast();
        console.log("  LP paid token0", in0);
        console.log("  LP paid token1", in1);
        _show("2 deposited");
    }

    /// @dev A trader swaps back and forth over several blocks: fees accrue; the range stays where Chainlink puts it.
    function _trade() internal {
        for (uint256 i; i < 4; i++) {
            _nextBlock();
            bool down = i % 2 == 0;
            vm.broadcast(traderKey);
            router.swap(
                key,
                SwapParams({
                    zeroForOne: down,
                    amountSpecified: -2e19,
                    sqrtPriceLimitX96: down ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
                ""
            );
        }
        _show("3 traded");
    }

    /// @dev The curator signs a range off chain; the trader (any address) submits it and pays the gas.
    function _intent() internal {
        _nextBlock();
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = lens.digest(hook, id, -2400, 0, lens.nonce(hook, id), deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(curatorKey, digest);
        vm.broadcast(traderKey);
        hook.execute(key, -2400, 0, deadline, abi.encodePacked(r, s, v));
        _show("4 curator's signed range");
    }

    /// @dev The LP takes half out, in kind.
    function _withdraw() internal {
        _nextBlock();
        address lp = vm.addr(lpKey);
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.broadcast(lpKey);
        (uint256 out0, uint256 out1) = hook.withdraw(key, shares / 2, 0, 0, lp);
        console.log("  LP got token0 ", out0);
        console.log("  LP got token1 ", out1);
        _show("5 half withdrawn");
    }

    /// @dev anvil mines each sent transaction in its own block; the simulation steps one block to match.
    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 2);
    }

    function _show(string memory step) internal view {
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (uint256 h0, uint256 h1) = lens.holdings(hook, id);
        console.log(step);
        console.log("  range lower   ", vm.toString(s.lower));
        console.log("  range upper   ", vm.toString(s.upper));
        (, int24 pool,,) = hook.poolManager().getSlot0(id);
        (bool live,, int24 cl) = lens.price(hook, id);
        console.log("  pool tick     ", vm.toString(pool));
        console.log("  Chainlink tick", live ? vm.toString(cl) : "stale");
        console.log("  liquidity     ", lens.liquidity(hook, id));
        console.log("  holdings 0    ", h0);
        console.log("  holdings 1    ", h1);
        console.log("  value/hold    ", lens.ratio(hook, id));
        console.log("  moves, signed ", s.moves, s.intentMoves);
        console.log("  fees 0, 1     ", s.fees0, s.fees1);
    }
}
