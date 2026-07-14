// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../src/FileStamp.sol";

/// @dev Two independent commit-reveal actors, used to prove the commitment binds
///      to the contract that made it, not just to EOAs.
contract Actor {
    FileStamp public fs;

    constructor(FileStamp _fs) {
        fs = _fs;
    }

    function doCommit(bytes32 hash, bytes32 salt) external {
        fs.commit(fs.commitmentFor(hash, address(this), salt));
    }

    function doReveal(bytes32 hash, bytes32 salt) external {
        fs.reveal(hash, salt);
    }
}

/// @title FileStamp edge cases
/// @notice Adversarial and boundary coverage beyond the main suite. Security is
///         the priority, so these focus on the commit-reveal seams: commit does
///         not reserve or stamp, the reveal binds the exact (hash, committer,
///         salt), the recorded time is always the commit time, and the sentinels
///         behave at their boundaries.
contract FileStampEdgeCasesTest is Test {
    FileStamp internal fs;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    uint256 internal minAge;

    function setUp() public {
        fs = new FileStamp();
        minAge = fs.MIN_COMMIT_AGE();
        vm.warp(1_700_000_000);
    }

    function _commit(address who, bytes32 hash, bytes32 salt) internal {
        vm.prank(who);
        fs.commit(fs.commitmentFor(hash, who, salt));
    }

    function _stamp(address who, bytes32 hash, bytes32 salt) internal returns (uint96 committedAt) {
        committedAt = uint96(block.timestamp);
        _commit(who, hash, salt);
        vm.warp(block.timestamp + minAge);
        vm.prank(who);
        fs.reveal(hash, salt);
    }

    // ─── The constant ─────────────────────────────────────────────

    function test_min_commit_age_is_one_minute() public view {
        assertEq(fs.MIN_COMMIT_AGE(), 60);
    }

    // ─── Commit does not create or reserve a stamp ────────────────

    // The single most important seam: a commit alone must leave the hash
    // unstamped. The record only exists after a reveal.
    function test_commit_alone_does_not_stamp() public {
        bytes32 hash = keccak256("secret");
        _commit(alice, hash, keccak256("s"));

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, address(0));
        assertEq(ts, 0);
    }

    // A commit is stored under the commitment key, not the hash. Even after
    // maturity, before reveal, the hash reads empty.
    function test_commit_does_not_populate_hash_slot_even_after_maturity() public {
        bytes32 hash = keccak256("secret");
        _commit(alice, hash, keccak256("s"));
        vm.warp(block.timestamp + minAge + 1 days);

        (address creator,) = fs.verify(hash);
        assertEq(creator, address(0));
    }

    // A commit does not reserve the hash against other committers. Bob can still
    // stage his own competing commitment for the same hash.
    function test_commit_does_not_reserve_hash_against_others() public {
        bytes32 hash = keccak256("contested");
        _commit(alice, hash, keccak256("a"));

        // Bob's commitment is a different blob (his address is bound in), so his
        // commit succeeds; nothing reverts.
        _commit(bob, hash, keccak256("b"));

        // Still unstamped until someone reveals.
        (address creator,) = fs.verify(hash);
        assertEq(creator, address(0));
    }

    // The commitments getter reflects the stored commitment.
    function test_commitments_getter_reflects_state() public {
        bytes32 hash = keccak256("x");
        bytes32 salt = keccak256("s");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        (bool existsBefore, uint96 tsBefore) = fs.commitments(c);
        assertFalse(existsBefore);
        assertEq(tsBefore, 0);

        _commit(alice, hash, salt);

        (bool existsAfter, uint96 tsAfter) = fs.commitments(c);
        assertTrue(existsAfter);
        assertEq(tsAfter, 1_700_000_000);
    }

    // ─── The same commitment blob cannot be committed twice ───────

    function test_same_blob_second_commit_reverts_even_from_other_sender() public {
        bytes32 c = fs.commitmentFor(keccak256("h"), alice, keccak256("s"));

        vm.prank(bob);
        fs.commit(c);

        // Carol tries to re-commit the identical blob; the write-once commit
        // guard rejects it regardless of who sends it.
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyCommitted.selector, c));
        fs.commit(c);
    }

    // ─── Reveal binds the exact (hash, committer, salt) ───────────

    function test_reveal_with_wrong_hash_reverts() public {
        bytes32 committed = keccak256("real");
        bytes32 other = keccak256("other");
        bytes32 salt = keccak256("s");
        _commit(alice, committed, salt);

        vm.warp(block.timestamp + minAge);
        bytes32 expected = fs.commitmentFor(other, alice, salt);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, expected));
        fs.reveal(other, salt);
    }

    function test_reveal_from_non_committer_reverts() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");
        _commit(alice, hash, salt);
        vm.warp(block.timestamp + minAge);

        bytes32 bobCommitment = fs.commitmentFor(hash, bob, salt);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, bobCommitment));
        fs.reveal(hash, salt);
    }

    // A contract's commitment can only be revealed by that same contract.
    function test_contract_cannot_reveal_another_contracts_commitment() public {
        Actor a = new Actor(fs);
        Actor b = new Actor(fs);
        bytes32 hash = keccak256("from-a");
        bytes32 salt = keccak256("s");

        a.doCommit(hash, salt);
        vm.warp(block.timestamp + minAge);

        // b's reveal derives commitmentFor(hash, b, salt), which was never made.
        vm.expectRevert(
            abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, fs.commitmentFor(hash, address(b), salt))
        );
        b.doReveal(hash, salt);

        // a reveals its own and is recorded.
        a.doReveal(hash, salt);
        (address creator,) = fs.verify(hash);
        assertEq(creator, address(a));
    }

    // ─── Recorded time is always the commit time ──────────────────

    // The heart of the "which tx is the proof" question: the stored timestamp is
    // the commit block's time, no matter how much later the reveal lands.
    function test_recorded_time_is_commit_block_regardless_of_reveal_delay() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");

        uint256 commitTime = block.timestamp;
        _commit(alice, hash, salt);

        uint256 revealTime = commitTime + 42 days;
        vm.warp(revealTime);
        vm.prank(alice);
        fs.reveal(hash, salt);

        (, uint96 ts) = fs.verify(hash);
        assertEq(ts, uint96(commitTime));
        assertTrue(uint256(ts) < revealTime);
    }

    // ─── No expiry: a commitment stays valid forever ──────────────

    function test_commitment_never_expires() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");

        uint256 commitTime = block.timestamp;
        _commit(alice, hash, salt);

        vm.warp(commitTime + 3650 days); // ten years later
        vm.prank(alice);
        fs.reveal(hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, alice);
        assertEq(ts, uint96(commitTime));
    }

    // ─── Double reveal ────────────────────────────────────────────

    // The commitment is not consumed by a reveal, but the stamp guard still
    // blocks a second reveal of the same hash.
    function test_second_reveal_by_same_committer_reverts_already_stamped() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");
        _stamp(alice, hash, salt);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, salt);
    }

    // ─── Salt and hash independence ───────────────────────────────

    // One salt reused across two different hashes yields two independent stamps.
    function test_same_salt_different_hashes_are_independent() public {
        bytes32 salt = keccak256("shared-salt");
        bytes32 h1 = keccak256("one");
        bytes32 h2 = keccak256("two");

        _commit(alice, h1, salt);
        _commit(alice, h2, salt);
        vm.warp(block.timestamp + minAge);
        vm.startPrank(alice);
        fs.reveal(h1, salt);
        fs.reveal(h2, salt);
        vm.stopPrank();

        (address c1,) = fs.verify(h1);
        (address c2,) = fs.verify(h2);
        assertEq(c1, alice);
        assertEq(c2, alice);
    }

    // Same hash and same salt from two committers are distinct commitments
    // (address-bound); both commits succeed and the first to reveal wins.
    function test_same_hash_and_salt_two_committers_first_reveal_wins() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");

        // Distinct commitment blobs despite identical (hash, salt).
        assertTrue(fs.commitmentFor(hash, alice, salt) != fs.commitmentFor(hash, bob, salt));

        _commit(alice, hash, salt);
        _commit(bob, hash, salt);
        vm.warp(block.timestamp + minAge);

        vm.prank(bob);
        fs.reveal(hash, salt);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, salt);

        (address creator,) = fs.verify(hash);
        assertEq(creator, bob);
    }

    // One committer stages two commitments for the same hash (different salts);
    // the first reveal wins and fixes the record.
    function test_two_commitments_same_hash_same_user_first_reveal_fixes_record() public {
        bytes32 hash = keccak256("h");
        bytes32 saltA = keccak256("a");
        bytes32 saltB = keccak256("b");

        _commit(alice, hash, saltA);
        _commit(alice, hash, saltB);
        vm.warp(block.timestamp + minAge);

        vm.prank(alice);
        fs.reveal(hash, saltA);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, saltB);

        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    // ─── commitmentFor purity ─────────────────────────────────────

    function test_commitmentFor_is_deterministic_and_distinct() public view {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");

        // Deterministic
        assertEq(fs.commitmentFor(hash, alice, salt), fs.commitmentFor(hash, alice, salt));
        // Distinct in each argument
        assertTrue(fs.commitmentFor(hash, alice, salt) != fs.commitmentFor(keccak256("h2"), alice, salt));
        assertTrue(fs.commitmentFor(hash, alice, salt) != fs.commitmentFor(hash, bob, salt));
        assertTrue(fs.commitmentFor(hash, alice, salt) != fs.commitmentFor(hash, alice, keccak256("s2")));
    }

    // ─── Boundary: commit at block.timestamp == 0 ─────────────────

    // The commitment's existence is guarded by an explicit bool, so a commit made
    // when block.timestamp is 0 (genesis; unreachable on mainnet) still reveals.
    // Its stored commit time is 0 and the maturity window degenerates.
    function test_commit_at_timestamp_zero_still_reveals() public {
        bytes32 hash = keccak256("genesis");
        bytes32 salt = keccak256("s");

        vm.warp(0);
        _commit(alice, hash, salt);

        vm.warp(minAge); // reach maturity (0 + 60)
        vm.prank(alice);
        fs.reveal(hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, alice);
        assertEq(ts, 0);
    }

    // ─── Boundary: address(0) creator (DF-4) ──────────────────────

    // Documented edge: a stamp whose creator is address(0) reads as unstamped and
    // stays overwritable. Unreachable for real transactions (msg.sender is never
    // zero); reachable only via a prank.
    function test_zero_address_creator_leaves_hash_overwritable() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");

        vm.prank(address(0));
        fs.commit(fs.commitmentFor(hash, address(0), salt));
        vm.warp(block.timestamp + minAge);
        vm.prank(address(0));
        fs.reveal(hash, salt);

        (address c0,) = fs.verify(hash);
        assertEq(c0, address(0)); // indistinguishable from never stamped

        // A real user can then claim it.
        _stamp(alice, hash, keccak256("a2"));
        (address c1,) = fs.verify(hash);
        assertEq(c1, alice);
    }

    // ─── Boundary: reveal one second past maturity ────────────────

    function test_reveal_one_second_after_maturity_succeeds() public {
        bytes32 hash = keccak256("h");
        bytes32 salt = keccak256("s");
        _commit(alice, hash, salt);

        vm.warp(block.timestamp + minAge + 1);
        vm.prank(alice);
        fs.reveal(hash, salt);

        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    // ─── ETH rejection on commitmentFor path is n/a; check no fallback ─

    function test_unknown_selector_reverts_no_fallback() public {
        (bool ok,) = address(fs).call(abi.encodeWithSelector(bytes4(0xdeadbeef)));
        assertFalse(ok);
    }

    // ─── Fuzz: commit alone never stamps, for any inputs ──────────

    function testFuzz_commit_alone_never_stamps(bytes32 hash, bytes32 salt, address who) public {
        vm.assume(who != address(0));
        vm.assume(uint160(who) > 0x10);

        vm.prank(who);
        fs.commit(fs.commitmentFor(hash, who, salt));

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, address(0));
        assertEq(ts, 0);
    }

    // ─── Fuzz: only the exact committer can reveal ────────────────

    function testFuzz_only_committer_can_reveal(bytes32 hash, bytes32 salt, address committer, address other) public {
        vm.assume(committer != address(0) && other != address(0));
        vm.assume(uint160(committer) > 0x10 && uint160(other) > 0x10);
        vm.assume(committer != other);

        _commit(committer, hash, salt);
        vm.warp(block.timestamp + minAge);

        bytes32 otherCommitment = fs.commitmentFor(hash, other, salt);
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, otherCommitment));
        fs.reveal(hash, salt);

        // The real committer still succeeds and is recorded.
        vm.prank(committer);
        fs.reveal(hash, salt);
        (address creator,) = fs.verify(hash);
        assertEq(creator, committer);
    }

    // ─── Fuzz: reveal timestamp is always the commit time ─────────

    function testFuzz_recorded_time_is_commit_time(bytes32 hash, bytes32 salt, uint64 commitAt, uint64 delay) public {
        commitAt = uint64(bound(commitAt, 1, type(uint64).max - minAge - 1));
        uint256 revealAt = uint256(commitAt) + minAge + bound(delay, 0, 3650 days);

        vm.warp(commitAt);
        _commit(alice, hash, salt);

        vm.warp(revealAt);
        vm.prank(alice);
        fs.reveal(hash, salt);

        (, uint96 ts) = fs.verify(hash);
        assertEq(ts, uint96(commitAt));
    }

    // ─── Fuzz: distinct committers never share a commitment ───────

    function testFuzz_commitment_distinct_per_committer(bytes32 hash, bytes32 salt, address a, address b) public view {
        vm.assume(a != b);
        assertTrue(fs.commitmentFor(hash, a, salt) != fs.commitmentFor(hash, b, salt));
    }
}
