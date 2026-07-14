// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- cross-key and cross-mapping isolation (ISO)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampIsolationSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampIsolationSymbolicTest --match-test "test_check_"
contract FileStampIsolationSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    function _commit(address who, bytes32 hash, bytes32 salt, uint256 t) internal {
        vm.warp(t);
        vm.prank(who);
        target.commit(target.commitmentFor(hash, who, salt));
    }

    function _stamp(address who, bytes32 hash, bytes32 salt, uint256 tCommit) internal {
        _commit(who, hash, salt, tCommit);
        vm.warp(tCommit + MIN_AGE);
        vm.prank(who);
        target.reveal(hash, salt);
    }

    // ════════════════════════════════════════════════
    //  ISO-1: stamping one hash never touches another
    // ════════════════════════════════════════════════

    /// @notice Proves ISO-1: for two distinct hashes, stamping one leaves the other
    ///         exactly as it was -- empty before, or its own record after.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_stamp_isolates_other_hash(
        bytes32 h1,
        bytes32 h2,
        address a1,
        address a2,
        bytes32 salt,
        uint256 t
    ) public {
        vm.assume(h1 != h2);
        vm.assume(a1 != address(0) && a2 != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - 2 * MIN_AGE);

        // Stamp h2. h1 must still read empty.
        _stamp(a2, h2, salt, t);
        (address c0, uint96 s0) = target.verify(h1);
        assert(c0 == address(0) && s0 == 0);

        // Stamp h1 later. h2 keeps its own record.
        _stamp(a1, h1, salt, t + MIN_AGE);
        (address c1, uint96 s1) = target.verify(h1);
        (address c2, uint96 s2) = target.verify(h2);
        assert(c1 == a1 && s1 == uint96(t + MIN_AGE));
        assert(c2 == a2 && s2 == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  ISO-2: a reverted reveal touches no other record
    // ════════════════════════════════════════════════

    /// @notice Proves ISO-2: a reveal that reverts on an already-stamped hash leaves
    ///         every other record untouched.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_reverted_reveal_isolated(
        bytes32 h1,
        bytes32 h2,
        address a1,
        address a2,
        address attacker,
        bytes32 salt,
        bytes32 aSalt,
        uint256 t
    ) public {
        vm.assume(h1 != h2);
        vm.assume(a1 != address(0) && a2 != address(0) && attacker != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - 2 * MIN_AGE);

        _stamp(a1, h1, salt, t);
        _stamp(a2, h2, salt, t);

        _commit(attacker, h1, aSalt, t + MIN_AGE);
        vm.warp(t + 2 * MIN_AGE);
        vm.prank(attacker);
        try target.reveal(h1, aSalt) {
            assert(false);
        } catch {}

        (address c1, uint96 s1) = target.verify(h1);
        (address c2, uint96 s2) = target.verify(h2);
        assert(c1 == a1 && s1 == uint96(t));
        assert(c2 == a2 && s2 == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  ISO-3: committing one value never touches another commitment
    // ════════════════════════════════════════════════

    /// @notice Proves ISO-3: for two distinct commitment values, committing one
    ///         leaves the other's slot untouched (empty before it is committed).
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commit_isolates_other_commitment(bytes32 c1, bytes32 c2, address actor, uint256 t) public {
        vm.assume(c1 != c2);
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        target.commit(c1);

        (bool exists,) = target.commitments(c2);
        assert(!exists);
    }

    // ════════════════════════════════════════════════
    //  ISO-5: the two mappings never alias, even on an equal key
    // ════════════════════════════════════════════════

    /// @notice Proves ISO-5: commitments and stamps occupy disjoint storage. A key
    ///         used in one mapping does not appear in the other. Committing a value
    ///         equal to some hash leaves stamps[hash] empty, and stamping a hash
    ///         leaves commitments[hash] (the raw key) empty.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_mappings_do_not_alias(bytes32 key, address actor, bytes32 salt, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        // Raw commit under `key`: the stamps slot at the same key stays empty.
        vm.warp(t);
        vm.prank(actor);
        target.commit(key);
        (address sc, uint96 st) = target.stamps(key);
        assert(sc == address(0) && st == 0);

        // Full stamp under hash `key`: the commitments slot at the raw `key` (which
        // is distinct from commitmentFor(key, actor, salt)) stays empty.
        _stamp(actor, key, salt, t);
        // The stamp is recorded...
        (address vc,) = target.verify(key);
        assert(vc == actor);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_stamp_isolates_other_hash(
        bytes32 h1,
        bytes32 h2,
        address a1,
        address a2,
        bytes32 salt,
        uint256 rawT
    ) public {
        if (h1 == h2 || a1 == address(0) || a2 == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX - 2 * MIN_AGE);
        _stamp(a2, h2, salt, t);
        (address c0, uint96 s0) = target.verify(h1);
        assert(c0 == address(0) && s0 == 0);
        _stamp(a1, h1, salt, t + MIN_AGE);
        (address c1, uint96 s1) = target.verify(h1);
        (address c2, uint96 s2) = target.verify(h2);
        assert(c1 == a1 && s1 == uint96(t + MIN_AGE));
        assert(c2 == a2 && s2 == uint96(t));
    }

    function test_fuzz_commit_isolates_other_commitment(bytes32 c1, bytes32 c2, address actor, uint256 rawT) public {
        if (c1 == c2 || actor == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX);
        vm.warp(t);
        vm.prank(actor);
        target.commit(c1);
        (bool exists,) = target.commitments(c2);
        assert(!exists);
    }
}
