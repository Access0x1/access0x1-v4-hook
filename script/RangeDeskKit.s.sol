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
import {ChainlinkSource} from "../src/price/ChainlinkSource.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {RangeDesk, IArrakisExecutorSource} from "../src/helpers/RangeDesk.sol";
import {MainnetKit} from "./MainnetKit.s.sol";
import {PotLists} from "./utils/PotLists.sol";
import {KitPool} from "./utils/KitPool.sol";

/// Typed reads the kit makes of the two partners, before anything is sent.
interface ITypeAndVersion {
    function typeAndVersion() external view returns (string memory);
}

/// RangeDesk on any network where Uniswap v4 and Chainlink both run (owner 2026-11-30: "Arrakis chooses ... any chain that uniswap
/// and chainlink do same for"), one network at a time: Ethereum first, then Base. Two stages, each one run:
///   desk()      ONE creation through CreateX's CREATE3 at the "RangeDesk" salt, so the desk has one address on every network
///               (script/utils/OneAddress.sol): opener = the deployer, Arrakis = its manager on this network (whose live
///               universalExecutor() chooses), forwarder = Chainlink CRE's KeystoneForwarder on this network, the one workflow =
///               its owner and name (mandate-range-chooser), payee = the estate Safe. Every immutable is read back.
///   deskPool()  the desk opens a Mandate ETH/USDC pool on a FREE spacing (the network's live pool keeps spacing 10 and its curator),
///               every switch on as the kit's pool, with the SAME lists as the live pool (each owner at 9/10 of its weight, the pot
///               at 1,000 of 10,000); the deployer makes the first deposit in the same run (never an open and empty pool); then,
///               through the Safe, the pot's World ID terms for the pool. What the curator's fee leaves at the desk after the list
///               goes to the Safe by forward(key), which anyone may call.
/// A network with neither door (no Arrakis manager and no CRE write forwarder: Unichain and Robinhood Chain today) is refused: a
/// desk there could choose nothing, and the hook already re-centres by itself when the price leaves the range.
/// Run only through script/range-desk.sh. Nothing in this file holds a key or an address of the split.
contract RangeDeskKit is MainnetKit {
    using PoolIdLibrary for PoolKey;

    /// The 10 name bytes Chainlink's forwarder writes for the workflow "mandate-range-chooser": the ASCII of the first 10 hex
    /// characters of sha256(name). The rule was read off the simulator: "mandate-range-chooser-local-simulation" hashes to
    /// ff1f972d3a, exactly what the CLI wrote into the report's metadata on 2026-11-30 (test/RangeDesk.t.sol holds that report).
    ///   printf '%s' mandate-range-chooser | shasum -a 256 | cut -c1-10   →   f128ba169d
    bytes10 internal constant WORKFLOW_NAME = "f128ba169d";
    /// The owner the CRE CLI derives from the estate's CRE login (`cre whoami`, 2026-11-30); only that account deploys under it.
    address internal constant WORKFLOW_OWNER = 0x8b01FfB8ACC9718Ed2af790aD41DbD0dc1975682;
    /// Arrakis's ArrakisStandardManager, one address on Ethereum and Base (Arrakis's deployments, read on chain 2026-11-30).
    address internal constant ARRAKIS_MANAGER = 0x2e6E879648293e939aA68bA4c6c129A1Be733bDA;
    /// The spacing the desk's pool takes when the wrapper names none: the network's live pool holds spacing 10.
    int24 internal constant DESK_SPACING = 20;

    /// Chainlink CRE's KeystoneForwarder for production writes, per network (Chainlink's CRE supported-networks page, read
    /// 2026-11-30; script/range-desk.sh check reads its typeAndVersion on chain). Zero: CRE does not write there.
    function forwarderOf(uint256 chainId) public pure returns (address) {
        if (chainId == 1) return 0x0b93082D9b3C7C97fAcd250082899BAcf3af3885;
        if (chainId == 8453) return 0xF8344CFd5c43616a4366C34E3EEE75af79a74482;
        return address(0);
    }

    /// Arrakis's manager per network. Zero: Arrakis does not run there.
    function arrakisOf(uint256 chainId) public pure returns (address) {
        if (chainId == 1 || chainId == 8453) return ARRAKIS_MANAGER;
        return address(0);
    }

    /// The desk's constructor arguments on this network.
    function deskArgs(address hook) public view returns (bytes memory) {
        return abi.encode(
            hook,
            DEPLOYER,
            arrakisOf(block.chainid),
            forwarderOf(block.chainid),
            WORKFLOW_OWNER,
            WORKFLOW_NAME,
            safeAddress(DEPLOYER)
        );
    }

    /// The desk pool's key: the kit's coins and changing fee on DESK_SPACING (or the wrapper's KIT_SPACING).
    function deskKey(address hook) public view returns (PoolKey memory) {
        Net memory n = net();
        int24 sp = int24(vm.envOr("KIT_SPACING", int256(DESK_SPACING)));
        return PoolKey(Currency.wrap(n.coin0), Currency.wrap(n.coin1), LPFeeLibrary.DYNAMIC_FEE_FLAG, sp, IHooks(hook));
    }

    /// Sends nothing: refuses a network where the desk could choose nothing, reads both partners, prints where the desk lands.
    function checkDoors() public view returns (address desk) {
        Net memory n = net();
        require(address(n.manager).code.length != 0, "no Uniswap v4 PoolManager here");
        address fwd = forwarderOf(block.chainid);
        address arr = arrakisOf(block.chainid);
        require(
            fwd != address(0) || arr != address(0),
            "neither Arrakis nor a CRE write forwarder runs here: a desk chooses nothing"
        );
        if (fwd != address(0)) {
            require(fwd.code.length != 0, "no code at the CRE forwarder");
            string memory tv = ITypeAndVersion(fwd).typeAndVersion();
            require(_startsWith(tv, "KeystoneForwarder"), "the CRE forwarder is not a KeystoneForwarder");
            console2.log("CRE_FORWARDER", fwd, tv);
        }
        if (arr != address(0)) {
            address exec = IArrakisExecutorSource(arr).universalExecutor();
            require(exec != address(0), "Arrakis's manager names no executor");
            console2.log("ARRAKIS_EXECUTOR", exec);
        }
        desk = addressOf("RangeDesk");
        console2.log("RANGE_DESK", desk);
    }

    /// @notice Stage 1: the desk, one creation, read back. Returns the manifest ("RangeDesk:address:arguments;") that
    ///         script/utils/explorer_verify.py reads from the broadcast record to verify it.
    function desk() external returns (string memory manifest_) {
        Net memory n = net();
        require(msg.sender == DEPLOYER, "the deployer sends the kit");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        require(address(hook) == HOOK, "HOOK is not Mandate's one address");
        require(address(hook.poolManager()) == address(n.manager), "HOOK is not on this network's PoolManager");
        _checkSafeCode();
        address safe = safeAddress(DEPLOYER);
        require(safe.code.length != 0, "the estate Safe holds no code here");
        checkDoors();
        vm.startBroadcast();
        RangeDesk d = RangeDesk(_deployOne("RangeDesk", type(RangeDesk).creationCode, deskArgs(address(hook))));
        vm.stopBroadcast();
        checkDesk(d, hook);
        console2.log("DESK", address(d));
        manifest_ = manifest;
    }

    /// The read-back of every immutable.
    function checkDesk(RangeDesk d, Mandate hook) public view {
        require(address(d).code.length != 0, "no code at the desk");
        require(address(d.hook()) == address(hook), "desk: hook");
        require(d.opener() == DEPLOYER, "desk: opener");
        require(address(d.arrakis()) == arrakisOf(block.chainid), "desk: Arrakis");
        require(d.forwarder() == forwarderOf(block.chainid), "desk: forwarder");
        require(d.workflowOwner() == WORKFLOW_OWNER && d.workflowName() == WORKFLOW_NAME, "desk: workflow");
        require(d.payee() == safeAddress(DEPLOYER), "desk: payee");
        if (address(d.arrakis()) != address(0)) {
            require(
                d.isChooser(IArrakisExecutorSource(address(d.arrakis())).universalExecutor()),
                "desk: Arrakis's executor"
            );
        }
        require(!d.isChooser(DEPLOYER) && !d.isChooser(address(0)), "desk: someone else chooses");
    }

    /// @notice Stage 2: the desk's pool, its first deposit, the pot's terms. SEED1, SPLIT_TO, SPLIT_BPS, SHARE_BPS and POT come
    ///         from the wrapper (the split from the private file), as for the kit's pool.
    function deskPool() external returns (PoolId id) {
        Net memory n = net();
        require(msg.sender == DEPLOYER, "the deployer sends the kit");
        require(n.coin0 == address(0), "the desk pool's coin0 is the native coin");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        RangeDesk d = RangeDesk(addressOf("RangeDesk"));
        checkDesk(d, hook);
        address safe = ChainlinkSource(address(hook.sources())).owner();
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        _checkPot(pot, hook, safe);
        PoolKey memory k = deskKey(address(hook));
        id = _openAndSeed(n, hook, d, k, address(pot));
        _potTerms(n, k, pot, safe);
        console2.log("SPACING", int256(k.tickSpacing));
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
    }

    /// The desk opens the pool with the lists, and the deployer's first deposit, in one broadcast; then both read back.
    function _openAndSeed(Net memory n, Mandate hook, RangeDesk d, PoolKey memory k, address pot)
        internal
        returns (PoolId id)
    {
        (Store.Lists memory l, uint16 shareBps) = lists();
        Store.Settings memory s = poolSettings(address(d), address(hook.sources()), shareBps);
        KitPool.checkKey(k, s);
        KitPool.checkFree(hook, k, s, WIDTH, _spacings());
        (uint160 sqrtP, KitPool.Plan memory p) = _plan(hook, k);
        vm.startBroadcast();
        id = d.open(k, s, WIDTH, l);
        IERC20(n.coin1).approve(address(hook), p.max1);
        (uint256 paid0, uint256 paid1) =
            hook.join{value: p.max0}(k, p.shares, p.max0, p.max1, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        KitPool.checkSeeded(hook, k, s, sqrtP, p, msg.sender);
        _checkDeskPool(hook, id, d, s.source, shareBps, pot);
        _logPlan(p);
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
    }

    /// Sends nothing: the first deposit deskPool() would make now, so the wrapper can check the deployer's coins first.
    function deskSeed() external view {
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        (, KitPool.Plan memory p) = _plan(hook, deskKey(address(hook)));
        _logPlan(p);
    }

    function _checkDeskPool(Mandate hook, PoolId id, RangeDesk d, address source, uint16 shareBps, address pot)
        internal
        view
    {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.source == source && got.curator == address(d) && got.feeBase == FEE_BASE && got.feeCap == 10_000
                && got.flow == 1 && got.receipts == 1 && got.standing == 1 && got.shareBps == shareBps
                && got.maxAge == MAX_AGE && got.registry == address(0),
            "settings readback"
        );
        address[] memory owners = vm.envAddress("SPLIT_TO", ",");
        uint256[] memory fileBps = vm.envUint("SPLIT_BPS", ",");
        PotLists.check(hook.splitOf(id), owners, fileBps, pot);
        PotLists.check(hook.shareOf(id), owners, fileBps, pot);
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    function _startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory b = bytes(prefix);
        if (a.length < b.length) return false;
        for (uint256 i; i < b.length; ++i) {
            if (a[i] != b[i]) return false;
        }
        return true;
    }
}
