// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {SafeOwner, ISafe} from "./utils/SafeOwner.sol";
import {FreshFeed} from "./utils/FreshFeed.sol";

interface IDescribed {
    function description() external view returns (string memory);
}

interface IDecimalsOf {
    function decimals() external view returns (uint8);
}

/// @notice THE MAJORS AT ONCE: Mandate's price source (ChainlinkSource, owned by the Safe) on Ethereum, Base or Unichain lists, in
///         ONE transaction of the Safe (a MultiSendCallOnly batch of `addCoin` calls), every major coin Chainlink prices there. The
///         list is not typed here: it is `deployments/<chain id>.coins.json` ("list"), which `script/coins.py` writes from Chainlink's
///         directory, Uniswap's default token list and the chain (`python3 script/coins.py --check` refuses a stale file). A listing
///         can never be undone: ChainlinkSource is add-only, a coin's feed and age limit are fixed for ever. Each coin counts only
///         after the source's wait (one hour).
///   payload(sender)  sends nothing: checks every row on chain (not listed yet, the feed's description, decimals and a fresh
///                    positive answer, the token's decimals; the Safe owns the source, its one owner is `sender`, threshold 1) and
///                    prints the Safe and the exact calldata of its one transaction, which script/mainnet.sh sends with `cast send`
///   readback()       sends nothing: every coin read back from the source (feed, decimals, age limit, a start time)
///   priced()         SIMULATION ONLY (script/mainnet.sh check coins runs it against its local fork after the batch): before the
///                    wait every coin's price is zero; then the clock is moved past the wait and every feed (the coin's and USDC's)
///                    holds its last real answer at the new clock (FreshFeed, in this simulation only), and price(coin, USDC) must
///                    be non-zero and within 2% of the sanity price POOL_PRICES (USDC per coin x 1e18, coins.py --check)
///   plan()           sends nothing: prints the rows and the batch's size
/// Run only through script/mainnet.sh (check coins / live coins).
contract MainnetCoins is SafeOwner {
    /// Safe 1.4.1's MultiSendCallOnly: no delegatecall inside the batch (code hash read on Ethereum, Base and Unichain 2026-12-01,
    /// the same as on Robinhood Chain: script/RobinhoodStocks.s.sol).
    address internal constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;
    bytes32 internal constant MULTISEND_CODEHASH = 0xecd5bd14a08c5d2122379900b2f272bdf107a7e92423c10dd5fe3254386c9939;
    uint256 internal constant MAX_DIFF_BPS = 200; // 2%, as script/coins.py

    struct Row {
        string symbol;
        address token;
        address feed;
        uint32 ageLimit;
        uint8 feedDecimals;
        uint8 tokenDecimals;
        string description;
        uint256 poolPriceE18; // USDC per coin x 1e18 from the deepest hookless pool when coins.py wrote the file
    }

    function _chain() internal view {
        require(block.chainid == 1 || block.chainid == 8453 || block.chainid == 130, "not Ethereum, Base or Unichain");
    }

    function _json() internal view returns (string memory json) {
        _chain();
        json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".coins.json"));
        require(vm.parseJsonUint(json, ".chainId") == block.chainid, "the coins file is not this chain's");
    }

    /// The source, from the coins file AND the kit's record (deployments/<id>.mandate.json): both must name it.
    function source() public view returns (ChainlinkSource src) {
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".mandate.json"));
        src = ChainlinkSource(vm.parseJsonAddress(_json(), ".source"));
        require(address(src) == vm.parseJsonAddress(rec, ".source"), "the coins file and the record name different sources");
    }

    function usdc() public view returns (address) {
        return vm.parseJsonAddress(_json(), ".usdc");
    }

    function rows() public view returns (Row[] memory r) {
        string memory json = _json();
        uint256 n = vm.parseJsonUint(json, ".list.count");
        r = new Row[](n);
        if (n == 0) return r;
        string[] memory sym = vm.parseJsonStringArray(json, ".list.symbol");
        address[] memory token = vm.parseJsonAddressArray(json, ".list.token");
        address[] memory feed = vm.parseJsonAddressArray(json, ".list.feed");
        uint256[] memory limit = vm.parseJsonUintArray(json, ".list.ageLimit");
        uint256[] memory fdec = vm.parseJsonUintArray(json, ".list.feedDecimals");
        uint256[] memory tdec = vm.parseJsonUintArray(json, ".list.tokenDecimals");
        string[] memory desc = vm.parseJsonStringArray(json, ".list.description");
        uint256[] memory pool = vm.parseJsonUintArray(json, ".list.poolPriceE18");
        require(
            sym.length == n && token.length == n && feed.length == n && limit.length == n && fdec.length == n
                && tdec.length == n && desc.length == n && pool.length == n,
            "ragged rows"
        );
        for (uint256 i; i < n; i++) {
            require(limit[i] > 0 && limit[i] <= type(uint32).max, string.concat(sym[i], ": age limit"));
            require(fdec[i] <= 18 && tdec[i] <= 36, string.concat(sym[i], ": decimals"));
            for (uint256 j; j < i; j++) {
                require(token[j] != token[i], string.concat(sym[i], ": listed twice"));
            }
            r[i] = Row(sym[i], token[i], feed[i], uint32(limit[i]), uint8(fdec[i]), uint8(tdec[i]), desc[i], pool[i]);
        }
    }

    /// The batch: one addCoin per row, packed for MultiSendCallOnly (operation 0, value 0).
    function batch(ChainlinkSource src, Row[] memory r) public pure returns (bytes memory packed) {
        for (uint256 i; i < r.length; i++) {
            bytes memory addCoin =
                abi.encodeCall(ChainlinkSource.addCoin, (Currency.wrap(r[i].token), IAggregator(r[i].feed), r[i].ageLimit));
            packed = bytes.concat(packed, abi.encodePacked(uint8(0), address(src), uint256(0), addCoin.length, addCoin));
        }
    }

    /// The Safe's one transaction (execTransaction to MultiSendCallOnly, operation 1), signed by `sender`'s own call: Safe 1.4.1
    /// takes a signature (r = the owner, s = 0, v = 1) from msg.sender as approved.
    function safeCall(ChainlinkSource src, Row[] memory r, address sender) public pure returns (bytes memory) {
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", batch(src, r));
        bytes memory signature = abi.encodePacked(uint256(uint160(sender)), uint256(0), uint8(1));
        return abi.encodeCall(ISafe.execTransaction, (MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), signature));
    }

    function _before(ChainlinkSource src, Row[] memory r) internal view {
        for (uint256 i; i < r.length; i++) {
            (IAggregator f,,, uint40 activeAt,) = src.feeds(Currency.wrap(r[i].token));
            require(address(f) == address(0) && activeAt == 0, string.concat(r[i].symbol, ": the source lists it already (run script/coins.py)"));
            require(
                keccak256(bytes(IDescribed(r[i].feed).description())) == keccak256(bytes(r[i].description)),
                string.concat(r[i].symbol, ": the feed's description")
            );
            require(IAggregator(r[i].feed).decimals() == r[i].feedDecimals, string.concat(r[i].symbol, ": the feed's decimals"));
            require(IDecimalsOf(r[i].token).decimals() == r[i].tokenDecimals, string.concat(r[i].symbol, ": the token's decimals"));
            (uint80 round, int256 answer,, uint256 updatedAt,) = IAggregator(r[i].feed).latestRoundData();
            require(round != 0 && answer > 0 && updatedAt <= block.timestamp, string.concat(r[i].symbol, ": the feed's answer"));
            require(block.timestamp - updatedAt <= r[i].ageLimit, string.concat(r[i].symbol, ": the feed's answer is older than its age limit"));
        }
    }

    function _safe(ChainlinkSource src, address sender) internal view returns (ISafe safe) {
        require(MULTISEND.codehash == MULTISEND_CODEHASH, "not Safe 1.4.1's MultiSendCallOnly");
        safe = ISafe(src.owner());
        require(address(safe) == vm.parseJsonAddress(_json(), ".safe"), "the source's owner is not the coins file's Safe");
        address[] memory owners = safe.getOwners();
        require(owners.length == 1 && owners[0] == sender && safe.getThreshold() == 1, "the Safe is not the sender's alone, threshold 1");
    }

    function plan() external view {
        ChainlinkSource src = source();
        Row[] memory r = rows();
        _before(src, r);
        for (uint256 i; i < r.length; i++) {
            console2.log("coin", r[i].symbol, r[i].token, r[i].feed);
        }
        console2.log("coins", r.length, "batch bytes", batch(src, r).length);
    }

    /// Sends nothing: the Safe and the exact calldata script/mainnet.sh sends to it, for the live node's own gas estimate.
    function payload(address sender) external view {
        ChainlinkSource src = source();
        Row[] memory r = rows();
        require(r.length > 0, "nothing to list on this network");
        _before(src, r);
        ISafe safe = _safe(src, sender);
        console2.log("SAFE", address(safe));
        console2.log("SOURCE", address(src));
        console2.log("ROWS", r.length);
        console2.log("SAFENONCE", safe.nonce());
        console2.logBytes(safeCall(src, r, sender));
    }

    /// Sends nothing: after the send, every coin is read back (its feed, both decimals, its age limit, a start time).
    function readback() external view {
        ChainlinkSource src = source();
        Row[] memory r = rows();
        uint256 last;
        for (uint256 i; i < r.length; i++) {
            (IAggregator f, uint8 fdec, uint8 tdec, uint40 activeAt, uint32 limit) = src.feeds(Currency.wrap(r[i].token));
            require(
                address(f) == r[i].feed && fdec == r[i].feedDecimals && tdec == r[i].tokenDecimals && limit == r[i].ageLimit
                    && activeAt != 0,
                string.concat(r[i].symbol, ": the coin")
            );
            if (activeAt > last) last = activeAt;
            console2.log("ok coin", r[i].symbol, activeAt);
        }
        console2.log("READ", r.length);
        console2.log("COUNTS_FROM", last);
    }

    /// The source's price of `coin` in USDC (USDC per whole coin x 1e18), or 0 when the source answers none.
    function priceE18(ChainlinkSource src, Row memory row, address usdc_) public view returns (uint256) {
        (uint160 sqrtP,) = src.price(Currency.wrap(row.token), Currency.wrap(usdc_));
        if (sqrtP == 0) return 0;
        // raw USDC per raw coin = sqrtP^2 / 2^192; x 10^coinDecimals / 10^usdcDecimals = USDC per coin
        uint256 x = FullMath.mulDiv(sqrtP, sqrtP, 1 << 96);
        return FullMath.mulDiv(x, 1e18 * 10 ** row.tokenDecimals, (1 << 96) * 10 ** IDecimalsOf(usdc_).decimals());
    }

    function _fresh(address feed) internal {
        if (feed.code.length == type(FreshFeed).runtimeCode.length) return;
        (uint80 round, int256 answer,,,) = IAggregator(feed).latestRoundData();
        uint8 dec = IAggregator(feed).decimals();
        vm.etch(feed, type(FreshFeed).runtimeCode);
        vm.store(feed, bytes32(uint256(0)), bytes32(uint256(answer)));
        vm.store(feed, bytes32(uint256(1)), bytes32(uint256(dec)));
        vm.store(feed, bytes32(uint256(2)), bytes32(uint256(round)));
    }

    /// SIMULATION ONLY (never broadcast): see the contract's notes. POOL_PRICES: the sanity prices, one per row, in row order.
    function priced() external {
        ChainlinkSource src = source();
        Row[] memory r = rows();
        address usdc_ = usdc();
        uint256[] memory pool = vm.envUint("POOL_PRICES", ",");
        require(pool.length == r.length, "POOL_PRICES: one per row");
        uint256 last;
        for (uint256 i; i < r.length; i++) {
            (,,, uint40 activeAt,) = src.feeds(Currency.wrap(r[i].token));
            require(activeAt > block.timestamp, string.concat(r[i].symbol, ": not listed, or counting already"));
            require(priceE18(src, r[i], usdc_) == 0, string.concat(r[i].symbol, ": priced before the wait"));
            if (activeAt > last) last = activeAt;
        }
        console2.log("ZERO_BEFORE_WAIT", r.length);
        (IAggregator usdcFeed,,,,) = src.feeds(Currency.wrap(usdc_));
        _fresh(address(usdcFeed));
        for (uint256 i; i < r.length; i++) {
            _fresh(r[i].feed);
        }
        vm.warp(last + 60);
        uint256 ok;
        for (uint256 i; i < r.length; i++) {
            uint256 p = priceE18(src, r[i], usdc_);
            require(p != 0, string.concat(r[i].symbol, ": no price after the wait"));
            uint256 diff = p > pool[i] ? p - pool[i] : pool[i] - p;
            uint256 bps = diff * 10_000 / pool[i];
            console2.log(string.concat("priced ", r[i].symbol, " source x1e18 ", vm.toString(p), " pool x1e18 ", vm.toString(pool[i]), " diff bps ", vm.toString(bps)));
            require(bps <= MAX_DIFF_BPS, string.concat(r[i].symbol, ": the source's price is over 2% from the pool's"));
            ok++;
        }
        console2.log("PRICED", ok);
    }
}
