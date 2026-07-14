// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- stamp write-once immutability (STMP)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampImmutabilitySymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampImmutabilitySymbolicTest --match-test "test_check_"
contract FileStampImmutabilitySymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant TWO_POW_96 = 2 ** 96;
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

    // ════════════════════════════════════════════════
    //  STMP-1: a second matured reveal always reverts
    // ════════════════════════════════════════════════

    /// @notice Proves STMP-1: once a hash is stamped, a second reveal reverts even
    ///         for a fully valid, matured competing commitment. First reveal wins.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_second_reveal_always_reverts(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 t
    ) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(s1 != s2); // distinct commitments so both can be recorded
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        _commit(first, hash, s1, t);
        _commit(second, hash, s2, t);

        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        vm.prank(second);
        try target.reveal(hash, s2) {
            assert(false); // hash already stamped
        } catch {}

        (address creator,) = target.verify(hash);
        assert(creator == first);
    }

    // ════════════════════════════════════════════════
    //  STMP-2: failed second reveal preserves the record
    // ════════════════════════════════════════════════

    /// @notice Proves STMP-2: after a reverted second reveal the stored creator and
    ///         timestamp are byte-identical to the original.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_failed_reveal_preserves_record(
        bytes32 hash,
        address first,
        address attacker,
        bytes32 s1,
        bytes32 s2,
        uint256 t
    ) public {
        vm.assume(first != address(0) && attacker != address(0));
        vm.assume(s1 != s2);
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        _commit(first, hash, s1, t);
        _commit(attacker, hash, s2, t);
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        vm.prank(attacker);
        try target.reveal(hash, s2) {
            assert(false);
        } catch {}

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == first);
        assert(ts == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  STMP-3: record permanent across an operation sequence
    // ════════════════════════════════════════════════

    /// @notice Proves STMP-3: a stamp survives a later successful reveal of a
    ///         different hash plus a failed re-reveal of its own hash.
    /// @dev Technique: T16 stateful symbolic interaction (sequence)
    /// @dev Classification: DIRECT
    function test_check_stamp_permanent_across_sequence(
        bytes32 hash,
        bytes32 otherHash,
        address first,
        address other,
        bytes32 salt,
        uint256 t
    ) public {
        vm.assume(hash != otherHash);
        vm.assume(first != address(0) && other != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - 3 * MIN_AGE);

        _commit(first, hash, salt, t);
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, salt);

        _commit(other, otherHash, salt, t + MIN_AGE);
        vm.warp(t + 2 * MIN_AGE);
        vm.prank(other);
        target.reveal(otherHash, salt);

        _commit(other, hash, salt, t + 2 * MIN_AGE);
        vm.warp(t + 3 * MIN_AGE);
        vm.prank(other);
        try target.reveal(hash, salt) {
            assert(false);
        } catch {}

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == first);
        assert(ts == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  STMP-4: the guard is creator, not timestamp (ts=0 still locks)
    // ════════════════════════════════════════════════

    /// @notice Proves STMP-4: a record whose stored commit time truncated to 0 (a
    ///         commit at block.timestamp == 2^96) is still immutable. The write-once
    ///         guard is creator != address(0), independent of the timestamp value.
    ///         Only reachable around year 2.5e21; kept on the record.
    /// @dev Technique: T16 stateful symbolic interaction, boundary time
    /// @dev Classification: DIRECT
    function test_check_zero_timestamp_record_still_locks(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2
    ) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(s1 != s2);

        // Commit at 2^96: stored time truncates to 0, maturity window degenerates.
        _commit(first, hash, s1, TWO_POW_96);
        _commit(second, hash, s2, TWO_POW_96);

        vm.warp(TWO_POW_96);
        vm.prank(first);
        target.reveal(hash, s1);

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == first);
        assert(ts == 0); // truncated commit time

        // Still locked: second matured reveal reverts.
        vm.prank(second);
        try target.reveal(hash, s2) {
            assert(false);
        } catch {}
        (address after_,) = target.verify(hash);
        assert(after_ == first);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_second_reveal_always_reverts(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 rawT
    ) public {
        if (first == address(0) || second == address(0) || s1 == s2) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        _commit(first, hash, s1, t);
        _commit(second, hash, s2, t);
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);
        vm.prank(second);
        try target.reveal(hash, s2) {
            assert(false);
        } catch {}
        (address creator,) = target.verify(hash);
        assert(creator == first);
    }

    function test_fuzz_failed_reveal_preserves_record(
        bytes32 hash,
        address first,
        address attacker,
        bytes32 s1,
        bytes32 s2,
        uint256 rawT
    ) public {
        if (first == address(0) || attacker == address(0) || s1 == s2) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        _commit(first, hash, s1, t);
        _commit(attacker, hash, s2, t);
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);
        vm.prank(attacker);
        try target.reveal(hash, s2) {
            assert(false);
        } catch {}
        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == first && ts == uint96(t));
    }
}
