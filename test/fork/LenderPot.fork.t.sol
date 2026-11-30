// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LenderPot} from "../../src/helpers/LenderPot.sol";
import {IHuman} from "../../src/interfaces/IHuman.sol";

struct MarketParams {
    address loanToken;
    address collateralToken;
    address oracle;
    address irm;
    uint256 lltv;
}

interface IMorpho {
    function supplyCollateral(MarketParams memory, uint256 assets, address onBehalf, bytes memory data) external;
    function borrow(MarketParams memory, uint256 assets, uint256 shares, address onBehalf, address receiver)
        external
        returns (uint256, uint256);
    function liquidate(MarketParams memory, address borrower, uint256 seizedAssets, uint256 repaidShares, bytes memory)
        external
        returns (uint256, uint256);
    function position(bytes32 id, address user) external view returns (uint256, uint128, uint128);
    function market(bytes32 id) external view returns (uint128, uint128, uint128, uint128, uint128, uint128);
    function accrueInterest(MarketParams memory) external;
}

interface IOracle {
    function price() external view returns (uint256);
}

interface IVaultV2Factory {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

interface IAdapterFactory {
    function createMorphoMarketV1AdapterV2(address parentVault) external returns (address);
}

interface IVaultV2 is IERC20 {
    function setCurator(address) external;
    function submit(bytes memory data) external;
    function setIsAllocator(address, bool) external;
    function addAdapter(address) external;
    function increaseAbsoluteCap(bytes memory idData, uint256 cap) external;
    function increaseRelativeCap(bytes memory idData, uint256 cap) external;
    function setPerformanceFeeRecipient(address) external;
    function setPerformanceFee(uint256) external;
    function setLiquidityAdapterAndData(address, bytes memory) external;
    function setMaxRate(uint256) external;
    function deposit(uint256 assets, address onBehalf) external returns (uint256);
    function redeem(uint256 shares, address receiver, address onBehalf) external returns (uint256);
    function previewRedeem(uint256 shares) external view returns (uint256);
    function accrueInterest() external;
}

/// @notice LenderPot as the fee receiver of a real Morpho vault on a fork of Robinhood Chain: people lend USDG through the
///         vault into the live NVDA/USDG Morpho market (the deepest one), a holder borrows USDG against NVDA and keeps the
///         stock, the vault's fee lands in the pot as vault shares and is split nine tenths to the owners and one tenth to
///         the verified lenders who stake there; when NVDA falls far enough the loan is liquidated.
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/LenderPot.fork.t.sol -vv
/// @dev Morpho's addresses on chain 4663 come from Morpho's own address book (morpho-org/sdks, morpho-ts addresses.ts);
///      the market is the one with the most USDG supplied against NVDA at the time of writing (read from Morpho's
///      CreateMarket events and market()). The vault here is a new one this test creates on the live factory; nothing
///      is sent to the chain. The human check is the live HumanCheck with its answer mocked for the two lenders (a World
///      ID proof cannot be made in a test).
contract LenderPotForkTest is Test {
    IMorpho constant MORPHO = IMorpho(0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010);
    IVaultV2Factory constant VAULTS = IVaultV2Factory(0x0FBad98595b0186dA120E41f77C102beb49f803c);
    IAdapterFactory constant ADAPTERS = IAdapterFactory(0x79370Ed003CE325C088E530d5e8655c99c2993e1);
    IHuman constant HUMAN = IHuman(0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F);
    IERC20 constant USDG = IERC20(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
    IERC20 constant NVDA = IERC20(0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC);
    bytes32 constant MARKET = 0xf5ff7d546af5e72f3912d2aa723088fd0bf66fddc158714995637714d9db6e4c;
    address immutable OWNER_A = makeAddr("owner a");
    address immutable OWNER_B = makeAddr("owner b");
    uint256 constant FEE = 0.1e18; // the vault keeps a tenth of the interest it earns; the pot passes a tenth of that on

    bool onFork;
    MarketParams params;
    IVaultV2 vault;
    address adapter;
    LenderPot pot;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address holder = makeAddr("holder");
    address liquidator = makeAddr("liquidator");

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
        params = MarketParams({
            loanToken: address(USDG),
            collateralToken: address(NVDA),
            oracle: 0x37CF511fA79B8446f1C23D6a81Df117F28240bE0,
            irm: 0x2BD3d5965B26B51814AC95127B2b80dD6CcC0fa1,
            lltv: 0.625e18
        });
        assertEq(keccak256(abi.encode(params)), MARKET, "the market's id");

        vault = IVaultV2(VAULTS.createVaultV2(address(this), address(USDG), bytes32("lenderpot fork")));
        adapter = ADAPTERS.createMorphoMarketV1AdapterV2(address(vault));
        address[] memory o = new address[](2);
        (o[0], o[1]) = (OWNER_A, OWNER_B);
        uint16[] memory b = new uint16[](2);
        (b[0], b[1]) = (4500, 4500);
        pot = new LenderPot(vault, HUMAN, o, b);

        vault.setCurator(address(this));
        _do(abi.encodeCall(IVaultV2.setIsAllocator, (address(this), true)));
        _do(abi.encodeCall(IVaultV2.addAdapter, (adapter)));
        bytes[3] memory ids = [
            abi.encode("this", adapter),
            abi.encode("collateralToken", address(NVDA)),
            abi.encode("this/marketParams", adapter, params)
        ];
        for (uint256 i; i < 3; ++i) {
            _do(abi.encodeCall(IVaultV2.increaseAbsoluteCap, (ids[i], type(uint128).max)));
            _do(abi.encodeCall(IVaultV2.increaseRelativeCap, (ids[i], 1e18)));
        }
        _do(abi.encodeCall(IVaultV2.setPerformanceFeeRecipient, (address(pot))));
        _do(abi.encodeCall(IVaultV2.setPerformanceFee, (FEE)));
        vault.setLiquidityAdapterAndData(adapter, abi.encode(params)); // every deposit goes straight into the market
        vault.setMaxRate(200e16 / uint256(365 days));

        vm.mockCall(address(HUMAN), abi.encodeCall(IHuman.isHuman, (alice)), abi.encode(true));
        vm.mockCall(address(HUMAN), abi.encodeCall(IHuman.isHuman, (bob)), abi.encode(true));
        for (uint256 i; i < 2; ++i) {
            address w = [alice, bob][i];
            deal(address(USDG), w, 100_000e6);
            vm.startPrank(w);
            USDG.approve(address(vault), type(uint256).max);
            vault.approve(address(pot), type(uint256).max);
            vm.stopPrank();
        }
    }

    /// @dev Every curator call is timelocked: submit it, then make it (a new vault's timelocks are zero).
    function _do(bytes memory data) internal {
        vault.submit(data);
        (bool ok, bytes memory ret) = address(vault).call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    function _lend(address who, uint256 usdg) internal returns (uint256 shares) {
        vm.prank(who);
        shares = vault.deposit(usdg, who);
    }

    /// @dev The holder keeps the stock as collateral and borrows `usdg` against it.
    function _borrow(uint256 nvda, uint256 usdg) internal {
        deal(address(NVDA), holder, nvda);
        vm.startPrank(holder);
        NVDA.approve(address(MORPHO), nvda);
        MORPHO.supplyCollateral(params, nvda, holder, "");
        MORPHO.borrow(params, usdg, 0, holder, holder);
        vm.stopPrank();
    }

    function test_lendersEarnTheTenth_ownersTheRest_andTheHolderKeepsTheStock() public {
        if (!onFork) return;
        uint256 a = _lend(alice, 30_000e6);
        uint256 bShares = _lend(bob, 10_000e6);
        vm.prank(alice);
        pot.stake(a);
        vm.prank(bob);
        pot.stake(bShares);

        uint256 nvdaPrice = IOracle(params.oracle).price(); // USDG raw per NVDA raw, scaled by 1e36
        uint256 nvda = 10 * 10 ** 18; // ten shares of NVDA
        uint256 worth = nvda * nvdaPrice / 1e36;
        _borrow(nvda, worth / 2); // half of what the stock is worth: below the market's 62.5%
        (,, uint128 coll) = MORPHO.position(MARKET, holder);
        assertEq(coll, nvda, "the stock stays the holder's, as collateral");
        assertEq(USDG.balanceOf(holder), worth / 2, "the holder has the loan");

        skip(30 days);
        vault.accrueInterest();
        uint256 fee = pot.unsplit();
        assertGt(fee, 0, "the vault's fee reached the pot");
        pot.split();
        uint256 owners = vault.balanceOf(OWNER_A) + vault.balanceOf(OWNER_B);
        assertLe(owners * 10, fee * 9, "owners never more than nine tenths");
        assertGe(pot.potHeld() * 10, fee, "the pot holds at least a tenth");

        skip(pot.STREAM());
        vm.prank(alice);
        uint256 ea = pot.claim();
        vm.prank(bob);
        uint256 eb = pot.claim();
        assertApproxEqRel(ea, 3 * eb, 0.001e18, "by stake: alice three times bob");
        assertLe(ea + eb, pot.potHeld() + ea + eb, "paid only what the pot held");
        assertGt(vault.previewRedeem(ea), 0, "the tenth is worth USDG");
        emit log_named_uint("vault fee in shares", fee);
        emit log_named_uint("alice's share of the tenth, USDG raw", vault.previewRedeem(ea));
    }

    function test_aStockThatFallsTooFar_isLiquidated() public {
        if (!onFork) return;
        _lend(alice, 30_000e6);
        uint256 price = IOracle(params.oracle).price();
        uint256 nvda = 10 * 10 ** 18;
        uint256 loan = nvda * price / 1e36 / 2;
        _borrow(nvda, loan);

        vm.expectRevert(); // healthy: nobody can take the stock
        vm.prank(liquidator);
        MORPHO.liquidate(params, holder, 1e18, 0, "");

        vm.mockCall(params.oracle, abi.encodeCall(IOracle.price, ()), abi.encode(price * 7 / 10)); // NVDA falls 30%
        deal(address(USDG), liquidator, loan);
        vm.startPrank(liquidator);
        USDG.approve(address(MORPHO), type(uint256).max);
        MORPHO.liquidate(params, holder, 1e18, 0, "");
        vm.stopPrank();
        assertEq(NVDA.balanceOf(liquidator), 1e18, "the liquidator took one share for the debt it repaid");
        (,, uint128 left) = MORPHO.position(MARKET, holder);
        assertEq(left, nvda - 1e18, "the rest stays the holder's");
    }

    function test_onlyAVerifiedLenderStakes_butAnyoneLends() public {
        if (!onFork) return;
        address eve = makeAddr("eve");
        deal(address(USDG), eve, 1000e6);
        vm.startPrank(eve);
        USDG.approve(address(vault), type(uint256).max);
        uint256 s = vault.deposit(1000e6, eve);
        vault.approve(address(pot), s);
        vm.expectRevert(LenderPot.NotHuman.selector);
        pot.stake(s);
        assertApproxEqAbs(vault.redeem(s, eve, eve), 1000e6, 1, "she lends and takes it back");
        vm.stopPrank();
    }
}
