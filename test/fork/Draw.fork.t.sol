// SPDX-License-Identifier: MIT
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
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/libraries/VRFV2PlusClient.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {ChainlinkSource} from "../../src/price/ChainlinkSource.sol";
import {TipJar} from "../../src/helpers/TipJar.sol";
import {MainnetKit} from "../../script/MainnetKit.s.sol";
import {SetHuman} from "../mocks/HumanMocks.sol";

/// The coordinator's public reads this test checks, beside IVRFCoordinatorV2Plus (VRFCoordinatorV2_5.sol in
/// lib/chainlink-evm at e640e1c: `s_provingKeys` and `s_requestCommitments` are public mappings).
interface ICoordinatorReads {
    function s_provingKeys(bytes32 keyHash) external view returns (bool exists, uint64 maxGas);
    function s_requestCommitments(uint256 requestId) external view returns (bytes32);
}

/// Gate G-R4 (plan 08 part R4): the daily draw against the real Chainlink VRF v2.5 coordinator, on Ethereum and Base
/// forks, beside a Mandate ETH/USDC pool the mainnet kit opens (script/MainnetKit.s.sol, as in Arrakis.fork.t.sol).
///   1. the gas lane: the key hash TipJar is built with is a proving key the coordinator holds, at the listed max gas;
///   2. a subscription made, funded in ETH and given TipJar as its consumer, the way the Safe will make it;
///   3. DONATE in both coins: the pool's fee growth moves by exactly amount x 2^128 / liquidity, TipJar keeps nothing;
///   4. three humans ENTER (free: the call refuses any value), a non-human and a second entry are refused;
///   5. TIP in both coins; CLOSE refuses before the day ends, then asks the real coordinator: the request id and the
///      commitment it stores are recomputed here from VRF v2.5's own formulas (key hash, TipJar, subscription, nonce 1;
///      block, 100,000 callback gas, one word, native payment), and the subscription shows a pending request;
///   6. the ANSWER: only the coordinator may give it, with exactly the 100,000 gas it forwards (TipJar's storage
///      cooled first, so the cost is the cold one), and the winner is the entrant at word mod 3; a second answer is
///      ignored;
///   7. CLAIM: anyone else is refused, the winner takes each coin to an address of its choice, exactly the prize,
///      once, and TipJar ends with nothing.
/// What a fork cannot give is Chainlink's own answer: it carries a proof made with the oracle's secret key. So step 6
/// calls TipJar from the coordinator's address, with the coordinator's calldata (rawFulfillRandomWords(requestId,
/// words), _deliverRandomness) and gas (_callWithExactGas(callbackGasLimit)). The human check is a stand-in here; the
/// real one (World's Address Book through HumanCheck) is G-R1's fork proof on World Chain. Sends nothing.
/// Passed 2026-11-21 at Ethereum block 26,467,042 and Base block 60,583,211. Sabotaged twice that day on the Ethereum fork
/// (restored): TipJar asking for 2 words -> red "the coordinator holds another request" (the real coordinator's stored
/// commitment); the winner at (word + 1) mod entries -> red "the winner is not the entrant at word mod 3".
/// Each test runs only when its endpoint is set:
///   ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org \
///     forge test --match-path test/fork/Draw.fork.t.sol -vv
contract DrawForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // Chainlink's "Supported networks" page for VRF v2.5 (read 2026-11-21), checksummed with cast to-check-sum-address.
    // Ethereum: the 200 gwei lane (the only one listed). Base: the 2 gwei lane (the 30 gwei lane is the other).
    address constant COORDINATOR_ETHEREUM = 0xD7f86b4b8Cae7D942340FF628F82735b7a20893a;
    bytes32 constant LANE_ETHEREUM = 0x8077df514608a09f83e4e8d300645594e5d7234665448ba83f51a50f842bd3d9;
    uint64 constant LANE_GAS_ETHEREUM = 200 gwei;
    address constant COORDINATOR_BASE = 0xd5D517aBE5cF79B7e95eC98dB0f0277788aFF634;
    bytes32 constant LANE_BASE = 0x00b81b5a830cb0a4009fbd8904de511e28631e62ce5ad231373d3cdad373ccab;
    uint64 constant LANE_GAS_BASE = 2 gwei;

    uint16 constant CONFIRMATIONS = 3; // Ethereum's minimum is 3; Base's is 0 (read from the coordinator below)

    // Labels no one uses on chain (makeAddr("alice") is an EIP-7702 forwarder on both chains; _noCode refuses any such)
    address curator = makeAddr("mandate-draw-curator");
    address alice = makeAddr("mandate-draw-provider");
    address safe = makeAddr("mandate-draw-safe");
    address donor = makeAddr("mandate-draw-donor");
    address tipper = makeAddr("mandate-draw-tipper");
    address stranger = makeAddr("mandate-draw-stranger");
    address payee = makeAddr("mandate-draw-payee");
    address[3] humans =
        [makeAddr("mandate-draw-human-0"), makeAddr("mandate-draw-human-1"), makeAddr("mandate-draw-human-2")];

    struct Run {
        MainnetKit.Net n;
        Mandate hook;
        PoolKey key;
        PoolId id;
        IERC20 usdc;
        TipJar jar;
        SetHuman human;
        IVRFCoordinatorV2Plus vrf;
        bytes32 lane;
        uint256 subId;
    }

    function test_fork_ethereum_theDailyDraw_againstTheRealCoordinator() public {
        string memory rpc = vm.envOr("ETHEREUM_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _run(rpc, 1, COORDINATOR_ETHEREUM, LANE_ETHEREUM, LANE_GAS_ETHEREUM);
    }

    function test_fork_base_theDailyDraw_againstTheRealCoordinator() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        _run(rpc, 8453, COORDINATOR_BASE, LANE_BASE, LANE_GAS_BASE);
    }

    function _run(string memory rpc, uint256 chainId, address coordinator, bytes32 lane, uint64 laneGas) internal {
        vm.createSelectFork(rpc);
        require(block.chainid == chainId, "not the chain asked for");
        console.log("forked at block", block.number);
        _noCode(curator);
        _noCode(alice);
        _noCode(safe);
        _noCode(donor);
        _noCode(tipper);
        _noCode(stranger);
        _noCode(payee);
        for (uint256 i; i < 3; ++i) {
            _noCode(humans[i]);
        }

        Run memory r = _openMandatePool();
        r.vrf = IVRFCoordinatorV2Plus(coordinator);
        r.lane = lane;
        _deployJar(r);
        _checkLane(r, laneGas);
        _subscribe(r);

        _donate(r);
        uint256 day = _enter(r);
        _tip(r);
        uint256 requestId = _close(r, day);
        address winner = _answer(r, day, requestId);
        _claim(r, day, winner);
    }

    // ---- 1. the lane ----

    function _checkLane(Run memory r, uint64 laneGas) internal view {
        (bool exists, uint64 maxGas) = ICoordinatorReads(address(r.vrf)).s_provingKeys(r.lane);
        assertTrue(exists, "the key hash is not a proving key this coordinator holds");
        assertEq(maxGas, laneGas, "the lane's max gas is not the one Chainlink lists");
        (bool ok, bytes memory ret) = address(r.vrf).staticcall(abi.encodeWithSignature("s_config()"));
        require(ok, "s_config() failed");
        (uint16 minConfirmations, uint32 maxGasLimit) = abi.decode(ret, (uint16, uint32));
        assertLe(minConfirmations, CONFIRMATIONS, "the coordinator wants more confirmations than TipJar asks");
        assertGe(maxGasLimit, r.jar.CALLBACK_GAS(), "the coordinator caps callback gas below TipJar's");
        console.log("lane max gas (wei)", maxGas);
        console.log("coordinator minimum confirmations", minConfirmations);
        console.log("coordinator max callback gas", maxGasLimit);
    }

    // ---- 2. the jar and its subscription ----

    function _deployJar(Run memory r) internal {
        Currency[] memory coins = new Currency[](2);
        coins[0] = Currency.wrap(address(0));
        coins[1] = Currency.wrap(r.n.coin1);
        r.jar = new TipJar(r.hook, safe, r.vrf, r.lane, CONFIRMATIONS, coins);
        r.human = new SetHuman();
        for (uint256 i; i < 3; ++i) {
            r.human.set(humans[i], true);
        }
        vm.prank(safe);
        r.jar.setHuman(r.human);
        assertEq(address(r.jar.poolManager()), address(r.n.manager), "TipJar's PoolManager is not the hook's");
    }

    function _subscribe(Run memory r) internal {
        r.subId = r.vrf.createSubscription();
        r.vrf.fundSubscriptionWithNative{value: 1 ether}(r.subId);
        r.vrf.addConsumer(r.subId, address(r.jar));
        vm.prank(safe);
        r.jar.setSubscription(r.subId, true);
        (, uint96 nativeBalance,, address owner, address[] memory consumers) = r.vrf.getSubscription(r.subId);
        assertEq(nativeBalance, 1 ether, "the subscription holds no ETH");
        assertEq(owner, address(this), "the subscription's owner");
        assertEq(consumers.length, 1, "one consumer");
        assertEq(consumers[0], address(r.jar), "TipJar is not the consumer");
        assertFalse(r.vrf.pendingRequestExists(r.subId), "a request before any close");
    }

    // ---- 3. donate ----

    function _donate(Run memory r) internal {
        uint256 a0 = 0.1 ether;
        uint256 a1 = 100e6;
        vm.deal(donor, a0);
        _give(r.n.manager, r.n.coin1, donor, a1);
        uint128 liquidity = r.n.manager.getLiquidity(r.id);
        assertGt(liquidity, 0, "no liquidity in range to receive a donation");
        (uint256 g0, uint256 g1) = r.n.manager.getFeeGrowthGlobals(r.id);
        vm.startPrank(donor);
        r.usdc.approve(address(r.jar), a1);
        r.jar.donate{value: a0}(r.key, a0, a1);
        vm.stopPrank();
        (uint256 h0, uint256 h1) = r.n.manager.getFeeGrowthGlobals(r.id);
        assertEq(h0 - g0, FullMath.mulDiv(a0, FixedPoint128.Q128, liquidity), "ETH fee growth is not the donation's");
        assertEq(h1 - g1, FullMath.mulDiv(a1, FixedPoint128.Q128, liquidity), "dollar fee growth is not the donation's");
        assertEq(donor.balance, 0, "the donor kept ETH");
        assertEq(r.usdc.balanceOf(donor), 0, "the donor kept dollars");
        assertEq(address(r.jar).balance, 0, "TipJar kept ETH from a donation");
        assertEq(r.usdc.balanceOf(address(r.jar)), 0, "TipJar kept dollars from a donation");
        console.log("donated: wei", a0);
        console.log("donated: raw USDC", a1);
        console.log("in-range liquidity", liquidity);
    }

    // ---- 4. enter ----

    function _enter(Run memory r) internal returns (uint256 day) {
        day = r.jar.today();
        for (uint256 i; i < 3; ++i) {
            vm.prank(humans[i]);
            assertEq(r.jar.enter(), day, "entered another day");
            assertEq(r.jar.entrantOf(day, i), humans[i], "the entrant's place");
        }
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotHuman.selector);
        r.jar.enter();
        vm.prank(humans[0]);
        vm.expectRevert(TipJar.AlreadyIn.selector);
        r.jar.enter();
        // free: the call refuses any value (enter is not payable)
        r.human.set(stranger, true);
        vm.deal(stranger, 1);
        vm.prank(stranger);
        (bool ok,) = address(r.jar).call{value: 1}(abi.encodeCall(TipJar.enter, ()));
        assertFalse(ok, "enter took a value");
        r.human.set(stranger, false);
        assertEq(r.jar.dayOf(day).entries, 3, "three entries");
        (bool any, uint256 next) = r.jar.nextToClose();
        assertTrue(any && next == day, "today is not next to close");
    }

    // ---- 5. tip and close ----

    function _tip(Run memory r) internal {
        vm.deal(tipper, 0.5 ether);
        _give(r.n.manager, r.n.coin1, tipper, 250e6);
        vm.startPrank(tipper);
        r.jar.tip{value: 0.5 ether}(Currency.wrap(address(0)), 0.5 ether);
        r.usdc.approve(address(r.jar), 250e6);
        r.jar.tip(Currency.wrap(r.n.coin1), 250e6);
        vm.stopPrank();
        assertEq(r.jar.open(Currency.wrap(address(0))), 0.5 ether, "the ETH tip");
        assertEq(r.jar.open(Currency.wrap(r.n.coin1)), 250e6, "the dollar tip");
        assertEq(address(r.jar).balance, 0.5 ether, "TipJar's ETH");
        assertEq(r.usdc.balanceOf(address(r.jar)), 250e6, "TipJar's dollars");
    }

    function _close(Run memory r, uint256 day) internal returns (uint256 requestId) {
        vm.expectRevert(TipJar.DayNotOver.selector);
        r.jar.close();
        vm.warp((day + 1) * 1 days + 1);
        vm.roll(block.number + 1);
        uint256 askedIn = block.number;
        uint256 closed;
        vm.prank(stranger); // anyone closes
        (closed, requestId) = r.jar.close();
        assertEq(closed, day, "closed another day");
        // VRF v2.5's own formulas (VRFCoordinatorV2_5._computeRequestId and requestRandomWords), nonce 1 for a new consumer
        uint256 preSeed = uint256(keccak256(abi.encode(r.lane, address(r.jar), r.subId, uint64(1))));
        assertEq(requestId, uint256(keccak256(abi.encode(r.lane, preSeed))), "the request id is not VRF's for TipJar");
        bytes memory extra = VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: true}));
        bytes32 commitment =
            keccak256(abi.encode(requestId, askedIn, r.subId, r.jar.CALLBACK_GAS(), uint32(1), address(r.jar), extra));
        assertEq(
            ICoordinatorReads(address(r.vrf)).s_requestCommitments(requestId),
            commitment,
            "the coordinator holds another request"
        );
        assertTrue(r.vrf.pendingRequestExists(r.subId), "the subscription shows no pending request");
        TipJar.Day memory d = r.jar.dayOf(day);
        assertEq(uint8(d.state), uint8(TipJar.State.Asked), "the day is not asked");
        assertEq(d.requestId, requestId, "the day's request");
        assertEq(r.jar.prizeOf(day, Currency.wrap(address(0))), 0.5 ether, "the ETH prize");
        assertEq(r.jar.prizeOf(day, Currency.wrap(r.n.coin1)), 250e6, "the dollar prize");
        assertEq(r.jar.open(Currency.wrap(address(0))), 0, "ETH tips left open");
        assertEq(r.jar.open(Currency.wrap(r.n.coin1)), 0, "dollar tips left open");
        console.log("request id", requestId);
    }

    // ---- 6. the answer ----

    function _answer(Run memory r, uint256 day, uint256 requestId) internal returns (address winner) {
        uint256[] memory words = new uint256[](1);
        words[0] = uint256(keccak256("mandate-draw-fork-word"));
        vm.prank(stranger);
        vm.expectRevert(TipJar.NotCoordinator.selector);
        r.jar.rawFulfillRandomWords(requestId, words);

        uint32 gasForAnswer = r.jar.CALLBACK_GAS();
        vm.cool(address(r.jar)); // the coordinator's answer comes in its own transaction: every slot cold
        vm.prank(address(r.vrf));
        uint256 g = gasleft();
        r.jar.rawFulfillRandomWords{gas: gasForAnswer}(requestId, words);
        g -= gasleft();
        winner = humans[words[0] % 3];
        TipJar.Day memory d = r.jar.dayOf(day);
        assertEq(uint8(d.state), uint8(TipJar.State.Won), "the day is not won");
        assertEq(d.winner, winner, "the winner is not the entrant at word mod 3");

        // a second answer changes nothing
        uint256[] memory other = new uint256[](1);
        other[0] = words[0] + 1;
        vm.prank(address(r.vrf));
        r.jar.rawFulfillRandomWords(requestId, other);
        assertEq(r.jar.dayOf(day).winner, winner, "a second answer moved the winner");
        console.log("answer gas, cold (of 100,000 forwarded)", g);
        console.log("winner index", words[0] % 3);
    }

    // ---- 7. claim ----

    function _claim(Run memory r, uint256 day, address winner) internal {
        Currency eth = Currency.wrap(address(0));
        Currency usd = Currency.wrap(r.n.coin1);
        address loser = winner == humans[0] ? humans[1] : humans[0];
        vm.prank(loser);
        vm.expectRevert(TipJar.NotTheWinner.selector);
        r.jar.claim(day, eth, loser);

        vm.startPrank(winner);
        assertEq(r.jar.claim(day, eth, payee), 0.5 ether, "the ETH claimed");
        assertEq(r.jar.claim(day, usd, payee), 250e6, "the dollars claimed");
        vm.expectRevert(TipJar.NothingToClaim.selector);
        r.jar.claim(day, eth, payee);
        vm.stopPrank();
        assertEq(payee.balance, 0.5 ether, "the payee's ETH");
        assertEq(r.usdc.balanceOf(payee), 250e6, "the payee's dollars");
        assertEq(address(r.jar).balance, 0, "TipJar kept ETH");
        assertEq(r.usdc.balanceOf(address(r.jar)), 0, "TipJar kept dollars");
    }

    // ---- the pool ----

    /// @dev The Mandate pool, as the kit opens it, seeded by alice (as in test/fork/Arrakis.fork.t.sol).
    function _openMandatePool() internal returns (Run memory r) {
        MainnetKit kit = new MainnetKit();
        r.n = kit.net();
        require(r.n.coin0 == address(0), "the kit's pool is not a native ETH pool");
        r.usdc = IERC20(r.n.coin1);
        ChainlinkSource source = new ChainlinkSource(address(this), 0, r.n.sequencer);
        source.addCoin(Currency.wrap(address(0)), r.n.feed0);
        source.addCoin(Currency.wrap(r.n.coin1), r.n.feed1);
        (, bytes32 salt) =
            HookMiner.find(address(this), 0x28C8, type(Mandate).creationCode, abi.encode(r.n.manager, source));
        r.hook = new Mandate{salt: salt}(r.n.manager, source);
        r.key = kit.key(address(r.hook));
        r.id = r.key.toId();
        Store.Settings memory s = kit.poolSettings(curator, address(source), 0); // read first: a prank is spent on the next call
        vm.prank(curator);
        r.hook.open(r.key, s, 1200);
        vm.deal(alice, 100 ether);
        _give(r.n.manager, r.n.coin1, alice, 200_000e6);
        vm.startPrank(alice);
        r.usdc.approve(address(r.hook), type(uint256).max);
        r.hook.join{value: 100 ether}(r.key, 1e16, 100 ether, 200_000e6, alice, block.timestamp);
        vm.stopPrank();
    }

    function _noCode(address who) internal view {
        require(who.code.length == 0, "a test actor holds code on this chain");
    }

    function _give(IPoolManager manager, address token, address to, uint256 amount) internal {
        vm.prank(address(manager));
        require(IERC20(token).transfer(to, amount), "transfer refused");
    }
}
