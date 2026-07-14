// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- commit semantics (CM)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampCommitSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampCommitSymbolicTest --match-test "test_check_"
contract FileStampCommitSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  CM-1: commit stores exactly (true, uint96(block.timestamp))
    // ════════════════════════════════════════════════

    /// @notice Proves CM-1: a commit records exists=true and the commit time, keyed
    ///         by the commitment value only. No committer address is persisted.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commit_records_time_and_exists(bytes32 commitment, address actor, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        target.commit(commitment);

        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(exists);
        assert(ts == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  CM-2: commit is write-once, no timestamp overwrite
    // ════════════════════════════════════════════════

    /// @notice Proves CM-2: a second commit of the same value reverts, from ANY
    ///         sender, and the stored commit time is not overwritten.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commit_write_once(bytes32 commitment, address a1, address a2, uint256 t1, uint256 t2) public {
        vm.assume(a1 != address(0) && a2 != address(0));
        vm.assume(t1 >= 1 && t1 <= U96_MAX - 1);
        vm.assume(t2 >= t1 && t2 <= U96_MAX);

        vm.warp(t1);
        vm.prank(a1);
        target.commit(commitment);

        vm.warp(t2);
        vm.prank(a2);
        try target.commit(commitment) {
            assert(false); // must revert: already committed
        } catch {}

        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(exists);
        assert(ts == uint96(t1)); // original time preserved
    }

    // ════════════════════════════════════════════════
    //  CM-3: a fresh commit always succeeds (liveness)
    // ════════════════════════════════════════════════

    /// @notice Proves CM-3: on a fresh contract, committing any value by any sender
    ///         succeeds. commit has exactly one revert path (already committed).
    /// @dev Technique: T16 stateful symbolic interaction, low-level call
    /// @dev Classification: DIRECT
    function test_check_fresh_commit_is_live(bytes32 commitment, address actor, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        (bool ok,) = address(target).call(abi.encodeWithSelector(FileStamp.commit.selector, commitment));
        assert(ok);
    }

    // ════════════════════════════════════════════════
    //  CM-4: bytes32(0) is an ordinary commitment key
    // ════════════════════════════════════════════════

    /// @notice Proves CM-4: the zero commitment value behaves like any other -- it
    ///         records once and a second commit reverts.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commit_zero_value(address actor, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        target.commit(bytes32(0));

        (bool exists, uint96 ts) = target.commitments(bytes32(0));
        assert(exists);
        assert(ts == uint96(t));

        vm.prank(actor);
        try target.commit(bytes32(0)) {
            assert(false);
        } catch {}
    }

    // ════════════════════════════════════════════════
    //  CM/STMP-6: commit alone never stamps a hash
    // ════════════════════════════════════════════════

    /// @notice Proves STMP-6: a commit leaves the hash unstamped. Only reveal writes
    ///         the stamp, so a commit reserves nothing readable via verify.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_commit_alone_does_not_stamp(bytes32 hash, address actor, bytes32 salt, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        target.commit(target.commitmentFor(hash, actor, salt));

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == address(0));
        assert(ts == 0);
    }

    // ════════════════════════════════════════════════
    //  CM: commit is oblivious to stamp state
    // ════════════════════════════════════════════════

    /// @notice Proves that commit never reads the stamps mapping: committing for a
    ///         hash that is already stamped still succeeds. Only the later reveal of
    ///         that hash reverts AlreadyStamped.
    /// @dev Technique: T16 stateful symbolic interaction (sequence)
    /// @dev Classification: DIRECT
    function test_check_commit_oblivious_to_stamp_state(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 t
    ) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);
        // second's commitment must be a fresh value, i.e. not the one first already
        // committed. Otherwise the second commit reverts AlreadyCommitted, which is a
        // separate property (write-once), not obliviousness to stamp state.
        vm.assume(target.commitmentFor(hash, second, s2) != target.commitmentFor(hash, first, s1));

        // first stamps the hash
        vm.warp(t);
        vm.prank(first);
        target.commit(target.commitmentFor(hash, first, s1));
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        // second commits for the same, already-stamped hash: still succeeds
        bytes32 c2 = target.commitmentFor(hash, second, s2);
        vm.prank(second);
        (bool ok,) = address(target).call(abi.encodeWithSelector(FileStamp.commit.selector, c2));
        assert(ok);

        (bool exists,) = target.commitments(c2);
        assert(exists);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_commit_records_time_and_exists(bytes32 commitment, address actor, uint256 rawT) public {
        if (actor == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX);
        vm.warp(t);
        vm.prank(actor);
        target.commit(commitment);
        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(exists && ts == uint96(t));
    }

    function test_fuzz_commit_write_once(bytes32 commitment, address a1, address a2, uint256 rawT1, uint256 rawT2)
        public
    {
        if (a1 == address(0) || a2 == address(0)) return;
        uint256 t1 = bound(rawT1, 1, U96_MAX - 1);
        uint256 t2 = bound(rawT2, t1, U96_MAX);
        vm.warp(t1);
        vm.prank(a1);
        target.commit(commitment);
        vm.warp(t2);
        vm.prank(a2);
        try target.commit(commitment) {
            assert(false);
        } catch {}
        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(exists && ts == uint96(t1));
    }
}
