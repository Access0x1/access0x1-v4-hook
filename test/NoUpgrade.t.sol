// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {FakeWorldID} from "test/utils/FakeWorldID.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {WorldHumanRegistry} from "src/WorldHumanRegistry.sol";
import {ProviderPoints} from "src/examples/ProviderPoints.sol";

/// @notice The owner's rule (2026-11-05): nothing in the submission can be upgraded. This reads the code itself, not
///         what the source says about it:
///         - no contract of the kit is a proxy: the EIP-1967 implementation, admin and beacon slots, the EIP-1822 slot
///           and the old zeppelinos slot are all empty;
///         - none can run SELFDESTRUCT or CALLCODE;
///         - only the hook DELEGATECALLs, and it delegates only to its four libraries (and the Modes library on to two more) whose addresses are constants
///           in their own code. Each library's code is exactly its compiled code, and delegates to nothing.
///         So the code at every address is that address's code for ever. After the deploy, only two lists can change:
///         the price source may add a new token (never change a token's feed), and the registry's listings, each change
///         48 hours in public. Neither can change what a pool already running does, beyond the close-only a removal
///         triggers (SPEC 4.4).
/// @dev The scan counts reachable opcodes only. Instruction boundaries are the EVM's own: a linear scan that skips push
///      data, the same scan that decides which JUMPDESTs are valid. After STOP, JUMP, RETURN, REVERT, INVALID or
///      SELFDESTRUCT nothing runs until the next JUMPDEST: it cannot be fallen into, and a jump lands only on a
///      JUMPDEST. So bytes there are data (constants the code copies with CODECOPY), not code. Measured 2026-11-05: the
///      CoW library ends in a 32-byte constant holding 0xFF; read as code it would look like a SELFDESTRUCT.
contract NoUpgradeTest is HookTestBase {
    /// @dev The one address: beforeInitialize | beforeAddLiquidity | beforeSwap | afterSwap | beforeSwapReturnDelta.
    uint160 internal constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    struct Scan {
        uint256 selfdestructs;
        uint256 callcodes;
        uint256 delegatecalls;
        address[] constants; // every 20-byte constant the reachable code pushes
    }

    Access0x1V4Hook internal hook;
    MockReference internal ref;

    function setUp() public {
        _deployV4();
        ref = new MockReference();
        _place(_initcode(), _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
    }

    function _initcode() internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref));
    }

    // ── the kit ──────────────────────────────────────────────────────────────────────────────────────────────────

    /// @notice Every contract of the kit, read from its code: no proxy, nothing that can end or swap its code, and the
    ///         only delegation is from the hook into exactly four libraries, and from the Modes library on into the CoW
    ///         and Limits libraries; those and the other three delegate to nothing.
    function test_noContractOfTheKitCanBeUpgraded() public {
        address[] memory hookLibs = _assertNoUpgradePath("hook", address(hook), true);
        string[4] memory direct = [
            "Access0x1Compass.sol:Access0x1Compass",
            "Access0x1Intents.sol:Access0x1Intents",
            "Access0x1Modes.sol:Access0x1Modes",
            "Access0x1Plugins.sol:Access0x1Plugins"
        ];
        _assertTheLibraries(hookLibs, direct, "Access0x1Modes.sol:Access0x1Modes");

        _assertNoUpgradePath("lens", address(new Access0x1V4Lens()), false);
        _assertNoUpgradePath("strategy", address(new VolatilityStrategy(600, 2)), false);
        _assertNoUpgradePath("registry", address(new StrategyRegistry(makeAddr("safe"), new address[](0))), false);
        _assertNoUpgradePath(
            "price source",
            address(
                new ChainlinkReferencePrice(
                    makeAddr("owner"),
                    IChainlinkFeed(address(0)),
                    IChainlinkFeed(address(0)),
                    new Currency[](0),
                    new IChainlinkFeed[](0),
                    new bool[](0)
                )
            ),
            false
        );
        _assertNoUpgradePath("World registry", address(new WorldHumanRegistry(new FakeWorldID(), 1, "x")), false);
        _assertNoUpgradePath("example plug-in", address(new ProviderPoints(hook)), false);
    }

    /// @dev The delegated-to set is exactly `names`, each one's code its compiled code (with the address a library writes
    ///      into its first push at construction, its call guard). Every library delegates to nothing, except the one named
    ///      `delegating`: its set is exactly the CoW and Limits libraries, which delegate to nothing.
    function _assertTheLibraries(address[] memory libs, string[4] memory names, string memory delegating) internal view {
        assertEq(libs.length, 4, "the hook delegates to something other than its four libraries");
        bool[4] memory seen;
        for (uint256 i; i < libs.length; i++) {
            uint256 k = _matchLibrary(libs[i], names);
            assertTrue(k < 4, "the hook delegates to code that is not one of its libraries");
            assertFalse(seen[k], "two delegate targets carry the same library");
            seen[k] = true;
            if (keccak256(bytes(names[k])) == keccak256(bytes(delegating))) {
                address[] memory below = _assertNoUpgradePath("Modes library", libs[i], true);
                string[2] memory two = ["Access0x1CoW.sol:Access0x1CoW", "Access0x1Limits.sol:Access0x1Limits"];
                assertEq(below.length, 2, "the Modes library delegates to something other than the CoW and Limits libraries");
                bool[2] memory got;
                for (uint256 m; m < below.length; m++) {
                    bool ok;
                    for (uint256 n; n < 2; n++) {
                        if (_isLibrary(below[m], two[n])) {
                            assertFalse(got[n], "two targets carry the same library");
                            got[n] = true;
                            ok = true;
                        }
                    }
                    assertTrue(ok, "the Modes library delegates to code that is not the CoW or the Limits library");
                    _assertNoUpgradePath("library below Modes", below[m], false);
                }
            } else {
                _assertNoUpgradePath("library", libs[i], false);
            }
        }
    }

    function _matchLibrary(address lib, string[4] memory names) internal view returns (uint256) {
        for (uint256 k; k < 4; k++) {
            if (_isLibrary(lib, names[k])) return k;
        }
        return 4;
    }

    /// @dev Whether `lib`'s code is the compiled code of `name`, with the call guard's address filled in.
    function _isLibrary(address lib, string memory name) internal view returns (bool) {
        bytes memory compiled = vm.getDeployedCode(name);
        // A library's runtime starts with PUSH20 <its own address>, written by its constructor.
        assertEq(uint8(compiled[0]), 0x73, "a library's code does not start with its call guard");
        for (uint256 b; b < 20; b++) {
            compiled[1 + b] = bytes20(lib)[b];
        }
        return keccak256(compiled) == keccak256(lib.code);
    }

    // ── the instrument, proven to see an upgrade path where there is one ────────────────────────────────────────────

    /// @notice Control: a real upgradeable proxy (OpenZeppelin's ERC1967Proxy) is caught, by its slot and by its
    ///         delegation to an address that is not a constant of its code.
    function test_instrument_catchesARealProxy() public {
        // OpenZeppelin refuses a proxy born without a call (ERC1967ProxyUninitialized); a read of the strategy is one.
        VolatilityStrategy impl = new VolatilityStrategy(600, 2);
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), abi.encodeWithSignature("base()"));
        (string memory why,) = _upgradePath(address(proxy), false);
        assertEq(why, "a proxy slot is set");
        // Even read as code alone, with its slot ignored: it delegates.
        Scan memory s = _scan(address(proxy).code);
        assertGt(s.delegatecalls, 0, "the proxy's DELEGATECALL was not seen");
    }

    /// @notice Control: the reachability rule, both ways, on hand-made code.
    function test_instrument_readsCodeNotData() public {
        // CALLER SELFDESTRUCT: runs.
        assertEq(_reasonFor(hex"33ff", false), "it can SELFDESTRUCT");
        // STOP, then 0xFF: data, cannot run.
        assertEq(_reasonFor(hex"00ff", false), "");
        // STOP, JUMPDEST, SELFDESTRUCT: a jump can land there, so it runs.
        assertEq(_reasonFor(hex"005bff", false), "it can SELFDESTRUCT");
        // PUSH1 0xff, STOP: the 0xFF is push data.
        assertEq(_reasonFor(hex"60ff00", false), "");
        // CALLCODE runs.
        assertEq(_reasonFor(hex"f2", false), "it can CALLCODE");
        // DELEGATECALL where none is allowed.
        assertEq(_reasonFor(hex"f4", false), "it delegates");
        // A DELEGATECALL behind a terminator with no JUMPDEST after it: data.
        assertEq(_reasonFor(hex"fef4", false), "");
    }

    function _reasonFor(bytes memory code, bool mayDelegate) internal returns (string memory why) {
        address a = makeAddr(string(abi.encodePacked("code-", code)));
        vm.etch(a, code);
        (why,) = _upgradePath(a, mayDelegate);
    }

    // ── the scan ─────────────────────────────────────────────────────────────────────────────────────────────────

    function _assertNoUpgradePath(string memory name, address a, bool mayDelegate)
        internal
        view
        returns (address[] memory delegates)
    {
        string memory why;
        (why, delegates) = _upgradePath(a, mayDelegate);
        assertEq(why, "", string.concat(name, ": ", why));
    }

    /// @return why Empty when `a` has no upgrade path, else the first reason found.
    /// @return delegates For a contract that may delegate: every 20-byte constant of its code that has code (the
    ///         addresses it can delegate to).
    function _upgradePath(address a, bool mayDelegate)
        internal
        view
        returns (string memory why, address[] memory delegates)
    {
        if (a.code.length == 0) return ("no code", delegates);
        bytes32[5] memory slots = [
            bytes32(0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc), // EIP-1967 implementation
            bytes32(0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103), // EIP-1967 admin
            bytes32(0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50), // EIP-1967 beacon
            bytes32(0xc5f16f0fcc639fa48a6947836d9850f504798523bf8c9a3a87d5876cf622bcf7), // EIP-1822 PROXIABLE
            bytes32(0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3) // zeppelinos implementation
        ];
        for (uint256 i; i < slots.length; i++) {
            if (vm.load(a, slots[i]) != bytes32(0)) return ("a proxy slot is set", delegates);
        }
        Scan memory s = _scan(a.code);
        if (s.selfdestructs > 0) return ("it can SELFDESTRUCT", delegates);
        if (s.callcodes > 0) return ("it can CALLCODE", delegates);
        if (s.delegatecalls == 0) return ("", delegates);
        if (!mayDelegate) return ("it delegates", delegates);
        uint256 n;
        address[] memory buf = new address[](s.constants.length);
        for (uint256 i; i < s.constants.length; i++) {
            address c = s.constants[i];
            if (c.code.length == 0 || c == a) continue;
            bool dup;
            for (uint256 k; k < n; k++) {
                if (buf[k] == c) dup = true;
            }
            if (!dup) buf[n++] = c;
        }
        if (n == 0) return ("it delegates, and its code names no contract", delegates);
        delegates = new address[](n);
        for (uint256 k; k < n; k++) {
            delegates[k] = buf[k];
        }
    }

    function _scan(bytes memory code) internal pure returns (Scan memory s) {
        address[] memory buf = new address[](code.length / 21 + 1);
        uint256 n;
        bool reachable = true;
        uint256 i;
        while (i < code.length) {
            uint8 op = uint8(code[i]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                uint256 len = op - 0x5f;
                if (reachable && len == 20 && i + 21 <= code.length) {
                    address c;
                    assembly ("memory-safe") {
                        c := shr(96, mload(add(add(code, 0x21), i)))
                    }
                    buf[n++] = c;
                }
                i += 1 + len;
                continue;
            }
            if (reachable) {
                if (op == 0xff) s.selfdestructs++;
                else if (op == 0xf2) s.callcodes++;
                else if (op == 0xf4) s.delegatecalls++;
            }
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
            i++;
        }
        s.constants = new address[](n);
        for (uint256 k; k < n; k++) {
            s.constants[k] = buf[k];
        }
    }
}
