// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- reveal record integrity and round-trip (RV/REC)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampRevealSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampRevealSymbolicTest --match-test "test_check_"
contract FileStampRevealSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  E2E-1: end-to-end key stitching (commit -> reveal round-trip)
    // ════════════════════════════════════════════════

    /// @notice Proves E2E-1: a commit of commitmentFor(hash, caller, salt) populates
    ///         exactly the slot the caller's reveal(hash, salt) re-derives and reads,
    ///         so a matured, matching commitment is always findable and finalizes to
    ///         stamps[hash] = (caller, commitTime). This stitches commit and reveal
    ///         through the same keccak key with no vm.store shortcut.
    /// @dev Technique: T16 stateful symbolic interaction (full sequence)
    /// @dev Classification: DIRECT
    function test_check_commit_reveal_roundtrip(bytes32 hash, address caller, bytes32 salt, uint256 t) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));

        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        (bool ok,) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(ok); // a matured matching commitment always finalizes

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == caller);
        assert(ts == uint96(t)); // records the commit time
    }

    // ════════════════════════════════════════════════
    //  REC-1: reveal records msg.sender and the commit time
    // ════════════════════════════════════════════════

    /// @notice Proves REC-1: a successful reveal stores exactly the caller as
    ///         creator and the commit time (not the reveal time) as timestamp.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_reveal_records_caller_and_commit_time(
        bytes32 hash,
        address caller,
        bytes32 salt,
        uint256 tCommit,
        uint256 tReveal
    ) public {
        vm.assume(caller != address(0));
        vm.assume(tCommit >= 1 && tCommit <= U96_MAX);
        vm.assume(tReveal >= tCommit + MIN_AGE);

        vm.warp(tCommit);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));

        vm.warp(tReveal);
        vm.prank(caller);
        target.reveal(hash, salt);

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == caller);
        assert(ts == uint96(tCommit));
    }

    // ════════════════════════════════════════════════
    //  REC-2: creator is never address(0) after a real reveal
    // ════════════════════════════════════════════════

    /// @notice Proves REC-2: after a reveal by a nonzero caller the stored creator is
    ///         nonzero, so the "unstamped" sentinel can never collide with a record.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_sentinel_never_zero_after_reveal(bytes32 hash, address caller, bytes32 salt, uint256 t) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        target.reveal(hash, salt);

        (address creator,) = target.verify(hash);
        assert(creator != address(0));
    }

    // ════════════════════════════════════════════════
    //  REC-3: verify() agrees with the stamps() getter
    // ════════════════════════════════════════════════

    /// @notice Proves REC-3: verify(h) and the auto getter stamps(h) return the same
    ///         data after a reveal.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_verify_matches_getter_after_reveal(bytes32 hash, address caller, bytes32 salt, uint256 t)
        public
    {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        target.reveal(hash, salt);

        (address vC, uint96 vT) = target.verify(hash);
        (address gC, uint96 gT) = target.stamps(hash);
        assert(vC == gC);
        assert(vT == gT);
    }

    /// @notice Proves REC-3 (unstamped side) and REC-4: an unstamped hash reads
    ///         (address(0), 0) via both verify and the getter.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_unstamped_reads_empty_both_accessors(bytes32 hash) public view {
        (address vC, uint96 vT) = target.verify(hash);
        (address gC, uint96 gT) = target.stamps(hash);
        assert(vC == address(0) && vT == 0);
        assert(gC == address(0) && gT == 0);
    }

    // ════════════════════════════════════════════════
    //  RV-7: reveal does not consume the commitment
    // ════════════════════════════════════════════════

    /// @notice Proves RV-7: after a reveal the commitment slot still reads exists
    ///         with its original commit time. The commitment is not cleared; the
    ///         stamp guard, not commitment deletion, blocks a second reveal.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_reveal_does_not_consume_commitment(bytes32 hash, address caller, bytes32 salt, uint256 t)
        public
    {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        bytes32 commitment = target.commitmentFor(hash, caller, salt);
        vm.warp(t);
        vm.prank(caller);
        target.commit(commitment);
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        target.reveal(hash, salt);

        (bool exists, uint96 cts) = target.commitments(commitment);
        assert(exists);
        assert(cts == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  RV-6: a commitment never expires
    // ════════════════════════════════════════════════

    /// @notice Proves RV-6: a reveal an arbitrarily long time after commit still
    ///         succeeds and records the original commit time. There is no max age.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commitment_never_expires(bytes32 hash, address caller, bytes32 salt, uint256 tReveal) public {
        vm.assume(caller != address(0));
        // Commit at time 1, reveal at any time from maturity up to the uint96 domain.
        vm.assume(tReveal >= 1 + MIN_AGE && tReveal <= U96_MAX);

        vm.warp(1);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));

        vm.warp(tReveal);
        vm.prank(caller);
        target.reveal(hash, salt);

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == caller);
        assert(ts == 1);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_commit_reveal_roundtrip(bytes32 hash, address caller, bytes32 salt, uint256 rawT) public {
        if (caller == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        vm.warp(t);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        target.reveal(hash, salt);
        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == caller && ts == uint96(t));
    }

    function test_fuzz_reveal_records_caller_and_commit_time(
        bytes32 hash,
        address caller,
        bytes32 salt,
        uint256 rawCommit,
        uint256 rawWait
    ) public {
        if (caller == address(0)) return;
        uint256 tCommit = bound(rawCommit, 1, U96_MAX);
        uint256 tReveal = tCommit + MIN_AGE + bound(rawWait, 0, 3650 days);
        vm.warp(tCommit);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));
        vm.warp(tReveal);
        vm.prank(caller);
        target.reveal(hash, salt);
        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == caller && ts == uint96(tCommit));
    }
}
