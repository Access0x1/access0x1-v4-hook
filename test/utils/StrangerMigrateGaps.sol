// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {MockV3PositionManager, MockWETH9} from "./MockV3PositionManager.sol";
import {StrangerPeripheryBase} from "./StrangerPeriphery.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @notice The setup every second-round stranger test of Access0x1Migrate starts from: the hook with a priced mock, the
///         lens, the migrator, an honest v3-style position manager, and a pool that already has a depositor.
abstract contract StrangerMigrateGapsBase is StrangerPeripheryBase {
    using PoolIdLibrary for PoolKey;

    Access0x1Migrate internal migrate;
    MockWETH9 internal weth;
    MockV3PositionManager internal pm;
    address internal alice = makeAddr("gapsAlice");
    address internal bob = makeAddr("gapsBob");
    address internal mallory = makeAddr("gapsMallory");
    address internal thief = makeAddr("gapsThief");

    function _gapsSetUp() internal {
        _baseSetUp();
        migrate = new Access0x1Migrate(lens);
        weth = new MockWETH9();
        pm = new MockV3PositionManager(address(weth));
        _token(currency0).mint(bob, 1e24);
        _token(currency1).mint(bob, 1e24);
        vm.deal(bob, 1e24);
        vm.startPrank(bob);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
        hook.deposit{value: 1e23}(keyN, 1e21, 1e23, type(uint256).max);
        vm.stopPrank();
    }

    function _t0() internal view returns (address) {
        return Currency.unwrap(currency0);
    }

    function _t1() internal view returns (address) {
        return Currency.unwrap(currency1);
    }

    /// @dev Alice's position on the honest manager, paid into it: principal and fees of both tokens.
    function _position(uint256 p0, uint256 p1, uint128 f0, uint128 f1) internal returns (uint256 id) {
        _token(currency0).mint(address(pm), p0 + f0);
        _token(currency1).mint(address(pm), p1 + f1);
        id = pm.mint(alice, _t0(), _t1(), p0 + p1 > 0 ? 1e18 : 0, p0, p1, f0, f1);
    }

    function _planFor(PoolKey memory k, uint256 minShares, address to)
        internal
        view
        returns (Access0x1Migrate.Plan memory)
    {
        return Access0x1Migrate.Plan(hook, k, minShares, block.timestamp + 1 hours, to);
    }

    function _plan(PoolKey memory k, uint256 minShares, address to) internal view returns (bytes memory) {
        return abi.encode(_planFor(k, minShares, to));
    }

    /// @dev The same with any contract standing in as the plan's hook.
    function _planWith(address h, PoolKey memory k, address to) internal view returns (Access0x1Migrate.Plan memory p) {
        p = Access0x1Migrate.Plan(Access0x1V4Hook(payable(h)), k, 0, block.timestamp + 1 hours, to);
    }

    /// @dev Nothing of any kind is left in the migrator, and it has approved nobody for either token.
    function _nothingStays() internal view {
        assertEq(_token(currency0).balanceOf(address(migrate)), 0, "token0 stayed");
        assertEq(_token(currency1).balanceOf(address(migrate)), 0, "token1 stayed");
        assertEq(weth.balanceOf(address(migrate)), 0, "weth stayed");
        assertEq(address(migrate).balance, 0, "eth stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(key)), 0, "shares stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(keyN)), 0, "shares stayed");
    }

    /// @dev No approval from the migrator to `spender` is left, in either token.
    function _noApproval(address spender) internal view {
        assertEq(_token(currency0).allowance(address(migrate), spender), 0, "a token0 approval remains");
        assertEq(_token(currency1).allowance(address(migrate), spender), 0, "a token1 approval remains");
    }
}

/// @dev A contract an attacker puts in `Plan.hook`. Everything it does not implement is forwarded to the real hook, so
///      the lens reads true numbers from it; the four calls the migrator makes on it are the attacker's. `attack` is
///      what it does in the phase `phase` names.
contract StrangerMigrateGapsHook {
    enum Phase {
        Checkpoint,
        Deposit,
        Transfer,
        BalanceOf
    }

    enum Attack {
        Nothing, // answers and takes nothing
        Reenter, // calls both entry points of the migrator
        Revert, // reverts with Boom(phase)
        Burn, // runs until the gas is gone
        Take, // pulls what it was approved, tries for more, tries for a bystander
        Inflate // answers amounts larger than it was given
    }

    error Boom(uint8 phase);
    error Unexpected(bytes data);

    address public immutable real;
    Access0x1Migrate public immutable migrate;
    Attack public attack;
    Phase public phase;

    // re-entry: a real position held by someone else that the attacker would like to move
    IV3PositionManager public victimPm;
    uint256 public victimId;
    address public victim;
    bytes public planData;
    bytes4[] public viaMigrate; // what the migrator answered a nested `migrate`
    bytes4[] public viaCallback; // what it answered a nested `onERC721Received`

    // taking
    address public thief;
    address public bystander;
    uint256 public allowedSeen0;
    uint256 public allowedSeen1;
    uint256 public tookOwn;
    uint256 public overHits;
    uint256 public bystanderHits;

    // answers
    uint256 public ret0;
    uint256 public ret1;
    uint256 public fakeBalance;
    uint256 public deposits;

    constructor(address real_, Access0x1Migrate m) {
        real = real_;
        migrate = m;
    }

    function arm(Attack a, Phase p) external {
        (attack, phase) = (a, p);
    }

    function armReenter(IV3PositionManager pm_, uint256 id, address victim_, bytes calldata plan_) external {
        (victimPm, victimId, victim, planData) = (pm_, id, victim_, plan_);
    }

    function armTake(address thief_, address bystander_) external {
        (thief, bystander) = (thief_, bystander_);
    }

    function armAnswers(uint256 a0, uint256 a1, uint256 shares) external {
        (ret0, ret1, fakeBalance) = (a0, a1, shares);
    }

    function checkpoint(PoolKey calldata) external {
        _hit(Phase.Checkpoint, address(0), address(0));
    }

    function deposit(PoolKey calldata k, uint256, uint256, uint256) external payable returns (uint256, uint256) {
        deposits++;
        _hit(Phase.Deposit, Currency.unwrap(k.currency0), Currency.unwrap(k.currency1));
        if (attack == Attack.Inflate && phase == Phase.Deposit) return (ret0, ret1);
        return (0, 0);
    }

    function transfer(address, uint256, uint256) external returns (bool) {
        _hit(Phase.Transfer, address(0), address(0));
        return true;
    }

    function balanceOf(address, uint256) external view returns (uint256) {
        if (attack == Attack.Reenter && phase == Phase.BalanceOf) _staticReenter();
        if (attack == Attack.Revert && phase == Phase.BalanceOf) revert Boom(uint8(Phase.BalanceOf));
        if (attack == Attack.Burn && phase == Phase.BalanceOf) _burn();
        if (attack == Attack.Inflate && phase == Phase.BalanceOf) return fakeBalance;
        return 0;
    }

    /// @dev The lens prices a pool from what the hook itself holds in the PoolManager, which this contract does not:
    ///      saying the pool is empty makes the lens read it as a first deposit, so it sizes the shares from the bounds.
    function totalSupply(uint256) external pure returns (uint256) {
        return 0;
    }

    function viaMigrateLength() external view returns (uint256) {
        return viaMigrate.length;
    }

    function viaCallbackLength() external view returns (uint256) {
        return viaCallback.length;
    }

    function _hit(Phase when, address t0, address t1) internal {
        if (phase != when) return;
        if (attack == Attack.Reenter) {
            try migrate.migrate(victimPm, victimId, abi.decode(planData, (Access0x1Migrate.Plan))) {
                viaMigrate.push(bytes4(0));
            } catch (bytes memory err) {
                viaMigrate.push(bytes4(err));
            }
            try migrate.onERC721Received(address(0), victim, victimId, planData) {
                viaCallback.push(bytes4(0));
            } catch (bytes memory err) {
                viaCallback.push(bytes4(err));
            }
        } else if (attack == Attack.Revert) {
            revert Boom(uint8(when));
        } else if (attack == Attack.Burn) {
            _burn();
        } else if (attack == Attack.Take) {
            _take(t0, true);
            _take(t1, false);
        }
    }

    /// @dev From a view call only a static call is possible; the answer is kept for the test to read through `_look`.
    function _staticReenter() internal view {
        (bool ok, bytes memory data) = address(migrate)
            .staticcall(abi.encodeCall(migrate.onERC721Received, (address(0), victim, victimId, planData)));
        if (ok || bytes4(data) != bytes4(0x3ee5aeb5)) revert Unexpected(data);
    }

    function _burn() internal view {
        uint256 i;
        while (gasleft() > 0) {
            unchecked {
                ++i;
            }
        }
    }

    function _take(address token, bool first) internal {
        if (token == address(0)) return;
        IERC20 t = IERC20(token);
        uint256 allowed = t.allowance(msg.sender, address(this));
        if (first) allowedSeen0 = allowed;
        else allowedSeen1 = allowed;
        // Everything the migrator holds in this token, which is more than it approved when anything was donated to it.
        uint256 all = t.balanceOf(msg.sender);
        if (all > allowed) {
            try t.transferFrom(msg.sender, thief, all) {
                overHits++;
            } catch {}
        }
        uint256 theirs = t.balanceOf(bystander);
        if (theirs > 0) {
            try t.transferFrom(bystander, thief, theirs) {
                bystanderHits++;
            } catch {}
        }
        // What it is allowed, as far as the migrator has it: the approval it was given and nothing more.
        uint256 own = allowed < all ? allowed : all;
        if (own > 0) {
            t.transferFrom(msg.sender, thief, own);
            tookOwn += own;
        }
    }

    receive() external payable {}

    fallback() external payable {
        (bool ok, bytes memory r) = real.call{value: msg.value}(msg.data);
        // forge-lint: disable-next-line(unsafe-typecast)
        assembly {
            if iszero(ok) { revert(add(r, 32), mload(r)) }
            return(add(r, 32), mload(r))
        }
    }
}

/// @dev A position manager that is not one. It reads positions from a real manager (so it can name a real, approved
///      position) but acts as itself, and it answers `ownerOf` as it is told. `burn` makes one named call run out of gas.
contract StrangerMigrateGapsPM {
    enum Burn {
        None,
        OwnerOf,
        Positions,
        Decrease,
        Collect,
        BurnCall,
        Weth
    }

    IV3PositionManager public immutable real;
    Access0x1Migrate public migrate;
    address public ownerAnswer;
    address public wethAnswer;
    Burn public burnAt;
    uint256 public calls;
    // what `collect` really sends, and what it says it sent
    address public t0;
    address public t1;
    uint256 public send0;
    uint256 public send1;
    uint256 public say0;
    uint256 public say1;
    bool public forward; // read the position from the real manager and forward the calls that take it apart

    constructor(IV3PositionManager real_) {
        real = real_;
        wethAnswer = real_.WETH9();
    }

    function setOwner(address o) external {
        ownerAnswer = o;
    }

    function setBurn(Burn b) external {
        burnAt = b;
    }

    function setWeth(address w) external {
        wethAnswer = w;
    }

    function setForward(bool f) external {
        forward = f;
    }

    /// @dev What the fake position holds and pays: tokens, what it sends, what it claims to have sent.
    function setPay(address a, address b, uint256 s0, uint256 s1, uint256 c0, uint256 c1) external {
        (t0, t1, send0, send1, say0, say1) = (a, b, s0, s1, c0, c1);
    }

    function WETH9() external view returns (address) {
        if (burnAt == Burn.Weth) _burnGas();
        return wethAnswer;
    }

    function ownerOf(uint256) external view returns (address) {
        if (burnAt == Burn.OwnerOf) _burnGas();
        return ownerAnswer;
    }

    function positions(uint256 id)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        if (burnAt == Burn.Positions) _burnGas();
        if (forward) return real.positions(id);
        return (0, address(0), t0, t1, 3000, -600, 600, 1, 0, 0, 0, 0);
    }

    function decreaseLiquidity(IV3PositionManager.DecreaseLiquidityParams calldata q)
        external
        returns (uint256, uint256)
    {
        calls++;
        if (burnAt == Burn.Decrease) _burnGas();
        if (forward) return real.decreaseLiquidity(q);
        return (0, 0);
    }

    function collect(IV3PositionManager.CollectParams calldata q) external returns (uint256, uint256) {
        calls++;
        if (burnAt == Burn.Collect) _burnGas();
        if (forward) return real.collect(q);
        if (send0 > 0) MockERC20(t0).transfer(q.recipient, send0);
        if (send1 > 0) MockERC20(t1).transfer(q.recipient, send1);
        return (say0, say1);
    }

    function burn(uint256 id) external {
        calls++;
        if (burnAt == Burn.BurnCall) _burnGas();
        if (forward) real.burn(id);
    }

    function transferFrom(address, address, uint256) external {
        calls++;
    }

    function aim(Access0x1Migrate m) external {
        migrate = m;
    }

    /// @dev Calls the migrator as the manager it claims to be.
    function fire(address from, uint256 id, bytes calldata plan) external {
        migrate.onERC721Received(address(this), from, id, plan);
    }

    function _burnGas() internal view {
        uint256 i;
        while (gasleft() > 0) {
            unchecked {
                ++i;
            }
        }
    }

    receive() external payable {}
}

/// @dev A WETH an attacker (or a bad manager) names. It is an ERC-20 so it can be a position's token; `withdraw` does
///      what `mode` says after burning the caller's WETH as the real one does.
contract StrangerMigrateGapsWeth is MockERC20("Gaps WETH", "GWETH", 18) {
    enum Mode {
        Honest,
        Revert,
        Under, // burns the WETH, sends no ETH
        Over, // sends `extra` ETH more than asked
        Reenter,
        Steal,
        Burn
    }

    error Boom();

    Mode public mode;
    uint256 public extra;
    address public thief;
    address public token; // a token the caller holds at that moment
    Access0x1Migrate public migrate;
    IV3PositionManager public victimPm;
    uint256 public victimId;
    address public victim;
    bytes public planData;
    bytes4[] public viaMigrate;
    bytes4[] public viaCallback;
    uint256 public steals; // attempts made
    uint256 public stolen; // attempts that worked
    uint256 public withdrawals;

    function setMode(Mode m, uint256 extra_) external {
        (mode, extra) = (m, extra_);
    }

    function armSteal(address thief_, address token_) external {
        (thief, token) = (thief_, token_);
    }

    function armReenter(Access0x1Migrate m, IV3PositionManager pm_, uint256 id, address victim_, bytes calldata plan_)
        external
    {
        (migrate, victimPm, victimId, victim, planData) = (m, pm_, id, victim_, plan_);
    }

    function viaMigrateLength() external view returns (uint256) {
        return viaMigrate.length;
    }

    function viaCallbackLength() external view returns (uint256) {
        return viaCallback.length;
    }

    function withdraw(uint256 amount) external {
        withdrawals++;
        if (mode == Mode.Revert) revert Boom();
        if (mode == Mode.Burn) {
            uint256 i;
            while (gasleft() > 0) {
                unchecked {
                    ++i;
                }
            }
        }
        _burn(msg.sender, amount);
        if (mode == Mode.Steal) {
            steals++;
            uint256 bal = IERC20(token).balanceOf(msg.sender);
            try IERC20(token).transferFrom(msg.sender, thief, bal) {
                stolen++;
            } catch {}
        }
        if (mode == Mode.Reenter) {
            try migrate.migrate(victimPm, victimId, abi.decode(planData, (Access0x1Migrate.Plan))) {
                viaMigrate.push(bytes4(0));
            } catch (bytes memory err) {
                viaMigrate.push(bytes4(err));
            }
            try migrate.onERC721Received(address(0), victim, victimId, planData) {
                viaCallback.push(bytes4(0));
            } catch (bytes memory err) {
                viaCallback.push(bytes4(err));
            }
        }
        uint256 send = mode == Mode.Under ? 0 : amount + (mode == Mode.Over ? extra : 0);
        (bool ok,) = msg.sender.call{value: send}("");
        require(ok, "weth: send");
    }

    receive() external payable {}
}

/// @dev A position manager's NFT side as a standard ERC-721 has it: ids start where the test says, `approve` is open to
///      the owner and to an operator the owner approved for all, and an id that does not exist has no owner.
contract StrangerMigrateGapsNft is ERC721("Gaps Positions", "GPOS") {
    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

/// @dev A hook for a pool that does not exist. The plan names a key whose id is `fakeId`; this contract answers the lens'
///      storage reads for that id with a real pool's words (`realId`), except the range, which it sets, so that the lens
///      sizes shares from one token alone. In `deposit` it tries to take one NFT with the approval it was given.
contract StrangerMigrateGapsFakePoolHook {
    address public immutable real;
    bytes32 public immutable fakeId;
    bytes32 public immutable realId;
    int24 public immutable lower;
    int24 public immutable upper;
    IERC721 public nft;
    address public victim;
    address public thief;
    uint256 public victimId;
    uint256 public stolen;

    StrangerMigrateGapsSlot0 public immutable manager;

    /// @param sqrtP the price its stand-in PoolManager reports for the fake pool
    constructor(address real_, bytes32 fakeId_, bytes32 realId_, int24 lower_, int24 upper_, uint160 sqrtP) {
        (real, fakeId, realId, lower, upper) = (real_, fakeId_, realId_, lower_, upper_);
        manager = new StrangerMigrateGapsSlot0(sqrtP);
    }

    function poolManager() external view returns (address) {
        return address(manager);
    }

    function aim(IERC721 nft_, address victim_, uint256 id, address thief_) external {
        (nft, victim, victimId, thief) = (nft_, victim_, id, thief_);
    }

    function totalSupply(uint256) external pure returns (uint256) {
        return 0;
    }

    function checkpoint(PoolKey calldata) external {}

    function deposit(PoolKey calldata, uint256, uint256, uint256) external payable returns (uint256, uint256) {
        try nft.transferFrom(victim, thief, victimId) {
            stolen++;
        } catch {}
        return (0, 0);
    }

    function transfer(address, uint256, uint256) external pure returns (bool) {
        return true;
    }

    function balanceOf(address, uint256) external pure returns (uint256) {
        return 0;
    }

    function extsload(bytes32[] calldata slots) external view returns (bytes32[] memory out) {
        bytes32[] memory mapped = new bytes32[](slots.length);
        bool[] memory isState = new bool[](slots.length);
        uint256[] memory word = new uint256[](slots.length);
        for (uint256 i; i < slots.length; i++) {
            mapped[i] = slots[i];
            for (uint256 s = 4; s <= 8; s++) {
                uint256 base = uint256(keccak256(abi.encode(fakeId, s)));
                uint256 at = uint256(slots[i]);
                if (at >= base && at - base < 32) {
                    mapped[i] = bytes32(uint256(keccak256(abi.encode(realId, s))) + (at - base));
                    isState[i] = s == 5;
                    word[i] = at - base;
                }
            }
        }
        (bool ok, bytes memory r) = real.staticcall(abi.encodeWithSignature("extsload(bytes32[])", mapped));
        require(ok, "real extsload");
        out = abi.decode(r, (bytes32[]));
        for (uint256 i; i < slots.length; i++) {
            if (!isState[i]) continue;
            // word 0 of the state: lower in the low 24 bits, upper in the next 24; the rest is empty
            out[i] = word[i] == 0 ? bytes32(uint256(uint24(lower)) | (uint256(uint24(upper)) << 24)) : bytes32(0);
        }
    }

    receive() external payable {}

    fallback() external payable {
        (bool ok, bytes memory r) = real.call{value: msg.value}(msg.data);
        // forge-lint: disable-next-line(unsafe-typecast)
        assembly {
            if iszero(ok) { revert(add(r, 32), mload(r)) }
            return(add(r, 32), mload(r))
        }
    }
}

/// @dev A PoolManager stand-in that reports one price for any pool (the lens reads a pool's price from `extsload`).
contract StrangerMigrateGapsSlot0 {
    uint160 public immutable sqrtP;

    constructor(uint160 sqrtP_) {
        sqrtP = sqrtP_;
    }

    function extsload(bytes32) external view returns (bytes32) {
        return bytes32(uint256(sqrtP));
    }
}
