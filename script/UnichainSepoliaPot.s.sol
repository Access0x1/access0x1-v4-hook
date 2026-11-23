// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {StrategyRegistry} from "../src/helpers/StrategyRegistry.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";
import {UnichainSepoliaBase} from "./utils/UnichainSepoliaBase.sol";
import {SafeOwner} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";
import {TestBadges} from "./utils/TestBadges.sol";

interface ISafeFactoryCode {
    function proxyCreationCode() external pure returns (bytes memory);
}

/// The verified-human pot (src/helpers/HumanRebate.sol, plan 08 part R) on Unichain Sepolia (1301), the way script/MainnetKit.s.sol
/// puts it on the main networks: the estate Safe of script/utils/SafeOwner.sol (one address on every chain) sets its terms, and the
/// pot is named at 1,000 of 10,000 on both of a pool's lists (script/utils/PotLists.sol), so a tenth of what the lists pay goes to it.
/// A pool's lists are fixed when it opens, so the pot needs a pool of its own: it REPLACES the ETH/USDC pool of the record (the deployer
/// leaves that one first, every share it holds, and seeds the new one), on the same hook, the same coins and the same settings, with
/// tick spacing POT_SPACING (spacing 10 and 20 are the earlier pools' keys).
/// The pot pays only a World ID verified human (owner, 11-22), so the live stage names NO human check: neither World's Address Book
/// (World Chain only) nor the Access0x1 badge minted per World ID (CredentialSbt, deployed nowhere yet) exists on this chain, and
/// the pot names its check once. Until the Safe names a World ID check, the pot fills and pays nobody, as on the main networks.
///   pot()       SENDS 7 transactions (6 when the Safe is already there): the Safe, the pot, the deployer's exit from the record's
///               pool, the new pool with the pot on both lists, the seed's USDC approval, the seed, through the Safe setTerms (a tenth
///               of the lowest fee, 5 dollars a day per coin)
///   rehearse()  ON A FORK ONLY: a stranger swaps both ways through the pot and is paid nothing; COLLECT fills the pot; with no check
///               named the deployer is paid nothing either; then, on the fork only, a stand-in check (TestBadges listing the deployer)
///               is named in place of World ID: a stranger is still paid nothing from a full pot, the listed deployer is paid exactly
///               what rebateOf said; the Safe RETIREs the pot and receives nothing; the deployer exits the new pool
/// Run only through script/unichain-sepolia.sh (check pot, live pot). Nothing in this file holds a key or an address of the split.
contract UnichainSepoliaPot is UnichainSepoliaBase, SafeOwner {
    using PoolIdLibrary for PoolKey;

    int24 internal constant POT_SPACING = 40; // divides every width of settings(): 200, 2,000, and the offset 60 is at least it
    uint256 internal constant FEED_AGE = 2 days; // settings().maxAge: the testnet feeds' answers are hours old

    function potKey(address hook) public pure returns (PoolKey memory) {
        return PoolKey(
            Currency.wrap(address(0)), Currency.wrap(USDC), LPFeeLibrary.DYNAMIC_FEE_FLAG, POT_SPACING, IHooks(hook)
        );
    }

    /// @notice The estate Safe's address on this chain: the canonical factory's CREATE2 of the same singleton, setup and salt.
    function safeAddress(address owner) public pure returns (address) {
        address[] memory owners = new address[](1);
        owners[0] = owner;
        bytes memory setup = abi.encodeCall(
            ISafeSetup.setup, (owners, 1, address(0), "", SAFE_FALLBACK, address(0), 0, payable(address(0)))
        );
        bytes32 salt = keccak256(abi.encodePacked(keccak256(setup), SAFE_SALT));
        bytes memory code =
            abi.encodePacked(ISafeFactoryCode(address(SAFE_FACTORY)).proxyCreationCode(), uint256(uint160(SAFE_L2)));
        return vm.computeCreate2Address(salt, keccak256(code), address(SAFE_FACTORY));
    }

    /// @notice The lists with the pot: the split file's wallets at 9/10 of their weights, the pot last at 1,000.
    function potLists(address rebate) public view returns (Store.Lists memory l, uint16 shareBps) {
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), rebate);
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        l = Store.Lists(to, bps, to, bps);
        shareBps = uint16(share);
    }

    /// @dev What pot() reads before it sends anything.
    struct Plan {
        Mandate hook;
        PoolKey old;
        address safe;
        uint256 shares;
        uint256 min0;
        uint256 min1;
        uint112 cap0;
        uint112 cap1;
    }

    function pot() external returns (PoolId id, HumanRebate rebate, address safe) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        _checkSafeCode();
        Plan memory p;
        p.hook = Mandate(vm.envAddress("HOOK"));
        p.old = liveKey(address(p.hook));
        require(PoolId.unwrap(p.old.toId()) == vm.envBytes32("OLD_POOL"), "the record's pool is not this script's ETH/USDC key");
        p.safe = safeAddress(msg.sender);
        p.shares = p.hook.balanceOf(msg.sender, uint256(PoolId.unwrap(p.old.toId())));
        (p.min0, p.min1) = _exitMins(p.hook, p.old, p.shares);
        (p.cap0, p.cap1) = _caps();

        vm.startBroadcast();
        if (p.safe.code.length == 0) require(_safe() == p.safe, "the Safe landed elsewhere");
        rebate = new HumanRebate(p.hook, p.safe);
        if (p.shares != 0) p.hook.exit(p.old, p.shares, p.min0, p.min1, msg.sender, block.timestamp + 1 hours);
        id = _openAndSeed(p.hook, rebate);
        _viaSafe(
            p.safe,
            address(rebate),
            abi.encodeCall(HumanRebate.setTerms, (potKey(address(p.hook)), 1000, p.cap0, p.cap1))
        );
        vm.stopBroadcast();

        _readBack(p, id, rebate);
        safe = p.safe;
        console2.log("SAFE", safe);
        console2.log("POT", address(rebate));
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
    }

    /// @dev What leaving the old pool pays now, less one percent, read by doing it and undoing it (nothing is sent).
    function _exitMins(Mandate hook, PoolKey memory old, uint256 shares) internal returns (uint256, uint256) {
        if (shares == 0) return (0, 0);
        uint256 snap = vm.snapshotState();
        vm.prank(msg.sender);
        (uint256 out0, uint256 out1) = hook.exit(old, shares, 0, 0, msg.sender, block.timestamp + 1 hours);
        vm.revertToState(snap);
        return (out0 * 99 / 100, out1 * 99 / 100);
    }

    /// @dev 5 dollars' worth of each coin a day, at its Chainlink feed's answer now.
    function _caps() internal view returns (uint112 cap0, uint112 cap1) {
        cap0 = PotLists.dailyCap(address(0), address(ETH_USD), FEED_AGE);
        cap1 = PotLists.dailyCap(USDC, address(USDC_USD), FEED_AGE);
    }

    function _openAndSeed(Mandate hook, HumanRebate rebate) internal returns (PoolId id) {
        (Store.Lists memory lists, uint16 shareBps) = potLists(address(rebate));
        PoolKey memory k = potKey(address(hook));
        Store.Settings memory s =
            liveSettings(msg.sender, address(hook.sources()), vm.envAddress("REGISTRY"), shareBps);
        id = hook.openWith(k, s, WIDTH, lists);
        IERC20(USDC).approve(address(hook), LIVE_MAX1);
        hook.join{value: LIVE_MAX0}(k, LIVE_SHARES, LIVE_MAX0, LIVE_MAX1, msg.sender, block.timestamp + 1 hours);
    }

    function _readBack(Plan memory p, PoolId id, HumanRebate rebate) internal view {
        Mandate hook = p.hook;
        address safe = p.safe;
        _checkSafe(safe, ISafeNonce(safe).nonce()); // the deployer is the one owner, threshold 1
        require(address(rebate.hook()) == address(hook) && rebate.safe() == safe, "the pot's hook or Safe");
        require(address(rebate.human()) == address(0), "the pot names a human check: it must wait for World ID");
        require(!rebate.isHuman(msg.sender), "the pot counts someone as verified with no check named");
        (uint16 rate, uint112 c0, uint112 c1) = rebate.termsOf(id);
        require(rate == 1000 && c0 == p.cap0 && c1 == p.cap1, "the pot's terms");
        require(rebate.lowestFee(potKey(address(hook))) == 500, "the pool's lowest fee is not the base 0.05%");
        require(
            hook.balanceOf(msg.sender, uint256(PoolId.unwrap(id))) == LIVE_SHARES - LOCKED_SHARES, "shares readback"
        );
        Store.Settings memory got = hook.settingsOf(id);
        require(got.registry == vm.envAddress("REGISTRY") && got.feeCap == 10_000 && got.flow == 1, "settings readback");
        PotLists.check(hook.splitOf(id), vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), address(rebate));
        PotLists.check(hook.shareOf(id), vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), address(rebate));
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
        require(hook.balanceOf(msg.sender, uint256(PoolId.unwrap(p.old.toId()))) == 0, "the deployer still holds old-pool shares");
    }

    // ---------------------------------------------------------------- on a fork only

    uint256 internal constant STRANGER_IN = 0.0003 ether;
    uint256 internal constant HUMAN_IN = 0.0001 ether;

    /// @notice After pot() on a fork: the four things the owner asked to see, each a require.
    function rehearse() external {
        require(block.chainid == 1301 && vm.envBool("FORK"), "on a fork of Unichain Sepolia only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        HumanRebate rebate = HumanRebate(payable(vm.envAddress("POT")));
        address stranger = vm.envAddress("STRANGER");
        PoolKey memory k = potKey(address(hook));
        require(!rebate.isHuman(stranger) && !rebate.isHuman(msg.sender), "someone counts as verified with no check named");
        _strangerSwaps(rebate, k, stranger);
        _collect(hook, rebate, k, stranger);
        _nobodyBeforeWorldId(rebate, k);
        _standInCheck(rebate);
        _strangerWithFullPot(rebate, k, stranger);
        _humanSwap(rebate, k);
        _retire(rebate, k);
        _exitAll(hook, k);
        console2.log("REHEARSED: nobody paid before a World ID check, stranger paid nothing, listed human paid what rebateOf said, Safe received nothing, exit open");
    }

    /// @dev 1. a wallet with no badge swaps both ways through the pot: every swap goes through and pays nothing back
    function _strangerSwaps(HumanRebate rebate, PoolKey memory k, address stranger) internal {
        for (uint256 i; i < 3; ++i) {
            vm.startBroadcast(stranger);
            (uint256 out, uint256 back) =
                rebate.swap{value: STRANGER_IN}(k, true, STRANGER_IN, 1, block.timestamp + 1 hours);
            require(out != 0 && back == 0, "a stranger's ETH swap");
            IERC20(USDC).approve(address(rebate), out);
            (uint256 out2, uint256 back2) = rebate.swap(k, false, out, 1, block.timestamp + 1 hours);
            vm.stopBroadcast();
            require(out2 != 0 && back2 == 0, "a stranger's USDC swap");
        }
    }

    /// @dev 2. SETTLE UP (anyone) takes the swaps' fees out of the range and credits the share list; COLLECT (anyone) brings the
    ///      pot's part into the pot's ledger for this pool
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

    /// @dev 2a. with coins in the pot and no check named, the deployer swaps too and is paid nothing: no one is paid before World ID
    function _nobodyBeforeWorldId(HumanRebate rebate, PoolKey memory k) internal {
        require(rebate.rebateOf(k, true, HUMAN_IN, msg.sender) == 0, "rebateOf promises a payment with no check named");
        (uint128 h0, uint128 h1) = rebate.potOf(k.toId());
        vm.startBroadcast(msg.sender);
        (uint256 out, uint256 back) = rebate.swap{value: HUMAN_IN}(k, true, HUMAN_IN, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        (uint128 a0, uint128 a1) = rebate.potOf(k.toId());
        require(out != 0 && back == 0 && a0 == h0 && a1 == h1, "the pot paid before a World ID check was named");
    }

    /// @dev FORK ONLY: a stand-in for the World ID check (TestBadges listing the deployer), named through the Safe, so the payout
    ///      itself is proven. The live stage never sends this.
    function _standInCheck(HumanRebate rebate) internal {
        vm.startBroadcast(msg.sender);
        TestBadges badges = new TestBadges(msg.sender);
        badges.list(msg.sender, true);
        HumanCheck check = new HumanCheck(address(0), address(badges), badges.HUMAN());
        _viaSafe(rebate.safe(), address(rebate), abi.encodeCall(HumanRebate.setHuman, (IHuman(address(check)))));
        vm.stopBroadcast();
        require(rebate.isHuman(msg.sender), "the stand-in check does not count the deployer");
    }

    /// @dev 2b. with coins in the pot, enough that a listed human would be paid on this very swap, a stranger still gets nothing back,
    ///      the swap goes through, and the pot is untouched
    function _strangerWithFullPot(HumanRebate rebate, PoolKey memory k, address stranger) internal {
        require(rebate.rebateOf(k, true, STRANGER_IN, msg.sender) != 0, "the pot could pay nobody: the stranger check would prove nothing");
        (uint128 h0, uint128 h1) = rebate.potOf(k.toId());
        vm.startBroadcast(stranger);
        (uint256 out, uint256 back) = rebate.swap{value: STRANGER_IN}(k, true, STRANGER_IN, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        (uint128 a0, uint128 a1) = rebate.potOf(k.toId());
        require(out != 0 && back == 0 && a0 == h0 && a1 == h1, "a stranger was paid from a full pot");
    }

    /// @dev 3. the deployer, on the fork's stand-in list, swaps and is paid back exactly what rebateOf said, in the coin spent
    function _humanSwap(HumanRebate rebate, PoolKey memory k) internal {
        uint256 said = rebate.rebateOf(k, true, HUMAN_IN, msg.sender);
        require(said != 0, "rebateOf promises a listed human nothing");
        vm.startBroadcast(msg.sender);
        (uint256 out, uint256 back) = rebate.swap{value: HUMAN_IN}(k, true, HUMAN_IN, 1, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(out != 0 && back == said, "the listed human was not paid what rebateOf said");
        console2.log("REBATE_PAID_WEI", back);
    }

    /// @dev 4. the Safe RETIREs the pot: everything it holds goes to the pool's providers, the Safe receives nothing
    function _retire(HumanRebate rebate, PoolKey memory k) internal {
        address safe = rebate.safe();
        uint256 safe0 = safe.balance;
        uint256 safe1 = IERC20(USDC).balanceOf(safe);
        (uint128 h0, uint128 h1) = rebate.potOf(k.toId());
        require(h1 != 0, "the pot held no USDC to retire");
        uint256 pot0 = address(rebate).balance;
        uint256 pot1 = IERC20(USDC).balanceOf(address(rebate));
        vm.startBroadcast(msg.sender);
        _viaSafe(safe, address(rebate), abi.encodeCall(HumanRebate.retire, (k)));
        vm.stopBroadcast();
        (uint128 a0, uint128 a1) = rebate.potOf(k.toId());
        require(a0 == 0 && a1 == 0, "RETIRE left the pot's ledger");
        require(
            address(rebate).balance == pot0 - h0 && IERC20(USDC).balanceOf(address(rebate)) == pot1 - h1,
            "RETIRE moved other than what the pot held"
        );
        require(safe.balance == safe0 && IERC20(USDC).balanceOf(safe) == safe1, "the Safe received coins");
    }

    /// @dev 5. the exit stays open: the deployer leaves the new pool with every share
    function _exitAll(Mandate hook, PoolKey memory k) internal {
        uint256 id = uint256(PoolId.unwrap(k.toId()));
        uint256 shares = hook.balanceOf(msg.sender, id);
        vm.startBroadcast(msg.sender);
        (uint256 out0, uint256 out1) = hook.exit(k, shares, 0, 0, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(out0 != 0 && out1 != 0 && hook.balanceOf(msg.sender, id) == 0, "the exit");
    }
}

interface ISafeSetup {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;
}

interface ISafeNonce {
    function nonce() external view returns (uint256);
}
