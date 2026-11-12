// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";
import {BaseScript} from "./base/BaseScript.sol";
import {ISafe, ISafeMessages, SafeSignatures} from "./base/Safe.sol";

/// @title SafeCuratorScript
/// @notice The Safe as a pool's curator: it opens the pool (openPool lets only the curator open, so the Safe itself
///         calls it, by a Safe transaction), and it signs the ranges it wants (ERC-1271: the Safe's fallback handler
///         answers for it). The Safe holds no coin of the pool: every LP's coins are held by the hook, as its range in
///         the PoolManager and its ERC-6909 claims there; the Safe's pay is fee shares of the hook, vesting.
/// @dev The curator is config.toml's `curator` for the chain: a Safe, or a
///      curator split (CuratorSplit) owned by a Safe, which is what Unichain mainnet names. With a
///      split, the Safe opens the pool by calling the split's openPool (the split is then the pool's curator for ever,
///      and its vested fee shares go to the split's recipients by release), and a range the Safe's owners sign is the
///      very same Safe message: the hook asks the split, the split asks the Safe (ERC-1271). Each step has a
///      plan (read only: what the owners sign, computed by the Safe and its handler themselves), a rehearsal (a fork
///      only: the owners approve on chain, impersonated, and the Safe executes, so everything after the signatures runs
///      on the Safe's real code), and a live step (the sender, an owner, executes; the other owners' signatures are
///      `cast wallet sign --no-hash` over the planned hash, passed in, checked by the Safe before anything is sent).
///      The pool is config.toml's pair on the hook, as a routed pool (cow false, fee pool_fee) or a CoW pool (cow true,
///      fee pool_fee_cow).
contract SafeCuratorScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    struct Pool {
        Deployment d;
        PoolKey key;
        PoolId id;
        Access0x1V4Hook hook;
        Access0x1V4Lens lens;
        ISafe safe; // the Safe that signs: the curator itself, or the split's owner
        address curator; // the pool's curator: the Safe, or the curator split
        bool viaSplit; // the curator is a split the Safe owns
        bool cow; // the pool runs in CoW mode (openPoolCow) rather than routed (openPool)
        uint32 maxAge;
    }

    // ── opening the pool ─────────────────────────────────────────────────────────────────────

    /// @notice What the Safe's owners sign to open the pool: the Safe transaction and its hash, from the Safe.
    function planOpen(bool cow) external {
        Pool memory p = _pool(cow);
        (address to, bytes memory data, bytes32 h) = _openTx(p);
        _sayOpen(p, to, data, h);
    }

    /// @notice A fork only: the Safe opens the pool, every owner it needs approving the hash on chain (impersonated).
    function rehearseOpen(bool cow) external {
        require(_isAnvil(), "rehearseOpen runs on a fork only: live, the owners sign (cast wallet sign --no-hash)");
        Pool memory p = _pool(cow);
        (address to, bytes memory data, bytes32 h) = _openTx(p);
        _sayOpen(p, to, data, h);
        bytes memory sigs = _approveOnFork(p.safe, h);
        _execOpen(p, to, data, h, sigs);
    }

    /// @notice Live: the sender, an owner of the Safe, executes the opening. `others` are the other owners' signatures
    ///         over the planned hash (65 bytes each, any order). Checked by the Safe itself before anything is sent.
    function open(bool cow, bytes calldata others) external {
        Pool memory p = _pool(cow);
        require(p.safe.isOwner(msg.sender), "the sender must be an owner of the Safe (it executes, and counts as one)");
        (address to, bytes memory data, bytes32 h) = _openTx(p);
        _sayOpen(p, to, data, h);
        (address[] memory who, bytes[] memory each) = SafeSignatures.signers(h, others);
        address[] memory all = new address[](who.length + 1);
        bytes[] memory sig = new bytes[](who.length + 1);
        for (uint256 i; i < who.length; i++) {
            require(who[i] != msg.sender, "the sender executes: its own signature is not passed in");
            (all[i], sig[i]) = (who[i], each[i]);
        }
        (all[who.length], sig[who.length]) = (msg.sender, SafeSignatures.approved(msg.sender));
        bytes memory sigs = SafeSignatures.sorted(address(p.safe), all, sig);
        _execOpen(p, to, data, h, sigs);
    }

    // ── a range the Safe signs ───────────────────────────────────────────────────────────────

    /// @notice What the Safe's owners sign for a range: the hook's EIP-712 digest and the Safe's message hash over it.
    ///         lower == upper picks the next range as 05 does, and a deadline of 0 is a day from now; pass the printed
    ///         numbers back unchanged to `intent`, or the hash differs.
    function planIntent(bool cow, int24 lower, int24 upper, uint256 deadline) external {
        Pool memory p = _pool(cow);
        (lower, upper, deadline) = _range(p, lower, upper, deadline);
        (bytes32 digest, bytes32 m) = _intentHash(p, lower, upper, deadline);
        _sayIntent(p, lower, upper, deadline, digest, m);
    }

    /// @notice A fork only: the next range, approved on chain by the owners (impersonated) and submitted by the sender.
    function rehearseIntent(bool cow) external {
        require(_isAnvil(), "rehearseIntent runs on a fork only: live, the owners sign (cast wallet sign --no-hash)");
        Pool memory p = _pool(cow);
        (int24 lower, int24 upper, uint256 deadline) = _range(p, 0, 0, 0);
        (bytes32 digest, bytes32 m) = _intentHash(p, lower, upper, deadline);
        _sayIntent(p, lower, upper, deadline, digest, m);
        _execIntent(p, lower, upper, deadline, _approveOnFork(p.safe, m));
    }

    /// @notice Live: submits the range with the owners' signatures over the planned message hash (65 bytes each, any
    ///         order). Anyone may submit; the Safe answers for itself through ERC-1271.
    function intent(bool cow, int24 lower, int24 upper, uint256 deadline, bytes calldata sigs) external {
        Pool memory p = _pool(cow);
        (, bytes32 m) = _intentHash(p, lower, upper, deadline);
        (address[] memory who, bytes[] memory each) = SafeSignatures.signers(m, sigs);
        _execIntent(p, lower, upper, deadline, SafeSignatures.sorted(address(p.safe), who, each));
    }

    // ── who holds the coins ──────────────────────────────────────────────────────────────────

    /// @notice The custody law, read from the chain: the hook holds the pool's coins and none outside the PoolManager,
    ///         and, the kit's one pool on this hook, its ERC-6909 claims there are exactly the pool's idle plus what
    ///         its orders hold: in CoW mode what waits (`held`), in the routed mode what limit orders kept and are owed
    ///         (`limitHeld`); each is always 0 in the other mode. The Safe's
    ///         own balances of the pair and its shares are printed on one line each, for the caller to compare before
    ///         and after (script/deploy.sh does): the Safe's pay is fee shares, held by the hook until they vest.
    function custody(bool cow) external {
        Pool memory p = _pool(cow);
        (address t0, address t1) = (p.d.token0, p.d.token1);
        (uint160 sqrtP,,,) = _manager(p.d).getSlot0(p.id);
        console.log("pool          ", vm.toString(PoolId.unwrap(p.id)), sqrtP == 0 ? "not open" : "open");
        console.log("on hook       ", address(p.hook), cow ? "CoW mode, 0x28C8" : "routed, 0x28C8");
        console.log("curator       ", p.lens.rules(p.hook, p.id).curator);
        require(_held(t0, address(p.hook)) == 0, "the hook holds token0 outside the PoolManager");
        require(_held(t1, address(p.hook)) == 0, "the hook holds token1 outside the PoolManager");
        Access0x1V4Hook.State memory s = p.lens.state(p.hook, p.id);
        IPoolManager pm = _manager(p.d);
        // Orders are held as claims too: in CoW mode what waits (`held`), in the routed mode the fees open limit epochs
        // kept and what filled ones are owed (`limitHeld`); each is 0 in the other mode. The hook's claims in a
        // currency are the pool's idle plus those (Access0x1CoW's and Access0x1Limits' own law).
        uint256 w0 = p.lens.held(p.hook, p.key.currency0) + p.lens.limitHeld(p.hook, p.key.currency0);
        uint256 w1 = p.lens.held(p.hook, p.key.currency1) + p.lens.limitHeld(p.hook, p.key.currency1);
        require(
            pm.balanceOf(address(p.hook), uint256(uint160(t0))) == s.idle0 + w0,
            "the hook's token0 claims are not idle0 plus what its orders hold"
        );
        require(
            pm.balanceOf(address(p.hook), uint256(uint160(t1))) == s.idle1 + w1,
            "the hook's token1 claims are not idle1 plus what its orders hold"
        );
        console.log("orders held   ", w0, w1);
        uint256 sid = uint256(PoolId.unwrap(p.id));
        console.log("safe coins    ", _held(t0, address(p.safe)), _held(t1, address(p.safe)));
        console.log("safe shares   ", p.hook.balanceOf(address(p.safe), sid));
        if (p.viaSplit) console.log("split shares  ", p.hook.balanceOf(p.curator, sid));
        console.log("hook unvested ", p.hook.balanceOf(address(p.hook), sid), s.unvested);
        require(p.hook.balanceOf(address(p.hook), sid) == s.unvested, "the hook's own shares are not the unvested fee");
        console.log(
            "custody ok     the hook holds every coin of the pool, as its range and claims in the PoolManager (orders included)"
        );
    }

    /// @notice Read only, a chain whose curator is a split: the pool's curator is the split, the split serves this hook,
    ///         its owner is config.toml's owner (the Safe) with no transfer pending, and it pays exactly the recipients and
    ///         shares of the private file. Stops at the first difference.
    function splitCheck(bool cow) external {
        Pool memory p = _pool(cow);
        require(p.viaSplit, "config.toml names no split_file for this chain");
        CuratorSplit split = CuratorSplit(p.curator);
        (uint160 sqrtP,,,) = _manager(p.d).getSlot0(p.id);
        require(sqrtP != 0, "the pool is not open yet");
        require(p.lens.rules(p.hook, p.id).curator == p.curator, "the pool's curator is not the split");
        console.log("ok   pool curator is the split", p.curator);
        require(address(p.safe) == _owner(), "the split's owner is not config.toml's owner");
        require(split.pendingOwner() == address(0), "the split has an ownership transfer pending");
        console.log("ok   split owner is the Safe ", address(p.safe));
        (address[] memory want, uint16[] memory wantBps) = _splitArrays(_readSplit(msg.sender));
        (address[] memory have, uint16[] memory haveBps) = split.split();
        require(have.length == want.length, "the split pays another number of recipients than the file");
        for (uint256 i; i < want.length; i++) {
            require(have[i] == want[i] && haveBps[i] == wantBps[i], "the split pays other recipients than the file");
            console.log("ok   split pays", have[i], haveBps[i]);
        }
        console.log("split check ok", have.length, "recipients, as the private file names them");
    }

    // ── internals ────────────────────────────────────────────────────────────────────────────

    function _held(address token, address who) internal view returns (uint256) {
        return token == address(0) ? who.balance : IERC20(token).balanceOf(who);
    }

    function _pool(bool cow) internal returns (Pool memory p) {
        p.d = _load();
        p.cow = cow;
        address c = _chainCurator();
        require(c != address(0), "config.toml names no curator for this chain");
        require(c.code.length != 0, "the curator config.toml names has no code: a Safe, or a split deployed by 00");
        p.curator = c;
        p.viaSplit = bytes(_splitFile()).length != 0;
        if (p.viaSplit) {
            // config.toml names a split_file: the curator is the split 00 created for this hook, owned by the Safe.
            require(c == p.d.split, "config.toml's curator is not the split the record names");
            CuratorSplit split = CuratorSplit(c);
            require(address(split.hook()) == p.d.hook, "the curator split serves another hook");
            p.safe = ISafe(split.owner());
            require(address(p.safe).code.length != 0, "the split's owner has no code: it must be a Safe");
        } else {
            p.safe = ISafe(c);
        }
        require(p.safe.getThreshold() >= 1, "the curator answers no getThreshold(): not a Safe");
        (string memory a, string memory b) = _pairSymbols();
        (p.d.token0, p.d.token1, p.maxAge) = _listedPair(a, b);
        _useKitPool(p.d, cow);
        p.key = _key(p.d);
        p.id = p.key.toId();
        p.hook = Access0x1V4Hook(payable(p.d.hook));
        p.lens = Access0x1V4Lens(p.d.lens);
    }

    /// @dev The Safe transaction that opens the pool: a call to the hook's openPool with the Safe as curator, or to the
    ///      split's openPool with the split as curator (the split passes it on to the hook, owner only).
    function _openTx(Pool memory p) internal view returns (address to, bytes memory data, bytes32 h) {
        (to, data) = _openCall(p);
        h = _safeTxHash(p.safe, to, data);
    }

    function _openCall(Pool memory p) internal view returns (address to, bytes memory data) {
        Access0x1V4Hook.Rules memory rules = _kitRules(p.hook, p.curator);
        Access0x1Compass.Bounds memory bounds = _kitBounds(p.d, p.maxAge);
        if (p.viaSplit) {
            return (
                p.curator,
                p.cow
                    ? abi.encodeCall(CuratorSplit.openPoolCow, (p.key, rules, bounds))
                    : abi.encodeCall(CuratorSplit.openPool, (p.key, rules, bounds))
            );
        }
        return (
            address(p.hook),
            p.cow
                ? abi.encodeCall(Access0x1V4Hook.openPoolCow, (p.key, rules, bounds))
                : abi.encodeCall(Access0x1V4Hook.openPool, (p.key, rules, bounds))
        );
    }

    function _safeTxHash(ISafe safe, address to, bytes memory data) internal view returns (bytes32) {
        return safe.getTransactionHash(to, 0, data, 0, 0, 0, 0, address(0), address(0), safe.nonce());
    }

    function _execOpen(Pool memory p, address to, bytes memory data, bytes32 h, bytes memory sigs) internal {
        (uint160 sqrtP,,,) = _manager(p.d).getSlot0(p.id);
        require(sqrtP == 0, "the pool is open already");
        // The Safe checks the signatures exactly as execTransaction will, before anything is sent.
        p.safe.checkSignatures(msg.sender, h, sigs);
        uint256 nonceBefore = p.safe.nonce();
        vm.broadcast();
        bool ok = p.safe.execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), sigs);
        require(ok, "the Safe's call to openPool failed");
        require(p.safe.nonce() == nonceBefore + 1, "the Safe's nonce did not move");
        require(p.lens.rules(p.hook, p.id).curator == p.curator, "the pool's curator is not config.toml's curator");
        (sqrtP,,,) = _manager(p.d).getSlot0(p.id);
        require(sqrtP != 0, "the pool did not open");
        _save(p.d);
        console.log("opened pool   ", vm.toString(PoolId.unwrap(p.id)));
        console.log("curator       ", p.curator, p.viaSplit ? "(the curator split, owned by the Safe)" : "(the Safe)");
        console.log("safe nonce    ", p.safe.nonce());
    }

    /// @dev The range to sign: the given one, or (lower == upper) the next one on Chainlink's price, held to the
    ///      pool's own bounds before anything is signed.
    function _range(Pool memory p, int24 lower, int24 upper, uint256 deadline)
        internal
        view
        returns (int24, int24, uint256)
    {
        (bool live,, int24 centre) = p.lens.price(p.hook, p.id);
        require(live, "no live Chainlink price: a range is never moved on a stale price");
        if (lower == upper) {
            Access0x1V4Hook.State memory s = p.lens.state(p.hook, p.id);
            (lower, upper) = _nextRange(centre, p.key.tickSpacing, s.lower, s.upper);
        }
        if (deadline == 0) deadline = block.timestamp + _kit().safeDeadline; // run_safe_deadline
        Access0x1Compass.Bounds memory b = p.lens.bounds(p.hook, p.id);
        require(
            CuratorMath.inBounds(centre, lower, upper, p.key.tickSpacing, b.wMin, b.wMax, b.oMax),
            "the range is outside the pool's bounds at today's price"
        );
        return (lower, upper, deadline);
    }

    function _intentHash(Pool memory p, int24 lower, int24 upper, uint256 deadline)
        internal
        view
        returns (bytes32 digest, bytes32 m)
    {
        require(p.lens.rules(p.hook, p.id).curator == p.curator, "config.toml's curator is not this pool's curator");
        digest = p.lens.digest(p.hook, p.id, lower, upper, p.lens.nonce(p.hook, p.id), deadline);
        address handler = address(uint160(uint256(vm.load(address(p.safe), SafeSignatures.FALLBACK_HANDLER_SLOT))));
        require(handler != address(0), "the Safe has no fallback handler: it cannot answer ERC-1271");
        m = ISafeMessages(handler).getMessageHashForSafe(address(p.safe), abi.encode(digest));
    }

    function _execIntent(Pool memory p, int24 lower, int24 upper, uint256 deadline, bytes memory sigs) internal {
        (, bytes32 m) = _intentHash(p, lower, upper, deadline);
        // For a message there is no executor: every signature must stand on its own (address(0) as executor).
        p.safe.checkSignatures(address(0), m, sigs);
        vm.broadcast();
        p.hook.execute(p.key, lower, upper, deadline, sigs);
        Access0x1V4Hook.State memory a = p.lens.state(p.hook, p.id);
        require(a.lower == lower && a.upper == upper, "the range did not move");
        console.log("range after   ", vm.toString(a.lower), vm.toString(a.upper));
        console.log("liquidity     ", p.lens.liquidity(p.hook, p.id));
    }

    /// @dev A fork only: as many owners as the threshold approve `h` on chain (anvil impersonates each), and their
    ///      approvals become the signature bytes. Live, an owner's key signs instead and nothing is sent until the end.
    function _approveOnFork(ISafe safe, bytes32 h) internal returns (bytes memory) {
        address[] memory owners = safe.getOwners();
        uint256 t = safe.getThreshold();
        address[] memory who = new address[](t);
        bytes[] memory each = new bytes[](t);
        for (uint256 i; i < t; i++) {
            who[i] = owners[i];
            each[i] = SafeSignatures.approved(owners[i]);
            vm.rpc("anvil_impersonateAccount", string.concat('["', vm.toString(owners[i]), '"]'));
            if (owners[i].balance < 0.01 ether) {
                vm.rpc("anvil_setBalance", string.concat('["', vm.toString(owners[i]), '","0x2386f26fc10000"]'));
            }
            vm.broadcast(owners[i]);
            safe.approveHash(h);
        }
        console.log("rehearsal: owners approved on the fork only", t, "of", owners.length);
        return SafeSignatures.sorted(address(safe), who, each);
    }

    function _sayOpen(Pool memory p, address to, bytes memory data, bytes32 h) internal view {
        console.log("safe          ", address(p.safe), p.safe.VERSION());
        console.log("threshold     ", p.safe.getThreshold(), "of", p.safe.getOwners().length);
        console.log("safe nonce    ", p.safe.nonce());
        if (p.viaSplit) {
            console.log("to (the split)", to);
            console.log("pool curator  ", p.curator, "(the split: vested fee shares go to its recipients)");
            (address[] memory r, uint16[] memory b) = CuratorSplit(p.curator).split();
            for (uint256 i; i < r.length; i++) {
                console.log("split pays    ", r[i], b[i]);
            }
        } else {
            console.log("to (the hook) ", to);
        }
        console.log("value         ", uint256(0));
        console.log("operation     ", uint256(0), "(call)");
        console.log("data          ", vm.toString(data));
        console.log("safeTxHash    ", vm.toString(h));
    }

    function _sayIntent(Pool memory p, int24 lower, int24 upper, uint256 deadline, bytes32 digest, bytes32 m)
        internal
        pure
    {
        console.log("safe          ", address(p.safe));
        console.log("range         ", vm.toString(lower), vm.toString(upper));
        console.log("deadline      ", deadline);
        console.log("hook digest   ", vm.toString(digest));
        console.log("safe message  ", vm.toString(m));
    }
}
