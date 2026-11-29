// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {MainnetKit} from "./MainnetKit.s.sol";
import {HumanStage, ICredentialSbt} from "./HumanStage.sol";

/// World ID's payback on Ethereum (1), Base (8453) and Unichain (130), the networks of script/MainnetKit.s.sol (owner, 2026-11-26: "do
/// the split, world id payback first"; 2026-11-29: "we cant just leave world id out of it"): the pot of stage 1 (POT, read by the
/// wrapper from deployments/<id>.mandate.json, or the fork's own stage 1) fills from its 1,000 of 10,000 on both payout lists of the
/// pool and names no human check, so it pays nobody back. This stage names it, once and for ever; on Ethereum the draw (TipJar, VRF)
/// comes later and reuses the same badges and check. What is sent and what the fork proves is script/HumanStage.sol, the one source
/// for every chain (Robinhood Chain's is script/RobinhoodHuman.s.sol):
///   human()          SENDS 4 transactions from the deployer, the Safe's one owner (threshold 1, so it signs the Safe's two calls in
///                    the same run): the badge contract (CredentialSbt, admin = the Safe alone) through CreateX at its one address,
///                    the Safe's grant of the issuer role to ISSUER (the KMS key the server signs vouchers with), HumanCheck (no
///                    Address Book, the badges, keccak256("access0x1.human")) through CreateX at its one address, the Safe's setHuman
///                    on the pot. Naming the check needs no pool: it may go out before the pool stage or after it.
///   rehearseHuman()  ON A FORK ONLY, after human() and after a stand-in provider joined the pool (its first deposit is small):
///                    HumanStage._rehearseHuman on the pool.
/// Run only through script/mainnet.sh (<chain> check human, live human). Nothing in this file holds a key that signs on chain.
contract MainnetHuman is MainnetKit, HumanStage {
    /// @dev small next to the stand-in provider's join on the fork (script/mainnet.sh REHEARSAL_SEEDS: 0.03 ETH and 60 USDC), so
    ///      every swap stays inside the pool's opening range, and large enough that the pot's tenth of the share list is not rounded
    ///      to nothing in USDC
    function _strangerIn() internal pure override returns (uint256) {
        return 0.001 ether;
    }

    function _humanIn() internal pure override returns (uint256) {
        return 0.0003 ether;
    }

    function _humanChain() internal view {
        require(block.chainid == 1 || block.chainid == 8453 || block.chainid == 130, "Ethereum, Base or Unichain only");
    }

    /// The badges, the check, and manifest_: every contract the stage created, as kit()'s: `Name:address:constructor arguments;`, for the verification
    function human() external returns (address badges, HumanCheck check, string memory manifest_) {
        _humanChain();
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        require(address(pot).code.length != 0, "POT has no code");
        require(pot.safe() == vm.envAddress("SAFE"), "the pot's Safe is not the record's Safe");
        require(address(pot.hook()) == vm.envAddress("HOOK"), "the pot's hook is not the record's hook");
        (badges, check) = _sendHuman(pot, vm.envAddress("ISSUER"));
        manifest_ = manifest;
    }

    function rehearseHuman() external {
        _humanChain();
        require(vm.envBool("FORK"), "on a fork only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        PoolKey memory k = key(address(pot.hook()));
        _rehearseHuman(
            pot, ICredentialSbt(vm.envAddress("BADGES")), HumanCheck(vm.envAddress("CHECK")), vm.envAddress("STRANGER"), k
        );
    }
}
