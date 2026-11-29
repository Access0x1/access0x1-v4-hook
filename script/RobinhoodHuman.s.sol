// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {RobinhoodChain} from "./RobinhoodChain.s.sol";
import {HumanStage, ICredentialSbt} from "./HumanStage.sol";

/// World ID's payback on Robinhood Chain (4663) (owner, 2026-11-29: "we cant just leave world id out of it"): the pot of stage 1
/// (POT, from deployments/4663.mandate.json or the fork's own stage 1) sits at 1,000 of 10,000 on both payout lists of the
/// USDG/NVDA and TSLA/USDG pools and names no human check, so it pays nobody back. This stage names it, once and for ever, with
/// the SAME sends as Ethereum, Base and Unichain (script/HumanStage.sol, the one source): the badge contract (CredentialSbt, admin =
/// the Safe alone) and HumanCheck, each through CreateX at its one address, the Safe's grant of the issuer role to ISSUER (the KMS
/// key the server signs vouchers with), the Safe's setHuman on the pot. Naming the check needs no pool: it may go out before the
/// pools stage or after it.
///   human()          SENDS those 4 transactions from the deployer, the Safe's one owner (threshold 1).
///   joinAny()        ON A FORK ONLY: a stand-in provider joins the USDG/NVDA pool beside its first deposit (JOIN0 USDG, JOIN1 NVDA).
///   rehearseHuman()  ON A FORK ONLY, after human() and the pools: HumanStage._rehearseHuman on the USDG/NVDA pool. Its coin0 is USDG,
///                    a token: the wrapper gives the stranger and the badge holder their USDG on the fork first.
/// Run only through script/robinhood.sh (check human, live human). Nothing in this file holds a key that signs on chain.
contract RobinhoodHuman is RobinhoodChain, HumanStage {
    using PoolIdLibrary for PoolKey;

    /// @dev 5 USDG a stranger's swap, 2 USDG the holder's: small next to the rehearsal's 100 USDG first deposit, large enough that
    ///      the pot's tenth of the share list is not rounded to nothing in NVDA
    function _strangerIn() internal pure override returns (uint256) {
        return 5e6;
    }

    function _humanIn() internal pure override returns (uint256) {
        return 2e6;
    }

    /// The badges, the check, and manifest_: every contract the stage created, as kit()'s: `Name:address:constructor arguments;`, for the verification
    function human() external returns (address badges, HumanCheck check, string memory manifest_) {
        require(block.chainid == 4663, "Robinhood Chain only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        require(address(pot).code.length != 0, "POT has no code");
        require(pot.safe() == vm.envAddress("SAFE"), "the pot's Safe is not the record's Safe");
        require(address(pot.hook()) == vm.envAddress("HOOK"), "the pot's hook is not the record's hook");
        (badges, check) = _sendHuman(pot, vm.envAddress("ISSUER"));
        manifest_ = manifest;
    }

    function joinAny() external {
        require(block.chainid == 4663 && vm.envBool("FORK"), "on a fork of Robinhood Chain only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        PoolKey memory k = nvdaKey(address(hook));
        uint256 max0 = vm.envUint("JOIN0");
        uint256 max1 = vm.envUint("JOIN1");
        uint256 id = uint256(PoolId.unwrap(k.toId()));
        require(hook.totalSupply(id) != 0, "the pool holds no first deposit");
        require(hook.balanceOf(msg.sender, id) == 0, "the provider already holds shares");
        Store.Book memory b = hook.bookOf(k.toId());
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(MANAGER, k.toId());
        uint256 shares = uint256(
            LiquidityAmounts.getLiquidityForAmounts(
                sqrtP, TickMath.getSqrtPriceAtTick(b.lower), TickMath.getSqrtPriceAtTick(b.upper), max0, max1
            )
        ) * 99 / 100;
        vm.startBroadcast();
        IERC20(USDG).approve(address(hook), max0);
        IERC20(NVDA).approve(address(hook), max1);
        hook.join(k, shares, max0, max1, msg.sender, block.timestamp + 1 hours);
        vm.stopBroadcast();
        require(hook.balanceOf(msg.sender, id) != 0, "the provider's shares");
        console2.log("JOINED", hook.balanceOf(msg.sender, id));
    }

    function rehearseHuman() external {
        require(block.chainid == 4663 && vm.envBool("FORK"), "on a fork of Robinhood Chain only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        PoolKey memory k = nvdaKey(address(pot.hook()));
        _rehearseHuman(
            pot, ICredentialSbt(vm.envAddress("BADGES")), HumanCheck(vm.envAddress("CHECK")), vm.envAddress("STRANGER"), k
        );
    }
}
