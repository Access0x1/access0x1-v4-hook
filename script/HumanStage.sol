// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {Mandate} from "../src/Mandate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";
import {OneAddress} from "./utils/OneAddress.sol";

/// The Access0x1 badge (src/CredentialSbt.sol in the Access0x1 repository) as far as the human stage calls it. Its code is NOT copied
/// here: the wrapper passes the creation code that repository builds (CRED_CODE), so there is one source of the badge.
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

/// The World ID stage, one source for every chain that runs it (Ethereum, Base and Unichain: script/MainnetHuman.s.sol; Robinhood
/// Chain: script/RobinhoodHuman.s.sol; Unichain Sepolia, sent 2026-11-22: script/UnichainSepoliaHuman.s.sol): a live pot (HumanRebate)
/// names its human check, ONCE and for ever, as the Access0x1 badge minted per World ID. Until then the pot fills from its 1,000 of
/// 10,000 on both payout lists and pays nobody back.
///   _sendHuman()     4 transactions from the deployer, the Safe's one owner: the badge contract (CredentialSbt, admin = the Safe
///                    alone), the Safe's grant of the issuer role to ISSUER (the server's signing key, a key-service key that never
///                    leaves it), HumanCheck (no Address Book, the badges, keccak256("access0x1.human")), the Safe's setHuman on the
///                    pot. setHuman cannot be undone: a wrong check would mean a new pot and a new pool.
///                    The badges and the check are each a CREATE3 through CreateX at their type's ONE address (script/utils/
///                    OneAddress.sol, labels "CredentialSbt" and "HumanCheck"): the same two addresses on every network, whatever
///                    each network's Safe and pot. Neither constructor reads msg.sender (the badges' admin is an argument, the Safe).
///                    The badges are per network all the same: a voucher's EIP-712 domain holds the chain id.
///                    Naming the check needs no pool: the stage can go out before the pool stage or after it.
///   _rehearseHuman() ON A FORK ONLY, after _sendHuman: with a stand-in issuer the Safe names on the fork, a badge claimed from a signed
///                    voucher makes its holder human; the same voucher again, an altered one and the same person's second wallet
///                    (same nonce) are refused; a stranger's swaps pay nothing even from a full pot; the holder is paid exactly what
///                    rebateOf said; a renounced badge stops counting.
/// Nothing in this file holds a key that signs on chain.
abstract contract HumanStage is SafeOwner, OneAddress {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    bytes32 internal constant HUMAN = keccak256("access0x1.human");
    bytes32 internal constant ISSUER_ROLE = keccak256("ISSUER_ROLE");
    bytes32 internal constant ADMIN_ROLE = 0x00;
    string internal constant CRED_NAME = "Access0x1 Credential"; // also the vouchers' EIP-712 domain name
    string internal constant CRED_SYMBOL = "A0X1C";
    string internal constant CRED_VERSION = "1";

    /// @dev what a stranger spends on each of its swaps, and what the badge holder spends on the swap that pays it back, in coin0
    function _strangerIn() internal pure virtual returns (uint256);
    function _humanIn() internal pure virtual returns (uint256);

    /// @dev the 4 sends; the caller has checked the chain and that `pot` is the one its record names
    function _sendHuman(HumanRebate pot, address issuer) internal returns (address badges, HumanCheck check) {
        _checkSafeCode();
        address safe = pot.safe();
        require(address(pot.human()) == address(0), "the pot already names a human check");
        require(issuer != address(0) && issuer != msg.sender && issuer != safe && issuer.code.length == 0, "ISSUER: a plain key, not the deployer");
        uint256 calls = ISafe(safe).nonce();
        _checkSafe(safe, calls); // the deployer is the Safe's one owner, threshold 1: it signs the Safe's two calls in the same run
        bytes memory credCode = vm.envBytes("CRED_CODE"); // CredentialSbt as its own repository builds it

        vm.startBroadcast();
        badges = _deployOne("CredentialSbt", credCode, abi.encode(CRED_NAME, CRED_SYMBOL, CRED_VERSION, safe));
        _viaSafe(safe, badges, abi.encodeCall(ICredentialSbt.grantRole, (ISSUER_ROLE, issuer)));
        check = HumanCheck(_deployOne("HumanCheck", type(HumanCheck).creationCode, abi.encode(address(0), badges, HUMAN)));
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setHuman, (IHuman(address(check)))));
        vm.stopBroadcast();

        // checked in the simulation forge runs before it sends: a contract the rehearsal put elsewhere stops the run with nothing sent
        _expectAt("EXPECT_BADGES", badges);
        _expectAt("EXPECT_CHECK", address(check));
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

    function _expectAt(string memory key, address want) internal view {
        address e = vm.envOr(key, address(0));
        require(e == address(0) || e == want, string.concat("the rehearsal put ", key, " elsewhere; this run puts it at ", vm.toString(want)));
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

    /// @dev the pool `k` must already hold liquidity (the wrapper has a stand-in provider join beside a small first deposit). When
    ///      coin0 is a token (Robinhood Chain's USDG), the wrapper gives the stranger and the holder their coin0 on the fork first
    function _rehearseHuman(HumanRebate pot, ICredentialSbt c, HumanCheck check, address stranger, PoolKey memory k) internal {
        address holder = vm.addr(HOLDER_KEY);
        address second = vm.addr(SECOND_KEY);
        address testIssuer = vm.addr(TEST_ISSUER_KEY);
        Mandate hook = Mandate(address(pot.hook()));
        require(address(k.hooks) == address(hook), "the pool is not the pot's hook's");
        require(address(pot.human()) == address(check), "run the human stage first");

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

    /// @dev what to send with a coin0 swap through the pot: native ETH as the call's value, a token approved to the pot (and nothing
    ///      sent with the call); called inside the swapper's broadcast
    function _payIn(HumanRebate rebate, PoolKey memory k, uint256 amountIn) internal returns (uint256 value) {
        if (k.currency0.isAddressZero()) return amountIn;
        IERC20(Currency.unwrap(k.currency0)).approve(address(rebate), amountIn);
    }

    /// @dev a wallet with no badge swaps both ways through the pot, three times: every swap goes through and pays nothing back
    function _strangerSwaps(HumanRebate rebate, PoolKey memory k, address stranger) internal {
        uint256 amountIn = _strangerIn();
        for (uint256 i; i < 3; ++i) {
            vm.startBroadcast(stranger);
            uint256 value = _payIn(rebate, k, amountIn);
            (uint256 out, uint256 back) = rebate.swap{value: value}(k, true, amountIn, 1, block.timestamp + 1 hours);
            require(out != 0 && back == 0, "a stranger's coin0 swap");
            IERC20(Currency.unwrap(k.currency1)).approve(address(rebate), out);
            (uint256 out2, uint256 back2) = rebate.swap(k, false, out, 1, block.timestamp + 1 hours);
            vm.stopBroadcast();
            require(out2 != 0 && back2 == 0, "a stranger's coin1 swap");
        }
    }

    /// @dev SETTLE UP and the pot's COLLECT, both by anyone: the pot's ledger grows in both coins
    function _collect(Mandate hook, HumanRebate rebate, PoolKey memory k, address anyone) internal {
        vm.startBroadcast(anyone);
        hook.settle(k);
        (uint256 got0, uint256 got1) = rebate.collect(k);
        vm.stopBroadcast();
        require(got0 != 0 && got1 != 0, "COLLECT brought nothing in one coin");
        (uint128 held0, uint128 held1) = rebate.potOf(k.toId());
        require(held0 >= got0 && held1 >= got1, "the pot's ledger did not grow");
        console2.log("POT_HELD0_WEI", held0);
        console2.log("POT_HELD1_UNITS", held1);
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

    /// @dev a claim must revert with exactly `want`: a refusal for any other reason proves nothing. Each refusal is sent by CHECKER, a
    ///      fork-only address that never broadcasts: inside a broadcasting script an impersonated call runs as its own transaction,
    ///      paid by its sender and spending its nonce, so sending it as the holder or the stranger would move the nonces their real
    ///      sends then need. claim takes any sender, so the subject alone says whose voucher it is.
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
        uint256 amountIn = _strangerIn();
        require(pot.rebateOf(k, true, amountIn, holder) != 0, "the pot could pay nobody: the stranger check would prove nothing");
        (uint128 h0, uint128 h1) = pot.potOf(k.toId());
        vm.startBroadcast(stranger);
        uint256 value = _payIn(pot, k, amountIn);
        (uint256 out, uint256 back) = pot.swap{value: value}(k, true, amountIn, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        (uint128 a0, uint128 a1) = pot.potOf(k.toId());
        require(out != 0 && back == 0 && a0 == h0 && a1 == h1, "a stranger was paid from a full pot");
    }

    /// @dev the badge holder swaps and is paid back exactly what rebateOf said, in the coin spent
    function _holderPaid(HumanRebate pot, PoolKey memory k, address holder) internal {
        uint256 amountIn = _humanIn();
        uint256 said = pot.rebateOf(k, true, amountIn, holder);
        require(said != 0, "rebateOf promises the badge holder nothing");
        vm.startBroadcast(holder);
        uint256 value = _payIn(pot, k, amountIn);
        (uint256 out, uint256 back) = pot.swap{value: value}(k, true, amountIn, 1, block.timestamp + 1 hours);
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
