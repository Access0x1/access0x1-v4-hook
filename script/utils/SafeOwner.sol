// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";

/// Safe 1.4.1, the calls the deploy scripts make (safe-global/safe-deployments, v1.4.1, "canonical").
interface ISafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
    function proxyCreationCode() external pure returns (bytes memory);
}

interface ISafe {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool success);
    function getOwners() external view returns (address[] memory);
    function getThreshold() external view returns (uint256);
    function nonce() external view returns (uint256);
}

/// The Safe that owns Mandate's price source on every main network: StockGate on Robinhood Chain (script/RobinhoodChain.s.sol),
/// ChainlinkSource on Ethereum, Base, Unichain and Arc (script/MainnetKit.s.sol). A source's owner can never change, so the Safe owns
/// it from its first block. The canonical proxy factory makes it with the same singleton, setup and salt on every chain, so it has
/// ONE address everywhere: the deployer as its one owner, threshold 1; more owners are added later in the Safe app.
abstract contract SafeOwner is Script {
    // address and code hash read on Robinhood Chain, Ethereum, Base, Unichain and Arc (2026-11-21): the same on each
    ISafeProxyFactory internal constant SAFE_FACTORY = ISafeProxyFactory(0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67);
    bytes32 internal constant SAFE_FACTORY_CODEHASH = 0x50c3cdc4074750a7a974204a716c999edd37482f907608d960b2b025ee0b3317;
    address internal constant SAFE_L2 = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762;
    bytes32 internal constant SAFE_L2_CODEHASH = 0xb1f926978a0f44a2c0ec8fe822418ae969bd8c3f18d61e5103100339894f81ff;
    address internal constant SAFE_FALLBACK = 0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99;
    bytes32 internal constant SAFE_FALLBACK_CODEHASH = 0x7c6007a5d711cea8dfd5d91f5940ec29c7f200fe511eb1fc1397b367af3c42f9;
    uint256 internal constant SAFE_SALT = uint256(keccak256("Mandate: the Safe that owns the price sources"));

    /// The factory, singleton and fallback handler hold the code read for Safe 1.4.1, or nothing is sent.
    function _checkSafeCode() internal view {
        require(address(SAFE_FACTORY).codehash == SAFE_FACTORY_CODEHASH, "not Safe 1.4.1's proxy factory");
        require(SAFE_L2.codehash == SAFE_L2_CODEHASH, "not Safe 1.4.1's L2 singleton");
        require(SAFE_FALLBACK.codehash == SAFE_FALLBACK_CODEHASH, "not Safe 1.4.1's fallback handler");
    }

    /// The estate Safe's address for `owner` on this chain: the canonical factory's CREATE2 of the same singleton, setup and salt.
    function safeAddress(address owner) public pure returns (address) {
        address[] memory owners = new address[](1);
        owners[0] = owner;
        bytes memory setup = abi.encodeCall(
            ISafe.setup, (owners, 1, address(0), "", SAFE_FALLBACK, address(0), 0, payable(address(0)))
        );
        bytes32 salt = keccak256(abi.encodePacked(keccak256(setup), SAFE_SALT));
        bytes memory code = abi.encodePacked(SAFE_FACTORY.proxyCreationCode(), uint256(uint160(SAFE_L2)));
        return vm.computeCreate2Address(salt, keccak256(code), address(SAFE_FACTORY));
    }

    /// The estate Safe, made in the caller's broadcast only when its address holds no code yet (a chain where an earlier kit made it
    /// keeps it: one Safe for every kit, fix round S8), with the calls it had already made before this run.
    function _estateSafe() internal returns (address safe, uint256 callsBefore) {
        safe = safeAddress(msg.sender);
        if (safe.code.length == 0) require(_safe() == safe, "the Safe landed elsewhere");
        else callsBefore = ISafe(safe).nonce();
    }

    /// A Safe 1.4.1 (L2 singleton, the standard fallback handler) with the deployer as its one owner.
    function _safe() internal returns (address) {
        address[] memory owners = new address[](1);
        owners[0] = msg.sender;
        bytes memory setup = abi.encodeCall(
            ISafe.setup, (owners, 1, address(0), "", SAFE_FALLBACK, address(0), 0, payable(address(0)))
        );
        return SAFE_FACTORY.createProxyWithNonce(SAFE_L2, setup, SAFE_SALT);
    }

    /// One call from the Safe, signed by the deployer as its one owner: a "pre-validated" signature (r = the owner,
    /// s = 0, v = 1), which the Safe accepts only when the owner itself sends the transaction. safeTxGas and gasPrice 0
    /// make the Safe revert the whole transaction if the call fails.
    function _viaSafe(address safe, address to, bytes memory data) internal {
        bytes memory signature = abi.encodePacked(uint256(uint160(msg.sender)), uint256(0), uint8(1));
        bool done = ISafe(safe).execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), signature);
        require(done, "the Safe's call failed");
    }

    /// Read back: the deployer is the Safe's one owner, threshold 1, and the Safe sent exactly `calls` calls.
    function _checkSafe(address safe, uint256 calls) internal view {
        address[] memory got = ISafe(safe).getOwners();
        require(got.length == 1 && got[0] == msg.sender && ISafe(safe).getThreshold() == 1, "the Safe's owners");
        require(ISafe(safe).nonce() == calls, "the Safe's call count");
    }
}
