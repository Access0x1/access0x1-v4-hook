// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {MainnetKit} from "./MainnetKit.s.sol";
import {HumanStage, ICredentialSbt} from "./HumanStage.sol";

/// World ID's payback on Ethereum (1), first and on its own (owner, 2026-11-26: "do the split, world id payback first"): the pot of
/// stage 1 (POT, read by the wrapper from deployments/1.mandate.json) fills from its 1,000 of 10,000 on both payout lists of the pool
/// and names no human check, so it pays nobody back. This stage names it, once and for ever; the draw (TipJar, VRF) comes later and
/// reuses the same badges and check. What is sent and what the fork proves is script/HumanStage.sol, the one source for every chain:
///   human()          SENDS 4 transactions from the deployer, the Safe's one owner (threshold 1, so it signs the Safe's two calls in
///                    the same run): the badge contract (CredentialSbt, admin = the Safe alone), the Safe's grant of the issuer role to
///                    ISSUER (the KMS key the server signs vouchers with), HumanCheck (no Address Book, the badges,
///                    keccak256("access0x1.human")), the Safe's setHuman on the pot.
///   rehearseHuman()  ON A FORK ONLY, after human() and after a stand-in provider joined the pool (it opened empty on 2026-11-26):
///                    HumanStage._rehearseHuman on the live pool.
/// Run only through script/mainnet.sh (ethereum check human, live human). Nothing in this file holds a key that signs on chain.
contract EthereumHuman is MainnetKit, HumanStage {
    /// @dev small next to the stand-in provider's join on the fork (script/mainnet.sh REHEARSAL_SEEDS: 0.03 ETH and 60 USDC), so
    ///      every swap stays inside the pool's opening range, and large enough that the pot's tenth of the share list is not rounded
    ///      to nothing in USDC
    function _strangerIn() internal pure override returns (uint256) {
        return 0.001 ether;
    }

    function _humanIn() internal pure override returns (uint256) {
        return 0.0003 ether;
    }

    function human() external returns (address badges, HumanCheck check) {
        require(block.chainid == 1, "Ethereum only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        require(address(pot).code.length != 0, "POT has no code");
        require(pot.safe() == vm.envAddress("SAFE"), "the pot's Safe is not the record's Safe");
        require(address(pot.hook()) == vm.envAddress("HOOK"), "the pot's hook is not the record's hook");
        return _sendHuman(pot, vm.envAddress("ISSUER"));
    }

    function rehearseHuman() external {
        require(block.chainid == 1 && vm.envBool("FORK"), "on a fork of Ethereum only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        PoolKey memory k = key(address(pot.hook()));
        _rehearseHuman(
            pot, ICredentialSbt(vm.envAddress("BADGES")), HumanCheck(vm.envAddress("CHECK")), vm.envAddress("STRANGER"), k
        );
    }
}
