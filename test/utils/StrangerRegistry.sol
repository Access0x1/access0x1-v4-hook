// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";

/// @dev A Chainlink feed that a test can make honest or hostile: answer, times, decimals, and how it fails.
///      Modes: 0 honest, 1 reverts, 2 burns all its gas, 3 returns too few bytes, 4 returns the answer followed by a
///      large blob of extra bytes, 5 reverts only in `decimals`.
contract StrangerRegistryFeed {
    uint8 public dec;
    uint8 public mode;
    int256 internal answer;
    uint256 internal startedAt;
    uint256 internal updatedAt;

    constructor(uint8 d) {
        dec = d;
    }

    function decimals() external view returns (uint8) {
        if (mode == 5) revert("decimals down");
        return dec;
    }

    function setDecimals(uint8 d) external {
        dec = d;
    }

    function setMode(uint8 m) external {
        mode = m;
    }

    function set(int256 a, uint256 started, uint256 updated) external {
        answer = a;
        startedAt = started;
        updatedAt = updated;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        uint8 m = mode;
        if (m == 1) revert("feed down");
        if (m == 2) {
            uint256 i;
            while (true) {
                i++;
            }
        }
        int256 a = answer;
        uint256 s = startedAt;
        uint256 u = updatedAt;
        if (m == 3) {
            assembly {
                mstore(0, 1)
                mstore(0x20, a)
                mstore(0x40, s)
                mstore(0x60, u)
                return(0, 0x80)
            }
        }
        if (m == 4) {
            assembly {
                mstore(0, 1)
                mstore(0x20, a)
                mstore(0x40, s)
                mstore(0x60, u)
                mstore(0x80, 1)
                return(0, 100000)
            }
        }
        return (1, a, s, u, 1);
    }
}

/// @dev A strategy that answers a fixed range, or fails as told. Modes: 0 answers (width, offset); 1 reverts; 2 burns
///      all its gas; 3 answers one word of 0xff; 4 answers the largest width and offset; 5 answers 150,000 bytes;
///      6 answers 63 bytes; 7 answers 96 bytes.
contract StrangerRegistryStrategy {
    uint8 public mode;
    uint24 public width = 1200;

    function setMode(uint8 m) external {
        mode = m;
    }

    function setWidth(uint24 w) external {
        width = w;
    }

    fallback() external {
        uint8 m = mode;
        if (m == 1) revert("no");
        if (m == 2) {
            uint256 i;
            while (true) {
                i++;
            }
        }
        uint256 w = width;
        assembly {
            switch m
            case 3 {
                mstore(0, not(0))
                return(0, 32)
            }
            case 4 {
                mstore(0, 0xffffff)
                mstore(0x20, 0x7fffff)
                return(0, 64)
            }
            case 5 { return(0, 150000) }
            case 6 { return(0, 63) }
            case 7 { return(0, 96) }
            default {
                mstore(0, w)
                mstore(0x20, 0)
                return(0, 64)
            }
        }
    }
}

/// @dev A registry the pool's curator controls: lists whatever it was told to, then goes hostile. Modes: 0 honest,
///      1 reverts, 2 burns all its gas, 3 answers the number 2, 4 answers 150,000 bytes, 5 answers 31 bytes.
contract StrangerRegistryRegistry {
    uint8 public mode;
    bool public listed = true;

    function setMode(uint8 m) external {
        mode = m;
    }

    function setListed(bool l) external {
        listed = l;
    }

    function isListed(address) external view returns (bool) {
        uint8 m = mode;
        if (m == 1) revert("no");
        if (m == 2) {
            uint256 i;
            while (true) {
                i++;
            }
        }
        bool l = listed;
        assembly {
            switch m
            case 3 {
                mstore(0, 2)
                return(0, 32)
            }
            case 4 { return(0, 150000) }
            case 5 { return(0, 31) }
            default {
                mstore(0, l)
                return(0, 32)
            }
        }
    }
}

/// @dev What every hook-level stranger test starts from: the official PoolManager, the hook at its mined mask with the
///      real Chainlink price source over feeds the test controls, a strategy registry held by a Safe, and funded LPs.
abstract contract StrangerRegistryBase is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C0;
    uint256 internal constant FUNDS = 1e30;

    address internal safe = makeAddr("safe");
    address internal curator = makeAddr("curator");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal stranger = makeAddr("stranger");

    StrangerRegistryFeed internal feed0;
    StrangerRegistryFeed internal feed1;
    ChainlinkReferencePrice internal price;
    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    StrangerRegistryStrategy internal strategy;
    StrategyRegistry internal registry;
    int256 internal answer0 = 1e8;
    int256 internal answer1 = 1e8;

    function setUp() public virtual {
        _deployV4();
        vm.warp(1_800_000_000);
        feed0 = new StrangerRegistryFeed(8);
        feed1 = new StrangerRegistryFeed(8);
        _fresh();
        Currency[] memory tokens = new Currency[](2);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](2);
        (tokens[0], tokens[1]) = (currency0, currency1);
        (feeds[0], feeds[1]) = (IChainlinkFeed(address(feed0)), IChainlinkFeed(address(feed1)));
        price = new ChainlinkReferencePrice(
            safe, IChainlinkFeed(address(0)), IChainlinkFeed(address(feed0)), tokens, feeds, new bool[](2)
        );
        hook = _newHook(price, 1);
        lens = new Access0x1V4Lens();
        strategy = new StrangerRegistryStrategy();
        address[] memory born = new address[](1);
        born[0] = address(strategy);
        registry = new StrategyRegistry(safe, born);
        _fund(alice);
        _fund(bob);
        _fund(carol);
    }

    /// @dev A hook over `ref`, placed at an address carrying exactly the routed mode's mask.
    function _newHook(IReferencePrice ref, uint160 tag) internal returns (Access0x1V4Hook h) {
        address where = _flagAddress(FLAGS | (tag << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false)), where);
        h = Access0x1V4Hook(payable(where));
    }

    /// @dev Both feeds answer their stored answers, made now.
    function _fresh() internal {
        feed0.set(answer0, block.timestamp, block.timestamp);
        feed1.set(answer1, block.timestamp, block.timestamp);
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        _fresh();
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(who, FUNDS);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _key(uint24 fee) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: fee,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
    }

    function _bounds(address strat, address reg) internal pure returns (Access0x1Compass.Bounds memory b) {
        b.strategy = strat;
        b.registry = reg;
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _rules(address plugin) internal view returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        r.plugin = plugin;
    }

    function _open(uint24 fee, address strat, address reg, address plugin) internal returns (PoolKey memory k) {
        k = _key(fee);
        Access0x1V4Hook.Rules memory r = _rules(plugin);
        Access0x1Compass.Bounds memory b = _bounds(strat, reg);
        vm.prank(curator);
        hook.openPool(k, r, b);
    }

    function _deposit(PoolKey memory k, address who, uint256 shares) internal {
        vm.prank(who);
        hook.deposit(k, shares, type(uint256).max, type(uint256).max);
    }

    function _withdrawAll(PoolKey memory k, address who) internal returns (uint256 a0, uint256 a1) {
        uint256 shares = hook.balanceOf(who, _sid(k));
        vm.prank(who);
        (a0, a1) = hook.withdraw(k, shares, 0, 0, who);
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    /// @dev Gas a swap costs, the first of its block.
    function _swapGas(PoolKey memory k, bool zeroForOne) internal returns (uint256 used) {
        uint256 g = gasleft();
        _swap(k, zeroForOne, 1e15);
        used = g - gasleft();
    }
}
