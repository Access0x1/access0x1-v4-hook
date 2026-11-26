// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {ICredentialSbt} from "./HumanStage.sol";
import {UnichainSepoliaPot} from "./UnichainSepoliaPot.s.sol";

/// The judges' World ID path on Unichain Sepolia (1301), WORLD-PLAN gate G-J1: the live pot (script/UnichainSepoliaPot.s.sol) names
/// its human check, ONCE and for ever, as the Access0x1 badge minted per World ID. What is sent and what the fork proves is
/// script/HumanStage.sol, the one source for every chain:
///   human()          SENDS 4 transactions from the deployer (HumanStage._sendHuman): the badge contract, the Safe's grant of the
///                    issuer role to ISSUER, HumanCheck, the Safe's setHuman on the pot.
///   rehearseHuman()  ON A FORK ONLY, after human() (the wrapper proves a second setHuman is refused, by an eth_call from the Safe: a
///                    broadcasting script runs each impersonated call as its own transaction, which the Safe's 0 ETH cannot pay for):
///                    HumanStage._rehearseHuman on the pot's own pool.
/// Run only through script/unichain-sepolia.sh (check human, live human). Nothing in this file holds a key that signs on chain.
contract UnichainSepoliaHuman is UnichainSepoliaPot {
    function human() external returns (address badges, HumanCheck check) {
        require(block.chainid == 1301, "Unichain Sepolia only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        require(pot.safe() == safeAddress(msg.sender), "the pot's Safe is not the deployer's estate Safe");
        return _sendHuman(pot, vm.envAddress("ISSUER"));
    }

    function rehearseHuman() external {
        require(block.chainid == 1301 && vm.envBool("FORK"), "on a fork of Unichain Sepolia only");
        HumanRebate pot = HumanRebate(payable(vm.envAddress("POT")));
        PoolKey memory k = potKey(address(pot.hook()));
        _rehearseHuman(
            pot, ICredentialSbt(vm.envAddress("BADGES")), HumanCheck(vm.envAddress("CHECK")), vm.envAddress("STRANGER"), k
        );
    }
}
