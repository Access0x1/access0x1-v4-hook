// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {StrangerDepositsGapsBase, StrangerDepositsGapsExecutor} from "./utils/StrangerDepositsGaps.sol";

/// @title StrangerDepositsGapsExecutorTest
/// @notice The executor of depositThrough is fixed at deployment, but the calldata it is given is the caller's. Here the
///         bound executor is as hostile as an executor can be: it runs any call it is given, as itself, and then hands
///         over from its own stock what the deposit asked for. A stranger who crafts that calldata can make it try to
///         pull from Alice (who has everything standing for the contract), send ETH, approve a spender and call back
///         into the contract. Each is refused or costs only the caller, and never more than the caller's own budget.
contract StrangerDepositsGapsExecutorTest is StrangerDepositsGapsBase {
    using PoolIdLibrary for PoolKey;

    StrangerDepositsGapsExecutor internal hx;
    Currency internal tIn;
    uint256 internal constant SHARES = 1e20;
    uint256 internal constant BUDGET = 5e22;

    function setUp() public {
        _depositsSetUp();
        tIn = Currency.wrap(address(t));
        hx = new StrangerDepositsGapsExecutor();
        // The contract under test is bound to the hostile executor, which is stocked and has approved it (as a payer).
        deposits = new Access0x1Deposits(manager, permit2, lens, address(hx));
        address[3] memory tokens = [Currency.unwrap(currency0), Currency.unwrap(currency1), address(t)];
        for (uint256 i; i < 3; i++) {
            MockERC20(tokens[i]).mint(address(hx), 1e24);
            vm.prank(address(hx));
            IERC20(tokens[i]).approve(address(deposits), type(uint256).max);
        }
        _seedPool(key);
        _seedNativePool();
        _aliceLeavesEverythingStanding();
        t.mint(mallory, 1e24);
        vm.prank(mallory);
        t.approve(address(deposits), type(uint256).max);
        vm.deal(mallory, 1e24);
    }

    // ── building the executor's calls ────────────────────────────────────────────────────────

    function _op(address target, bytes memory data) internal pure returns (StrangerDepositsGapsExecutor.Op memory) {
        return StrangerDepositsGapsExecutor.Op(target, 0, data);
    }

    function _give(address token, uint256 amount)
        internal
        pure
        returns (StrangerDepositsGapsExecutor.Delivery[] memory d)
    {
        d = new StrangerDepositsGapsExecutor.Delivery[](1);
        d[0] = StrangerDepositsGapsExecutor.Delivery(token, amount);
    }

    function _run(StrangerDepositsGapsExecutor.Op[] memory ops, StrangerDepositsGapsExecutor.Delivery[] memory dels)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(StrangerDepositsGapsExecutor.run, (ops, dels));
    }

    struct Snap {
        uint256 a0;
        uint256 a1;
        uint256 aT;
        uint160 allowance;
        uint48 nonce;
    }

    function _snap() internal view returns (Snap memory s) {
        (s.a0, s.a1, s.aT) = _aliceBalances();
        (s.allowance,, s.nonce) = permit2.allowance(alice, address(t), address(deposits));
    }

    function _aliceWhole(Snap memory s) internal view {
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(b0, s.a0, "Alice lost token0");
        assertEq(b1, s.a1, "Alice lost token1");
        assertEq(bt, s.aT, "Alice lost the input token");
        (uint160 amount,, uint48 nonce) = permit2.allowance(alice, address(t), address(deposits));
        assertEq(amount, s.allowance, "Alice's Permit2 allowance moved");
        assertEq(nonce, s.nonce, "Alice's Permit2 nonce moved");
        assertEq(t.allowance(alice, address(deposits)), type(uint256).max, "Alice's approval moved");
    }

    /// @dev Mallory buys SHARES paying in t, through the hostile executor with the given first call; the second call
    ///      hands over currency1. `ops` run inside the first call, after which it hands over currency0.
    function _depositThrough(StrangerDepositsGapsExecutor.Op[] memory ops)
        internal
        returns (bool ok, bytes memory ret)
    {
        hook.checkpoint(key);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), SHARES);
        StrangerDepositsGapsExecutor.Op[] memory none = new StrangerDepositsGapsExecutor.Op[](0);
        bytes memory call0 = _run(ops, _give(Currency.unwrap(currency0), c0));
        bytes memory call1 = _run(none, _give(Currency.unwrap(currency1), c1));
        vm.prank(mallory);
        (ok, ret) = address(deposits)
            .call(
                abi.encodeCall(
                    Access0x1Deposits.depositThrough,
                    (
                        hook,
                        key,
                        SHARES,
                        Access0x1Deposits.Through(tIn, BUDGET, address(hx), call0, call1),
                        mallory,
                        _approval()
                    )
                )
            );
    }

    // ── a hostile executor and Alice's standing funds (S1, S5, S6) ───────────────────────────

    /// @notice The executor, called with crafted data, tries to pull Alice's tokens by the token and by Permit2, to approve
    ///         a spender, to send ETH on, and to call every entry point of the contract again as a new caller. Pulls from
    ///         Alice fail for want of an allowance to the executor (hers are to the contract); the approvals bind only
    ///         the executor's own stock; each nested entry is refused with its exact error; Mallory keeps his budget and
    ///         gets the shares; Alice loses nothing; the contract holds nothing and allows no one anything.
    function test_stranger_S5_aHostileExecutorCannotReachAlicesFundsOrReenter() public {
        address c0 = Currency.unwrap(currency0);
        StrangerDepositsGapsExecutor.Op[] memory ops = new StrangerDepositsGapsExecutor.Op[](11);
        ops[0] = _op(c0, abi.encodeCall(IERC20.transferFrom, (alice, address(hx), 1e21)));
        ops[1] = _op(address(permit2), _permitPull(alice, address(hx), c0));
        ops[2] = _op(address(t), abi.encodeCall(IERC20.transferFrom, (alice, address(hx), 1e21)));
        ops[3] = _op(address(permit2), _permitPull(alice, address(hx), address(t)));
        ops[4] = _op(address(t), abi.encodeCall(IERC20.approve, (thief, type(uint256).max)));
        ops[5] = _op(
            address(permit2),
            abi.encodeCall(IAllowanceTransfer.approve, (address(t), thief, type(uint160).max, type(uint48).max))
        );
        Access0x1Deposits.Funds memory f = _approval();
        ops[6] = _op(
            address(deposits), abi.encodeCall(Access0x1Deposits.deposit, (hook, key, 1e20, 1e22, 1e22, address(hx), f))
        );
        ops[7] = _op(
            address(deposits),
            abi.encodeCall(Access0x1Deposits.depositAny, (hook, key, 1e20, tIn, 1e22, legT0, legT1, address(hx), f))
        );
        ops[8] = _op(
            address(deposits),
            abi.encodeCall(
                Access0x1Deposits.depositThrough,
                (hook, key, 1e20, Access0x1Deposits.Through(tIn, 1e22, address(hx), "", ""), address(hx), f)
            )
        );
        ops[9] = _op(
            address(deposits), abi.encodeCall(Access0x1Deposits.unlockCallback, (abi.encode(tIn, legT0, 1, legT1, 1)))
        );
        ops[10] = StrangerDepositsGapsExecutor.Op(thief, 0, ""); // sends on the (zero) ETH it holds
        Snap memory s = _snap();
        uint256 mine = t.balanceOf(mallory);
        (bool ok,) = _depositThrough(ops);
        assertTrue(ok, "the deposit failed");
        assertEq(hx.calls(), 2, "the executor was not called twice (the test proves nothing)");
        assertEq(hx.resultCount(), 11, "not every crafted call ran (the test proves nothing)");
        _expectResult(0, false, abi.encodeWithSignature("Panic(uint256)", 0x11)); // no allowance to the executor
        _expectResult(1, false, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, uint256(0)));
        _expectResult(2, false, abi.encodeWithSignature("Panic(uint256)", 0x11));
        _expectResult(3, false, abi.encodeWithSelector(IAllowanceTransfer.AllowanceExpired.selector, uint256(0)));
        (bool a4,) = hx.result(4);
        (bool a5,) = hx.result(5);
        assertTrue(a4 && a5, "the executor could not approve from its own stock");
        bytes memory guard = abi.encodeWithSignature("ReentrancyGuardReentrantCall()");
        for (uint256 i = 6; i < 9; i++) {
            _expectResult(i, false, guard);
        }
        _expectResult(9, false, abi.encodeWithSelector(Access0x1Deposits.NotPoolManager.selector));
        assertEq(t.balanceOf(mallory), mine, "the caller's budget was taken");
        assertEq(hook.balanceOf(mallory, _sid(key)), SHARES, "not exactly the shares asked for");
        _aliceWhole(s);
        assertEq(t.allowance(address(deposits), address(hx)), 0, "the executor kept an allowance");
        assertEq(t.allowance(address(deposits), thief), 0, "a spender holds the contract's allowance");
        assertEq(_token(currency0).balanceOf(thief) + _token(currency1).balanceOf(thief) + t.balanceOf(thief), 0);
        _nothingStays();
    }

    function _permitPull(address from, address to, address token) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("transferFrom(address,address,uint160,address)", from, to, uint160(1e21), token);
    }

    function _expectResult(uint256 i, bool ok, bytes memory ret) internal view {
        (bool gotOk, bytes memory gotRet) = hx.result(i);
        assertEq(gotOk, ok, "a crafted call had the wrong outcome");
        assertEq(gotRet, ret, "a crafted call was refused for another reason");
    }

    /// @notice An executor that takes everything it is allowed takes the caller's budget and no more: the contract holds
    ///         only what the caller pulled, so Mallory loses exactly his stated maximum, the thief gains exactly that,
    ///         and Alice (whose tokens sit behind the same contract) loses nothing.
    function test_stranger_S1_aHostileExecutorTakesNoMoreThanTheCallersBudget() public {
        StrangerDepositsGapsExecutor.Op[] memory ops = new StrangerDepositsGapsExecutor.Op[](1);
        ops[0] = _op(
            address(hx), abi.encodeCall(StrangerDepositsGapsExecutor.takeAll, (address(t), address(deposits), thief))
        );
        Snap memory s = _snap();
        uint256 mine = t.balanceOf(mallory);
        (bool ok,) = _depositThrough(ops);
        assertTrue(ok, "the deposit failed");
        assertEq(t.balanceOf(thief), BUDGET, "the executor did not take the budget (the test proves nothing)");
        assertEq(mine - t.balanceOf(mallory), BUDGET, "the caller lost something other than his stated budget");
        assertEq(hook.balanceOf(mallory, _sid(key)), SHARES, "not exactly the shares asked for");
        _aliceWhole(s);
        assertEq(t.allowance(address(deposits), address(hx)), 0, "the executor kept an allowance");
        _nothingStays();
    }

    // ── native ETH: the executor is paid in value (S7, S1) ───────────────────────────────────

    function _ethThrough(StrangerDepositsGapsExecutor.Delivery[] memory dels, uint256 n1)
        internal
        returns (bool, bytes memory)
    {
        StrangerDepositsGapsExecutor.Op[] memory none = new StrangerDepositsGapsExecutor.Op[](0);
        bytes memory call1 = _run(none, dels);
        n1; // the cost is read by the caller of this helper
        vm.prank(mallory);
        return address(deposits).call{value: 1e22}(
            abi.encodeCall(
                Access0x1Deposits.depositThrough,
                (
                    hook,
                    keyN,
                    SHARES,
                    Access0x1Deposits.Through(Currency.wrap(address(0)), 1e22, address(hx), "", call1),
                    mallory,
                    _approval()
                )
            )
        );
    }

    /// @notice The executor is handed the contract's ETH as call value. One that keeps it and delivers nothing makes the
    ///         deposit revert with what was short, and Mallory has all his ETH back.
    function test_stranger_S7_anExecutorThatKeepsTheEthAndDeliversNothingCostsNothing() public {
        hook.checkpoint(keyN);
        (, uint256 n1) = lens.cost(hook, keyN.toId(), SHARES);
        uint256 had = mallory.balance;
        uint256 aliceEth = alice.balance;
        (bool ok, bytes memory ret) = _ethThrough(new StrangerDepositsGapsExecutor.Delivery[](0), n1);
        assertFalse(ok, "the deposit went through");
        assertEq(
            ret,
            abi.encodeWithSelector(Access0x1Deposits.ShortOutput.selector, currency1, uint256(0), n1),
            "refused for another reason"
        );
        assertEq(mallory.balance, had, "the caller lost ETH in a refused call");
        assertEq(address(hx).balance, 0, "the executor kept ETH from a refused call");
        assertEq(alice.balance, aliceEth, "Alice lost ETH");
        _nothingStays();
    }

    /// @notice An executor that delivers what the shares need but keeps the rest of the ETH leaves the caller with a loss
    ///         of exactly what he sent and no more; no one else's ETH is involved, and nothing stays in the contract.
    function test_stranger_S1_anExecutorThatKeepsTheChangeCostsTheCallerAtMostWhatHeSent() public {
        hook.checkpoint(keyN);
        (uint256 n0, uint256 n1) = lens.cost(hook, keyN.toId(), SHARES);
        StrangerDepositsGapsExecutor.Delivery[] memory dels = new StrangerDepositsGapsExecutor.Delivery[](2);
        dels[0] = StrangerDepositsGapsExecutor.Delivery(address(0), n0);
        dels[1] = StrangerDepositsGapsExecutor.Delivery(Currency.unwrap(currency1), n1);
        uint256 had = mallory.balance;
        uint256 aliceEth = alice.balance;
        (bool ok,) = _ethThrough(dels, n1);
        assertTrue(ok, "the deposit failed");
        assertEq(address(hx).balance, 1e22 - n0, "the executor did not keep the change (the test proves nothing)");
        assertEq(had - mallory.balance, 1e22, "the caller lost something other than the ETH he sent");
        assertEq(hook.balanceOf(mallory, _sid(keyN)), SHARES, "not exactly the shares asked for");
        assertEq(alice.balance, aliceEth, "Alice lost ETH");
        _nothingStays();
    }
}
