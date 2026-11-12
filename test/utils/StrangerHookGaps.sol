// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ProviderPoints} from "src/examples/ProviderPoints.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ICredential} from "src/interfaces/ICredential.sol";
import {RecordingPlugin} from "test/utils/Plugins.sol";
import {StrangerHookCuratorBase, StrangerHookCuratorRef} from "test/utils/StrangerHookCurator.sol";

/// @dev A credential registry that answers as told: 0 says yes to accounts it was given, 1 reverts, 2 burns every unit
///      of gas it is given, 3 answers 96 bytes.
contract StrangerHookGapsRegistry is ICredential {
    mapping(address => bool) public held;
    uint8 public mode;

    function set(address who, bool value) external {
        held[who] = value;
    }

    function setMode(uint8 m) external {
        mode = m;
    }

    function hasValidCredential(address account, bytes32) external view returns (bool) {
        if (mode == 1) revert("down");
        if (mode == 2) {
            while (true) {}
        }
        if (mode == 3) {
            assembly ("memory-safe") {
                return(0, 96)
            }
        }
        return held[account];
    }
}

/// @dev A strategy registry that answers as told: 0 lists every strategy, 1 lists none, 2 reverts, 3 burns every unit
///      of gas it is given, 4 answers 96 bytes.
contract StrangerHookGapsStrategyRegistry {
    uint8 public mode;

    function setMode(uint8 m) external {
        mode = m;
    }

    function isListed(address) external view returns (bool) {
        if (mode == 2) revert("down");
        if (mode == 3) {
            while (true) {}
        }
        if (mode == 4) {
            assembly ("memory-safe") {
                return(0, 96)
            }
        }
        return mode == 0;
    }
}

/// @notice One fixture for both modes of the hook (routed 0x28C8, CoW 0x28C8): a shared price source, the lens, a
///         strategy, the points plug-in and a recording plug-in, and three honest pools on the one hook (no plug-in,
///         the points plug-in, the recording plug-in), each with `alice` and `bob` funded. A second hook of the same
///         mode over the same PoolManager can be placed for tests that need a key another hook opened.
abstract contract StrangerHookGapsBase is StrangerHookCuratorBase {
    using PoolIdLibrary for PoolKey;

    ProviderPoints internal points;
    RecordingPlugin internal spy;
    PoolKey internal keyP; // the points plug-in
    PoolKey internal keyS; // the recording plug-in
    PoolId internal idP;
    PoolId internal idS;

    /// @dev true = the CoW hook (0x28C8), false = the routed hook (0x28C8).
    function _cow() internal pure virtual returns (bool);

    function _poolsAreCow() internal view override returns (bool) {
        return _cow();
    }

    /// @dev A second hook over the same PoolManager and price source, placed at its own flag address.
    function _deployMode(uint160 n) internal returns (Access0x1V4Hook h) {
        address where = _flagAddress(FLAGS | (n << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)), where);
        h = Access0x1V4Hook(payable(where));
    }

    function _setUpGaps() internal {
        _deployV4();
        (curator, curatorKey) = makeAddrAndKey("curator");
        ref = new StrangerHookCuratorRef();
        hook = _deployMode(2);
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        points = new ProviderPoints(hook);
        spy = new RecordingPlugin();

        key = _key(3000);
        keyP = _key(500);
        keyS = _key(100);
        (id, idP, idS) = (key.toId(), keyP.toId(), keyS.toId());
        _open(key, _rules(curator), _bounds(address(strategy), address(0)));
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.plugin = address(points);
        _open(keyP, r, _bounds(address(strategy), address(0)));
        r.plugin = address(spy);
        _open(keyS, r, _bounds(address(strategy), address(0)));
        _fund(alice);
        _fund(bob);
        _fund(mallory);
    }
}
