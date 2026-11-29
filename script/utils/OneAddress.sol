// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";

/// The two CreateX functions the kits use (github.com/pcaversaccio/createx).
interface ICreateX {
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address newContract);
    function computeCreate3Address(bytes32 salt) external view returns (address computedAddress);
}

/// ONE address for every contract of Mandate's kit on every network: Ethereum (1), Base (8453), Unichain (130) and Robinhood
/// Chain (4663), as the Access0x1 router does (owner, 2026-11-29: "learn from access router ... that always does same create3
/// address").
///
/// Each contract is created with CREATE3 through CreateX. Its address then depends on two things only: the account that sends it
/// (DEPLOYER) and the salt. Not on its code, not on its constructor's arguments, not on the deployer's nonce. So the hook keeps
/// each network's own arguments (that network's PoolManager and price source) and its code unchanged, and still lands at one
/// address everywhere. Mined with CREATE2 (the kits before 2026-11-29), the address hashed the arguments too, and every network's
/// PoolManager differs, so the hook had another address on each.
///
/// NOTHING HERE IS UPGRADEABLE. CreateX's CREATE3 makes a 16-byte proxy with CREATE2, and that proxy CREATEs the contract once, with
/// its own creation code: the contract's code sits directly at its final address. The proxy is never called again, holds no code
/// pointer and forwards nothing; there is no proxy IN FRONT of the hook, no delegatecall, no admin, nothing that can swap its code
/// (Uniswap's hooklist refuses an upgradeable hook). The hook's own constructor runs AT the final address, so BaseHook's check of
/// the permission bits still applies. The rehearsal (script/utils/code_match.py) compares the deployed runtime code with this
/// commit's build, byte for byte outside the immutables.
///
/// The salt is `DEPLOYER (20 bytes) ‖ 0x00 ‖ 11 bytes`, which CreateX reads like this:
///   - the first 20 bytes equal the sender: only DEPLOYER can use it, so nobody can take one of these addresses on a network the
///     kit has not reached yet (a stranger who sends the same salt lands elsewhere);
///   - byte 21 is 0x00: the chain id is NOT mixed in (0x01 would mix it in and give every network another address);
///   - the last 11 bytes are the first 11 of keccak256(abi.encode(NAMESPACE, label, n)). `label` is the contract's own name, one
///     salt per contract TYPE, so an address always means one kind of contract; n is 0 for every type but the hook, whose n was
///     mined ONCE (below) so that its address ends in its permission bits. Never mined again per run: another n is another address.
///
/// What follows from "the address does not depend on the code": the address proves WHO deployed, not WHAT. Every kit reads each
/// contract back before it ends, and a second run on a network is refused (the address already holds code).
abstract contract OneAddress is Script {
    error NoCreateXOnThisNetwork();
    error NotTheCreateXThisKitKnows(bytes32 codehash);
    error AlreadyDeployedAt(string name, address where);
    error LandedElsewhere(string name, address expected, address actual);
    error NoHookSaltFound();

    ICreateX internal constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);
    /// keccak256 of CreateX's runtime code, read on Ethereum, Base, Unichain and Robinhood Chain on 2026-11-29 (11,838 bytes on each;
    /// `cast keccak "$(cast code 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed --rpc-url <rpc>)"`). A network where it differs is refused.
    bytes32 internal constant CREATEX_CODEHASH = 0xbd8a7ea8cfca7b4e5f5041d7d4b17bc317c5ce42cfbc42066a00cf26b43eb53f;
    /// keccak256 of the 16-byte proxy CreateX deploys for CREATE3 (its own `computeCreate3Address`).
    bytes32 internal constant CREATE3_PROXY_INITCODE_HASH = 0x21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f;

    /// The one account every address belongs to (the owner's keystore account "default"). Another sender gets other addresses.
    address internal constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    /// Changing this moves every address on every network: changed on purpose only, never per run.
    string internal constant NAMESPACE = "mandate.one-address.v1";

    /// The hook's permission bits (src/Mandate.sol getHookPermissions; docs: the 02 table): its address must end in them.
    uint160 internal constant HOOK_BITS = 0x28C8;
    /// Mined once on 2026-11-29 and fixed here, so every network sends the same salt:
    ///   forge script script/utils/OneAddress.sol:MineHook --sig 'run()'
    /// printed `try 26212` and `hook 0x0e35514B94E46FBd75Db57606173f72B3E0628c8` (an independent Python mine of the same rule found the
    /// same; test/script/OneAddress.t.sol mines again and must find exactly these).
    uint256 internal constant HOOK_TRY = 26212;
    address internal constant HOOK = 0x0e35514B94E46FBd75Db57606173f72B3E0628c8;

    /// One address in 16,384 ends in 14 given bits; this many tries cannot run out in practice.
    uint256 internal constant MAX_TRIES = 1_000_000;

    /// What the kit created in this run, one `Name:address:constructor arguments;` per contract, returned by kit() so the send's own
    /// record (broadcast/.../kit-latest.json, "returns") names every contract with its arguments for the verification step.
    string internal manifest;

    /// The salt of try `n` for the contract called `label`, as `deployer` sends it to CreateX.
    function oneSalt(address deployer, string memory label, uint256 n) public pure returns (bytes32 salt) {
        bytes32 tail = keccak256(abi.encode(NAMESPACE, label, n));
        salt = bytes32((uint256(uint160(deployer)) << 96) | (uint256(tail) >> 168));
    }

    /// The fixed salt of a contract type (n = 0), and of the hook (n = HOOK_TRY).
    function saltOf(string memory label) public pure returns (bytes32) {
        return oneSalt(DEPLOYER, label, keccak256(bytes(label)) == keccak256("Mandate") ? HOOK_TRY : 0);
    }

    /// Where a contract type lands on every network.
    function addressOf(string memory label) public pure returns (address) {
        return create3Address(DEPLOYER, saltOf(label));
    }

    /// Where CreateX puts a CREATE3 deployment sent by `deployer` with `salt` (byte 21 = 0x00), on any network. CreateX's own steps:
    /// the guarded salt, the proxy it makes with CREATE2, the contract that proxy creates with its first nonce. Hashed in scratch
    /// memory without moving the free memory pointer: mining calls this tens of thousands of times.
    function create3Address(address deployer, bytes32 salt) public pure returns (address hook) {
        address createX = address(CREATEX);
        bytes32 proxyHash = CREATE3_PROXY_INITCODE_HASH;
        assembly ("memory-safe") {
            let m := mload(0x40)
            // guarded = keccak256(bytes32(deployer) ‖ salt)
            mstore(m, deployer)
            mstore(add(m, 0x20), salt)
            let guarded := keccak256(m, 0x40)
            // proxy = keccak256(0xff ‖ CreateX ‖ guarded ‖ proxy initcode hash)[12:]
            mstore8(m, 0xff)
            mstore(add(m, 0x01), shl(96, createX))
            mstore(add(m, 0x15), guarded)
            mstore(add(m, 0x35), proxyHash)
            let proxy := and(keccak256(m, 0x55), 0xffffffffffffffffffffffffffffffffffffffff)
            // contract = keccak256(0xd6 ‖ 0x94 ‖ proxy ‖ 0x01)[12:]: the proxy's first CREATE
            mstore8(m, 0xd6)
            mstore8(add(m, 0x01), 0x94)
            mstore(add(m, 0x02), shl(96, proxy))
            mstore8(add(m, 0x16), 0x01)
            hook := and(keccak256(m, 0x17), 0xffffffffffffffffffffffffffffffffffffffff)
        }
    }

    /// The first try whose address ends in exactly HOOK_BITS (all 14 permission bits) and does not start with 0x91 (Uniswap's
    /// router does not pick up a hook there). Used once to find HOOK_TRY, and by the tests to prove it; never by a deploy.
    function mineHook(address deployer) public pure returns (uint256 n, address hook) {
        uint256 free;
        assembly ("memory-safe") {
            free := mload(0x40)
        }
        for (; n < MAX_TRIES; ++n) {
            hook = create3Address(deployer, oneSalt(deployer, "Mandate", n));
            // each try's abi.encode is scratch: give its memory back, or the loop pays for memory that grows every try
            assembly ("memory-safe") {
                mstore(0x40, free)
            }
            if (uint160(hook) & 0x3FFF != HOOK_BITS) continue;
            if (uint160(hook) >> 152 == 0x91) continue;
            return (n, hook);
        }
        revert NoHookSaltFound();
    }

    /// Refuses a network where CreateX is missing or is not the contract read on the four networks.
    function checkCreateX() public view {
        if (address(CREATEX).code.length == 0) revert NoCreateXOnThisNetwork();
        bytes32 codehash = address(CREATEX).codehash;
        if (codehash != CREATEX_CODEHASH) revert NotTheCreateXThisKitKnows(codehash);
    }

    /// One CREATE3 through CreateX, inside the caller's broadcast (so CreateX sees DEPLOYER as its sender): `name` at its one
    /// address, or a revert. A second run on a network is refused before anything is sent (the address already holds code); a
    /// contract that lands anywhere else stops the run. Adds the contract to the manifest.
    function _deployOne(string memory name, bytes memory creationCode, bytes memory args) internal returns (address got) {
        checkCreateX();
        address expected = addressOf(name);
        if (expected.code.length != 0) revert AlreadyDeployedAt(name, expected);
        got = CREATEX.deployCreate3(saltOf(name), abi.encodePacked(creationCode, args));
        if (got != expected || got.code.length == 0) revert LandedElsewhere(name, expected, got);
        manifest = string.concat(manifest, name, ":", vm.toString(got), ":", vm.toString(args), ";");
        console2.log(string.concat("CREATE3 ", name, " ", vm.toString(got)));
    }
}

/// Mines the hook's try once and prints it (sends nothing, needs no network):
///   forge script script/utils/OneAddress.sol:MineHook --sig 'run()'
contract MineHook is OneAddress {
    function run() external pure {
        (uint256 n, address hook) = mineHook(DEPLOYER);
        console2.log("try", n);
        console2.log("hook", hook);
        console2.logBytes32(oneSalt(DEPLOYER, "Mandate", n));
    }
}
