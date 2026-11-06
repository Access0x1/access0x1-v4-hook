// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";

/// @dev A WETH9 stand-in: deposit wraps, withdraw unwraps.
contract MockWETH9 is MockERC20("Wrapped Ether", "WETH", 18) {
    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = msg.sender.call{value: amount}("");
        require(ok, "weth: send");
    }

    receive() external payable {}
}

/// @dev Stands in for a v3-style NonfungiblePositionManager: each position holds two amounts of principal and two of
///      fees (owed), paid out on decreaseLiquidity and collect exactly as the real one pays what it owes. Ownership,
///      approvals and the safe transfer with data behave as ERC-721's.
contract MockV3PositionManager {
    struct P {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint256 principal0;
        uint256 principal1;
        uint128 owed0;
        uint128 owed1;
    }

    address public immutable WETH9;
    uint256 public next = 1;
    mapping(uint256 => P) internal _p;
    mapping(uint256 => address) internal _owner;
    mapping(uint256 => address) internal _approved;
    mapping(address => mapping(address => bool)) internal _all;

    error NotOwner();
    error NotApproved();
    error NotEmpty();

    constructor(address weth) {
        WETH9 = weth;
    }

    /// @dev Mints a position; the tokens it stands for must be sent to this contract by the test.
    function mint(
        address to,
        address t0,
        address t1,
        uint128 liquidity,
        uint256 principal0,
        uint256 principal1,
        uint128 fees0,
        uint128 fees1
    ) external returns (uint256 id) {
        id = next++;
        _p[id] = P(t0, t1, 3000, -600, 600, liquidity, principal0, principal1, fees0, fees1);
        _owner[id] = to;
    }

    function positions(uint256 id)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        P storage p = _p[id];
        return (0, address(0), p.token0, p.token1, p.fee, p.tickLower, p.tickUpper, p.liquidity, 0, 0, p.owed0, p.owed1);
    }

    function decreaseLiquidity(IV3PositionManager.DecreaseLiquidityParams calldata q)
        external
        returns (uint256 a0, uint256 a1)
    {
        _auth(q.tokenId);
        P storage p = _p[q.tokenId];
        require(q.liquidity <= p.liquidity, "too much");
        a0 = p.principal0 * q.liquidity / p.liquidity;
        a1 = p.principal1 * q.liquidity / p.liquidity;
        p.principal0 -= a0;
        p.principal1 -= a1;
        p.liquidity -= q.liquidity;
        p.owed0 += uint128(a0);
        p.owed1 += uint128(a1);
    }

    function collect(IV3PositionManager.CollectParams calldata q) external returns (uint256 a0, uint256 a1) {
        _auth(q.tokenId);
        P storage p = _p[q.tokenId];
        a0 = q.amount0Max < p.owed0 ? q.amount0Max : p.owed0;
        a1 = q.amount1Max < p.owed1 ? q.amount1Max : p.owed1;
        p.owed0 -= uint128(a0);
        p.owed1 -= uint128(a1);
        MockERC20(p.token0).transfer(q.recipient, a0);
        MockERC20(p.token1).transfer(q.recipient, a1);
    }

    function burn(uint256 id) external {
        _auth(id);
        P storage p = _p[id];
        if (p.liquidity != 0 || p.owed0 != 0 || p.owed1 != 0) revert NotEmpty();
        delete _p[id];
        delete _owner[id];
        delete _approved[id];
    }

    function ownerOf(uint256 id) external view returns (address) {
        if (_owner[id] == address(0)) revert NotOwner();
        return _owner[id];
    }

    function approve(address to, uint256 id) external {
        if (_owner[id] != msg.sender) revert NotOwner();
        _approved[id] = to;
    }

    function setApprovalForAll(address op, bool ok) external {
        _all[msg.sender][op] = ok;
    }

    function transferFrom(address from, address to, uint256 id) public {
        if (_owner[id] != from) revert NotOwner();
        if (msg.sender != from && msg.sender != _approved[id] && !_all[from][msg.sender]) revert NotApproved();
        _owner[id] = to;
        _approved[id] = address(0);
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes calldata data) external {
        transferFrom(from, to, id);
        if (to.code.length > 0) {
            require(
                IERC721Receiver(to).onERC721Received(msg.sender, from, id, data)
                    == IERC721Receiver.onERC721Received.selector,
                "unsafe"
            );
        }
    }

    function _auth(uint256 id) internal view {
        address o = _owner[id];
        if (msg.sender != o && msg.sender != _approved[id] && !_all[o][msg.sender]) revert NotApproved();
    }
}
