// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {WorldHumanRegistry, IWorldIDVerifier} from "src/WorldHumanRegistry.sol";

/// @title DeployWorldHumanRegistry
/// @notice Deploys the proven-humans registry against World ID's own on-chain verifier for this chain.
/// @dev Run with `--sig 'run(uint64,string)' <rpId> human`. rpId is required: the numeric relying-party id behind the app's `rp_…` id in World's Developer Portal. A proof
///      only verifies for the RP it was requested by, so a wrong id makes every proof fail; nothing defaults it.
///      base is the text before the year number in the action ("human" gives "human-55" in 2026), and must match the
///      action created in the portal. The verifier is World's own, from the table below; nothing is read from the
///      environment.
contract DeployWorldHumanRegistry is Script {
    function verifierFor(uint256 chainId) public pure returns (address) {
        if (chainId == 480) return 0x00000000009E00F9FE82CfeeBB4556686da094d7; // World Chain: WorldIDVerifier
        if (chainId == 5042) return 0x304E14e4dC0508C0927e3b307a2C18422C07E394; // Arc: WorldIDSatellite
        return address(0);
    }

    function run(uint64 rpId, string memory base) external returns (WorldHumanRegistry reg) {
        IWorldIDVerifier verifier = IWorldIDVerifier(verifierFor(block.chainid));
        require(address(verifier) != address(0), "no World ID verifier known for this chain");
        require(address(verifier).code.length > 0, "no code at the World ID verifier address on this chain");
        require(rpId != 0, "rpId must be the app's numeric relying-party id");
        require(bytes(base).length > 0, "base must name the action, e.g. human");

        vm.broadcast();
        reg = new WorldHumanRegistry(verifier, rpId, base);

        uint256 epoch = block.timestamp / reg.EPOCH();
        console.log("WorldHumanRegistry", address(reg));
        console.log("verifier", address(verifier));
        console.log("rpId", uint256(rpId));
        console.log("action to create in the portal:", reg.actionText(epoch));
        console.log("credential id (bytes32) a pool names:");
        console.logBytes32(reg.HUMAN());
    }
}
