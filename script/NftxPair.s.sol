// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Price} from "../src/libraries/Price.sol";

/// Opens Mandate's OWN pool for an NFTX floor token against a quote token (USDG, or another ERC-20).
/// A floor token is a plain ERC-20 from NFTX's Locker, so nothing of NFTX is called here, and NFTX's own
/// pools and hook are not touched: a v4 pool names exactly one hook, and this pool names Mandate.
/// Every address comes from the environment. Rehearse on a fork only:
///   forge script script/NftxPair.s.sol --fork-url "$RPC_URL" --sender "$CURATOR" --skip-simulation
///
/// Attribution: a forge script cannot append an ERC-8021 suffix to the transaction it builds. To carry a
/// builder code, send the same `open` call with cast instead: data = calldata + `script/suffix.sh` (BUILDER_CODE).
///
///   HOOK         the deployed Mandate
///   FLOOR_TOKEN  the collection's floor token (confirm it on chain against NFTX's Locker first)
///   QUOTE_TOKEN  USDG or another ERC-20 (native ETH pools are not supported by this build)
///   SOURCE       a price source on the hook's approved list that has a LIVE price for this pair
///   CURATOR      the account that opens and steers the pool (the script's sender)
contract NftxPair is Script {
    function run() external returns (PoolId id) {
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        address floor = vm.envAddress("FLOOR_TOKEN");
        address quote = vm.envAddress("QUOTE_TOKEN");
        address source = vm.envAddress("SOURCE");
        address curator = vm.envAddress("CURATOR");
        (address a, address b) = floor < quote ? (floor, quote) : (quote, floor);
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(a),
            currency1: Currency.wrap(b),
            fee: uint24(vm.envOr("FEE", uint256(3000))),
            tickSpacing: int24(int256(vm.envOr("TICK_SPACING", uint256(60)))),
            hooks: IHooks(address(hook))
        });
        // There is no Chainlink feed for an NFT collection's floor unless one is shown to exist. Without a
        // live price the hook refuses to open the pool (NoPrice): the rule is kept, no price is invented here.
        (bool live,) = Price.read(source, key.currency0, key.currency1, vm.envOr("MAX_AGE", uint256(3600)));
        require(live, "SOURCE has no live Chainlink price for this pair: the pool cannot open");
        Store.Settings memory s = Store.Settings({
            curator: curator,
            feeCapBps: uint16(vm.envOr("FEE_CAP_BPS", uint256(0))),
            vestPeriod: uint32(vm.envOr("VEST_PERIOD", uint256(30 days))),
            maxAge: uint32(vm.envOr("MAX_AGE", uint256(3600))),
            source: source,
            widthMin: int24(int256(vm.envOr("WIDTH_MIN", uint256(600)))),
            widthMax: int24(int256(vm.envOr("WIDTH_MAX", uint256(12000)))),
            offsetMax: int24(int256(vm.envOr("OFFSET_MAX", uint256(120)))),
            capacity: uint128(vm.envOr("CAPACITY", uint256(1e30))),
            feeBase: 0,
            feeCap: 0,
            gapSlope: 0,
            moveSlope: 0,
            flow: 0,
            receipts: 0,
            payeeRegistry: address(0),
            windowStart: 0,
            windowEnd: 0,
            router: address(0),
            standing: 0,
            shareBps: 0,
            registry: address(0),
            plugin: address(0),
            gate: 0,
            gateRoot: bytes32(0),
            gateVerifier: address(0)
        });
        vm.startBroadcast(curator);
        id = hook.open(key, s, int24(int256(vm.envOr("WIDTH", uint256(2400)))));
        vm.stopBroadcast();
        console2.logBytes32(PoolId.unwrap(id));
    }
}
