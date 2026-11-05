// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";

/// @dev Says every call in an event and keeps only what fits a small plug-in's gas: the count, the selector, the gas
///      it arrived with (three words; a plug-in has PLUGIN_GAS, so ten cold writes would not fit).
contract RecordingPlugin is IAccess0x1Plugin {
    event Told(
        bytes4 selector,
        PoolId id,
        PoolId to,
        address owner,
        uint256 shares,
        uint256 sharesOut,
        uint256 amount0,
        uint256 amount1,
        address caller
    );

    event Moved(PoolId id, address from, address to, uint256 shares, address caller);

    uint256 public calls;
    bytes4 public lastSelector;
    uint256 public gasAtEntry;

    function _note(bytes4 sel) internal {
        gasAtEntry = gasleft();
        calls++;
        lastSelector = sel;
    }

    function onDeposit(PoolId id, address owner, uint256 shares, uint256 a0, uint256 a1) external {
        _note(this.onDeposit.selector);
        emit Told(this.onDeposit.selector, id, PoolId.wrap(0), owner, shares, 0, a0, a1, msg.sender);
    }

    function onWithdraw(PoolId id, address owner, uint256 shares, uint256 a0, uint256 a1) external {
        _note(this.onWithdraw.selector);
        emit Told(this.onWithdraw.selector, id, PoolId.wrap(0), owner, shares, 0, a0, a1, msg.sender);
    }

    function onMigrate(PoolId from, PoolId to, address owner, uint256 sharesIn, uint256 sharesOut) external {
        _note(this.onMigrate.selector);
        emit Told(this.onMigrate.selector, from, to, owner, sharesIn, sharesOut, 0, 0, msg.sender);
    }

    function onTransfer(PoolId id, address from, address to, uint256 shares) external {
        _note(this.onTransfer.selector);
        emit Moved(id, from, to, shares, msg.sender);
    }
}

/// @dev Refuses everything.
contract RevertingPlugin is IAccess0x1Plugin {
    function onDeposit(PoolId, address, uint256, uint256, uint256) external pure {
        revert("no");
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external pure {
        revert("no");
    }

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external pure {
        revert("no");
    }

    function onTransfer(PoolId, address, address, uint256) external pure {
        revert("no");
    }
}

/// @dev Burns every unit of gas it is given.
contract BurnerPlugin is IAccess0x1Plugin {
    uint256 public x;

    function _burn() internal {
        while (true) {
            x++;
        }
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {
        _burn();
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {
        _burn();
    }

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {
        _burn();
    }

    function onTransfer(PoolId, address, address, uint256) external {
        _burn();
    }
}

/// @dev Answers with the most data a plug-in's gas can buy (180,000 bytes: 5,625 words of memory cost it 78,673 gas),
///      to make a caller that copies the answer pay for it a second time.
contract BombPlugin {
    uint256 public constant SIZE = 180_000;

    fallback() external {
        assembly {
            return(0, 180000)
        }
    }
}

/// @dev Tries to take the LP's shares and tokens when told about them; every try must fail.
contract ThiefPlugin is IAccess0x1Plugin {
    Access0x1V4Hook public immutable hook;
    PoolKey internal key;
    uint256 public stolen;

    constructor(Access0x1V4Hook hook_) {
        hook = hook_;
    }

    function setKey(PoolKey calldata k) external {
        key = k;
    }

    function _try(address owner, uint256 shares) internal {
        uint256 sid = uint256(PoolId.unwrap(_id()));
        try hook.transferFrom(owner, address(this), sid, shares) {
            stolen++;
        } catch {}
        try hook.withdraw(key, shares, 0, 0, address(this)) {
            stolen++;
        } catch {}
    }

    function _id() internal view returns (PoolId) {
        PoolKey memory k = key;
        return PoolId.wrap(keccak256(abi.encode(k)));
    }

    function onDeposit(PoolId, address owner, uint256 shares, uint256, uint256) external {
        _try(owner, shares);
    }

    function onWithdraw(PoolId, address owner, uint256, uint256, uint256) external {
        _try(owner, 1);
    }

    function onMigrate(PoolId, PoolId, address owner, uint256, uint256 sharesOut) external {
        _try(owner, sharesOut);
    }

    function onTransfer(PoolId, address, address to, uint256 shares) external {
        _try(to, shares);
    }
}

/// @dev Calls back into the hook (a checkpoint) when told about a withdrawal: the books must still add up.
contract ReentrantPlugin is IAccess0x1Plugin {
    Access0x1V4Hook public immutable hook;
    PoolKey internal key;
    uint256 public reentered;

    constructor(Access0x1V4Hook hook_) {
        hook = hook_;
    }

    function setKey(PoolKey calldata k) external {
        key = k;
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {}

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {
        hook.checkpoint(key);
        reentered++;
    }

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}

    function onTransfer(PoolId, address, address, uint256) external {}
}

/// @dev When told of a transfer, tries a told action of its own: moving one of its shares back to the sender. It tries
///      once only (a transient flag), so its own recursion never eats the gas: only the hook's gas check can stop the
///      nested transfer, because inside a plug-in's 100,000 gas the nested plug-in call can never be paid for.
contract RecursivePlugin is IAccess0x1Plugin {
    Access0x1V4Hook public immutable hook;
    uint256 public nested;
    bool transient busy;

    constructor(Access0x1V4Hook hook_) {
        hook = hook_;
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {}

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {}

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}

    function onTransfer(PoolId id, address from, address, uint256) external {
        if (busy) return;
        busy = true;
        try hook.transfer(from, uint256(PoolId.unwrap(id)), 1) {
            nested++;
        } catch {}
        busy = false;
    }
}

/// @dev Changes its behaviour on command: 0 listens, 1 reverts, 2 burns all its gas, 3 answers 180,000 bytes (the
///      most its gas can buy). The invariant suite flips it at random while LPs and traders act.
contract MoodyPlugin {
    uint8 public mood;
    uint256 public heard;

    function setMood(uint8 m) external {
        mood = m % 4;
    }

    fallback() external {
        uint8 m = mood;
        if (m == 1) revert("moody");
        if (m == 2) {
            while (true) {
                heard++;
            }
        }
        if (m == 3) {
            assembly {
                return(0, 180000)
            }
        }
        heard++;
    }
}

/// @dev Opens a PoolManager delta of its own when told of a transfer (it owes the manager one wei of native ETH).
///      Outside an unlock the manager refuses it, the call fails and is ignored; inside another contract's unlock it
///      is enough to fail that unlock at its end.
contract DeltaPlugin is IAccess0x1Plugin {
    IPoolManager public immutable manager;

    constructor(IPoolManager manager_) {
        manager = manager_;
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {}

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {}

    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}

    function onTransfer(PoolId, address, address, uint256) external {
        manager.mint(address(this), 0, 1);
    }
}

/// @dev A contract that moves or withdraws its shares from inside its own PoolManager unlock, as a vault or a router
///      composing several steps might.
contract UnlockComposer is IUnlockCallback {
    using PoolIdLibrary for PoolKey;

    IPoolManager public immutable manager;
    Access0x1V4Hook public immutable hook;
    PoolKey internal _key;
    address internal _to;
    uint256 internal _amount;
    bool internal _exit;

    constructor(IPoolManager manager_, Access0x1V4Hook hook_) {
        manager = manager_;
        hook = hook_;
    }

    function transferInside(PoolKey calldata key, address to, uint256 amount) external {
        _key = key;
        _to = to;
        _amount = amount;
        _exit = false;
        manager.unlock("");
    }

    function withdrawInside(PoolKey calldata key, uint256 shares) external {
        _key = key;
        _amount = shares;
        _exit = true;
        manager.unlock("");
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        require(msg.sender == address(manager), "not the manager");
        if (_exit) {
            hook.withdraw(_key, _amount, 0, 0, address(this));
        } else {
            // forge-lint: disable-next-line(unused-return)
            hook.transfer(_to, uint256(PoolId.unwrap(_key.toId())), _amount);
        }
        return "";
    }
}

