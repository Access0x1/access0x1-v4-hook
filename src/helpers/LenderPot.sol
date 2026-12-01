// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IHuman} from "../interfaces/IHuman.sol";

/// @title LenderPot
/// @notice The fee receiver of one lending vault (a MetaMorpho vault, whose fee is paid in its own shares), and the
///         pot that hands a tenth of that fee to the verified people who lend in it.
///         - `split()`, anyone: every vault share that arrived since the last split is divided at once: nine tenths to
///           the owners by their weights, one tenth into the pot. POT_BPS is a constant: nothing can lower it.
///         - The pot streams what it receives over STREAM seconds to the shares staked here, in proportion to each
///           stake and to the time it was staked. What arrives while a stream runs joins it, and the stream then ends at
///           the amount-weighted mean of its old end and STREAM from now, so splitting dust often cannot hold it back. Only a verified human (World ID, through HumanCheck) can stake.
///           Staked shares stay vault shares, so they keep earning the vault's interest as well.
///         - `withdraw` and `claim` never ask for the human check and never wait: a stake is never trapped.
/// @dev Nobody owns this contract and nothing in it can change after it is created. While nothing is staked the
///      stream pauses (its end moves later), so no part of the pot is paid to nobody. Rounding leaves at most
///      one unit per second of the stream's length of each received amount in the pot, never with an owner.
contract LenderPot {
    using SafeERC20 for IERC20;

    uint16 public constant POT_BPS = 1000;
    uint16 public constant BPS = 10_000;
    uint256 public constant STREAM = 7 days;
    uint256 public constant MAX_OWNERS = 8;

    /// @notice The vault: what is staked, what the vault pays as its fee, and what the pot pays out.
    IERC20 public immutable vault;
    /// @notice Who counts as a verified human.
    IHuman public immutable human;

    address[] private _owners;
    uint16[] private _ownerBps;

    uint256 public totalStaked;
    mapping(address => uint256) public stakeOf;

    /// @notice Shares held for the pot: received and not yet claimed (streamed or not).
    uint256 public potHeld;
    uint256 public rate; // shares a second, scaled by 1e18
    uint256 public streamEnd;
    uint256 public lastUpdate;
    uint256 public perShare; // pot shares earned by one staked share, scaled by 1e36
    mapping(address => uint256) public perSharePaid;
    mapping(address => uint256) public earned_;

    bool private transient _busy;

    error BadOwners();
    error NotHuman();
    error NothingIn();
    error TooMuch();
    error Busy();

    event Split(uint256 fresh, uint256 toOwners, uint256 toPot);
    event Staked(address indexed who, uint256 amount);
    event Withdrawn(address indexed who, uint256 amount);
    event Claimed(address indexed who, uint256 amount);

    modifier lock() {
        if (_busy) revert Busy();
        _busy = true;
        _;
        _busy = false;
    }

    /// @param owners_ the owners' wallets, at most MAX_OWNERS, none zero, none twice
    /// @param ownerBps_ their weights, which add up to exactly BPS - POT_BPS
    constructor(IERC20 vault_, IHuman human_, address[] memory owners_, uint16[] memory ownerBps_) {
        if (address(vault_).code.length == 0 || address(human_).code.length == 0) revert BadOwners();
        uint256 n = owners_.length;
        if (n == 0 || n > MAX_OWNERS || n != ownerBps_.length) revert BadOwners();
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            if (owners_[i] == address(0) || ownerBps_[i] == 0) revert BadOwners();
            for (uint256 j; j < i; ++j) {
                if (owners_[j] == owners_[i]) revert BadOwners();
            }
            sum += ownerBps_[i];
        }
        if (sum != BPS - POT_BPS) revert BadOwners();
        vault = vault_;
        human = human_;
        _owners = owners_;
        _ownerBps = ownerBps_;
    }

    function owners() external view returns (address[] memory, uint16[] memory) {
        return (_owners, _ownerBps);
    }

    /// @notice Vault shares here that belong to nobody yet: the fee that arrived since the last split.
    function unsplit() public view returns (uint256) {
        return vault.balanceOf(address(this)) - totalStaked - potHeld;
    }

    /// @notice Pot shares `who` can claim now.
    function earned(address who) public view returns (uint256) {
        return earned_[who] + stakeOf[who] * (_perShareNow() - perSharePaid[who]) / 1e36;
    }

    /// @notice Anyone: divide the fee that arrived. Nine tenths to the owners, one tenth streamed by the pot.
    function split() external lock returns (uint256 fresh) {
        fresh = unsplit();
        if (fresh == 0) revert NothingIn();
        _update(address(0));
        uint256 toOwners;
        uint256 n = _owners.length;
        for (uint256 i; i < n; ++i) {
            uint256 part = fresh * _ownerBps[i] / BPS;
            toOwners += part;
            vault.safeTransfer(_owners[i], part);
        }
        uint256 toPot = fresh - toOwners; // the pot takes the rounding: never less than POT_BPS of fresh
        uint256 remaining = block.timestamp < streamEnd ? streamEnd - block.timestamp : 0;
        uint256 left = remaining * rate / 1e18;
        potHeld += toPot;
        // the new part streams over STREAM, what is left keeps its own end: the stream ends at their mean weighted by
        // amount, so a split of dust barely moves the end and nobody can hold the pot back by splitting often
        uint256 total = toPot + left;
        uint256 lasts = (left * remaining + toPot * STREAM) / total;
        rate = total * 1e18 / lasts;
        streamEnd = block.timestamp + lasts;
        lastUpdate = block.timestamp;
        emit Split(fresh, toOwners, toPot);
    }

    /// @notice A verified human stakes vault shares.
    function stake(uint256 amount) external lock {
        if (amount == 0) revert NothingIn();
        if (!human.isHuman(msg.sender)) revert NotHuman();
        _update(msg.sender);
        uint256 before = vault.balanceOf(address(this));
        vault.safeTransferFrom(msg.sender, address(this), amount);
        uint256 got = vault.balanceOf(address(this)) - before;
        stakeOf[msg.sender] += got;
        totalStaked += got;
        emit Staked(msg.sender, got);
    }

    /// @notice Take staked shares back, at any time, with no check.
    function withdraw(uint256 amount) external lock {
        if (amount == 0) revert NothingIn();
        if (amount > stakeOf[msg.sender]) revert TooMuch();
        _update(msg.sender);
        stakeOf[msg.sender] -= amount;
        totalStaked -= amount;
        vault.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Take what the pot has paid you so far, at any time, with no check.
    function claim() external lock returns (uint256 amount) {
        _update(msg.sender);
        amount = earned_[msg.sender];
        if (amount == 0) revert NothingIn();
        earned_[msg.sender] = 0;
        potHeld -= amount;
        vault.safeTransfer(msg.sender, amount);
        emit Claimed(msg.sender, amount);
    }

    function _perShareNow() private view returns (uint256) {
        if (totalStaked == 0) return perShare;
        uint256 until = block.timestamp < streamEnd ? block.timestamp : streamEnd;
        if (until <= lastUpdate) return perShare;
        return perShare + (until - lastUpdate) * rate * 1e18 / totalStaked;
    }

    function _update(address who) private {
        if (totalStaked == 0) {
            // nothing staked: the stream waits, so the pot is never paid to nobody
            if (lastUpdate < streamEnd) streamEnd = block.timestamp + (streamEnd - lastUpdate);
        } else {
            perShare = _perShareNow();
        }
        lastUpdate = block.timestamp;
        if (who != address(0)) {
            earned_[who] = earned(who);
            perSharePaid[who] = perShare;
        }
    }
}
