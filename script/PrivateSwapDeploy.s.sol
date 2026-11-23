// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {Mandate} from "../src/Mandate.sol";
import {PrivateSwap, IEligibility} from "../src/helpers/PrivateSwap.sol";

/// PrivateSwap beside the live Mandate hook on Unichain Sepolia (plan 08 part S). Test network only: it refuses any other chain.
/// Everything comes from the environment, nothing is written here:
///   HOOK         the hook of deployments/1301.mandate.json (checked: holds code, its poolManager() is Unichain Sepolia's)
///   ISSUER       the address of the badge issuer's key (the signer of PrivateBinding); not zero
///   GUARDIAN     the owner's Safe, the only account that may block an ID; must hold code (a Safe, never a plain key)
///   ELIGIBILITY  optional, zero on Unichain Sepolia (no Stock Tokens there)
/// After the deploy it reads every immutable back and prints the one line to put in the record as "privateSwap".
contract PrivateSwapDeploy is Script {
    address internal constant MANAGER = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC; // Uniswap v4, Unichain Sepolia

    function run() external returns (PrivateSwap desk) {
        require(block.chainid == 1301, "Unichain Sepolia (1301) only");
        Mandate hook = Mandate(vm.envAddress("HOOK"));
        address issuer = vm.envAddress("ISSUER");
        address guardian = vm.envAddress("GUARDIAN");
        address eligibility = vm.envOr("ELIGIBILITY", address(0));
        require(address(hook).code.length != 0, "HOOK holds no code");
        require(address(hook.poolManager()) == MANAGER, "HOOK is not on Unichain Sepolia's PoolManager");
        require(issuer != address(0), "ISSUER is zero");
        require(guardian.code.length != 0, "GUARDIAN must be the Safe (it holds no code)");

        vm.startBroadcast();
        desk = new PrivateSwap(hook, issuer, guardian, IEligibility(eligibility));
        vm.stopBroadcast();

        require(address(desk.hook()) == address(hook), "read back: hook");
        require(address(desk.manager()) == MANAGER, "read back: manager");
        require(desk.issuer() == issuer && desk.guardian() == guardian, "read back: issuer or guardian");
        require(address(desk.eligibility()) == eligibility, "read back: eligibility");
        console2.log("privateSwap", address(desk));
    }
}
