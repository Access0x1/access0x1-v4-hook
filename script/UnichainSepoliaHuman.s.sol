// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Mandate} from "../src/Mandate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {UnichainSepoliaPot, ISafeNonce} from "./UnichainSepoliaPot.s.sol";

/// The Access0x1 badge (src/CredentialSbt.sol in the Access0x1 repository) as far as this stage calls it. Its code is NOT copied here:
/// the wrapper passes the creation code that repository builds (CRED_CODE), so there is one source of the badge.
interface ICredentialSbt {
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
    function tokenOfSubject(address subject, bytes32 credType) external view returns (uint256);
    function renounce(uint256 tokenId) external;
    function name() external view returns (string memory);

    error CredentialSbt__BadSignature();
    error CredentialSbt__NonceUsed(address issuer, uint256 nonce);
}

/// The judges' World ID path on Unichain Sepolia (1301), WORLD-PLAN gate G-J1: the live pot (script/UnichainSepoliaPot.s.sol) names
/// its human check, ONCE and for ever, as the Access0x1 badge minted per World ID.
///   human()     SENDS 4 transactions from the deployer: the badge contract (CredentialSbt, admin = the estate Safe alone), the Safe's
///               grant of the issuer role to ISSUER (the server's signing key, a key service key that never leaves it), HumanCheck
///               (no Address Book on this chain, the badges, keccak256("access0x1.human")), the Safe's setHuman on the pot. setHuman
///               cannot be undone: a wrong check would mean a new pot and a new pool.
///   rehearseHuman()  ON A FORK ONLY, after human() (the wrapper proves a second setHuman is refused, by an eth_call from the Safe:
///               a broadcasting script runs each impersonated call as its own transaction, which the Safe's 0 ETH cannot pay for): with a stand-in issuer the Safe names on the fork, a
///               badge claimed from a signed voucher makes its holder human; the same voucher again, an altered one and the same
///               person's second wallet (same nonce) are refused; a stranger's swaps pay nothing even from a full pot; the holder
///               is paid exactly what rebateOf said; a renounced badge stops counting.
/// Run only through script/unichain-sepolia.sh (check human, live human). Nothing in this file holds a key that signs on chain.
contract UnichainSepoliaHuman is UnichainSepoliaPot {
    using PoolIdLibrary for PoolKey;

    bytes32 internal constant HUMAN = keccak256("access0x1.human");
    bytes32 internal constant ISSUER_ROLE = keccak256("ISSUER_ROLE");
    bytes32 internal constant ADMIN_ROLE = 0x00;
    string internal constant CRED_NAME = "Access0x1 Credential"; // also the vouchers' EIP-712 domain name
    string internal constant CRED_SYMBOL = "A0X1C";
    string internal constant CRED_VERSION = "1";

    function human() external returns (address badges, HumanCheck check) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        _checkSafeCode();
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        address safe = pot.safe();
        require(safe == safeAddress(msg.sender), "the pot's Safe is not the deployer's estate Safe");
        require(address(pot.human()) == address(0), "the pot already names a human check");
        address issuer = vm.envAddress("ISSUER");
        require(issuer != address(0) && issuer != msg.sender && issuer.code.length == 0, "ISSUER: a plain key, not the deployer");
        bytes memory code =
            abi.encodePacked(vm.envBytes("CRED_CODE"), abi.encode(CRED_NAME, CRED_SYMBOL, CRED_VERSION, safe));
        uint256 calls = ISafeNonce(safe).nonce();

        vm.startBroadcast();
        assembly {
            badges := create(0, add(code, 0x20), mload(code))
        }
        require(badges != address(0), "the badge contract did not deploy");
        _viaSafe(safe, badges, abi.encodeCall(ICredentialSbt.grantRole, (ISSUER_ROLE, issuer)));
        check = new HumanCheck(address(0), badges, HUMAN);
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setHuman, (IHuman(address(check)))));
        vm.stopBroadcast();

        _checkSafe(safe, calls + 2);
        ICredentialSbt c = ICredentialSbt(badges);
        require(keccak256(bytes(c.name())) == keccak256(bytes(CRED_NAME)), "the badge's name");
        require(c.hasRole(ADMIN_ROLE, safe) && !c.hasRole(ADMIN_ROLE, msg.sender), "the badge's admin is the Safe alone");
        require(c.hasRole(ISSUER_ROLE, issuer) && !c.hasRole(ISSUER_ROLE, msg.sender), "the issuer role is ISSUER's alone");
        require(address(pot.human()) == address(check), "the pot does not name the check");
        require(
            check.badges() == badges && check.addressBook() == address(0) && check.credType() == HUMAN,
            "the check reads something else"
        );
        require(!pot.isHuman(msg.sender) && !pot.isHuman(issuer) && !pot.isHuman(safe), "someone counts as human with no badge");
        console2.log("BADGES", badges);
        console2.log("CHECK", address(check));
    }

    // ---------------------------------------------------------------- on a fork only

    /// @dev Fork-only keys: they sign nothing anywhere else and hold nothing.
    uint256 internal constant TEST_ISSUER_KEY = uint256(keccak256("fork only: a stand-in issuer"));
    uint256 internal constant HOLDER_KEY = uint256(keccak256("fork only: a person World ID verified"));
    address internal constant CHECKER = address(uint160(uint256(keccak256("fork only: the refusal checker"))));
    uint256 internal constant SECOND_KEY = uint256(keccak256("fork only: the same person's second wallet"));
    uint256 internal constant NULLIFIER = uint256(keccak256("fork only: that person's World ID nullifier"));

    struct Voucher {
        address subject;
        uint64 expiresAt;
        uint256 nonce;
        uint256 deadline;
        bytes sig;
    }

    function rehearseHuman() external {
        require(block.chainid == 1301 && vm.envBool("FORK"), "on a fork of Unichain Sepolia only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        ICredentialSbt c = ICredentialSbt(vm.envAddress("BADGES"));
        HumanCheck check = HumanCheck(vm.envAddress("CHECK"));
        address stranger = vm.envAddress("STRANGER");
        address holder = vm.addr(HOLDER_KEY);
        address second = vm.addr(SECOND_KEY);
        address testIssuer = vm.addr(TEST_ISSUER_KEY);
        Mandate hook = Mandate(address(pot.hook()));
        PoolKey memory k = potKey(address(hook));
        require(address(pot.human()) == address(check), "run human() first");

        vm.startBroadcast(msg.sender);
        _viaSafe(pot.safe(), address(c), abi.encodeCall(ICredentialSbt.grantRole, (ISSUER_ROLE, testIssuer)));
        (bool ok,) = holder.call{value: 0.01 ether}("");
        require(ok, "funding the holder");
        vm.stopBroadcast();

        Voucher memory v = _voucher(c, holder, TEST_ISSUER_KEY);
        _refusedClaims(c, v, testIssuer, stranger, second);
        require(!pot.isHuman(holder), "the holder counts before claiming");
        vm.startBroadcast(holder);
        c.claim(testIssuer, holder, HUMAN, 1, v.expiresAt, v.nonce, v.deadline, v.sig);
        vm.stopBroadcast();
        require(check.isHuman(holder) && pot.isHuman(holder), "a claimed badge does not make its holder human");
        _replays(c, v, testIssuer, second);
        require(!pot.isHuman(second) && !pot.isHuman(stranger), "someone without a badge counts");

        _strangerSwaps(pot, k, stranger);
        _collect(hook, pot, k, stranger);
        _strangerPaidNothing(pot, k, stranger, holder);
        _holderPaid(pot, k, holder);
        _renounced(c, check, pot, holder);
        console2.log("REHEARSED: a voucher claimed once, replays and altered vouchers refused; stranger paid nothing, badge holder paid what rebateOf said; a renounced badge stops counting");
    }

    /// @dev the voucher the server signs after World says yes: nonce = keccak256(abi.encode(credType, nullifier)) (the fleet human
    ///      package voucherNonce), a year's badge, an hour to claim
    function _voucher(ICredentialSbt c, address subject, uint256 key) internal view returns (Voucher memory v) {
        v.subject = subject;
        v.expiresAt = uint64(block.timestamp + 365 days);
        v.nonce = uint256(keccak256(abi.encode(HUMAN, NULLIFIER)));
        v.deadline = block.timestamp + 1 hours;
        (uint8 w, bytes32 r, bytes32 s) = vm.sign(key, c.claimDigest(subject, HUMAN, 1, v.expiresAt, v.nonce, v.deadline));
        v.sig = abi.encodePacked(r, s, w);
    }

    /// @dev a claim sent as `from` must revert with exactly `want`: a refusal for any other reason proves nothing
    /// @dev each refusal is sent by CHECKER, a fork-only address that never broadcasts: inside a broadcasting script an impersonated
    ///      call runs as its own transaction, paid by its sender and spending its nonce, so sending it as the holder or the stranger
    ///      would move the nonces their real sends then need. claim takes any sender, so the subject alone says whose voucher it is.
    function _refused(ICredentialSbt c, bytes memory call, bytes4 want, string memory why) internal {
        vm.deal(CHECKER, 1 ether);
        vm.prank(CHECKER);
        (bool ok, bytes memory e) = address(c).call(call);
        require(!ok, why);
        require(e.length >= 4 && bytes4(e) == want, string.concat(why, ", refused for another reason: ", vm.toString(e)));
    }

    function _claimCall(address issuer, address subject, uint64 expiresAt, Voucher memory v) internal pure returns (bytes memory) {
        return abi.encodeCall(ICredentialSbt.claim, (issuer, subject, HUMAN, 1, expiresAt, v.nonce, v.deadline, v.sig));
    }

    /// @dev before the real claim: the voucher taken by a stranger for itself, a voucher for a longer badge, and one signed by a key
    ///      without the issuer role are each refused as a bad signature
    function _refusedClaims(ICredentialSbt c, Voucher memory v, address issuer, address stranger, address second) internal {
        bytes4 bad = ICredentialSbt.CredentialSbt__BadSignature.selector;
        _refused(c, _claimCall(issuer, stranger, v.expiresAt, v), bad, "a stranger claimed the holder's voucher");
        _refused(c, _claimCall(issuer, v.subject, v.expiresAt + 365 days, v), bad, "an altered voucher minted");
        Voucher memory forged = _voucher(c, second, SECOND_KEY); // signed by a key that holds no role
        _refused(c, _claimCall(vm.addr(SECOND_KEY), second, forged.expiresAt, forged), bad, "a key with no issuer role minted");
    }

    /// @dev after the claim: the same voucher again, and the same person's second wallet (same nullifier, so same nonce, though its
    ///      voucher is properly signed), are each refused as a used nonce
    function _replays(ICredentialSbt c, Voucher memory v, address issuer, address second) internal {
        bytes4 used = ICredentialSbt.CredentialSbt__NonceUsed.selector;
        _refused(c, _claimCall(issuer, v.subject, v.expiresAt, v), used, "the same voucher minted twice");
        Voucher memory again = _voucher(c, second, TEST_ISSUER_KEY);
        _refused(c, _claimCall(issuer, second, again.expiresAt, again), used, "one World ID got a badge on a second wallet");
    }

    /// @dev with enough in the pot that the holder would be paid on this very swap, a stranger is paid nothing and the pot is untouched
    function _strangerPaidNothing(HumanRebate pot, PoolKey memory k, address stranger, address holder) internal {
        require(pot.rebateOf(k, true, STRANGER_IN, holder) != 0, "the pot could pay nobody: the stranger check would prove nothing");
        (uint128 h0, uint128 h1) = pot.potOf(k.toId());
        vm.startBroadcast(stranger);
        (uint256 out, uint256 back) = pot.swap{value: STRANGER_IN}(k, true, STRANGER_IN, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        (uint128 a0, uint128 a1) = pot.potOf(k.toId());
        require(out != 0 && back == 0 && a0 == h0 && a1 == h1, "a stranger was paid from a full pot");
    }

    /// @dev the badge holder swaps and is paid back exactly what rebateOf said, in the coin spent
    function _holderPaid(HumanRebate pot, PoolKey memory k, address holder) internal {
        uint256 said = pot.rebateOf(k, true, HUMAN_IN, holder);
        require(said != 0, "rebateOf promises the badge holder nothing");
        vm.startBroadcast(holder);
        (uint256 out, uint256 back) = pot.swap{value: HUMAN_IN}(k, true, HUMAN_IN, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(out != 0 && back == said, "the badge holder was not paid what rebateOf said");
        console2.log("REBATE_PAID_WEI", back);
    }

    /// @dev the holder gives the badge up: the check stops counting them at once
    function _renounced(ICredentialSbt c, HumanCheck check, HumanRebate pot, address holder) internal {
        uint256 id = c.tokenOfSubject(holder, HUMAN);
        vm.startBroadcast(holder);
        c.renounce(id);
        vm.stopBroadcast();
        require(!check.isHuman(holder) && !pot.isHuman(holder), "a renounced badge still counts");
    }
}
