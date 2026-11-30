// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Mandate} from "../../src/Mandate.sol";
import {PrivateSwap} from "../../src/helpers/PrivateSwap.sol";
import {PrivateSwapDeploy} from "../../script/PrivateSwapDeploy.s.sol";

/// A stand-in for the Safe on the fork: the deploy script requires the guardian to hold code.
contract StandInSafe {}

/// The deploy rehearsed on a fork of Ethereum or Unichain Sepolia at its head: script/PrivateSwapDeploy.s.sol deploys beside the LIVE hook and reads
/// every immutable back; then a bound wallet seals and, a block later, runs a real swap of ETH for USDC through the LIVE pool, the
/// recipient is paid, nothing stays in the contract; the guardian blocks the person and their next seal is refused. Sends nothing to
/// the live chain. The issuer key is a throwaway made here (fork only); on the live chain the issuer is the badge issuer's key.
/// It runs only when PRIVATE_SWAP_FORK_RPC (or UNICHAIN_SEPOLIA_RPC) is set; the hook and the pool come from the record
/// (script/private-swap.sh [ethereum] check passes them):
///   UNICHAIN_SEPOLIA_RPC=https://sepolia.unichain.org forge test --match-path test/fork/PrivateSwap.fork.t.sol -vv
contract PrivateSwapForkTest is Test {
    bytes32 constant TAG = keccak256("fork-person");
    bytes32 constant SALT = keccak256("fork-salt");
    uint256 issuerKey = uint256(keccak256("private-swap fork issuer, never used on a live chain"));
    address person = makeAddr("person");
    address payee = makeAddr("payee");
    bool onFork;
    Mandate hook;
    PoolKey key;
    PrivateSwap desk;
    StandInSafe safe;

    function setUp() public {
        string memory rpc = vm.envOr("PRIVATE_SWAP_FORK_RPC", vm.envOr("UNICHAIN_SEPOLIA_RPC", string("")));
        if (bytes(rpc).length == 0) return; // offline: every test returns at once
        vm.createSelectFork(rpc);
        onFork = true;
        hook = Mandate(vm.envOr("HOOK", address(0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8))); // deployments/1301.mandate.json "hook"
        key = PoolKey(
            Currency.wrap(vm.envOr("POOL_CURRENCY0", address(0))),
            Currency.wrap(vm.envOr("POOL_CURRENCY1", address(0x31d0220469e10c4E71834a79b1f276d740d3768F))),
            uint24(vm.envOr("POOL_FEE", uint256(0x800000))),
            int24(int256(vm.envOr("POOL_SPACING", uint256(20)))),
            IHooks(address(hook))
        );
        safe = new StandInSafe();
        vm.setEnv("HOOK", vm.toString(address(hook)));
        vm.setEnv("ISSUER", vm.toString(vm.addr(issuerKey)));
        vm.setEnv("GUARDIAN", vm.toString(address(safe)));
        desk = new PrivateSwapDeploy().run();
    }

    function _bind() internal {
        uint64 t = uint64(block.timestamp);
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PrivateSwap"),
                keccak256("1"),
                block.chainid,
                address(desk)
            )
        );
        bytes32 s = keccak256(
            abi.encode(keccak256("PrivateBinding(address wallet,bytes32 tag,uint64 issuedAt,uint64 expiresAt)"), person, TAG, t, t + 1 days)
        );
        (uint8 v, bytes32 r, bytes32 ss) = vm.sign(issuerKey, keccak256(abi.encodePacked("\x19\x01", domain, s)));
        vm.prank(person);
        desk.bind(TAG, t, t + 1 days, abi.encodePacked(r, ss, v));
    }

    function test_deployBesideTheLiveHook_thenASealedSwapThroughTheLivePool_thenABlock() public {
        if (!onFork) return;
        assertEq(address(desk.hook()), address(hook));
        assertEq(address(desk.manager()), address(hook.poolManager()));
        _bind();
        assertTrue(desk.canSeal(person));

        uint128 amountIn = 1e14; // 0.0001 ETH (fork money only)
        PrivateSwap.Order memory o = PrivateSwap.Order(key, true, amountIn, 1, payee, uint64(block.timestamp + 1 hours));
        bytes32 c = desk.commitmentOf(o, SALT);
        vm.prank(person);
        desk.seal(c);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 2);
        vm.deal(person, amountIn);
        IERC20 usdc = IERC20(Currency.unwrap(key.currency1));
        uint256 before = usdc.balanceOf(payee);
        vm.prank(person);
        uint256 got = desk.run{value: amountIn}(person, o, SALT);
        assertGt(got, 0, "the live pool paid nothing");
        assertEq(usdc.balanceOf(payee) - before, got);
        assertEq(address(desk).balance + usdc.balanceOf(address(desk)), 0);
        emit log_named_uint("live pool: USDC (6 decimals) for 0.0001 ETH", got);

        vm.prank(address(safe));
        desk.blockTag(TAG, keccak256("fork rehearsal"));
        vm.prank(person);
        vm.expectRevert(PrivateSwap.TagBlocked.selector);
        desk.seal(keccak256("after the block"));
    }
}
