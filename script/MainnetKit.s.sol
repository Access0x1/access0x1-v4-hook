// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/interfaces/IVRFCoordinatorV2Plus.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {MandateStats} from "../src/helpers/MandateStats.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {TipJar} from "../src/helpers/TipJar.sol";
import {FloorToDollars, IFlEth} from "../src/helpers/FloorToDollars.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";
import {PotLists} from "./utils/PotLists.sol";
import {KitPool} from "./utils/KitPool.sol";
import {OneAddress} from "./utils/OneAddress.sol";

/// Mandate on Ethereum (1), Base (8453), Unichain (130), Arc (5042) and Ink (57073): one kit for the five (plan 08 part Q). Robinhood Chain
/// (4663), the stock satellite, has its own kit (script/RobinhoodChain.s.sol).
///
/// The hook's list of price sources is a ChainlinkSource whose owner, wait and sequencer feed can never change, so the Safe of
/// script/utils/SafeOwner.sol (one address on every chain) owns it from its first block. A coin the source lists counts only after
/// WAIT (one hour, below), so the deployment takes two stages. Every contract of stage 1 is created through CreateX's CREATE3
/// (script/utils/OneAddress.sol), so each has ONE address on Ethereum, Base, Unichain and Robinhood Chain whatever its arguments:
/// the hook at OneAddress.HOOK (its bits 0x28C8 mined once), each other contract type at its own fixed salt. Nothing is upgradeable:
/// each contract's code sits directly at its address, with no proxy in front of it.
///   kit()    the linked libraries, the Safe, the source, the hook at its one address that names the source, the stats
///            helper (URC-3), through the Safe the pool's two coins with their Chainlink feeds, the pot (HumanRebate, plan 08
///            part R), which must exist before the pool opens because a pool's lists are fixed then, and last the tip jar
///            (TipJar, part R3 and R4: the daily draw on Ethereum and Base, DONATE only elsewhere) and, on Ethereum and Base, the
///            floor helper (FloorToDollars, part R5), so DONATE works from the pool's first block (14 transactions, 15 on
///            Ethereum and Base)
///   pool()   WAIT (one hour) later: the chain's pool, every switch on, the pot at 1,000 of 10,000 on both lists, opened AND given its first
///            deposit in the same run (script/utils/KitPool.sol: never an open and empty pool), SEED1 of coin1 and its worth of
///            coin0 at Chainlink's price; then through the Safe the pot's terms for the pool
///   swaps()  ON A FORK ONLY (script/mainnet.sh check pool): a small swap each way through the new pool
/// The pools: native ETH / Circle's USDC on Ethereum, Base, Unichain and Ink; Circle's USDC / EURC on Arc.
/// Run only through script/mainnet.sh. Nothing in this file holds a key or an address of the split.
contract MainnetKit is SafeOwner, OneAddress {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant MASK = 0x28C8;
    /// WAIT: the public notice between listing a coin and any pool being able to open on it. ChainlinkSource counts a coin's feed only
    /// WAIT after the Safe lists it (`addCoin`), and a feed, once listed, can never be changed or removed, so anyone watching the
    /// source sees every feed WAIT before it can price a pool. It is a constructor argument of ChainlinkSource (`wait`), FIXED FOR
    /// EVER when stage 1 is sent: the pool stage (pool()) can go out WAIT after stage 1, not before. One hour on every main network
    /// (owner, 2026-11-29: "why do we need one day to wait. can we just cut that time"); it was one day before.
    uint256 internal constant WAIT = 1 hours;
    uint24 internal constant FEE_BASE = 500; // 0.05%, the hook's tier (2026-11-05)
    int24 internal constant SPACING = 10; // the kit's key; KIT_SPACING names another when this key is already open (fix round D9)
    int24 internal constant WIDTH = 1200; // the opening range, about 6% each side of Chainlink's price
    uint32 internal constant MAX_AGE = 90_000; // the USDC / USD feeds print once a day (heartbeats 82,800 s and 86,400 s)
    /// Each feed's own age limit (ChainlinkSource.addCoin; finding 8 of the cold review of 2026-11-27) is set in net() beside the
    /// feed's address: the feed's heartbeat plus a tenth (`_beat`). A heartbeat is the longest a feed stays silent while its price
    /// does not move, so it shows as the largest gap between two answers in a row: script/feed-rhythm.sh reads that gap for every
    /// feed below from its chain and stops when a gap is longer than the limit held here.

    /// One chain's kit. coin0 = address(0) is the chain's native coin (ETH). Every address below was read from its publisher on
    /// 2026-11-21 and then on its chain (script/mainnet.sh check reads them again): the PoolManager from Uniswap's v4 deployments
    /// page; USDC and EURC from Circle's contract-address pages (USDC also from Uniswap's default token list); the feeds from
    /// Chainlink's reference-data directory, by the rule of plan 08 part Q: the plain feed where Chainlink lists one, otherwise
    /// the SHARED SVR feed ("for use by any protocol"), never a dedicated Aave or Compound SVR feed.
    struct Net {
        string name;
        IPoolManager manager;
        address coin0;
        address coin1;
        IAggregator feed0;
        uint32 limit0; // feed0's own age limit, seconds
        IAggregator feed1;
        uint32 limit1; // feed1's own age limit, seconds
        string desc0; // the feed's description(), checked before the coin is added
        string desc1;
        IAggregator sequencer; // Chainlink's L2 sequencer-uptime feed, or zero where Chainlink lists none
    }

    function net() public view returns (Net memory) {
        if (block.chainid == 1) {
            // Ethereum: plain "eth-usd" and "usdc-usd"; not a rollup, no sequencer feed
            return Net(
                "Ethereum",
                IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90),
                address(0),
                0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
                IAggregator(0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419),
                _beat(3600), // ETH / USD: heartbeat 3,600 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 3,636 s)
                IAggregator(0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6),
                _beat(82_800), // USDC / USD: heartbeat 82,800 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 82,848 s)
                "ETH / USD",
                "USDC / USD",
                IAggregator(address(0))
            );
        }
        if (block.chainid == 8453) {
            // Base: no plain ETH / USD is listed, so the shared SVR "eth-usd-shared-svr-2" (8 decimals); plain "usdc-usd"
            return Net(
                "Base",
                IPoolManager(0x498581fF718922c3f8e6A244956aF099B2652b2b),
                address(0),
                0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
                IAggregator(0x50015f8b17fb2C290Dde41fDc246ed0dcEE93a8b),
                _beat(1200), // ETH / USD shared SVR: heartbeat 1,200 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 1,201 s)
                IAggregator(0x7e860098F58bBFC8648a4311b374B1D669a2bc6B),
                _beat(86_400), // USDC / USD: heartbeat 86,400 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 86,428 s)
                "ETH / USD",
                "USDC / USD",
                IAggregator(0xBCF85224fc0756B9Fa45aA7892530B47e10b6433)
            );
        }
        if (block.chainid == 130) {
            // Unichain: the only ETH / USD listed is "eth-usd-svr" (18 decimals, a day's heartbeat); plain "usdc-usd" (18 decimals)
            return Net(
                "Unichain",
                IPoolManager(0x1F98400000000000000000000000000000000004),
                address(0),
                0x078D782b760474a361dDA0AF3839290b0EF57AD6,
                IAggregator(0xBcE70e194940a157f3A80566505a7E96f5238CCa),
                _beat(86_400), // ETH / USD SVR: "a day's heartbeat" (above)
                IAggregator(0xbd1cD1518eFB92a92100da62D4C488c810dFd75b),
                _beat(86_400), // USDC / USD: heartbeat 86,400 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 86,428 s)
                "ETH / USD",
                "USDC / USD",
                IAggregator(0x495639D9914e7D270c5dCC641BfB1d807423F813)
            );
        }
        if (block.chainid == 5042) {
            // Arc: USDC's ERC-20 face (it moves the same balance as Arc's coin) and EURC; shared SVR feeds; no sequencer feed listed
            return Net(
                "Arc",
                IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951),
                0x3600000000000000000000000000000000000000,
                0xbEf5f6d51CB62b58e6A8f77868681825C6fe21c1,
                IAggregator(0x84EA90AC252Dc437031461836DB5164219147905),
                _beat(86_400), // USDC / USD shared SVR: heartbeat 86,400 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 86,422 s)
                IAggregator(0x361b95c10b76Ca3f35C686d423e43A951755Bf23),
                _beat(86_400), // EURC / USD shared SVR: heartbeat 86,400 s (measured 2026-11-27, script/feed-rhythm.sh, 30 rounds: largest gap 86,422 s)
                "USDC / USD",
                "EURC / USD",
                IAggregator(address(0))
            );
        }
        if (block.chainid == 57073) {
            // Ink: plain "eth-usd" (heartbeat 3,600 s) and "usdc-usd" (43,200 s), both 8 decimals; Circle's USDC (Circle's page)
            return Net(
                "Ink",
                IPoolManager(0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32),
                address(0),
                0x2D270e6886d130D724215A266106e6832161EAEd,
                IAggregator(0x963d5d3aD2Dfd3fe759d376fF62A0963176DBdF5),
                _beat(3600), // ETH / USD: heartbeat 3,600 s (above)
                IAggregator(0x89991637dbaCd0999dE1bc8e86330302EAd2CD89),
                _beat(43_200), // USDC / USD: heartbeat 43,200 s (above)
                "ETH / USD",
                "USDC / USD",
                IAggregator(0xFB6acA74A4069b69C4383e8BE8f7D34e4aFeC3Fb)
            );
        }
        revert("not Ethereum, Base, Unichain, Arc or Ink");
    }

    /// A feed's age limit from its stated heartbeat: the heartbeat plus a tenth.
    function _beat(uint32 heartbeat) internal pure returns (uint32) {
        return heartbeat + heartbeat / 10;
    }

    /// The daily draw on this chain (plan 08 part R4, WHERE THE DRAW RUNS). Chainlink's VRF v2.5 "Supported networks" page
    /// (docs.chain.link/vrf/v2-5/supported-networks, read 2026-11-21, checksummed with cast to-check-sum-address) lists Ethereum
    /// and Base of the kit's chains; Unichain, Arc and Ink are not on it, so their tip jar has no coordinator and only donates.
    /// test/fork/Draw.fork.t.sol reads these from the kit and proves them against the real coordinator: the key hash is a
    /// proving key it holds at `laneGas`, its minimum confirmations are at most `confirmations`, its callback cap at least
    /// TipJar's, and a real request and its stored commitment match VRF v2.5's own formulas.
    struct Draw {
        IVRFCoordinatorV2Plus coordinator; // zero: no draw on this chain
        bytes32 lane; // the key hash: Ethereum's 200 gwei lane (the only one listed), Base's 2 gwei lane (the 30 gwei one is the other)
        uint64 laneGas; // the lane's max gas price as the coordinator holds it (the fork test checks it; nothing sends it)
        uint16 confirmations; // Ethereum's minimum is 3, Base's 0: 3 on both
    }

    function draw() public view returns (Draw memory) {
        if (block.chainid == 1) {
            return Draw(
                IVRFCoordinatorV2Plus(0xD7f86b4b8Cae7D942340FF628F82735b7a20893a),
                0x8077df514608a09f83e4e8d300645594e5d7234665448ba83f51a50f842bd3d9,
                200 gwei,
                3
            );
        }
        if (block.chainid == 8453) {
            return Draw(
                IVRFCoordinatorV2Plus(0xd5D517aBE5cF79B7e95eC98dB0f0277788aFF634),
                0x00b81b5a830cb0a4009fbd8904de511e28631e62ce5ad231373d3cdad373ccab,
                2 gwei,
                3
            );
        }
        return Draw(IVRFCoordinatorV2Plus(address(0)), bytes32(0), 0, 0);
    }

    /// The draw's prize coins: the pool's two coins (native ETH and USDC) where the chain has a draw, none where it only donates.
    function prizeCoins() public view returns (Currency[] memory coins) {
        if (address(draw().coordinator) == address(0)) return coins;
        Net memory n = net();
        coins = new Currency[](2);
        coins[0] = Currency.wrap(n.coin0);
        coins[1] = Currency.wrap(n.coin1);
    }

    /// NFTX's flETH (docs.nftx.io/contracts/addresses.md, read 2026-11-21) on the chains where NFTX v4 runs on the kit's
    /// PoolManager: Ethereum and Base. Zero elsewhere, and no floor helper there (plan 08 part R5). test/fork/
    /// FloorToDollars.fork.t.sol reads it from the kit and sells a real floor token through it.
    function flEth() public view returns (IFlEth) {
        if (block.chainid == 1) return IFlEth(0x000000000bB1f9944965c64066D10038a84F9af2);
        if (block.chainid == 8453) return IFlEth(0x000000000D564D5be76f7f0d28fE52605afC7Cf8);
        return IFlEth(address(0));
    }

    function key(address hook) public view returns (PoolKey memory) {
        Net memory n = net();
        return PoolKey(
            Currency.wrap(n.coin0), Currency.wrap(n.coin1), LPFeeLibrary.DYNAMIC_FEE_FLAG, kitSpacing(), IHooks(hook)
        );
    }

    /// The key's tick spacing: SPACING, or KIT_SPACING when the wrapper names the next free one (fix round D9: a key belongs to
    /// whoever opens it first; pool() refuses a key open under another curator and names the next spacing that is free).
    function kitSpacing() public view returns (int24) {
        return int24(vm.envOr("KIT_SPACING", int256(SPACING)));
    }

    /// The spacings pool() offers when the kit's key is taken: each divides the width and both width bounds, and fits offsetMax.
    function _spacings() internal pure returns (int24[] memory sp) {
        sp = new int24[](4);
        (sp[0], sp[1], sp[2], sp[3]) = (20, 30, 40, 60);
    }

    function _checkChain(Net memory n) internal view {
        require(address(n.manager).code.length != 0, "PoolManager missing");
        checkCreateX();
        _checkSafeCode();
        require(n.coin0 < n.coin1, "the coins are not sorted");
        if (n.coin0 != address(0)) require(IERC20(n.coin0).decimals() == 6, "coin0 is not a 6-decimal coin");
        require(IERC20(n.coin1).decimals() == 6, "coin1 is not a 6-decimal coin");
        _checkFeed(n.feed0, n.desc0, n.limit0);
        _checkFeed(n.feed1, n.desc1, n.limit1);
        if (address(n.sequencer) != address(0)) {
            (, int256 down,,,) = n.sequencer.latestRoundData();
            require(down == 0, "the sequencer feed says down");
        }
    }

    function _checkFeed(IAggregator feed, string memory desc, uint32 limit) internal view {
        require(keccak256(bytes(_description(feed))) == keccak256(bytes(desc)), "a feed's description");
        (uint80 round, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();
        require(round != 0 && answer > 0 && updatedAt <= block.timestamp, "a feed's answer");
        require(block.timestamp - updatedAt <= MAX_AGE, "a feed's last answer is older than the pools' maxAge");
        require(block.timestamp - updatedAt <= limit, "a feed's last answer is older than its own age limit");
    }

    function _description(IAggregator feed) internal view returns (string memory) {
        (bool ok, bytes memory out) = address(feed).staticcall(abi.encodeWithSignature("description()"));
        require(ok, "a feed has no description");
        return abi.decode(out, (string));
    }

    // ================================================================ stage 1: the kit

    /// When the wrapper sets EXPECT_SOURCE, EXPECT_HOOK, EXPECT_STATS, EXPECT_POT, EXPECT_TIPJAR and EXPECT_FLOOR (the live
    /// stage), the run stops before anything is sent unless each lands where the rehearsal put it. With CREATE3 every address is
    /// fixed by OneAddress (the sender and a named salt), so this holds unless the tree is not the rehearsed one. `floor` is zero on
    /// a chain with no flETH (Unichain, Arc, Ink). `manifest` names every contract the stage created, with its address and
    /// constructor arguments, for the verification step (script/utils/explorer_verify.py reads it from the send's own record).
    function kit()
        external
        returns (
            address safe,
            ChainlinkSource source,
            Mandate hook,
            MandateStats stats,
            HumanRebate pot,
            TipJar tipJar,
            FloorToDollars floor,
            string memory manifest_
        )
    {
        require(msg.sender == DEPLOYER, "the sender is not the deployer every one address belongs to");
        Net memory n = net();
        _checkChain(n);
        vm.startBroadcast();
        uint256 safeCalls;
        (safe, safeCalls) = _estateSafe();
        source = ChainlinkSource(
            _deployOne("ChainlinkSource", type(ChainlinkSource).creationCode, abi.encode(safe, WAIT, n.sequencer))
        );
        hook = _hook(n, source);
        stats = MandateStats(_deployOne("MandateStats", type(MandateStats).creationCode, abi.encode(hook)));
        _expect("EXPECT_SOURCE", address(source));
        _expect("EXPECT_HOOK", address(hook));
        _expect("EXPECT_STATS", address(stats));
        _viaSafe(safe, address(source), abi.encodeCall(ChainlinkSource.addCoin, (Currency.wrap(n.coin0), n.feed0, n.limit0)));
        _viaSafe(safe, address(source), abi.encodeCall(ChainlinkSource.addCoin, (Currency.wrap(n.coin1), n.feed1, n.limit1)));
        pot = HumanRebate(payable(_deployOne("HumanRebate", type(HumanRebate).creationCode, abi.encode(hook, safe))));
        _expect("EXPECT_POT", address(pot));
        (tipJar, floor) = _jarAndFloor(hook, safe);
        vm.stopBroadcast();
        _readKit(n, safe, safeCalls + 2, source, hook, stats);
        _checkPot(pot, hook, safe);
        _checkParts(tipJar, floor, hook, safe);
        require(address(tipJar.human()) == address(0) && tipJar.subId() == 0, "the new tip jar names a human check or subscription");
        console2.log("CHAIN", n.name);
        console2.log("SAFE", safe);
        console2.log("SOURCE", address(source));
        console2.log("HOOK", address(hook));
        console2.log("STATS", address(stats));
        console2.log("POT", address(pot));
        console2.log("TIPJAR", address(tipJar));
        console2.log("FLOOR", address(floor));
        console2.logBytes32(saltOf("Mandate"));
        manifest_ = manifest;
    }

    /// The hook at its one address (OneAddress.HOOK, the same on every network: its 0x28C8 bits were mined once), with this
    /// network's PoolManager and source as its arguments, created directly there: no proxy in front of it, nothing upgradeable.
    /// Its constructor runs at that address, so BaseHook's own check of the permission bits applies.
    function _hook(Net memory n, ChainlinkSource source) internal returns (Mandate hook) {
        hook = Mandate(_deployOne("Mandate", type(Mandate).creationCode, abi.encode(n.manager, ISources(address(source)))));
        require(address(hook) == HOOK, "the hook is not at its one address");
    }

    /// Stage 1's last transactions: the tip jar with this chain's draw (or none), then the floor helper where NFTX's flETH is.
    function _jarAndFloor(Mandate hook, address safe) internal returns (TipJar tipJar, FloorToDollars floor) {
        Draw memory d = draw();
        tipJar = TipJar(
            payable(
                _deployOne(
                    "TipJar",
                    type(TipJar).creationCode,
                    abi.encode(hook, safe, d.coordinator, d.lane, d.confirmations, prizeCoins())
                )
            )
        );
        _expect("EXPECT_TIPJAR", address(tipJar));
        IFlEth fl = flEth();
        if (address(fl) != address(0)) {
            floor = FloorToDollars(
                payable(_deployOne("FloorToDollars", type(FloorToDollars).creationCode, abi.encode(hook, fl)))
            );
            _expect("EXPECT_FLOOR", address(floor));
        }
    }

    /// Read the tip jar and the floor helper back from the chain the script runs on: `bash script/mainnet.sh <chain> read`
    /// runs it against the live chain, so the live addresses are held to the same checks as the rehearsal's.
    function readParts(TipJar tipJar, FloorToDollars floor, Mandate hook, address safe) external view {
        _checkParts(tipJar, floor, hook, safe);
        console2.log("PARTS_OK");
    }

    /// Read back: the tip jar donates through this hook only, the Safe is its one setter, and its draw (coordinator, key hash,
    /// confirmations, prize coins) is this chain's or none (the Safe names the human check and the VRF subscription later). The
    /// floor helper sells into this hook's pools and unwraps this chain's flETH, and exists only where flETH is.
    function _checkParts(TipJar tipJar, FloorToDollars floor, Mandate hook, address safe) internal view {
        Draw memory d = draw();
        require(address(tipJar).code.length != 0, "no code at the tip jar");
        require(address(tipJar.hook()) == address(hook) && tipJar.safe() == safe, "the tip jar's hook and Safe");
        require(address(tipJar.poolManager()) == address(hook.poolManager()), "the tip jar's PoolManager");
        require(
            address(tipJar.coordinator()) == address(d.coordinator) && tipJar.keyHash() == d.lane
                && tipJar.confirmations() == d.confirmations,
            "the tip jar's draw"
        );
        Currency[] memory want = prizeCoins();
        Currency[] memory got = tipJar.coins();
        require(got.length == want.length, "the tip jar's prize coins");
        for (uint256 i; i < got.length; ++i) {
            require(Currency.unwrap(got[i]) == Currency.unwrap(want[i]), "the tip jar's prize coins");
        }
        IFlEth fl = flEth();
        if (address(fl) == address(0)) {
            require(address(floor) == address(0), "a floor helper on a chain with no flETH");
            return;
        }
        require(address(floor).code.length != 0, "no code at the floor helper");
        require(address(floor.hook()) == address(hook) && address(floor.flEth()) == address(fl), "the floor helper's hook and flETH");
        require(address(floor.poolManager()) == address(hook.poolManager()), "the floor helper's PoolManager");
    }

    /// Read back: the pot swaps through this hook only, the Safe is its one setter, and no human check is named yet (the Safe
    /// names one once, when the chain's human badge contract exists; until then nobody is paid back).
    function _checkPot(HumanRebate pot, Mandate hook, address safe) internal view {
        require(address(pot).code.length != 0, "no code at the pot");
        require(address(pot.hook()) == address(hook) && pot.safe() == safe, "the pot's hook and Safe");
        require(address(pot.poolManager()) == address(hook.poolManager()), "the pot's PoolManager");
    }

    function _expect(string memory name, address got) internal view {
        address want = vm.envOr(name, address(0));
        require(want == address(0) || want == got, string.concat(name, ": not where the rehearsal put it"));
    }

    /// Read back: the address carries the permissions; the hook names the source; the Safe owns the source; the coins.
    function _readKit(Net memory n, address safe, uint256 safeCalls, ChainlinkSource source, Mandate hook, MandateStats stats)
        internal
        view
    {
        require(uint160(address(hook)) & Hooks.ALL_HOOK_MASK == MASK, "address bits are not 0x28C8");
        require(address(hook.poolManager()) == address(n.manager), "wrong PoolManager");
        require(address(hook.sources()) == address(source), "the hook does not name the source");
        require(
            source.owner() == safe && source.wait() == WAIT && address(source.sequencer()) == address(n.sequencer),
            "the source"
        );
        _checkSafe(safe, safeCalls); // the source's two coins, after any call an earlier kit made through the same Safe
        (IAggregator f0,,, uint40 at0, uint32 l0) = source.feeds(Currency.wrap(n.coin0));
        (IAggregator f1,,, uint40 at1, uint32 l1) = source.feeds(Currency.wrap(n.coin1));
        require(address(f0) == address(n.feed0) && address(f1) == address(n.feed1), "the coins' feeds");
        require(l0 == n.limit0 && l1 == n.limit1, "the coins' feed age limits");
        require(at0 == block.timestamp + WAIT && at1 == block.timestamp + WAIT, "the coins' wait");
        require(stats.hook() == address(hook), "the stats helper");
    }

    // ================================================================ stage 2: the pool

    /// @notice Every switch on, as on Robinhood Chain, with this pool's own numbers: a 0.05% base, a price age that outlasts the
    ///         USDC / USD feeds' one-day heartbeat, and range limits that are multiples of spacing 10.
    function poolSettings(address curator, address source, uint16 shareBps)
        public
        pure
        returns (Store.Settings memory s)
    {
        s.curator = curator;
        s.feeCapBps = 2000; // the curator's share of fees, at most 20%
        s.vestPeriod = 1 days; // the hook's minimum
        s.maxAge = MAX_AGE;
        s.source = source;
        s.widthMin = 600;
        s.widthMax = 6000;
        s.offsetMax = 120; // at least the spacing, and 2 x offsetMax under widthMin
        s.capacity = 1e30;
        s.feeBase = FEE_BASE; // 0.05% when the pool's price sits on Chainlink's
        s.feeCap = 10_000; // never above 1%
        s.gapSlope = 10; // + 0.001% per tick the swap leaves between the pool's price and Chainlink's
        s.moveSlope = 20; // + 0.002% per tick Chainlink moved in the block
        s.flow = 1; // the gap term is paid only by swaps that move the price AWAY from Chainlink's
        s.receipts = 1; // any payee, through any router
        s.standing = 1; // signed standing exits
        s.shareBps = shareBps;
        // no registry: nothing can make the pool close-only; no window, router, plug-in or gate
    }

    /// @notice The lists: the split from the environment the wrapper fills from a private file (never from this repository),
    ///         each owner wallet at 9/10 of its file weight, then the pot (POT) at 1,000 of 10,000, the same on both lists.
    function lists() public view returns (Store.Lists memory l, uint16 shareBps) {
        (address[] memory to, uint16[] memory bps) =
            PotLists.build(vm.envAddress("SPLIT_TO", ","), vm.envUint("SPLIT_BPS", ","), vm.envAddress("POT"));
        uint256 share = vm.envUint("SHARE_BPS");
        require(share != 0 && share <= 3000, "SHARE_BPS: 1 to 3,000");
        l = Store.Lists(to, bps, to, bps);
        shareBps = uint16(share);
    }

    /// @notice OPEN and the first deposit in ONE run (fix round S8, script/utils/KitPool.sol): SEED1, the most the deposit may take
    ///         of coin1 in raw units (USDC or EURC, 6 decimals), from the environment, and coin0's worth of it at Chainlink's price
    ///         read in this run (ETH in wei; USDC on Arc), never typed. Before anything is sent the run refuses a key whose base fee
    ///         or spacing the kits do not open, a key already open under another curator (naming the next free spacing), and a
    ///         first deposit the hook would refuse; forge simulates the whole run first, so a first deposit that fails sends
    ///         nothing at all. The hook sends back what the range does not use (native ETH by a call).
    function pool() external returns (PoolId id) {
        Net memory n = net();
        _checkChain(n);
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        require(address(hook.poolManager()) == address(n.manager), "HOOK is not this chain's hook");
        address source = address(hook.sources());
        PoolKey memory k = key(address(hook));
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        _checkPot(pot, hook, ChainlinkSource(source).owner());
        (Store.Lists memory l, uint16 shareBps) = lists();
        Store.Settings memory s = poolSettings(msg.sender, source, shareBps);
        KitPool.checkKey(k, s);
        KitPool.checkFree(hook, k, s, WIDTH, _spacings());
        (uint160 sqrtP, KitPool.Plan memory p) = _plan(hook, k);
        vm.startBroadcast();
        uint256 paid0;
        uint256 paid1;
        (id, paid0, paid1) = KitPool.openAndSeed(hook, k, s, WIDTH, l, p, msg.sender);
        vm.stopBroadcast();
        KitPool.checkSeeded(hook, k, s, sqrtP, p, msg.sender);
        _checkPool(hook, id, source, shareBps, address(pot));
        _potTerms(n, k, pot, ChainlinkSource(source).owner());
        _logPlan(p);
        console2.log("PAID0", paid0);
        console2.log("PAID1", paid1);
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(id));
    }

    /// Sends nothing: the first deposit pool() would make now (SEED1, Chainlink's price), so the wrapper can check the deployer
    /// holds MAX0 and MAX1 before the SEND prompt (and, on a fork only, give them to it).
    function seed() external view {
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        (, KitPool.Plan memory p) = _plan(hook, key(address(hook)));
        _logPlan(p);
    }

    function _plan(Mandate hook, PoolKey memory k) internal view returns (uint160 sqrtP, KitPool.Plan memory p) {
        (sqrtP,) = ChainlinkSource(address(hook.sources())).price(k.currency0, k.currency1);
        require(sqrtP != 0, "no price: the coins' wait has not passed, a feed is stale, or the sequencer is down");
        p = KitPool.plan(sqrtP, WIDTH, k.tickSpacing, true, vm.envUint("SEED1"));
    }

    function _logPlan(KitPool.Plan memory p) internal pure {
        console2.log("SHARES", p.shares);
        console2.log("MAX0", p.max0);
        console2.log("MAX1", p.max1);
        console2.log("HOLD0", p.hold0);
        console2.log("HOLD1", p.hold1);
        console2.log("LOWER", int256(p.lower));
        console2.log("UPPER", int256(p.upper));
    }

    /// Through the Safe, the pot's terms for the pool: a tenth of the pool's lowest fee (the most the pot allows), and at most
    /// 5 dollars' worth of each coin paid back to one caller a day, in each coin's own units at its Chainlink feed's last answer.
    function _potTerms(Net memory n, PoolKey memory k, HumanRebate pot, address safe) internal {
        uint16 rate = uint16(pot.MAX_RATE_BPS());
        uint112 cap0 = PotLists.dailyCap(n.coin0, address(n.feed0), MAX_AGE);
        uint112 cap1 = PotLists.dailyCap(n.coin1, address(n.feed1), MAX_AGE);
        uint256 calls = ISafe(safe).nonce();
        vm.startBroadcast();
        _viaSafe(safe, address(pot), abi.encodeCall(HumanRebate.setTerms, (k, rate, cap0, cap1)));
        vm.stopBroadcast();
        (uint16 gotRate, uint112 got0, uint112 got1) = pot.termsOf(k.toId());
        require(gotRate == rate && got0 == cap0 && got1 == cap1, "the pot's terms");
        _checkSafe(safe, calls + 1);
        console2.log("POT_CAP0", cap0);
        console2.log("POT_CAP1", cap1);
    }

    function _checkPool(Mandate hook, PoolId id, address source, uint16 shareBps, address pot) internal view {
        Store.Settings memory got = hook.settingsOf(id);
        require(
            got.source == source && got.curator == msg.sender && got.feeBase == FEE_BASE && got.feeCap == 10_000
                && got.flow == 1 && got.receipts == 1 && got.standing == 1 && got.shareBps == shareBps
                && got.maxAge == MAX_AGE && got.registry == address(0),
            "settings readback"
        );
        // both lists from the hook against the private file: every owner at 9/10 of its weight, the pot last at 1,000
        address[] memory owners = vm.envAddress("SPLIT_TO", ",");
        uint256[] memory fileBps = vm.envUint("SPLIT_BPS", ",");
        PotLists.check(hook.splitOf(id), owners, fileBps, pot);
        PotLists.check(hook.shareOf(id), owners, fileBps, pot);
        Store.Book memory b = hook.bookOf(id);
        require(b.upper - b.lower == WIDTH, "range readback");
    }

    // ================================================================ fork only: the pool trades

    /// @notice ON A FORK ONLY, after pool() (the pool holds its first deposit): an address with no part in the kit (the wrapper's
    ///         stand-in for any provider, check human) joins beside it with at most JOIN0 of coin0 and JOIN1 of coin1, through the
    ///         same public JOIN anyone calls: 99% of the liquidity the two amounts buy at the pool's price over its range.
    function joinAny() external {
        Net memory n = net();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        PoolKey memory k = key(address(hook));
        uint256 max0 = vm.envUint("JOIN0");
        uint256 max1 = vm.envUint("JOIN1");
        uint256 id = uint256(PoolId.unwrap(k.toId()));
        require(hook.totalSupply(id) != 0, "the pool holds no first deposit");
        require(hook.balanceOf(msg.sender, id) == 0, "the provider already holds shares");
        Store.Book memory b = hook.bookOf(k.toId());
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(n.manager, k.toId());
        uint256 shares = uint256(
            LiquidityAmounts.getLiquidityForAmounts(
                sqrtP, TickMath.getSqrtPriceAtTick(b.lower), TickMath.getSqrtPriceAtTick(b.upper), max0, max1
            )
        ) * 99 / 100;
        vm.startBroadcast();
        if (n.coin0 != address(0)) IERC20(n.coin0).approve(address(hook), max0);
        IERC20(n.coin1).approve(address(hook), max1);
        hook.join{value: n.coin0 == address(0) ? max0 : 0}(k, shares, max0, max1, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(hook.balanceOf(msg.sender, id) != 0, "the provider's shares");
        console2.log("JOINED", hook.balanceOf(msg.sender, id));
    }

    /// @notice ON A FORK ONLY, after pool(): a small swap each way through the pool. Never run against the live chain
    ///         (script/mainnet.sh calls it only on its local fork, and it deploys a test router).
    function swaps() external {
        Net memory n = net();
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        PoolKey memory k = key(address(hook));
        vm.startBroadcast();
        PoolSwapTest router = new PoolSwapTest(n.manager);
        if (n.coin0 != address(0)) IERC20(n.coin0).approve(address(router), type(uint256).max);
        IERC20(n.coin1).approve(address(router), type(uint256).max);
        // ETH pools: 0.001 ETH for USDC, then 2 USDC for ETH; Arc: 2 USDC for EURC, then 2 EURC for USDC
        uint256 in0 = n.coin0 == address(0) ? 0.001 ether : 2e6;
        _swap(router, k, true, in0, n.coin0 == address(0) ? in0 : 0);
        _swap(router, k, false, 2e6, 0);
        vm.stopBroadcast();
        console2.log("SWAPS 2");
    }

    /// @notice ON A FORK ONLY, after swaps(): gate G-R3 (plan 08 part R2). SETTLE UP (anyone) collects the swaps' fees, which
    ///         credits each name on the share list its part; then the pot's COLLECT (anyone) must move exactly every part the
    ///         hook ever logged for the pot in this pool (ShareCredited, read from the fork's first block FROM_BLOCK) into the
    ///         pot's ledger for the pool, and leave nothing owed. Prints amounts only, never a list name.
    function collectShare() external {
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        PoolKey memory k = key(address(hook));
        PotLists.Before memory b = PotLists.before(hook, pot, k, vm.envUint("FROM_BLOCK"), block.number); // the EVM's number is the chain's own here
        vm.recordLogs();
        vm.startBroadcast();
        hook.settle(k);
        (uint256 got0, uint256 got1) = pot.collect(k);
        vm.stopBroadcast();
        (uint256 credited0, uint256 credited1, uint256 logs) = PotLists.afterCollect(b, hook, pot, k, got0, got1);
        console2.log("POT_CREDIT_LOGS", logs);
        console2.log("POT_COLLECTED0", credited0);
        console2.log("POT_COLLECTED1", credited1);
        console2.log("POOL_ID");
        console2.logBytes32(PoolId.unwrap(k.toId()));
    }

    function _swap(PoolSwapTest router, PoolKey memory k, bool zeroForOne, uint256 amountIn, uint256 value) internal {
        router.swap{value: value}(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }
}
