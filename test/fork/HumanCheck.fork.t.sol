// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, Vm, console} from "forge-std/Test.sol";
import {HumanCheck} from "../../src/helpers/HumanCheck.sol";

/// World's Address Book on World Chain, as far as HumanCheck meets it (selector 0x2bc91fed, read 2026-11-21 in the toolkit's
/// knowledge/the-hook/WORLD-PLAN.md). It logs AccountVerified(address indexed account, uint256 verifiedUntil): topic
/// 0xff3030c6…, read from its logs on 2026-11-21 and matched to that signature with cast keccak.
interface IAddressBook {
    function addressVerifiedUntil(address account) external view returns (uint256);
}

/// The Access0x1 badge, src/CredentialSbt.sol in the Access0x1 repository (ICredentialSbt), as far as this test calls it.
interface ICredentialSbt {
    function ISSUER_ROLE() external view returns (bytes32);
    function hasRole(bytes32 role, address account) external view returns (bool);
    function grantRole(bytes32 role, address account) external;
    function claimDigest(
        address subject,
        bytes32 credType,
        uint8 level,
        uint64 expiresAt,
        uint256 nonce,
        uint256 deadline
    ) external view returns (bytes32);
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
    function hasValidCredential(address subject, bytes32 credType) external view returns (bool);
    function isNonceUsed(address issuer, uint256 nonce) external view returns (bool);
    function renounce(uint256 tokenId) external;
    function revoke(uint256 tokenId) external;
}

/// Gate G-R1 (plan 08 part R1), its fork half: HumanCheck against the two real sources it reads.
///   World Chain (480): for every account the Address Book verified in the newest 100-block window that has a verification
///   (the public endpoint's log limit), HumanCheck's answer is the Address Book's (`addressVerifiedUntil > now`); at least
///   one of them is a human now; an address never verified is not; the newest one stops being human exactly at its
///   `verifiedUntil` (one second before, it still is); the Address Book's answer, read cold, fits HumanCheck's 40,000 gas.
///   The accounts are found in the chain's own logs when the test runs: none is written here.
///   Base (8453): the Access0x1 badge contract deployed from the Access0x1 repository's src/CredentialSbt.sol (AllFans'
///   Base kit, deployments/allfans-base.json there; the source has not changed since that deploy's commit 2cf8dc2). Its
///   admin is read from the RoleGranted log of its deploy block, and on the fork grants ISSUER_ROLE to a test issuer. A
///   badge of type keccak256("access0x1.human") claimed from a voucher that issuer signed makes HumanCheck say yes; the
///   voucher's nonce is the one the fleet's human package (packages, access0x1/human) derives from the World ID nullifier (`voucherNonce`: keccak256 of
///   abi.encode(credType, nullifier)), so the same person's second wallet gets the same nonce and its claim reverts; a
///   badge of another type does not count; an expired, a renounced and a revoked badge each make it no.
/// Sends nothing. Each test runs only when its endpoint is set (mainnet.base.org answered the deploy-block log read with
/// HTTP 429 on 2026-11-21; publicnode did not):
///   WORLD_RPC=https://worldchain-mainnet.g.alchemy.com/public BASE_RPC=https://base-rpc.publicnode.com \
///     forge test --match-path test/fork/HumanCheck.fork.t.sol -vv
/// Passed 2026-11-21: World Chain block 37,986,003 (29 verifications in the newest window, 29 of them human now; the
/// Address Book read cold 2,905 gas, HumanCheck.isHuman cold 8,864), Base block 60,586,349 (isHuman on the badge, cold,
/// 13,854 gas). Sabotaged twice in src/helpers/HumanCheck.sol (restored): `until > block.timestamp` -> `>=` -> red "at its
/// verifiedUntil it is still a human"; the badge's `ok && word == 1` -> `ok` -> red "a wallet with no badge is a human".
contract HumanCheckForkTest is Test {
    address constant ADDRESS_BOOK = 0x57b930D551e677CC36e2fA036Ae2fe8FdaE0330D;
    bytes32 constant ACCOUNT_VERIFIED = keccak256("AccountVerified(address,uint256)");
    uint256 constant LOG_WINDOW = 100; // blocks per eth_getLogs on the public World Chain endpoint
    uint256 constant LOG_WINDOWS = 30;

    // deployments/allfans-base.json in the Access0x1 repository; its first deploy transaction's receipt names the block
    address constant BADGES_BASE = 0x85862A1845deeA19b7538267A1995623dBd8f7C7;
    uint256 constant BADGES_BASE_DEPLOY_BLOCK = 55_344_795;
    bytes32 constant ROLE_GRANTED = keccak256("RoleGranted(bytes32,address,address)");

    bytes32 constant HUMAN = keccak256("access0x1.human");
    bytes32 constant OTHER_TYPE = keccak256("allfans.creator");
    uint8 constant LEVEL = 1; // BADGE_LEVEL in @access0x1/human
    uint64 constant LIFE = 365 days; // BADGE_LIFE_SECONDS
    uint256 constant VOUCHER_LIFE = 3600; // VOUCHER_VALID_SECONDS

    // ---- World Chain ----

    function test_fork_world_humanCheck_answersAsTheAddressBook() public {
        string memory rpc = vm.envOr("WORLD_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        vm.createSelectFork(rpc);
        require(block.chainid == 480, "not World Chain");
        console.log("forked at block", block.number);
        require(ADDRESS_BOOK.code.length > 0, "no Address Book on this chain");
        HumanCheck check = new HumanCheck(ADDRESS_BOOK, address(0), bytes32(0));
        IAddressBook book = IAddressBook(ADDRESS_BOOK);

        Vm.EthGetLogs[] memory logs = _newestVerifications();
        address newest = address(uint160(uint256(logs[logs.length - 1].topics[1])));
        uint256 newestUntil = abi.decode(logs[logs.length - 1].data, (uint256));

        // cold first: the Address Book's own answer and HumanCheck's, before anything else on the fork touched them
        vm.cool(ADDRESS_BOOK);
        uint256 g = gasleft();
        book.addressVerifiedUntil(newest);
        g -= gasleft();
        assertLt(g, check.SOURCE_GAS(), "the Address Book's answer does not fit HumanCheck's gas");
        vm.cool(ADDRESS_BOOK);
        vm.cool(address(check));
        uint256 h = gasleft();
        check.isHuman(newest);
        h -= gasleft();
        console.log("Address Book read, cold (gas)", g);
        console.log("HumanCheck.isHuman, cold (gas)", h);

        uint256 humans;
        for (uint256 i; i < logs.length; ++i) {
            address account = address(uint160(uint256(logs[i].topics[1])));
            uint256 until = book.addressVerifiedUntil(account);
            bool yes = until > block.timestamp;
            assertEq(check.isHuman(account), yes, "HumanCheck's answer is not the Address Book's");
            if (yes) ++humans;
        }
        assertGt(humans, 0, "no account in the window is a human now");
        assertEq(book.addressVerifiedUntil(newest), newestUntil, "the newest verification is not what the book holds");
        console.log("verifications read", logs.length);
        console.log("humans now among them", humans);

        address nobody = makeAddr("mandate-human-nobody");
        assertEq(book.addressVerifiedUntil(nobody), 0, "a fresh label is in the Address Book");
        assertFalse(check.isHuman(nobody), "an address never verified is a human");

        vm.warp(newestUntil - 1);
        assertTrue(check.isHuman(newest), "one second before its verifiedUntil it is no longer a human");
        vm.warp(newestUntil);
        assertFalse(check.isHuman(newest), "at its verifiedUntil it is still a human");
    }

    /// @dev The newest window of blocks that holds at least one AccountVerified, oldest log first.
    function _newestVerifications() internal view returns (Vm.EthGetLogs[] memory logs) {
        bytes32[] memory topics = new bytes32[](1);
        topics[0] = ACCOUNT_VERIFIED;
        uint256 to = block.number;
        for (uint256 i; i < LOG_WINDOWS && logs.length == 0; ++i) {
            logs = vm.eth_getLogs(to - (LOG_WINDOW - 1), to, ADDRESS_BOOK, topics);
            to -= LOG_WINDOW;
        }
        require(logs.length > 0, "no verification in the newest 3,000 blocks");
    }

    // ---- Base ----

    /// What the Base steps share.
    struct Badge {
        ICredentialSbt badges;
        HumanCheck check;
        address issuer;
        uint256 issuerKey;
        uint64 expiresAt;
        uint256 deadline;
    }

    function test_fork_base_aBadgeFromASignedVoucher_isAHuman_once() public {
        string memory rpc = vm.envOr("BASE_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline
        vm.createSelectFork(rpc);
        require(block.chainid == 8453, "not Base");
        console.log("forked at block", block.number);
        require(BADGES_BASE.code.length > 0, "no badge contract");
        Badge memory b;
        b.badges = ICredentialSbt(BADGES_BASE);
        b.check = new HumanCheck(address(0), BADGES_BASE, HUMAN);
        b.expiresAt = uint64(block.timestamp) + LIFE;
        b.deadline = block.timestamp + VOUCHER_LIFE;

        // the issuer: a test key, granted by the admin the deploy block names
        (b.issuer, b.issuerKey) = makeAddrAndKey("mandate-human-issuer");
        address admin = _admin();
        assertTrue(b.badges.hasRole(bytes32(0), admin), "the deploy block's admin is no longer the admin");
        bytes32 issuerRole = b.badges.ISSUER_ROLE();
        vm.prank(admin);
        b.badges.grantRole(issuerRole, b.issuer);

        // 1. the voucher claimed: a human
        address wallet1 = makeAddr("mandate-human-wallet-1");
        uint256 nullifier = uint256(keccak256("mandate-human-nullifier"));
        assertFalse(b.check.isHuman(wallet1), "a wallet with no badge is a human");
        uint256 token1 = _claim(b, wallet1, HUMAN, nullifier);
        assertTrue(b.badges.hasValidCredential(wallet1, HUMAN), "the badge is not valid");
        assertTrue(b.check.isHuman(wallet1), "a claimed badge is not a human");
        assertTrue(b.badges.isNonceUsed(b.issuer, _nonce(HUMAN, nullifier)), "the nullifier's nonce is not spent");
        vm.cool(BADGES_BASE);
        vm.cool(address(b.check));
        uint256 g = gasleft();
        b.check.isHuman(wallet1);
        g -= gasleft();
        assertLt(g, b.check.SOURCE_GAS(), "the badge read does not fit HumanCheck's gas");
        console.log("HumanCheck.isHuman on the badge, cold (gas)", g);

        // 2. the same World ID on a second wallet: the same nonce, so its claim reverts
        _secondWalletRefused(b, nullifier);

        // 3. a badge of another type does not count
        address wallet3 = makeAddr("mandate-human-wallet-3");
        _claim(b, wallet3, OTHER_TYPE, uint256(keccak256("mandate-human-nullifier-3")));
        assertTrue(b.badges.hasValidCredential(wallet3, OTHER_TYPE), "the other badge is not valid");
        assertFalse(b.check.isHuman(wallet3), "a badge of another type is a human");

        // 4. expired: valid through expiresAt, no after it
        uint256 snap = vm.snapshotState();
        vm.warp(b.expiresAt);
        assertTrue(b.check.isHuman(wallet1), "the badge ended before its expiresAt");
        vm.warp(uint256(b.expiresAt) + 1);
        assertFalse(b.check.isHuman(wallet1), "an expired badge is a human");
        vm.revertToState(snap);

        // 5. revoked by the issuer
        address wallet4 = makeAddr("mandate-human-wallet-4");
        uint256 token4 = _claim(b, wallet4, HUMAN, uint256(keccak256("mandate-human-nullifier-4")));
        assertTrue(b.check.isHuman(wallet4), "the fourth wallet's badge is not a human");
        vm.prank(b.issuer);
        b.badges.revoke(token4);
        assertFalse(b.check.isHuman(wallet4), "a revoked badge is a human");

        // 6. renounced by its holder
        vm.prank(wallet1);
        b.badges.renounce(token1);
        assertFalse(b.check.isHuman(wallet1), "a renounced badge is a human");
    }

    function _secondWalletRefused(Badge memory b, uint256 nullifier) internal {
        address wallet2 = makeAddr("mandate-human-wallet-2");
        uint256 nonce = _nonce(HUMAN, nullifier);
        bytes memory sig = _sign(b, wallet2, HUMAN, nonce);
        vm.prank(wallet2);
        vm.expectRevert(abi.encodeWithSignature("CredentialSbt__NonceUsed(address,uint256)", b.issuer, nonce));
        b.badges.claim(b.issuer, wallet2, HUMAN, LEVEL, b.expiresAt, nonce, b.deadline, sig);
        assertFalse(b.check.isHuman(wallet2), "the second wallet is a human");
    }

    /// @dev The subject claims a voucher the issuer signed, its nonce derived from the nullifier.
    function _claim(Badge memory b, address subject, bytes32 credType, uint256 nullifier) internal returns (uint256) {
        uint256 nonce = _nonce(credType, nullifier);
        bytes memory sig = _sign(b, subject, credType, nonce);
        vm.prank(subject);
        return b.badges.claim(b.issuer, subject, credType, LEVEL, b.expiresAt, nonce, b.deadline, sig);
    }

    /// @dev voucherNonce(credType, nullifier) in the human package: keccak256(abi.encode(credType, nullifier)).
    function _nonce(bytes32 credType, uint256 nullifier) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(credType, nullifier)));
    }

    /// @dev The badge contract's admin, from the RoleGranted(DEFAULT_ADMIN_ROLE) its constructor logged.
    function _admin() internal view returns (address) {
        bytes32[] memory topics = new bytes32[](2);
        topics[0] = ROLE_GRANTED;
        topics[1] = bytes32(0);
        Vm.EthGetLogs[] memory logs =
            vm.eth_getLogs(BADGES_BASE_DEPLOY_BLOCK, BADGES_BASE_DEPLOY_BLOCK, BADGES_BASE, topics);
        require(logs.length == 1, "the deploy block does not name one admin");
        return address(uint160(uint256(logs[0].topics[2])));
    }

    function _sign(Badge memory b, address subject, bytes32 credType, uint256 nonce)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = b.badges.claimDigest(subject, credType, LEVEL, b.expiresAt, nonce, b.deadline);
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(b.issuerKey, digest);
        return abi.encodePacked(r, sg, v);
    }
}
