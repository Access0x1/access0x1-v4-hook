// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";
import {BaseScript} from "./base/BaseScript.sol";

interface IV3PoolRead {
    function slot0() external view returns (uint160 sqrtPriceX96, int24 tick);
}

interface IUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
}

/// @title SeedAndEarnScript
/// @notice Fork only. The steps of script/seed-and-earn.sh after the kit is deployed and the Safe has opened the pool
///         through its curator split: the Treasury Safe's seed deposit, a real Uniswap v3 position moved in, swaps by a
///         second account (the chain's v4 router, and once the Universal Router), a public checkpoint at each price the
///         rehearsal sets, the vested fee released through the split, and every recipient withdrawing for tokens.
/// @dev What this proves and what it does not. The curator's pay is a performance fee on the rise of the pool's value
///      over simply holding (the ratio), above its high-water mark, minted as pool shares, vested over the pool's vest
///      period and clawed back if the rise goes away. So a seed of S dollars whose ratio rises g over the mark earns the
///      curator about feeBps/10,000 * S * g (a little less: the fee is new shares, which dilutes; CuratorMath.feeShares),
///      and only once the ratio has passed the mark AND the vest period has run. With no swaps there is no gain; with
///      a price move and no swaps the ratio of a concentrated range only falls (it is valued at Chainlink's price, the
///      hold basket too). Nothing here promises a yield: every number printed is what this fork did once.
///      Every step refuses a node that is not anvil. Each step is one forge run; script/seed-and-earn.sh moves the feed
///      and the clock between them (cast rpc), which a forge simulation could not see.
contract SeedAndEarnScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    /// @dev The Universal Router's command for a v4 swap (Uniswap's Commands.V4_SWAP).
    uint8 internal constant V4_SWAP = 0x10;

    struct Pool {
        Deployment d;
        PoolKey key;
        PoolId id;
        uint256 sid;
        Access0x1V4Hook hook;
        Access0x1V4Lens lens;
        CuratorSplit split;
    }

    // ── 1. the Safe's seed ───────────────────────────────────────────────────────────────────

    /// @notice The Safe (impersonated on the fork; live it would be a Safe transaction its owners sign) buys shares
    ///         through the hook's ordinary public deposit, with seed_amount0 and seed_amount1 of config.toml as its
    ///         budget, then calls the public checkpoint in the next transaction so the high-water mark is set at the
    ///         seed's own entry price.
    function seed() external {
        Pool memory p = _pool();
        address safe = _owner();
        require(msg.sender == safe, "seed is sent by config.toml's owner, the Safe (impersonated on the fork)");
        uint256 a0 = _setting("seed_amount0", type(uint128).max);
        uint256 a1 = _setting("seed_amount1", type(uint128).max);
        require(a0 > 0 && a1 > 0, "config.toml: seed_amount0 and seed_amount1 must be above 0");
        console.log("WARNING       the seed amounts are the owner's decision (config.toml seed_amount0/1), not advice");
        console.log("WARNING       RSRV is never used: the seed is the pool's own pair, never the RSRV token");
        uint256 shares = _sharesFor(p.d, p.key, a0, a1);
        require(shares > 0, "the seed budget buys no shares");
        console.log("seed budget   ", a0, a1);
        console.log("shares asked  ", shares);
        vm.startBroadcast();
        _approve(p.d.token0, address(p.hook));
        _approve(p.d.token1, address(p.hook));
        // The amounts paid are read back from the chain by afterSeed (the Deposited log), not from this simulation.
        // forge-lint: disable-next-line(unused-return)
        p.hook.deposit{value: p.d.token0 == address(0) ? a0 : 0}(p.key, shares, a0, a1);
        p.hook.checkpoint(p.key);
        vm.stopBroadcast();
    }

    /// @notice Read only, from the chain: the seed's Deposited log since `fromBlock`, its value, the Safe's shares and the
    ///         marks the checkpoint after it set.
    function afterSeed(uint256 fromBlock) external {
        Pool memory p = _pool();
        address safe = _owner();
        VmSafe.EthGetLogs[] memory logs = _logs(p, fromBlock, address(p.hook), DEPOSITED, safe);
        require(logs.length == 1, "the Safe's seed is not one Deposited log");
        (uint256 shares, uint256 in0, uint256 in1) = abi.decode(logs[0].data, (uint256, uint256, uint256));
        console.log("seed paid     ", in0, in1, "(Deposited log)");
        console.log("seed shares   ", shares, "the Safe holds", p.hook.balanceOf(safe, p.sid));
        console.log("seed value    ", _usd(p, _value(p, in0, in1)), "in token1 at Chainlink's price");
        _marks(p, "after the seed and its checkpoint");
    }

    // ── 2. liquidity from another pool: a real v3 position moved in ──────────────────────────

    /// @notice A fork-only helper account deploys Access0x1Migrate (no owner, no role); then the position's real owner,
    ///         impersonated, sends it the NFT with the plan as the transfer's data: one transfer, the move runs inside it.
    ///         Prints the position before (principal at the v3 pool's price, valued at Chainlink's), the shares minted,
    ///         the dust back, and the hook pool's in-range liquidity before and after.
    function migrate(uint256 tokenId, address helper) external {
        Pool memory p = _pool();
        IV3PositionManager nfpm = IV3PositionManager(_settingAddress("v3_position_manager"));
        address holder = nfpm.ownerOf(tokenId);
        require(holder.code.length == 0, "the position's owner is not a plain account");
        _sayPosition(p, nfpm, tokenId, holder);
        console.log("hook depth    ", p.lens.liquidity(p.hook, p.id), "liquidity units in the range, before");
        console.log("supply        ", p.hook.totalSupply(p.sid), "before");
        vm.broadcast(helper);
        Access0x1Migrate m = new Access0x1Migrate(p.lens);
        bytes memory plan = abi.encode(Access0x1Migrate.Plan(p.hook, p.key, 1, block.timestamp + 600, address(0)));
        vm.broadcast(holder);
        nfpm.safeTransferFrom(holder, address(m), tokenId, plan);
    }

    /// @notice Read only, from the chain: the move's Migrated log (shares, what went in, what came back), the hook's
    ///         Deposited log for it, and the pool's depth and supply now against `depthBefore` and `supplyBefore`.
    function afterMove(uint256 fromBlock, address holder, address helper, uint256 depthBefore, uint256 supplyBefore)
        external
    {
        Pool memory p = _pool();
        bytes32[] memory topics = new bytes32[](1);
        topics[0] = keccak256("Migrated(address,uint256,bytes32,address,uint256,uint256,uint256,uint256,uint256)");
        // The helper is a fresh address: its one transaction created the Migrate contract.
        require(vm.getNonce(helper) == 1, "the helper sent other than the one creation");
        address m = vm.computeCreateAddress(helper, 0);
        VmSafe.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, m, topics);
        require(logs.length == 1, "not one Migrated log");
        require(logs[0].topics[3] == PoolId.unwrap(p.id), "the move went to another pool");
        console.log("migrate via   ", logs[0].emitter);
        uint256 shares = _sayMigrated(p, holder, logs[0].data);
        uint128 depth = p.lens.liquidity(p.hook, p.id);
        uint256 supply = p.hook.totalSupply(p.sid);
        console.log("hook depth    ", depthBefore, "->", depth);
        console.log("supply        ", supplyBefore, "->", supply);
        console.log("moved share   ", shares * 10_000 / supply, "bps of the pool's shares, so of every later swap fee");
        require(depth > depthBefore && supply == supplyBefore + shares, "the move did not add depth");
        _marks(p, "after the move");
    }

    function _sayMigrated(Pool memory p, address holder, bytes memory data) internal view returns (uint256 shares) {
        (address to, uint256 s, uint256 used0, uint256 used1, uint256 back0, uint256 back1) =
            abi.decode(data, (address, uint256, uint256, uint256, uint256, uint256));
        require(to == holder && s > 0 && p.hook.balanceOf(holder, p.sid) == s, "the shares are not the holder's");
        console.log("shares minted ", s, "to the holder (Migrated log)");
        console.log("went in       ", used0, used1, "(token0, token1)");
        console.log("came back     ", back0, back1, "(what the hook range's own mix could not take, to the holder)");
        console.log("value in      ", _usd(p, _value(p, used0, used1)), "token1 at Chainlink's price");
        return s;
    }

    function _sayPosition(Pool memory p, IV3PositionManager nfpm, uint256 tokenId, address holder) internal {
        (uint256 eth, uint256 other, uint128 liq) = _v3Amounts(nfpm, tokenId);
        console.log("v3 position   ", tokenId, "owner", holder);
        console.log("v3 liquidity  ", liq);
        console.log(
            "v3 principal  ", eth, other, "(as the hook pool's token0 ETH and token1; uncollected fees come on top)"
        );
        console.log("v3 value      ", _usd(p, _value(p, eth, other)), "in token1 at Chainlink's price");
    }

    // ── 3. a second account trades through the pool ─────────────────────────────────────────

    /// @notice seed_trade_rounds round trips through the chain's v4 router (config.toml swap_router), each selling
    ///         seed_trade_in0 of token0 and selling back every token1 it got, then one sale of token0 through Uniswap's
    ///         Universal Router (config.toml universal_router, its V4_SWAP command) and its token1 sold back through the
    ///         v4 router. Each swap is filled by the hook's one range, whose depth now includes the moved position.
    function swaps() external {
        Pool memory p = _pool();
        uint256 rounds = _setting("seed_trade_rounds", 100);
        uint256 amountIn = _setting("seed_trade_in0", type(uint128).max);
        require(rounds > 0 && amountIn > 0, "config.toml: seed_trade_rounds and seed_trade_in0 must be above 0");
        address ur = _settingAddress("universal_router");
        require(ur.code.length > 0, "no Universal Router at config.toml's universal_router");
        console.log("trader        ", msg.sender);
        console.log("filled by     ", p.lens.liquidity(p.hook, p.id), "liquidity units in the hook's range");
        uint256 deadline = block.timestamp + _kit().swapDeadline;
        vm.startBroadcast();
        _approve(p.d.token1, p.d.swapRouter);
        for (uint256 i; i < rounds; i++) {
            uint256 out = _routerSwap(p, true, amountIn, deadline);
            _routerSwap(p, false, out, deadline);
        }
        uint256 urOut = _universalSwap(p, ur, amountIn, deadline);
        _routerSwap(p, false, urOut, deadline);
        vm.stopBroadcast();
    }

    /// @notice Read only, from the chain: every Swap the PoolManager logged for this pool since `fromBlock`, with the
    ///         router that sent it, the amounts, and the in-range liquidity that filled it (the event's own field).
    function afterSwaps(uint256 fromBlock) external {
        Pool memory p = _pool();
        bytes32[] memory topics = new bytes32[](2);
        topics[0] = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
        topics[1] = PoolId.unwrap(p.id);
        VmSafe.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, p.d.poolManager, topics);
        require(logs.length > 0, "no swap in the pool");
        address ur = _settingAddress("universal_router");
        uint256 viaUr;
        for (uint256 i; i < logs.length; i++) {
            (int128 a0, int128 a1,, uint128 liq, int24 tick, uint24 fee) =
                abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            address sender = address(uint160(uint256(logs[i].topics[2])));
            if (sender == ur) viaUr++;
            console.log(
                string.concat(
                    "swap          ",
                    sender == ur ? "Universal Router " : (sender == p.d.swapRouter ? "v4 router " : "other "),
                    vm.toString(int256(a0)),
                    " ",
                    vm.toString(int256(a1)),
                    " filled by liquidity ",
                    vm.toString(uint256(liq)),
                    " tick ",
                    vm.toString(tick),
                    " fee ",
                    vm.toString(uint256(fee))
                )
            );
        }
        console.log("swaps         ", logs.length, "in the pool; through the Universal Router:", viaUr);
        require(viaUr > 0, "no swap came through the Universal Router");
    }

    // ── 4. a public checkpoint at the price the rehearsal set ────────────────────────────────

    /// @notice Anyone's checkpoint: collects the range's swap fees, then clawback, vesting, and a new fee if the ratio is
    ///         above the high-water mark. Prints the marks before; `show` reads them after, from the chain.
    function checkpointNow(string calldata label) external {
        Pool memory p = _pool();
        _marks(p, string.concat(label, ", before"));
        vm.broadcast();
        p.hook.checkpoint(p.key);
    }

    /// @notice Read only: the marks now, from the chain.
    function show(string calldata label) external {
        Pool memory p = _pool();
        _marks(p, label);
    }

    // ── 5. the vested fee, released through the split ────────────────────────────────────────

    /// @notice Anyone's checkpointAndRelease on the split: the hook vests what is due to the split (everything, once the
    ///         vest period has run), and the split pays its whole balance to its recipients by basis points.
    function release() external {
        Pool memory p = _pool();
        _marks(p, "before release");
        console.log("split holds   ", p.hook.balanceOf(address(p.split), p.sid));
        vm.broadcast();
        p.split.checkpointAndRelease(p.key);
    }

    // ── 6. the proof, from the chain's own logs, and every recipient withdrawing ─────────────

    /// @notice Read only. From the hook's and the split's logs since `fromBlock`: every PerformanceFee, Clawback and
    ///         Vested (to the split) of this pool, and every Released. Each recipient's shares must equal what the split
    ///         released to it, their sum what the hook vested to the split, and that the fee the hook minted less what it
    ///         clawed back and what still vests. Prints PROOF ok or stops.
    function proof(uint256 fromBlock) external {
        Pool memory p = _pool();
        uint256 minted =
            _sumLogs(p, fromBlock, address(p.hook), keccak256("PerformanceFee(bytes32,uint256,uint256)"), false);
        uint256 clawed = _sumLogs(p, fromBlock, address(p.hook), keccak256("Clawback(bytes32,uint256,uint256)"), false);
        uint256 vested = _sumLogs(p, fromBlock, address(p.hook), keccak256("Vested(bytes32,address,uint256)"), true);
        (address[] memory who, uint256[] memory paid) = _released(p, fromBlock);
        (address[] memory r, uint16[] memory bps) = p.split.split();
        require(who.length == r.length, "the split released to another number of recipients");
        uint256 sum;
        console.log("fee minted    ", minted, "shares (PerformanceFee)");
        console.log("clawed back   ", clawed, "shares (Clawback)");
        console.log("vested split  ", vested, "shares (Vested to the split)");
        console.log("still vesting ", p.lens.state(p.hook, p.id).unvested);
        for (uint256 i; i < r.length; i++) {
            require(who[i] == r[i], "the split released to another recipient");
            uint256 bal = p.hook.balanceOf(r[i], p.sid);
            require(bal == paid[i], "a recipient holds other than the split released to it");
            console.log("wallet        ", r[i], bps[i], bal);
            sum += bal;
        }
        console.log("wallets sum   ", sum);
        require(sum == vested, "the wallets' shares are not what the hook vested to the split");
        require(
            minted == vested + clawed + p.lens.state(p.hook, p.id).unvested, "fee minted != vested + clawed + vesting"
        );
        require(p.hook.balanceOf(address(p.split), p.sid) == 0, "the split kept shares");
        console.log("PROOF ok       wallets' shares == vested to the split == fee minted - clawed - still vesting");
    }

    /// @notice Every recipient, impersonated on the fork, withdraws all its shares for tokens through the hook's public
    ///         withdraw (no gate, no fee). Prints each one's shares and their value at Chainlink's price before.
    function payout() external {
        Pool memory p = _pool();
        (address[] memory r,) = p.split.split();
        (uint256 v,) = p.lens.valueAndCap(p.hook, p.id);
        uint256 supply = p.hook.totalSupply(p.sid);
        for (uint256 i; i < r.length; i++) {
            uint256 shares = p.hook.balanceOf(r[i], p.sid);
            require(shares > 0, "a recipient holds no shares");
            console.log("wallet        ", r[i], shares);
            console.log("  worth       ", _usd(p, v * shares / supply), "token1 at Chainlink's price, before");
        }
        for (uint256 i; i < r.length; i++) {
            uint256 shares = p.hook.balanceOf(r[i], p.sid);
            vm.broadcast(r[i]);
            // What it got is afterPayout's (the Withdrawn log), not this simulation's.
            // forge-lint: disable-next-line(unused-return)
            p.hook.withdraw(p.key, shares, 0, 0, r[i]);
        }
    }

    /// @notice Read only, from the chain: each recipient's Withdrawn log since `fromBlock`, what it got, its value at
    ///         Chainlink's price, and that it holds no share now.
    function afterPayout(uint256 fromBlock) external {
        Pool memory p = _pool();
        (address[] memory r,) = p.split.split();
        uint256 total;
        for (uint256 i; i < r.length; i++) {
            VmSafe.EthGetLogs[] memory logs = _logs(p, fromBlock, address(p.hook), WITHDRAWN, r[i]);
            require(logs.length == 1, "a recipient has not one Withdrawn log");
            (uint256 shares, uint256 g0, uint256 g1) = abi.decode(logs[0].data, (uint256, uint256, uint256));
            require(g0 + g1 > 0 && p.hook.balanceOf(r[i], p.sid) == 0, "a recipient could not withdraw");
            require(
                _bal(p.d.token0, r[i]) >= g0 && _bal(p.d.token1, r[i]) >= g1, "a recipient does not hold what it got"
            );
            uint256 worth = _value(p, g0, g1);
            total += worth;
            console.log("wallet        ", r[i], shares);
            console.log("  withdrew    ", g0, g1, "(token0, token1; Withdrawn log)");
            console.log("  worth       ", _usd(p, worth), "token1 at Chainlink's price");
        }
        console.log("all five got  ", _usd(p, total), "token1 at Chainlink's price, in all");
        console.log("PAYOUT ok      every wallet withdrew all its shares for tokens");
    }

    // ── internals ────────────────────────────────────────────────────────────────────────────

    function _pool() internal returns (Pool memory p) {
        require(_isAnvil(), "seed-and-earn runs on an anvil fork only");
        p.d = _load();
        require(p.d.poolHook == p.d.hook, "the record's pool is not on the routed hook");
        require(p.d.split != address(0), "the record names no curator split: deploy with a split_file");
        (string memory a, string memory b) = _pairSymbols();
        require(
            keccak256(bytes(a)) != keccak256("RSRV") && keccak256(bytes(b)) != keccak256("RSRV"),
            "RSRV is never used for the seed"
        );
        p.key = _key(p.d);
        p.id = p.key.toId();
        p.sid = uint256(PoolId.unwrap(p.id));
        p.hook = Access0x1V4Hook(payable(p.d.hook));
        p.lens = Access0x1V4Lens(p.d.lens);
        p.split = CuratorSplit(p.d.split);
        require(p.lens.rules(p.hook, p.id).curator == address(p.split), "the pool's curator is not the split");
    }

    function _marks(Pool memory p, string memory label) internal view {
        Access0x1V4Hook.State memory s = p.lens.state(p.hook, p.id);
        (bool live,, int24 tick) = p.lens.price(p.hook, p.id);
        console.log(string.concat("== ", label));
        console.log("  chainlink   ", live ? "live" : "stale", vm.toString(tick));
        if (live) console.log("  ratio       ", p.lens.ratio(p.hook, p.id));
        console.log("  hwm         ", s.hwm);
        console.log("  unvested    ", s.unvested, "vest until", s.vestUntil);
        console.log("  supply      ", p.hook.totalSupply(p.sid));
        console.log("  fees earned ", s.fees0, s.fees1);
        console.log("  split holds ", p.hook.balanceOf(address(p.split), p.sid));
    }

    /// @dev The v3 position's principal at its pool's current price, as (ETH, token1) of the hook's pool.
    function _v3Amounts(IV3PositionManager nfpm, uint256 tokenId)
        internal
        returns (uint256 eth, uint256 other, uint128 liq)
    {
        (,, address t0,,, int24 lo, int24 hi, uint128 l,,,,) = nfpm.positions(tokenId);
        (uint160 sqrtP,) = IV3PoolRead(_settingAddress("v3_pool")).slot0();
        (uint160 sa, uint160 sb) = (TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi));
        uint256 a0;
        uint256 a1;
        if (sqrtP <= sa) {
            a0 = SqrtPriceMath.getAmount0Delta(sa, sb, l, false);
        } else if (sqrtP < sb) {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtP, sb, l, false);
            a1 = SqrtPriceMath.getAmount1Delta(sa, sqrtP, l, false);
        } else {
            a1 = SqrtPriceMath.getAmount1Delta(sa, sb, l, false);
        }
        liq = l;
        (eth, other) = t0 == nfpm.WETH9() ? (a0, a1) : (a1, a0);
    }

    function _routerSwap(Pool memory p, bool zeroForOne, uint256 amountIn, uint256 deadline)
        internal
        returns (uint256)
    {
        // The amount out is the simulation's; it only sizes the sale back. What happened is afterSwaps' (the logs).
        address tokenOut = zeroForOne ? p.d.token1 : p.d.token0;
        uint256 before = _bal(tokenOut, msg.sender);
        _router(p.d).swapExactTokensForTokens{value: zeroForOne && p.d.token0 == address(0) ? amountIn : 0}({
            amountIn: amountIn,
            amountOutMin: 0, // a fork rehearsal: no price limit
            zeroForOne: zeroForOne,
            poolKey: p.key,
            hookData: "",
            receiver: msg.sender,
            deadline: deadline
        });
        return _bal(tokenOut, msg.sender) - before;
    }

    /// @dev Token0 for token1 through the Universal Router: V4_SWAP with SWAP_EXACT_IN_SINGLE, SETTLE_ALL, TAKE_ALL.
    function _universalSwap(Pool memory p, address ur, uint256 amountIn, uint256 deadline) internal returns (uint256) {
        require(p.d.token0 == address(0), "the Universal Router step sells native ETH (the pool's token0)");
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: p.key, zeroForOne: true, amountIn: uint128(amountIn), amountOutMinimum: 0, hookData: ""
            })
        );
        params[1] = abi.encode(p.key.currency0, amountIn);
        params[2] = abi.encode(p.key.currency1, uint256(0));
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            params
        );
        uint256 before = _bal(p.d.token1, msg.sender);
        IUniversalRouter(ur).execute{value: amountIn}(abi.encodePacked(V4_SWAP), inputs, deadline);
        return _bal(p.d.token1, msg.sender) - before;
    }

    bytes32 internal constant DEPOSITED = keccak256("Deposited(bytes32,address,uint256,uint256,uint256)");
    bytes32 internal constant WITHDRAWN = keccak256("Withdrawn(bytes32,address,uint256,uint256,uint256)");

    /// @dev The hook's logs of `topic` for this pool and `who` (the second indexed field) since fromBlock.
    function _logs(Pool memory p, uint256 fromBlock, address emitter, bytes32 topic, address who)
        internal
        view
        returns (VmSafe.EthGetLogs[] memory)
    {
        bytes32[] memory topics = new bytes32[](3);
        (topics[0], topics[1], topics[2]) = (topic, PoolId.unwrap(p.id), bytes32(uint256(uint160(who))));
        return vm.eth_getLogs(fromBlock, block.number, emitter, topics);
    }

    function _sumLogs(Pool memory p, uint256 fromBlock, address emitter, bytes32 topic, bool toSplit)
        internal
        view
        returns (uint256 total)
    {
        bytes32[] memory topics = new bytes32[](toSplit ? 3 : 2);
        topics[0] = topic;
        topics[1] = PoolId.unwrap(p.id);
        if (toSplit) topics[2] = bytes32(uint256(uint160(address(p.split))));
        VmSafe.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, emitter, topics);
        // Vested carries (shares); PerformanceFee and Clawback carry (shares, ratio): the shares are the first word.
        for (uint256 i; i < logs.length; i++) {
            total += uint256(bytes32(logs[i].data));
        }
    }

    /// @dev Every Released of this pool since fromBlock, summed per recipient (in the split's order).
    function _released(Pool memory p, uint256 fromBlock)
        internal
        view
        returns (address[] memory who, uint256[] memory paid)
    {
        bytes32[] memory topics = new bytes32[](2);
        topics[0] = keccak256("Released(bytes32,address[],uint256[])");
        topics[1] = PoolId.unwrap(p.id);
        VmSafe.EthGetLogs[] memory logs = vm.eth_getLogs(fromBlock, block.number, address(p.split), topics);
        require(logs.length > 0, "the split released nothing");
        for (uint256 i; i < logs.length; i++) {
            (address[] memory w, uint256[] memory a) = abi.decode(logs[i].data, (address[], uint256[]));
            if (i == 0) {
                who = w;
                paid = new uint256[](w.length);
            }
            require(w.length == who.length, "the split's recipients changed between releases");
            for (uint256 j; j < w.length; j++) {
                require(w[j] == who[j], "the split's recipients changed between releases");
                paid[j] += a[j];
            }
        }
    }

    /// @dev Token1 units of (a0, a1) at Chainlink's live price.
    function _value(Pool memory p, uint256 a0, uint256 a1) internal view returns (uint256) {
        (bool live, uint160 sqrtP,) = p.lens.price(p.hook, p.id);
        require(live, "no live Chainlink price");
        return CuratorMath.value(a0, a1, sqrtP);
    }

    function _bal(address token, address who) internal view returns (uint256) {
        return token == address(0) ? who.balance : IERC20(token).balanceOf(who);
    }

    /// @dev token1 units as a decimal string ("1234.567890" for 6 decimals).
    function _usd(Pool memory p, uint256 v) internal view returns (string memory) {
        uint8 dec = IERC20(p.d.token1).decimals();
        uint256 one = 10 ** dec;
        string memory frac = vm.toString(v % one);
        while (bytes(frac).length < dec) frac = string.concat("0", frac);
        return string.concat(vm.toString(v / one), ".", frac);
    }
}
