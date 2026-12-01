// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IERC20 as OzIERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources, IReferencePrice} from "../src/interfaces/IReferencePrice.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {StockLens} from "../src/helpers/StockLens.sol";
import {StockShelf} from "../src/helpers/StockShelf.sol";
import {AgentFloat} from "../src/helpers/AgentFloat.sol";
import {StockLend} from "../src/helpers/StockLend.sol";
import {LenderPot} from "../src/helpers/LenderPot.sol";
import {StockStarter} from "../src/helpers/StockStarter.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";
import {KitPool} from "./utils/KitPool.sol";
import {OneAddress} from "./utils/OneAddress.sol";
import {MirrorFeed} from "./utils/MirrorFeed.sol";
import {TestBadges} from "./utils/TestBadges.sol";

/// Mandate's whole kit on the two TEST networks, so every button is pressed end to end in Chrome before anything goes to a main
/// network (owner, 2026-11-30: testnet first; docs/TESTNET-E2E.md, gates E1 and E2):
///   Ethereum Sepolia (11155111)          the dollar side: USDG (Paxos), USDC and EURC (Circle), DAI, and native ETH, every one
///                                        priced by its real Chainlink feed on Sepolia
///   Robinhood Chain testnet (46630)      the stock side: USDG (Paxos), TSLA (Robinhood's faucet stock) and native ETH. Chainlink
///                                        has no feeds there, so each is priced by a MirrorFeed whose keeper copies the answer of
///                                        Chainlink's feed on Robinhood Chain main network (4663); its description says so
/// The SAME contracts as the main networks, the same hook bytes at the same one address (CreateX's CREATE3 from the same
/// deployer and salt), the same gate, door, pot, tip jar, lens, shelf, float, StockLend, LenderPot and StockStarter. What differs
/// here, all stated:
///   - WAIT is 10 minutes (one hour on main networks), so a listed coin counts the same afternoon;
///   - the human check reads TestBadges, a hand-kept list of testers (World ID has no verifier on these chains);
///   - every pool is StockStarter's shape (0.30% base, spacing 60), so `start` and StockLend see the same keys;
///   - on 46630 the feeds are mirrors (above); the tip jar only donates on both (no VRF subscription is funded).
///   kit()     stage 1: the Safe, the hook, the door, the gate, the helpers, the coins through the Safe, the human check, StockLend
///             and its LenderPot, StockStarter
///   pools()   stage 2, WAIT later: each coin's Mandate pool against USDG, opened and given its first deposit in one run from the
///             deployer's own faucet coins (SEED_<COIN> raw USDG units; 0 skips that pool), then through the Safe the pot's terms
///   routes()  stage 3: through the Safe, each coin's pinned route to USDG through its own Mandate pool (a route's pools must be
///             open, so this follows the pools); counts WAIT later, then lendWith and StockStarter work for that coin
///   push()    46630 only: the keeper copies each mirror's 4663 answer (MIRROR_<COIN>, read by the wrapper from 4663)
///   relend()  a live kit's StockLend and LenderPot made again from this commit's code (the review fixes of 2026-12-01)
/// Run only through script/testnet.sh. Nothing in this file holds a key or an address of the split.
contract TestnetKit is SafeOwner, OneAddress {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant MASK = 0x28C8;
    uint256 internal constant WAIT = 10 minutes;
    uint256 internal constant WINDOW = 1 hours;
    uint256 internal constant JUMP_BPS = 2500;
    uint256 internal constant BAND_BPS = 200;
    int24 internal constant SPACING = 60; // StockStarter's
    int24 internal constant WIDTH = 1200;
    uint32 internal constant AGE = 90_000; // a day's heartbeat and an hour
    /// 46630: the testnet-only key that copies Chainlink 4663's rounds into the mirrors every minute (fleet scripts/mirror-keeper, its
    /// private key only in Parameter Store /mandate/testnet/mirror_keeper_pk; owner 11-30: "it should always automatically. thats how
    /// mainnet will be"). It can push a mirror's price and nothing else.
    address internal constant MIRROR_KEEPER = 0x99e86cEE28dbDB448BbE82a5aCFD2a7BE54B497d;

    // StockLend: the numbers of docs/STOCK-LEND.md, unchanged
    uint256 internal constant OPEN_BPS = 6000;
    uint256 internal constant LIQ_BPS = 8000;
    uint256 internal constant BONUS_BPS = 500;
    uint256 internal constant BASE_RATE_BPS = 200;
    uint256 internal constant SLOPE_BPS = 1800;
    uint256 internal constant FEE_BPS = 1000;

    struct Coin {
        string name;
        address token; // address(0): native ETH
        address feed; // Sepolia: Chainlink's; 46630: the 4663 feed the mirror copies
        string feedDesc; // the feed's description(), checked before it is listed (Sepolia)
    }

    // ---------------------------------------------------------------- the two networks

    function manager() public view returns (IPoolManager) {
        if (block.chainid == 11155111) return IPoolManager(0xE03A1074c86CFeDd5C142C4F04F1a1536e203543);
        if (block.chainid == 46630) return IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
        revert("Ethereum Sepolia or Robinhood Chain testnet only");
    }

    function usdg() public view returns (address) {
        if (block.chainid == 11155111) return 0xfBb2A78CceEb415b00300925e464C3E44E6e06b0;
        if (block.chainid == 46630) return 0x7E955252E15c84f5768B83c41a71F9eba181802F;
        revert("Ethereum Sepolia or Robinhood Chain testnet only");
    }

    /// USDG first, then the coins that get a pool against it. Every address read on its chain 2026-11-30 (docs/TESTNET-E2E.md).
    function coins() public view returns (Coin[] memory c) {
        if (block.chainid == 11155111) {
            c = new Coin[](5);
            c[0] = Coin("USDG", 0xfBb2A78CceEb415b00300925e464C3E44E6e06b0, 0x90E422f6B8cB0bD178C0F84764ad790715cbc2aa, "USDG / USD");
            c[1] = Coin("USDC", 0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238, 0xA2F78ab2355fe2f984D808B5CeE7FD0A93D5270E, "USDC / USD");
            c[2] = Coin("EURC", 0x08210F9170F89Ab7658F0B5E3fF39b0E03C594D4, 0x1a81afB8146aeFfCFc5E50e8479e826E7D55b910, "EUR / USD");
            c[3] = Coin("DAI", 0xFF34B3d4Aee8ddCd6F9AFFFB6Fe49bD371b8a357, 0x14866185B1962B63C3Ea9E03Bc1da838bab34C19, "DAI / USD");
            c[4] = Coin("ETH", address(0), 0x694AA1769357215DE4FAC081bf1f309aDC325306, "ETH / USD");
            return c;
        }
        if (block.chainid == 46630) {
            c = new Coin[](3);
            c[0] = Coin("USDG", 0x7E955252E15c84f5768B83c41a71F9eba181802F, 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2, "USDG / USD");
            c[1] = Coin("TSLA", 0xC9f9c86933092BbbfFF3CCb4b105A4A94bf3Bd4E, 0x4A1166a659A55625345e9515b32adECea5547C38, "Robinhood TSLA / USD");
            c[2] = Coin("ETH", address(0), 0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9, "ETH / USD");
            return c;
        }
        revert("Ethereum Sepolia or Robinhood Chain testnet only");
    }

    function _checkChain() internal view {
        require(address(manager()).code.length != 0, "PoolManager missing");
        checkCreateX();
        _checkSafeCode();
        Coin[] memory c = coins();
        require(IERC20(c[0].token).decimals() == 6, "USDG's decimals");
        for (uint256 i; i < c.length; ++i) {
            if (c[i].token != address(0)) require(c[i].token.code.length != 0, string.concat(c[i].name, " holds no code"));
            if (block.chainid == 11155111) {
                (bool ok, bytes memory d) = c[i].feed.staticcall(abi.encodeWithSignature("description()"));
                require(ok && keccak256(abi.decode(d, (bytes))) == keccak256(bytes(c[i].feedDesc)), string.concat(c[i].name, "'s feed"));
            }
        }
    }

    // ================================================================ stage 1: the kit

    // what kit() deployed, kept in storage so each step stays inside the stack
    struct Kit {
        address safe;
        Mandate hook;
        StockDoor door;
        StockGate gate;
        MandateStats stats;
        HumanRebate pot;
        TipJar tipJar;
        StockLens lens;
        StockShelf shelf;
        AgentFloat float_;
        TestBadges badges;
        HumanCheck human;
        StockLend lend;
        LenderPot lenderPot;
        StockStarter starter;
    }

    Kit internal k_;
    address[] internal feeds_;

    /// `manifest_` names every contract created through CreateX, with its address and arguments (script/utils/explorer_verify.py
    /// reads it from the broadcast record); the plain creations of the same run are read from the record's transactions.
    function kit() external returns (address safe, string memory manifest_) {
        require(msg.sender == DEPLOYER, "the sender is not the deployer every one address belongs to");
        _checkChain();
        Coin[] memory c = coins();
        vm.startBroadcast();
        uint256 safeCalls;
        (k_.safe, safeCalls) = _estateSafe();
        feeds_ = _feeds(c);
        (k_.hook, k_.door, k_.gate) = _circle(k_.safe);
        for (uint256 i; i < c.length; ++i) {
            _viaSafe(
                k_.safe, address(k_.gate), abi.encodeCall(StockGate.addCoin, (Currency.wrap(c[i].token), IChainlinkFeed(feeds_[i]), 0))
            );
        }
        _helpers();
        _lending(c[0].token);
        vm.stopBroadcast();
        _readBack(c, safeCalls);
        _logKit(c);
        safe = k_.safe;
        manifest_ = manifest;
    }

    function _helpers() internal {
        Mandate hook = k_.hook;
        k_.stats = MandateStats(_deployOne("MandateStats", type(MandateStats).creationCode, abi.encode(hook)));
        k_.pot = HumanRebate(payable(_deployOne("HumanRebate", type(HumanRebate).creationCode, abi.encode(hook, k_.safe))));
        k_.tipJar = TipJar(
            payable(
                _deployOne(
                    "TipJar",
                    type(TipJar).creationCode,
                    abi.encode(hook, k_.safe, IVRFCoordinatorV2Plus(address(0)), bytes32(0), uint16(0), new Currency[](0))
                )
            )
        );
        k_.lens = StockLens(_deployOne("StockLens", type(StockLens).creationCode, abi.encode(k_.gate)));
        k_.shelf = StockShelf(_deployOne("StockShelf", type(StockShelf).creationCode, abi.encode(hook)));
        k_.float_ = AgentFloat(_deployOne("AgentFloat", type(AgentFloat).creationCode, abi.encode(k_.gate)));
    }

    /// The testers' human check (stated above), then StockLend and the LenderPot it pays, in a row, then StockStarter.
    function _lending(address usdg_) internal {
        k_.badges = new TestBadges(DEPLOYER);
        k_.human = new HumanCheck(address(0), address(k_.badges), k_.badges.HUMAN());
        (k_.lend, k_.lenderPot) = _lendPair(k_.gate, usdg_, k_.human);
        (Store.Lists memory l, uint16 shareBps) = lists(address(k_.pot));
        k_.starter = new StockStarter(k_.hook, k_.gate, Currency.wrap(usdg_), shareBps, l.splitTo, l.splitBps);
    }

    /// StockLend with the numbers of docs/STOCK-LEND.md, then the LenderPot it pays, created next so StockLend can name it: the one
    /// way both the kit and `relend` make the pair.
    function _lendPair(StockGate gate, address usdg_, HumanCheck human) internal returns (StockLend lend, LenderPot lenderPot) {
        address potAt = vm.computeCreateAddress(DEPLOYER, vm.getNonce(DEPLOYER) + 1);
        lend = new StockLend(
            gate, Currency.wrap(usdg_), OPEN_BPS, LIQ_BPS, BONUS_BPS, BASE_RATE_BPS, SLOPE_BPS, AGE + 1 hours, FEE_BPS, potAt
        );
        lenderPot = new LenderPot(OzIERC20(address(lend)), IHuman(address(human)), _owners(), _ownerBps());
    }

    /// On a network whose kit is live: a new StockLend and its LenderPot, made as the kit makes them, on the kit's gate and human
    /// check. Sent after the review fixes of 2026-12-01 (StockLend's under-water close writes the bad debt off; LenderPot's stream
    /// ends at the amount-weighted mean), so the testnets run the code that goes to the main networks. Nothing else changes and the
    /// Safe signs nothing: the old pair stays on chain, owned by nobody, and whatever is in it is taken back by its own lenders; the
    /// record and the Lend page name the new pair.
    function relend() external {
        require(msg.sender == DEPLOYER, "the sender is not the deployer");
        _checkChain();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        StockGate gate = StockGate(address(hook.sources()));
        HumanCheck human = HumanCheck(vm.envAddress("HUMAN"));
        require(address(gate).code.length != 0 && address(human).code.length != 0, "the kit's gate or human check is missing");
        require(gate.owner() == vm.envAddress("SAFE"), "the gate is not the kit's");
        vm.startBroadcast();
        (StockLend lend, LenderPot lenderPot) = _lendPair(gate, usdg(), human);
        vm.stopBroadcast();
        require(lend.feeTo() == address(lenderPot) && address(lenderPot.vault()) == address(lend), "StockLend and its pot");
        require(address(lend.gate()) == address(gate) && Currency.unwrap(lend.usdg()) == usdg(), "StockLend's gate or USDG");
        require(address(lenderPot.human()) == address(human), "the pot's human check");
        console2.log("STOCKLEND", address(lend));
        console2.log("LENDERPOT", address(lenderPot));
    }

    function _readBack(Coin[] memory c, uint256 safeCalls) internal view {
        Kit memory k = k_;
        require(uint160(address(k.hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(k.hook.poolManager()) == address(manager()) && address(k.hook.sources()) == address(k.gate), "the hook");
        require(address(k.door.hook()) == address(k.hook) && address(k.gate.hook()) == address(k.hook), "the circle");
        require(address(k.gate.door()) == address(k.door) && k.gate.owner() == k.safe && k.gate.wait() == WAIT, "the gate");
        _checkSafe(k.safe, safeCalls + c.length);
        for (uint256 i; i < c.length; ++i) {
            (IChainlinkFeed f,,,, uint40 activeAt,) = k.gate.coins(Currency.wrap(c[i].token));
            require(address(f) == feeds_[i] && activeAt == block.timestamp + WAIT, string.concat(c[i].name, "'s entry"));
        }
        require(address(k.stats.mandate()) == address(k.hook), "stats");
        require(address(k.pot.hook()) == address(k.hook) && k.pot.safe() == k.safe, "the pot");
        require(address(k.tipJar.hook()) == address(k.hook) && address(k.tipJar.coordinator()) == address(0), "the tip jar");
        require(address(k.lens.gate()) == address(k.gate) && address(k.shelf.hook()) == address(k.hook), "lens and shelf");
        require(address(k.float_.gate()) == address(k.gate), "the float");
        require(k.lend.feeTo() == address(k.lenderPot) && address(k.lenderPot.vault()) == address(k.lend), "StockLend and its pot");
        require(address(k.lenderPot.human()) == address(k.human) && k.human.badges() == address(k.badges), "the human check");
        require(address(k.starter.hook()) == address(k.hook) && address(k.starter.gate()) == address(k.gate), "the starter");
    }

    function _logKit(Coin[] memory c) internal view {
        Kit memory k = k_;
        console2.log("SAFE", k.safe);
        console2.log("HOOK", address(k.hook));
        console2.log("DOOR", address(k.door));
        console2.log("GATE", address(k.gate));
        console2.log("STATS", address(k.stats));
        console2.log("POT", address(k.pot));
        console2.log("TIPJAR", address(k.tipJar));
        console2.log("LENS", address(k.lens));
        console2.log("SHELF", address(k.shelf));
        console2.log("FLOAT", address(k.float_));
        console2.log("BADGES", address(k.badges));
        console2.log("HUMAN", address(k.human));
        console2.log("STOCKLEND", address(k.lend));
        console2.log("LENDERPOT", address(k.lenderPot));
        console2.log("STARTER", address(k.starter));
        for (uint256 i; i < c.length; ++i) {
            console2.log(string.concat("FEED_", c[i].name), feeds_[i]);
        }
    }

    /// Sepolia: Chainlink's feeds as they are. 46630: one MirrorFeed per coin, its first round the 4663 feed's latest (MIRROR_<COIN>,
    /// MIRROR_<COIN>_AT), kept fresh from then on by MIRROR_KEEPER.
    function _feeds(Coin[] memory c) internal returns (address[] memory feeds) {
        feeds = new address[](c.length);
        for (uint256 i; i < c.length; ++i) {
            if (block.chainid == 11155111) {
                feeds[i] = c[i].feed;
            } else {
                int256 first = vm.envInt(string.concat("MIRROR_", c[i].name));
                feeds[i] = address(_mirror(c[i], first));
            }
        }
    }

    function _circle(address safe) internal returns (Mandate hook, StockDoor door, StockGate gate) {
        address predicted = addressOf("StockGate");
        hook = Mandate(_deployOne("Mandate", type(Mandate).creationCode, abi.encode(manager(), ISources(predicted))));
        require(address(hook) == HOOK, "the hook is not at its one address");
        door = StockDoor(_deployOne("StockDoor", type(StockDoor).creationCode, abi.encode(hook)));
        gate = StockGate(
            _deployOne("StockGate", type(StockGate).creationCode, abi.encode(safe, WAIT, door, WINDOW, JUMP_BPS, BAND_BPS))
        );
        require(address(gate) == predicted, "StockGate is not where the hook looks");
    }

    function _owners() internal view returns (address[] memory o) {
        o = new address[](2);
        o[0] = vm.envAddress("OWNER_A");
        o[1] = vm.envAddress("OWNER_B");
    }

    function _ownerBps() internal pure returns (uint16[] memory b) {
        b = new uint16[](2);
        b[0] = 4500;
        b[1] = 4500;
    }

    /// The swap-fee share's lists, as the main networks': the split from the environment, then the pot at 1,000 of 10,000.
    function lists(address pot) public view returns (Store.Lists memory l, uint16 shareBps) {
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), pot);
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        l = Store.Lists(to, bps, to, bps);
        shareBps = uint16(share);
    }

    // ================================================================ stage 2: the pools

    function keyOf(address coin, address hook) public view returns (PoolKey memory k) {
        address u = usdg();
        (address c0, address c1) = coin < u ? (coin, u) : (u, coin);
        k = PoolKey(Currency.wrap(c0), Currency.wrap(c1), LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(hook));
    }

    /// StockStarter's pool shape (src/helpers/StockStarter.sol), with the deployer as the first pools' curator.
    function settings(address curator, address source, uint16 shareBps) public pure returns (Store.Settings memory s) {
        s.curator = curator;
        s.feeCapBps = 2000;
        s.vestPeriod = 1 days;
        s.maxAge = AGE;
        s.source = source;
        s.widthMin = 600;
        s.widthMax = 6000;
        s.offsetMax = 120;
        s.capacity = 1e30;
        s.feeBase = 3000;
        s.feeCap = 10_000;
        s.gapSlope = 10;
        s.moveSlope = 20;
        s.flow = 1;
        s.receipts = 1;
        s.standing = 1;
        s.shareBps = shareBps;
    }

    // stage 2's context, in storage so the loop stays inside the stack
    Mandate internal pHook_;
    HumanRebate internal pPot_;
    address internal pGate_;
    address internal pSafe_;
    Store.Lists internal pLists_;
    uint16 internal pShareBps_;

    function pools() external {
        _checkChain();
        pHook_ = Mandate(vm.envAddress("HOOK"));
        pPot_ = HumanRebate(payable(vm.envAddress("POT")));
        pGate_ = address(pHook_.sources());
        pSafe_ = StockGate(pGate_).owner();
        uint256 safeCalls = ISafe(pSafe_).nonce();
        (Store.Lists memory l, uint16 shareBps) = lists(address(pPot_));
        pLists_ = l;
        pShareBps_ = shareBps;
        Coin[] memory c = coins();
        uint256 opened;
        for (uint256 i = 1; i < c.length; ++i) {
            uint256 seedUsdg = vm.envOr(string.concat("SEED_", c[i].name), uint256(0));
            if (seedUsdg == 0) continue;
            _openOne(c[i], seedUsdg);
            ++opened;
        }
        _checkSafe(pSafe_, safeCalls + opened);
        console2.log("POOLS_OPENED", opened);
    }

    function _openOne(Coin memory coin, uint256 seedUsdg) internal {
        PoolKey memory k = keyOf(coin.token, address(pHook_));
        Store.Settings memory s = settings(msg.sender, pGate_, pShareBps_);
        KitPool.checkKey(k, s);
        KitPool.checkFree(pHook_, k, s, WIDTH, new int24[](0));
        (uint160 sqrtRef,) = IReferencePrice(pGate_).price(k.currency0, k.currency1);
        KitPool.Plan memory p = KitPool.plan(sqrtRef, WIDTH, SPACING, Currency.unwrap(k.currency1) == usdg(), seedUsdg);
        _haveBoth(coin.name, k, p);
        vm.startBroadcast();
        (PoolId id,,) = KitPool.openAndSeed(pHook_, k, s, WIDTH, pLists_, p, msg.sender);
        _setTerms(k);
        vm.stopBroadcast();
        KitPool.checkSeeded(pHook_, k, s, sqrtRef, p, msg.sender);
        console2.log(string.concat(coin.name, "_POOL"));
        console2.logBytes32(PoolId.unwrap(id));
        console2.log(string.concat(coin.name, "_SHARES"), p.shares);
    }

    /// The deployer's own coins pay the first deposit (faucet coins: we buy nothing). Says what is missing before anything is sent.
    function _haveBoth(string memory name, PoolKey memory k, KitPool.Plan memory p) internal view {
        address c0 = Currency.unwrap(k.currency0);
        address c1 = Currency.unwrap(k.currency1);
        uint256 h0 = c0 == address(0) ? msg.sender.balance : IERC20(c0).balanceOf(msg.sender);
        uint256 h1 = IERC20(c1).balanceOf(msg.sender);
        console2.log(string.concat(name, "_NEEDS coin0 / holds"), p.max0, h0);
        console2.log(string.concat(name, "_NEEDS coin1 / holds"), p.max1, h1);
        require(h0 >= p.max0 && h1 >= p.max1, string.concat(name, ": the deployer does not hold both sides of the first deposit"));
    }

    function _setTerms(PoolKey memory k) internal {
        bytes memory call_ = abi.encodeCall(
            HumanRebate.setTerms, (k, uint16(pPot_.MAX_RATE_BPS()), _cap(pGate_, k.currency0), _cap(pGate_, k.currency1))
        );
        _viaSafe(pSafe_, address(pPot_), call_);
    }

    /// 5 dollars' worth of a coin a day, from the feed the gate lists it with.
    function _cap(address gate, Currency coin) internal view returns (uint112) {
        (IChainlinkFeed f,,,,,) = StockGate(gate).coins(coin);
        return PotLists.dailyCap(Currency.unwrap(coin), address(f), AGE);
    }

    // ================================================================ stage 3: the routes

    function routes() external {
        _checkChain();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        StockGate gate = StockGate(address(hook.sources()));
        address safe = gate.owner();
        uint256 safeCalls = ISafe(safe).nonce();
        Coin[] memory c = coins();
        uint256 added;
        for (uint256 i = 1; i < c.length; ++i) {
            PoolKey memory k = keyOf(c[i].token, address(hook));
            (uint160 sqrtP,,,) = manager().getSlot0(k.toId());
            if (sqrtP == 0) continue; // no pool yet: no route
            (, PoolKey[] memory have) = gate.routeOf(Currency.wrap(c[i].token), Currency.wrap(usdg()));
            if (have.length != 0) continue;
            PoolKey[] memory hops = new PoolKey[](1);
            hops[0] = k;
            vm.startBroadcast();
            _viaSafe(safe, address(gate), abi.encodeCall(StockGate.addRoute, (Currency.wrap(c[i].token), hops)));
            vm.stopBroadcast();
            ++added;
            console2.log(string.concat("ROUTE_", c[i].name, " counts at"), block.timestamp + WAIT);
        }
        _checkSafe(safe, safeCalls + added);
        console2.log("ROUTES_ADDED", added);
    }

    // ================================================================ 46630: the mirrors

    function _mirror(Coin memory c, int256 first) internal returns (MirrorFeed) {
        return new MirrorFeed(
            MIRROR_KEEPER,
            c.feed,
            8,
            string.concat("TESTNET MIRROR of Chainlink 4663 ", c.feedDesc, " ", vm.toString(c.feed)),
            first,
            vm.envUint(string.concat("MIRROR_", c.name, "_AT"))
        );
    }

    /// 46630: a new mirror for each coin, signed by MIRROR_KEEPER (the first round Chainlink 4663's latest), and the Safe QUEUES each as
    /// the coin's replacement feed with the same print limit (StockGate.replaceCoin). Nothing changes now: the gate keeps the old feed
    /// until its replacement wait (at least a day) has passed and someone calls applyCoin, which the keeper does by itself.
    function remirror() external {
        require(block.chainid == 46630 || block.chainid == 31337, "the mirrors are on Robinhood Chain testnet only");
        StockGate gate = StockGate(address(Mandate(vm.envAddress("HOOK")).sources()));
        address safe = gate.owner();
        uint256 calls = ISafe(safe).nonce();
        Coin[] memory c = coins();
        address[] memory made = new address[](c.length);
        vm.startBroadcast();
        for (uint256 i; i < c.length; ++i) {
            (IChainlinkFeed old,,,,, uint32 maxPrint) = gate.coins(Currency.wrap(c[i].token));
            require(address(old) != address(0), string.concat(c[i].name, " is not listed"));
            made[i] = address(_mirror(c[i], vm.envInt(string.concat("MIRROR_", c[i].name))));
            _viaSafe(
                safe,
                address(gate),
                abi.encodeCall(StockGate.replaceCoin, (Currency.wrap(c[i].token), IChainlinkFeed(made[i]), maxPrint))
            );
        }
        vm.stopBroadcast();
        _checkSafe(safe, calls + c.length);
        for (uint256 i; i < c.length; ++i) {
            (IChainlinkFeed q,,,, uint40 at,) = gate.queuedCoins(Currency.wrap(c[i].token));
            require(address(q) == made[i] && at == block.timestamp + gate.replaceWait(), "a replacement is not queued");
            require(MirrorFeed(made[i]).keeper() == MIRROR_KEEPER && MirrorFeed(made[i]).source() == c[i].feed, "a mirror's keeper or source");
            console2.log(string.concat("MIRROR_FEED_", c[i].name), made[i]);
        }
        console2.log("REPLACEMENT_APPLIES_AT", block.timestamp + gate.replaceWait());
    }

    /// The FIRST mirrors (keeper: the deployer) until the replacement applies: the deployer copies Chainlink 4663's answers by hand.
    /// A coin whose feed is already the keeper's is skipped. Goes once every coin's feed is the keeper's.
    function push() external {
        require(block.chainid == 46630 || block.chainid == 31337, "the mirrors are on Robinhood Chain testnet only");
        StockGate gate = StockGate(address(Mandate(vm.envAddress("HOOK")).sources()));
        Coin[] memory c = coins();
        uint256 pushed;
        vm.startBroadcast();
        for (uint256 i; i < c.length; ++i) {
            (IChainlinkFeed f,,,,,) = gate.coins(Currency.wrap(c[i].token));
            if (FirstMirror(address(f)).keeper() != msg.sender) continue;
            FirstMirror(address(f)).push(vm.envInt(string.concat("MIRROR_", c[i].name)));
            ++pushed;
        }
        vm.stopBroadcast();
        console2.log("MIRRORS_PUSHED", pushed);
    }
}

/// The first mirrors' push (keeper: the deployer, the time of a round the time of the push); replaced by MirrorFeed's keeper.
interface FirstMirror {
    function keeper() external view returns (address);
    function push(int256 answer) external;
}
