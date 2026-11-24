// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";

/// The VRF v2.5 coordinator's public getters the floor reads (lib/chainlink-evm/contracts/src/v0.8/vrf/SubscriptionAPI.sol `Config
/// public s_config`, VRFCoordinatorV2_5.sol `mapping(bytes32 => ProvingKey) public s_provingKeys`), in their declared order.
interface IDrawCoordinatorConfig {
    function s_config()
        external
        view
        returns (
            uint16 minimumRequestConfirmations,
            uint32 maxGasLimit,
            bool reentrancyLock,
            uint32 stalenessSeconds,
            uint32 gasAfterPaymentCalculation,
            uint32 fulfillmentFlatFeeNativePPM,
            uint32 fulfillmentFlatFeeLinkDiscountPPM,
            uint8 nativePremiumPercentage,
            uint8 linkPremiumPercentage
        );
    function s_provingKeys(bytes32 keyHash) external view returns (bool exists, uint64 maxGas);
}

/// The Access0x1 badge (src/CredentialSbt.sol in the Access0x1 repository) as far as this stage calls it. Its code is NOT copied here:
/// the wrapper passes the creation code that repository builds (CRED_CODE), so there is one source of the badge.
interface IDrawBadges {
    function hasRole(bytes32 role, address account) external view returns (bool);
    function grantRole(bytes32 role, address account) external;
    function claimDigest(address subject, bytes32 credType, uint8 level, uint64 expiresAt, uint256 nonce, uint256 deadline)
        external
        view
        returns (bytes32);
    function claim(
        address issuer,
        address subject,
        bytes32 credType,
        uint8 level,
        uint64 expiresAt,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external returns (uint256 tokenId);
    function name() external view returns (string memory);

    error CredentialSbt__NonceUsed(address issuer, uint256 nonce);
}

/// The daily draw goes live on Ethereum (plan 08 R4, gates G-D1, G-D2, G-D5): the tip jar of stage 1 (TIPJAR, read by the wrapper
/// from deployments/1.mandate.json) names no human check and no VRF subscription, so nobody can enter and no day can be drawn.
///   human()               SENDS 2 transactions from the deployer: the badge contract (CredentialSbt, admin = the jar's Safe alone,
///                         no issuer yet), then HumanCheck(no Address Book, the badges, keccak256("access0x1.human")).
///   newSubscription()     SENDS 1: createSubscription on the jar's own coordinator (the deployer owns the subscription).
///   fundSubscription(id)  SENDS 2: fundSubscriptionWithNative{value: FUND_WEI}(id), addConsumer(id, the jar). The id comes from the
///                         receipt of newSubscription (its SubscriptionCreated log): the coordinator derives it from the previous
///                         block's hash, so the id a script simulates is not the id the chain gives once the send is mined.
///   subscription()        newSubscription and fundSubscription in one run: ON A FORK ONLY (one simulated block, one id).
///   safeBatch()           sends nothing: prints the Safe's calls (grant ISSUER_ROLE to the issuer, the jar's setHuman, the jar's
///                         setSubscription, and the pot's setHuman when POT names a live pot: 4 calls on Ethereum) as
///                         CALLS <n> and CALL <i> <to> <value> <data>, the bytes script/mainnet.sh turns into the Transaction Builder's file.
///   fundFloorOnChain()    sends nothing: the least FUND_WEI may be, from the coordinator's own config and the jar's lane (FLOOR_WEI).
///   rehearseDraw()        ON A FORK ONLY, simulated (time moves): all of the above, the Safe's batch impersonated, then one whole day.
/// Run only through script/mainnet.sh (ethereum check draw, live draw, safe draw). Nothing in this file holds a key that signs on chain.
contract EthereumDraw is Script {
    bytes32 public constant HUMAN = keccak256("access0x1.human");
    bytes32 public constant ISSUER_ROLE = keccak256("ISSUER_ROLE");
    bytes32 internal constant ADMIN_ROLE = 0x00;
    string internal constant CRED_NAME = "Access0x1 Credential"; // also the vouchers' EIP-712 domain name
    string internal constant CRED_SYMBOL = "A0X1C";
    string internal constant CRED_VERSION = "1";

    /// @notice one call the Safe makes
    struct Call {
        address to;
        uint256 value;
        bytes data;
    }

    /// @notice The Safe's batch, in this order: the issuer may sign vouchers, the jar names the check, the jar names the subscription
    ///         (paid in ETH: the owner holds ETH, not LINK), and, when the pot is live on the chain (pot != 0), the pot names the
    ///         same check (plan 08 G-D1: "and on the pot, if the pot is live there"). pot == address(0): no pot, three calls.
    function safeCalls(address badges, address issuer, address tipJar, address check, uint256 subId, address pot)
        public
        pure
        returns (Call[] memory c)
    {
        require(badges != address(0) && issuer != address(0) && tipJar != address(0) && check != address(0), "a zero address");
        require(subId != 0, "no subscription");
        require(pot != tipJar, "the pot is the tip jar");
        c = new Call[](pot == address(0) ? 3 : 4);
        c[0] = Call(badges, 0, abi.encodeCall(IDrawBadges.grantRole, (ISSUER_ROLE, issuer)));
        c[1] = Call(tipJar, 0, abi.encodeCall(TipJar.setHuman, (IHuman(check))));
        c[2] = Call(tipJar, 0, abi.encodeCall(TipJar.setSubscription, (subId, true)));
        if (pot != address(0)) c[3] = Call(pot, 0, abi.encodeCall(HumanRebate.setHuman, (IHuman(check))));
    }

    // ---------------------------------------------------------------- the floor

    /// @notice The gas one real Ethereum fulfilment charged the subscription for the proof, outside the consumer's callback: measured
    ///         2026-11-24 from real RandomWordsFulfilled transactions on the coordinator 0xD7f8...893a (the minimum charged gas among
    ///         them, the callback's own gas taken out). A measured number with its source, never a guess (plan 08 G-D2).
    uint256 public constant FULFIL_GAS = 101_660;

    /// @notice The least the subscription may hold: one answer at the lane's MAX gas price, with the coordinator's native premium.
    ///         floor = (gasAfterPaymentCalculation + FULFIL_GAS + callbackGasLimit) * laneMaxGasPrice * (100 + premium%) / 100
    function fundFloor(uint256 gasAfterPayment, uint256 callbackGas, uint256 laneMaxGasPrice, uint256 premiumPercent)
        public
        pure
        returns (uint256)
    {
        return (gasAfterPayment + FULFIL_GAS + callbackGas) * laneMaxGasPrice * (100 + premiumPercent) / 100;
    }

    /// @notice The floor from the chain: the coordinator's s_config (gasAfterPaymentCalculation, nativePremiumPercentage), the jar's
    ///         lane s_provingKeys(jar.keyHash()) (it must be a lane the coordinator registered; its maxGas is the lane's max gas
    ///         price) and the jar's own callback gas limit (TipJar.CALLBACK_GAS).
    function fundFloorOnChain() public view returns (uint256 floor_) {
        require(block.chainid == 1, "Ethereum only");
        TipJar jar = _jar();
        IDrawCoordinatorConfig co = IDrawCoordinatorConfig(address(jar.coordinator()));
        (,,,, uint32 gasAfter,,, uint8 premium,) = co.s_config();
        (bool exists, uint64 laneMax) = co.s_provingKeys(jar.keyHash());
        require(exists && laneMax != 0, "the jar's key hash is not a lane the coordinator registered");
        uint256 callbackGas = jar.CALLBACK_GAS();
        floor_ = fundFloor(gasAfter, callbackGas, laneMax, premium);
        console2.log("FLOOR_GAS_AFTER_PAYMENT", uint256(gasAfter));
        console2.log("FLOOR_FULFIL_GAS", FULFIL_GAS);
        console2.log("FLOOR_CALLBACK_GAS", callbackGas);
        console2.log("FLOOR_LANE_MAX_GAS_WEI", uint256(laneMax));
        console2.log("FLOOR_NATIVE_PREMIUM_PERCENT", uint256(premium));
        console2.log("FLOOR_WEI", floor_);
    }

    /// @notice refuses a subscription balance under the floor
    function checkFund(uint256 fund) public view {
        require(fund != 0, "FUND_WEI: the subscription's balance in wei");
        require(fund >= fundFloorOnChain(), "FUND_WEI is under the floor (FLOOR_WEI above)");
    }

    // ---------------------------------------------------------------- the sends

    function human() public returns (address badges, HumanCheck check) {
        require(block.chainid == 1, "Ethereum only");
        TipJar jar = _jar();
        address safe = jar.safe();
        require(address(jar.human()) == address(0), "the tip jar already names a human check");
        bytes memory code =
            abi.encodePacked(vm.envBytes("CRED_CODE"), abi.encode(CRED_NAME, CRED_SYMBOL, CRED_VERSION, safe));
        vm.startBroadcast();
        assembly {
            badges := create(0, add(code, 0x20), mload(code))
        }
        require(badges != address(0), "the badge contract did not deploy");
        check = new HumanCheck(address(0), badges, HUMAN);
        vm.stopBroadcast();

        // checked in the simulation forge runs before it sends: a contract the rehearsal put elsewhere stops the run with nothing sent
        _expect("EXPECT_BADGES", badges);
        _expect("EXPECT_CHECK", address(check));
        IDrawBadges c = IDrawBadges(badges);
        require(keccak256(bytes(c.name())) == keccak256(bytes(CRED_NAME)), "the badge's name");
        require(c.hasRole(ADMIN_ROLE, safe) && !c.hasRole(ADMIN_ROLE, msg.sender), "the badge's admin is the Safe alone");
        require(!c.hasRole(ISSUER_ROLE, msg.sender) && !c.hasRole(ISSUER_ROLE, safe), "an issuer before the Safe names one");
        require(
            check.badges() == badges && check.addressBook() == address(0) && check.credType() == HUMAN,
            "the check reads something else"
        );
        console2.log("BADGES", badges);
        console2.log("CHECK", address(check));
    }

    function newSubscription() public returns (uint256 subId) {
        require(block.chainid == 1, "Ethereum only");
        TipJar jar = _jar();
        require(jar.subId() == 0, "the tip jar already names a subscription");
        IVRFCoordinatorV2Plus co = jar.coordinator();
        vm.startBroadcast();
        subId = co.createSubscription();
        vm.stopBroadcast();
        (,,, address owner, address[] memory consumers) = co.getSubscription(subId);
        require(owner == msg.sender && consumers.length == 0, "the new subscription is not the deployer's alone");
    }

    function fundSubscription(uint256 subId) public {
        require(block.chainid == 1, "Ethereum only");
        TipJar jar = _jar();
        require(jar.subId() == 0, "the tip jar already names a subscription");
        uint256 fund = vm.envUint("FUND_WEI");
        checkFund(fund);
        IVRFCoordinatorV2Plus co = jar.coordinator();
        (, uint96 before,, address owner, address[] memory consumers) = co.getSubscription(subId);
        require(owner == msg.sender, "the subscription is not the deployer's");
        require(consumers.length == 0, "the subscription already has a consumer");
        require(before == 0, "the subscription already holds ETH: funding it again would send FUND_WEI twice");

        vm.startBroadcast();
        co.fundSubscriptionWithNative{value: fund}(subId);
        co.addConsumer(subId, address(jar));
        vm.stopBroadcast();

        (, uint96 native,,, address[] memory now_) = co.getSubscription(subId);
        require(uint256(native) == uint256(before) + fund, "the subscription's ETH is not what was sent");
        require(now_.length == 1 && now_[0] == address(jar), "the tip jar is not the subscription's one consumer");
        console2.log("SUB_ID", subId);
        console2.log("SUB_NATIVE_WEI", uint256(native));
    }

    /// @dev fork only: the id createSubscription returns inside one simulated run is the id fundSubscription then uses
    function subscription() public returns (uint256 subId) {
        require(block.chainid == 1 && vm.envOr("FORK", false), "on a fork of Ethereum only (live: newSubscription, then fundSubscription)");
        subId = newSubscription();
        fundSubscription(subId);
    }

    /// @notice the Safe's batch from the live addresses, checked against the chain first
    function safeBatch() external view {
        require(block.chainid == 1, "Ethereum only");
        TipJar jar = _jar();
        address badges = vm.envAddress("BADGES");
        HumanCheck check = HumanCheck(vm.envAddress("CHECK"));
        address issuer = vm.envAddress("ISSUER");
        uint256 subId = vm.envUint("SUB_ID");
        address pot = _pot(jar);
        require(issuer.code.length == 0 && issuer != jar.safe(), "ISSUER: a plain key");
        require(IDrawBadges(badges).hasRole(ADMIN_ROLE, jar.safe()), "the badge's admin is not the jar's Safe");
        require(check.badges() == badges && check.credType() == HUMAN, "the check reads other badges");
        (,,,, address[] memory consumers) = jar.coordinator().getSubscription(subId);
        require(consumers.length == 1 && consumers[0] == address(jar), "the tip jar is not the subscription's consumer");
        Call[] memory c = safeCalls(badges, issuer, address(jar), address(check), subId, pot);
        console2.log("SAFE", jar.safe());
        console2.log(string.concat("CALLS ", vm.toString(c.length)));
        for (uint256 i; i < c.length; ++i) {
            console2.log(string.concat("CALL ", vm.toString(i), " ", vm.toString(c[i].to), " ", vm.toString(c[i].value), " ", vm.toString(c[i].data)));
        }
    }

    // ---------------------------------------------------------------- on a fork only

    /// @dev Fork-only keys and wallets: they sign nothing anywhere else and hold nothing.
    uint256 internal constant TEST_ISSUER_KEY = uint256(keccak256("fork only: a stand-in draw issuer"));
    uint256 internal constant A_KEY = uint256(keccak256("fork only: the first verified entrant"));
    uint256 internal constant B_KEY = uint256(keccak256("fork only: the second verified entrant"));
    address internal constant STRANGER = address(uint160(uint256(keccak256("fork only: a wallet with no badge"))));
    address internal constant TIPPER = address(uint160(uint256(keccak256("fork only: the tipper"))));
    address internal constant CLOSER = address(uint160(uint256(keccak256("fork only: whoever closes the day"))));
    uint256 internal constant WORD = uint256(keccak256("fork only: the coordinator's word"));
    uint256 internal constant TIP = 1 ether;

    // the rehearsal's state, kept in storage so no function runs out of stack
    TipJar internal _j;
    address internal _badges;
    address internal _check;
    uint256 internal _sub;
    uint256 internal _day;
    uint256 internal _req;
    uint256 internal _prize;
    uint256 internal _open0;
    uint256 internal _bal0;

    function rehearseDraw() external {
        require(block.chainid == 1 && vm.envOr("FORK", false), "on a fork of Ethereum only");
        _j = _jar();
        uint256 g = gasleft();
        (address badges, HumanCheck check) = human();
        _step("human (badges + check)", g);
        (_badges, _check) = (badges, address(check));
        g = gasleft();
        _sub = subscription();
        _step("subscription (create + fund + addConsumer)", g);
        _safeBatchImpersonated();
        _badgesClaimed();
        _oneDay();
        console2.log("REHEARSED: tipJar", address(_j));
        console2.log("REHEARSED: safe", _j.safe());
        console2.log("REHEARSED: coordinator", address(_j.coordinator()));
        console2.log("REHEARSED: badges", _badges);
        console2.log("REHEARSED: check", _check);
        console2.log("REHEARSED: subId", _sub);
        console2.log("REHEARSED: stand-in issuer", vm.addr(TEST_ISSUER_KEY));
        console2.log("REHEARSED: day", _day);
        console2.log("REHEARSED: requestId", _req);
        console2.log("REHEARSED: prize wei", _prize);
        console2.log("REHEARSED: the draw: two badge holders entered, a stranger was refused, the day closed with one VRF request, the coordinator's word picked entrant word mod 2, the winner claimed exactly the prize, a second claim was refused");
    }

    /// @dev the Safe's calls, exactly the bytes safeCalls gives, from the Safe's address; then each setHuman a second time is refused
    function _safeBatchImpersonated() internal {
        address pot = _pot(_j);
        Call[] memory c = safeCalls(_badges, vm.envAddress("ISSUER"), address(_j), _check, _sub, pot);
        address safe = _j.safe();
        for (uint256 i; i < c.length; ++i) {
            uint256 g = gasleft();
            vm.prank(safe);
            (bool ok, bytes memory e) = c[i].to.call{value: c[i].value}(c[i].data);
            require(ok, string.concat("the Safe's call ", vm.toString(i), " reverted: ", vm.toString(e)));
            _step(string.concat("safe call ", vm.toString(i)), g);
        }
        require(address(_j.human()) == _check, "the jar does not name the check");
        require(_j.subId() == _sub && _j.payInNative(), "the jar does not name the subscription, paid in ETH");
        require(IDrawBadges(_badges).hasRole(ISSUER_ROLE, vm.envAddress("ISSUER")), "the issuer does not hold the role");
        bytes memory again = abi.encodeCall(TipJar.setHuman, (IHuman(_check)));
        _refused(safe, address(_j), again, TipJar.HumanAlreadySet.selector, "the jar's second setHuman went through");
        if (pot != address(0)) {
            require(address(HumanRebate(payable(pot)).human()) == _check, "the pot does not name the check");
            _refused(safe, pot, again, HumanRebate.HumanAlreadySet.selector, "the pot's second setHuman went through");
            console2.log("REHEARSED: pot", pot);
        }
        console2.log("REHEARSED: safe calls", c.length);
        // a stand-in issuer the Safe names on the fork only, so the fork can sign vouchers
        address standIn = vm.addr(TEST_ISSUER_KEY);
        vm.prank(safe);
        IDrawBadges(_badges).grantRole(ISSUER_ROLE, standIn);
    }

    function _badgesClaimed() internal {
        address a = vm.addr(A_KEY);
        address b = vm.addr(B_KEY);
        require(!_j.isHuman(a) && !_j.isHuman(b) && !_j.isHuman(STRANGER), "someone counts before any badge");
        bytes memory claimA = _claimCall(a, uint256(keccak256(abi.encode(HUMAN, "fork only: A's nullifier"))));
        bytes memory claimB = _claimCall(b, uint256(keccak256(abi.encode(HUMAN, "fork only: B's nullifier"))));
        uint256 g = gasleft();
        vm.prank(a);
        (bool ok, bytes memory e) = _badges.call(claimA);
        require(ok, string.concat("A's claim: ", vm.toString(e)));
        _step("claim (badge A)", g);
        vm.prank(b);
        (ok, e) = _badges.call(claimB);
        require(ok, string.concat("B's claim: ", vm.toString(e)));
        _refused(a, _badges, claimA, IDrawBadges.CredentialSbt__NonceUsed.selector, "the same voucher minted twice");
        require(_j.isHuman(a) && _j.isHuman(b) && !_j.isHuman(STRANGER), "only the two holders count");
    }

    function _oneDay() internal {
        _closeAndAsk();
        _answerAndClaim();
    }

    /// @dev one ETH tipped, both holders enter, a stranger is refused, the day ends, close() asks VRF once for our subscription
    function _closeAndAsk() internal {
        Currency eth = Currency.wrap(address(0));
        _open0 = _j.open(eth);
        _bal0 = address(_j).balance;
        _refused(STRANGER, address(_j), abi.encodeCall(TipJar.enter, ()), TipJar.NotHuman.selector, "a stranger entered");
        vm.deal(TIPPER, TIP);
        uint256 g = gasleft();
        vm.prank(TIPPER);
        _j.tip{value: TIP}(eth, TIP);
        _step("tip 1 ETH", g);
        address a = vm.addr(A_KEY);
        address b = vm.addr(B_KEY);
        g = gasleft();
        vm.prank(a);
        _day = _j.enter();
        _step("enter (A)", g);
        vm.prank(b);
        require(_j.enter() == _day, "B entered another day");
        require(_j.dayOf(_day).entries == 2, "the day holds other entries");

        vm.warp((_day + 1) * 1 days + 1);
        g = gasleft();
        vm.prank(CLOSER);
        (uint256 closed, uint256 req) = _j.close();
        _step("close (asks VRF)", g);
        require(closed == _day && req != 0, "close did not ask for the day's word");
        require(_j.coordinator().pendingRequestExists(_sub), "the request did not reach the coordinator for our subscription");
        _req = req;
        _prize = _j.prizeOf(_day, eth);
        require(_prize == _open0 + TIP && _j.open(eth) == 0, "the prize is not every open tip");
    }

    /// @dev the coordinator's word picks entrant word mod 2; the winner claims exactly the prize, once; the jar keeps nothing it owed
    function _answerAndClaim() internal {
        Currency eth = Currency.wrap(address(0));
        uint256[] memory words = new uint256[](1);
        words[0] = WORD;
        _refused(STRANGER, address(_j), abi.encodeCall(TipJar.rawFulfillRandomWords, (_req, words)), TipJar.NotCoordinator.selector, "a stranger answered");
        address co = address(_j.coordinator());
        uint256 g = gasleft();
        vm.prank(co);
        _j.rawFulfillRandomWords(_req, words);
        _step("the answer (callback)", g);
        address winner = WORD % 2 == 0 ? vm.addr(A_KEY) : vm.addr(B_KEY);
        address loser = WORD % 2 == 0 ? vm.addr(B_KEY) : vm.addr(A_KEY);
        require(_j.dayOf(_day).winner == winner, "the winner is not entrant word mod 2");

        _refused(loser, address(_j), abi.encodeCall(TipJar.claim, (_day, eth, loser)), TipJar.NotTheWinner.selector, "the loser claimed");
        uint256 w0 = winner.balance;
        g = gasleft();
        vm.prank(winner);
        uint256 got = _j.claim(_day, eth, winner);
        _step("claim (the prize)", g);
        require(got == _prize && winner.balance == w0 + _prize, "the winner did not get exactly the prize");
        require(address(_j).balance == _bal0 + TIP - _prize, "the jar kept ETH it owed");
        _refused(winner, address(_j), abi.encodeCall(TipJar.claim, (_day, eth, winner)), TipJar.NothingToClaim.selector, "a second claim paid");
        console2.log("REHEARSED: jar ETH after", address(_j).balance);
    }

    // ---------------------------------------------------------------- helpers

    function _jar() internal view returns (TipJar jar) {
        jar = TipJar(payable(vm.envAddress("TIPJAR")));
        require(address(jar).code.length != 0, "TIPJAR has no code");
        require(jar.safe() == vm.envAddress("SAFE"), "the tip jar's Safe is not the record's Safe");
        require(address(jar.coordinator()).code.length != 0, "the tip jar has no VRF coordinator");
    }

    /// @dev POT (the record's "pot"): zero when the chain has no pot. A live pot must be the jar's Safe's, and must name no check yet
    function _pot(TipJar jar) internal view returns (address pot) {
        pot = vm.envOr("POT", address(0));
        if (pot == address(0)) return pot;
        require(pot.code.length != 0, "POT has no code");
        require(HumanRebate(payable(pot)).safe() == jar.safe(), "the pot's Safe is not the jar's Safe");
        require(address(HumanRebate(payable(pot)).human()) == address(0), "the pot already names a check");
    }

    function _expect(string memory key, address want) internal view {
        address e = vm.envOr(key, address(0));
        require(e == address(0) || e == want, string.concat("the rehearsal put ", key, " elsewhere; this run puts it at ", vm.toString(want)));
    }

    function _claimCall(address subject, uint256 nonce) internal view returns (bytes memory) {
        uint64 expiresAt = uint64(block.timestamp + 365 days);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 d = IDrawBadges(_badges).claimDigest(subject, HUMAN, 1, expiresAt, nonce, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(TEST_ISSUER_KEY, d);
        return abi.encodeCall(
            IDrawBadges.claim, (vm.addr(TEST_ISSUER_KEY), subject, HUMAN, 1, expiresAt, nonce, deadline, abi.encodePacked(r, s, v))
        );
    }

    /// @dev a call sent as `from` must revert with exactly `want`: a refusal for any other reason proves nothing
    function _refused(address from, address to, bytes memory call, bytes4 want, string memory why) internal {
        vm.prank(from);
        (bool ok, bytes memory e) = to.call(call);
        require(!ok, why);
        require(e.length >= 4 && bytes4(e) == want, string.concat(why, ", refused for another reason: ", vm.toString(e)));
    }

    /// @dev the gas a step used in this run (execution only: no 21,000 base, no calldata)
    function _step(string memory what, uint256 before) internal view {
        console2.log(string.concat("REHEARSED: gas ", what), before - gasleft());
    }
}
