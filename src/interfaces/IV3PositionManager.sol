// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title IV3PositionManager
/// @notice The part of Uniswap v3's NonfungiblePositionManager that a migration uses. PancakeSwap v3 and SushiSwap v3
///         deploy the same contract with the same ABI (their position managers are forks of it), so one interface
///         serves the three venues.
interface IV3PositionManager {
    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function positions(uint256 tokenId)
        external
        view
        returns (
            uint96 nonce,
            address operator,
            address token0,
            address token1,
            uint24 fee,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            uint256 feeGrowthInside0LastX128,
            uint256 feeGrowthInside1LastX128,
            uint128 tokensOwed0,
            uint128 tokensOwed1
        );

    function decreaseLiquidity(DecreaseLiquidityParams calldata params)
        external
        payable
        returns (uint256 amount0, uint256 amount1);

    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);

    function burn(uint256 tokenId) external payable;

    function ownerOf(uint256 tokenId) external view returns (address);

    function transferFrom(address from, address to, uint256 tokenId) external;

    function safeTransferFrom(address from, address to, uint256 tokenId, bytes calldata data) external;

    function WETH9() external view returns (address);
}

/// @notice WETH9's two functions a migration needs: the v3 position holds WETH, the hook's pool may hold native ETH.
interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
}
