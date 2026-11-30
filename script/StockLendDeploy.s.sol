// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockGate} from "../src/helpers/StockGate.sol";
import {StockLend} from "../src/helpers/StockLend.sol";
import {LenderPot} from "../src/helpers/LenderPot.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";

/// StockLend and its LenderPot on Robinhood Chain (4663) only, two creations from one sender in a row:
///   nonce n    StockLend(gate, USDG, 6000, 8000, 500, 200, 1800, maxAge, 1000, feeTo = the address of nonce n + 1)
///   nonce n+1  LenderPot(StockLend, HUMAN, OWNERS, OWNER_BPS)
/// The pot's constructor needs the lend shares to hold code, so the pot comes second and StockLend is told its address first.
/// Everything comes from the environment (the wrapper reads it from deployments/4663.mandate.json), nothing is typed here:
///   GATE       the record's StockGate (checked: lists USDG and STOCK, STOCK is a stock with a print limit)
///   USDG       Robinhood Chain's USDG (checked: listed on the gate, not a stock)
///   STOCK      the stock whose print limit sets maxAge (its limit plus an hour)
///   HUMAN      the record's HumanCheck (World ID)
///   OWNER_A, OWNER_B   the two owners' wallets, 4500 each (the pot keeps POT_BPS = 1000 for humans)
/// After both creations it reads every setting back and prints the lines the wrapper records.
contract StockLendDeploy is Script {
    uint256 internal constant OPEN_BPS = 6000;
    uint256 internal constant LIQ_BPS = 8000;
    uint256 internal constant BONUS_BPS = 500;
    uint256 internal constant BASE_RATE_BPS = 200;
    uint256 internal constant SLOPE_BPS = 1800;
    uint256 internal constant FEE_BPS = 1000;
    uint256 internal constant AGE_MARGIN = 1 hours;

    function run() external returns (StockLend lend, LenderPot pot) {
        require(block.chainid == 4663, "Robinhood Chain (4663) only");
        StockGate gate = StockGate(vm.envAddress("GATE"));
        Currency usdg = Currency.wrap(vm.envAddress("USDG"));
        IHuman human = IHuman(vm.envAddress("HUMAN"));
        uint256 maxAge = _maxAge(gate, usdg, Currency.wrap(vm.envAddress("STOCK")));
        require(address(human).code.length != 0, "HUMAN holds no code");
        address potAt = vm.computeCreateAddress(msg.sender, vm.getNonce(msg.sender) + 1);

        vm.startBroadcast();
        lend = new StockLend(gate, usdg, OPEN_BPS, LIQ_BPS, BONUS_BPS, BASE_RATE_BPS, SLOPE_BPS, maxAge, FEE_BPS, potAt);
        pot = new LenderPot(IERC20(address(lend)), human, _owners(), _bps());
        vm.stopBroadcast();

        require(address(pot) == potAt, "the pot did not land at the address StockLend pays");
        _readBack(lend, pot, gate, usdg, human, maxAge);
        console2.log("stockLend", address(lend));
        console2.log("lenderPot", address(pot));
        console2.log("maxAge", maxAge);
    }

    /// The stock's print limit plus an hour; refuses unless the gate lists USDG as a dollar and STOCK as a stock with a limit.
    function _maxAge(StockGate gate, Currency usdg, Currency stock) internal view returns (uint256) {
        require(address(gate).code.length != 0, "GATE holds no code");
        (,,, bool usdgStock, uint40 usdgAt,) = gate.coins(usdg);
        require(usdgAt != 0 && !usdgStock, "USDG is not listed on the gate as a dollar");
        (,,, bool isStock, uint40 stockAt, uint32 maxPrint) = gate.coins(stock);
        require(stockAt != 0 && isStock && maxPrint != 0, "STOCK is not a listed stock with a print limit");
        return uint256(maxPrint) + AGE_MARGIN;
    }

    function _owners() internal view returns (address[] memory o) {
        o = new address[](2);
        o[0] = vm.envAddress("OWNER_A");
        o[1] = vm.envAddress("OWNER_B");
    }

    function _bps() internal pure returns (uint16[] memory b) {
        b = new uint16[](2);
        b[0] = 4500;
        b[1] = 4500;
    }

    function _readBack(StockLend lend, LenderPot pot, StockGate gate, Currency usdg, IHuman human, uint256 maxAge) internal view {
        require(address(lend.gate()) == address(gate) && Currency.unwrap(lend.usdg()) == Currency.unwrap(usdg), "read back: gate or USDG");
        require(lend.openBps() == OPEN_BPS && lend.liqBps() == LIQ_BPS && lend.bonusBps() == BONUS_BPS, "read back: limits");
        require(lend.baseRateBps() == BASE_RATE_BPS && lend.slopeBps() == SLOPE_BPS, "read back: rate");
        require(lend.maxAge() == maxAge && lend.feeBps() == FEE_BPS && lend.feeTo() == address(pot), "read back: age or fee");
        require(address(pot.vault()) == address(lend) && address(pot.human()) == address(human), "read back: pot");
    }
}
