// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {Mandate} from "../src/Mandate.sol";
import {MandateFill} from "../src/helpers/MandateFill.sol";
import {IWETH9} from "../src/interfaces/IUniswapX.sol";
import {OneAddress} from "./utils/OneAddress.sol";

interface IReactorPermit2 {
    function permit2() external view returns (address);
}

/// MandateFill on every network where Mandate and UniswapX both run, one network at a time: Ethereum first, then Base, Unichain,
/// Robinhood Chain. ONE creation through CreateX's CREATE3 at the "MandateFill" salt, so the filler has one address on every
/// network (script/utils/OneAddress.sol), with that network's UniswapX reactors and WETH. No owner and nothing to set after.
/// Run only through script/mandate-fill.sh.
contract MandateFillKit is OneAddress {
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    /// UniswapX's reactors per network, from Uniswap/UniswapX README (read 2026-12-01), each read on chain the same day (code
    /// present, `permit2()` answers Permit2): Ethereum V2 Dutch, V3 Dutch and Exclusive Dutch; Base V3 Dutch and Priority;
    /// Unichain and Robinhood Chain V3 Dutch. A network with none is refused.
    function reactorsOf(uint256 chainId) public pure returns (address[] memory r) {
        if (chainId == 1) {
            r = new address[](3);
            r[0] = 0x00000011F84B9aa48e5f8aA8B9897600006289Be; // V2 Dutch
            r[1] = 0x0000000015757c461808EA25Eb309638B62681cf; // V3 Dutch
            r[2] = 0x6000da47483062A0D734Ba3dc7576Ce6A0B645C4; // Exclusive Dutch
        } else if (chainId == 8453) {
            r = new address[](2);
            r[0] = 0x000000008a8330B5d1F43A62Bf4C673A49f27ba0; // V3 Dutch
            r[1] = 0x000000001Ec5656dcdB24D90DFa42742738De729; // Priority
        } else if (chainId == 130) {
            r = new address[](1);
            r[0] = 0x000000005aF66799D1a6317714D66800f9CA1406; // V3 Dutch
        } else if (chainId == 4663) {
            r = new address[](1);
            r[0] = 0x000000007A1C8e570011EeDF86A2A35593013cBA; // V3 Dutch
        }
    }

    /// Wrapped ether per network (Ethereum's canonical WETH9; the OP Stack predeploy on Base and Unichain; Robinhood Chain's WETH,
    /// the one its v4 pools and the kit's StockGate use).
    function wethOf(uint256 chainId) public pure returns (address) {
        if (chainId == 1) return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
        if (chainId == 8453 || chainId == 130) return 0x4200000000000000000000000000000000000006;
        if (chainId == 4663) return 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
        return address(0);
    }

    /// The filler's constructor arguments on this network.
    function fillArgs() public view returns (bytes memory) {
        return abi.encode(HOOK, reactorsOf(block.chainid), wethOf(block.chainid));
    }

    /// Sends nothing: refuses a network without the hook, a reactor or WETH, reads each reactor's Permit2, prints where the filler
    /// lands.
    function checkNet() public view returns (address filler) {
        checkCreateX();
        require(HOOK.code.length != 0, "no Mandate hook here");
        address[] memory r = reactorsOf(block.chainid);
        require(r.length != 0, "no UniswapX reactor known on this network");
        for (uint256 i; i < r.length; ++i) {
            require(r[i].code.length != 0, "a reactor holds no code");
            require(IReactorPermit2(r[i]).permit2() == PERMIT2, "a reactor does not answer Permit2");
            console2.log("REACTOR", r[i]);
        }
        address w = wethOf(block.chainid);
        require(w.code.length != 0, "no WETH code");
        console2.log("WETH", w);
        filler = addressOf("MandateFill");
        console2.log("MANDATE_FILL", filler);
    }

    /// @notice The one creation, read back. Returns the manifest ("MandateFill:address:arguments;") that
    ///         script/utils/explorer_verify.py reads from the broadcast record to verify it.
    function fill() external returns (string memory manifest_) {
        require(msg.sender == DEPLOYER, "the deployer sends the kit");
        checkNet();
        vm.startBroadcast();
        address got = _deployOne("MandateFill", type(MandateFill).creationCode, fillArgs());
        vm.stopBroadcast();
        checkFill(got);
        console2.log("FILL", got);
        manifest_ = manifest;
    }

    /// The read-back of every immutable.
    function checkFill(address fillAt) public view {
        require(fillAt.code.length != 0, "no code at the filler");
        MandateFill f = MandateFill(payable(fillAt));
        require(address(f.hook()) == HOOK, "filler: hook");
        require(address(f.manager()) == address(Mandate(payable(HOOK)).poolManager()), "filler: manager");
        require(address(f.weth()) == wethOf(block.chainid), "filler: WETH");
        address[] memory r = reactorsOf(block.chainid);
        address[3] memory slots = [f.reactor0(), f.reactor1(), f.reactor2()];
        for (uint256 i; i < 3; ++i) {
            require(slots[i] == (i < r.length ? r[i] : address(0)), "filler: reactors");
            if (i < r.length) require(f.isReactor(r[i]), "filler: a reactor refused");
        }
        require(!f.isReactor(address(0)) && !f.isReactor(DEPLOYER), "filler: someone else is a reactor");
        require(f.MAX_HOPS() == 4, "filler: MAX_HOPS");
    }
}
