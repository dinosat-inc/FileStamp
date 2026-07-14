// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../src/FileStamp.sol";

/// @dev Helper used to test contract-as-caller (factory pattern). It runs the
///      full commit-reveal on its own behalf, so the recorded creator is the
///      factory address.
contract StampingFactory {
    FileStamp public fs;

    constructor(FileStamp _fs) {
        fs = _fs;
    }

    function commitFor(bytes32 hash, bytes32 salt) external {
        fs.commit(fs.commitmentFor(hash, address(this), salt));
    }

    function revealFor(bytes32 hash, bytes32 salt) external {
        fs.reveal(hash, salt);
    }
}

contract FileStampTest is Test {
    FileStamp internal fs;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal minAge;

    function setUp() public {
        fs = new FileStamp();
        minAge = fs.MIN_COMMIT_AGE();
        // Start at a realistic mainnet-era timestamp so nothing lives at t=0.
        vm.warp(1_700_000_000);
    }

    // Full happy-path commit-reveal for `actor`. Commits at the current time,
    // then warps exactly minAge forward and reveals.
    function _stamp(address actor, bytes32 hash, bytes32 salt) internal returns (uint96 commitTime) {
        commitTime = uint96(block.timestamp);
        vm.prank(actor);
        fs.commit(fs.commitmentFor(hash, actor, salt));

        vm.warp(block.timestamp + minAge);
        vm.prank(actor);
        fs.reveal(hash, salt);
    }

    // ─── Happy path ───────────────────────────────────────────────

    function test_commit_reveal_records_creator_and_commit_time() public {
        bytes32 hash = keccak256("my-logo.svg");
        bytes32 salt = keccak256("salt");

        uint96 committedAt = _stamp(alice, hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, alice);
        // Records the COMMIT time, not the (later) reveal time.
        assertEq(ts, committedAt);
        assertEq(ts, 1_700_000_000);
    }

    function test_recorded_time_is_commit_time_not_reveal_time() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");

        uint256 commitTime = block.timestamp;
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));

        // Reveal much later than the maturity minimum.
        vm.warp(commitTime + 5 days);
        vm.prank(alice);
        fs.reveal(hash, salt);

        (, uint96 ts) = fs.verify(hash);
        assertEq(ts, uint96(commitTime));
    }

    function test_commit_emits_event() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        vm.expectEmit(true, true, false, true);
        emit FileStamp.Committed(c, alice, uint96(block.timestamp));
        vm.prank(alice);
        fs.commit(c);
    }

    function test_reveal_emits_stamped_with_commit_time() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");

        uint96 committedAt = uint96(block.timestamp);
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));

        vm.warp(block.timestamp + minAge);
        vm.expectEmit(true, true, false, true);
        emit FileStamp.Stamped(hash, alice, committedAt);
        vm.prank(alice);
        fs.reveal(hash, salt);
    }

    function test_verify_returns_zero_for_unstamped() public view {
        (address creator, uint96 ts) = fs.verify(keccak256("unknown"));
        assertEq(creator, address(0));
        assertEq(ts, 0);
    }

    function test_commitmentFor_matches_manual_encoding() public view {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        assertEq(fs.commitmentFor(hash, alice, salt), keccak256(abi.encode(hash, alice, salt)));
    }

    function test_public_mapping_matches_verify() public {
        bytes32 hash = keccak256("logo");
        _stamp(alice, hash, keccak256("s"));

        (address mCreator, uint96 mTs) = fs.stamps(hash);
        (address vCreator, uint96 vTs) = fs.verify(hash);
        assertEq(mCreator, vCreator);
        assertEq(mTs, vTs);
    }

    // ─── Maturity window ──────────────────────────────────────────

    function test_reveal_before_maturity_reverts() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        vm.prank(alice);
        fs.commit(c);

        // One second short of maturity.
        vm.warp(block.timestamp + minAge - 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.CommitmentNotMature.selector, c));
        fs.reveal(hash, salt);
    }

    function test_reveal_at_exact_maturity_boundary_succeeds() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");

        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));

        vm.warp(block.timestamp + minAge); // exactly mature
        vm.prank(alice);
        fs.reveal(hash, salt);

        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    function test_reveal_in_same_block_as_commit_reverts() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        vm.startPrank(alice);
        fs.commit(c);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.CommitmentNotMature.selector, c));
        fs.reveal(hash, salt);
        vm.stopPrank();
    }

    // ─── Unknown / mismatched commitments ─────────────────────────

    function test_reveal_without_commit_reverts() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        vm.warp(block.timestamp + minAge);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, c));
        fs.reveal(hash, salt);
    }

    function test_reveal_with_wrong_salt_reverts() public {
        bytes32 hash = keccak256("logo");
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, keccak256("right")));

        vm.warp(block.timestamp + minAge);
        bytes32 wrong = fs.commitmentFor(hash, alice, keccak256("wrong"));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, wrong));
        fs.reveal(hash, keccak256("wrong"));
    }

    function test_commit_twice_reverts() public {
        bytes32 c = fs.commitmentFor(keccak256("logo"), alice, keccak256("s"));
        vm.prank(alice);
        fs.commit(c);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyCommitted.selector, c));
        fs.commit(c);
    }

    // ─── Front-running resistance (the reason this contract exists) ─

    // A mempool observer sees only the blinded commitment. Copying it and
    // committing first is useless: the commitment is bound to Alice's address,
    // so only Alice can reveal it. Alice still gets the stamp.
    function test_attacker_cannot_reveal_a_copied_commitment() public {
        bytes32 hash = keccak256("alice-secret.svg");
        bytes32 salt = keccak256("alice-salt");
        bytes32 c = fs.commitmentFor(hash, alice, salt);

        // Bob copies the commitment blob from the mempool and front-runs the commit.
        vm.prank(bob);
        fs.commit(c);

        vm.warp(block.timestamp + minAge);

        // Bob cannot reveal it: his reveal derives commitmentFor(hash, bob, salt).
        bytes32 bobCommitment = fs.commitmentFor(hash, bob, salt);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, bobCommitment));
        fs.reveal(hash, salt);

        // Alice reveals against the same stored commitment and wins.
        vm.prank(alice);
        fs.reveal(hash, salt);
        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    // The classic reveal front-run: Bob watches Alice's reveal, learns (hash,
    // salt), and tries to steal it. He has no matured commitment of his own, so
    // he cannot: reusing Alice's (hash, salt) derives a commitment he never made.
    function test_attacker_cannot_reuse_revealed_hash_and_salt() public {
        bytes32 hash = keccak256("alice-secret.svg");
        bytes32 salt = keccak256("alice-salt");

        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));
        vm.warp(block.timestamp + minAge);

        // Bob tries to front-run Alice's reveal with the very same arguments.
        bytes32 bobCommitment = fs.commitmentFor(hash, bob, salt);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, bobCommitment));
        fs.reveal(hash, salt);
    }

    // Even if Bob commits his own (hash, bob, salt) the instant he sees Alice's
    // reveal, his commitment is not mature. Alice's reveal lands first and locks
    // the hash; Bob's later reveal reverts AlreadyStamped.
    function test_fresh_commitment_cannot_beat_a_matured_reveal() public {
        bytes32 hash = keccak256("alice-secret.svg");
        bytes32 aliceSalt = keccak256("alice-salt");
        bytes32 bobSalt = keccak256("bob-salt");

        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, aliceSalt));
        vm.warp(block.timestamp + minAge);

        // Bob sees the hash and commits his own claim in the same block.
        vm.prank(bob);
        fs.commit(fs.commitmentFor(hash, bob, bobSalt));

        // Alice's matured reveal lands first.
        vm.prank(alice);
        fs.reveal(hash, aliceSalt);

        // Bob's commitment matures a minute later, but the hash is already taken.
        vm.warp(block.timestamp + minAge);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, bobSalt);

        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    // ─── First reveal wins / immutability ─────────────────────────

    function test_second_reveal_of_same_hash_reverts() public {
        bytes32 hash = keccak256("contested");
        bytes32 aliceSalt = keccak256("a");
        bytes32 bobSalt = keccak256("b");

        // Both commit early.
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, aliceSalt));
        vm.prank(bob);
        fs.commit(fs.commitmentFor(hash, bob, bobSalt));

        vm.warp(block.timestamp + minAge);

        vm.prank(alice);
        fs.reveal(hash, aliceSalt);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, bobSalt);

        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    function test_stamp_cannot_be_overwritten_later() public {
        bytes32 hash = keccak256("logo");
        _stamp(alice, hash, keccak256("a"));

        // Bob commits and matures a year later, still cannot overwrite.
        vm.prank(bob);
        fs.commit(fs.commitmentFor(hash, bob, keccak256("b")));
        vm.warp(block.timestamp + 365 days);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, keccak256("b"));

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, alice);
        assertEq(ts, 1_700_000_000);
    }

    // ─── Independence ─────────────────────────────────────────────

    function test_different_hashes_are_independent() public {
        bytes32 h1 = keccak256("logo-v1");
        bytes32 h2 = keccak256("logo-v2");
        _stamp(alice, h1, keccak256("s1"));
        _stamp(bob, h2, keccak256("s2"));

        (address c1,) = fs.verify(h1);
        (address c2,) = fs.verify(h2);
        assertEq(c1, alice);
        assertEq(c2, bob);
    }

    function test_same_creator_multiple_hashes() public {
        bytes32 h1 = keccak256("logo");
        bytes32 h2 = keccak256("banner");
        _stamp(alice, h1, keccak256("s1"));
        _stamp(alice, h2, keccak256("s2"));

        (address c1,) = fs.verify(h1);
        (address c2,) = fs.verify(h2);
        assertEq(c1, alice);
        assertEq(c2, alice);
    }

    // ─── Boundary hashes and salts ────────────────────────────────

    function test_zero_hash_can_be_stamped() public {
        _stamp(alice, bytes32(0), keccak256("s"));
        (address creator,) = fs.verify(bytes32(0));
        assertEq(creator, alice);
    }

    function test_max_hash_can_be_stamped() public {
        bytes32 maxHash = bytes32(type(uint256).max);
        _stamp(alice, maxHash, keccak256("s"));
        (address creator,) = fs.verify(maxHash);
        assertEq(creator, alice);
    }

    function test_zero_salt_works() public {
        bytes32 hash = keccak256("logo");
        _stamp(alice, hash, bytes32(0));
        (address creator,) = fs.verify(hash);
        assertEq(creator, alice);
    }

    // ─── Timestamp (uint96 storage) ───────────────────────────────

    function test_commit_time_at_uint96_max_boundary() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        uint256 boundary = uint256(type(uint96).max);

        vm.warp(boundary);
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));

        vm.warp(boundary + minAge);
        vm.prank(alice);
        fs.reveal(hash, salt);

        (, uint96 ts) = fs.verify(hash);
        assertEq(uint256(ts), boundary);
    }

    // A commit above 2^96-1 truncates its stored time to 0. The record still
    // locks (creator guard), only reachable around year 2.5 trillion CE.
    function test_commit_time_above_uint96_truncates_but_locks() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        uint256 huge = uint256(type(uint96).max) + 1;

        vm.warp(huge);
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));

        // Stored commit time truncated to 0, so the maturity window collapses.
        vm.prank(alice);
        fs.reveal(hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, alice);
        assertEq(ts, 0);

        // Still immutable: guard is creator, not timestamp.
        vm.prank(bob);
        fs.commit(fs.commitmentFor(hash, bob, keccak256("b")));
        vm.warp(huge + minAge);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, keccak256("b"));
    }

    // ─── Contract as caller ───────────────────────────────────────

    function test_contract_as_caller_records_contract_address() public {
        StampingFactory factory = new StampingFactory(fs);
        bytes32 hash = keccak256("from-factory");
        bytes32 salt = keccak256("s");

        uint96 committedAt = uint96(block.timestamp);
        factory.commitFor(hash, salt);
        vm.warp(block.timestamp + minAge);
        factory.revealFor(hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, address(factory));
        assertEq(ts, committedAt);
    }

    // ─── ETH rejection (no payable surface) ───────────────────────

    function test_contract_rejects_plain_ETH_transfer() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool sent,) = address(fs).call{value: 1 ether}("");
        assertFalse(sent);
        assertEq(address(fs).balance, 0);
    }

    function test_commit_is_not_payable() public {
        bytes32 c = fs.commitmentFor(keccak256("logo"), alice, keccak256("s"));
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool sent,) = address(fs).call{value: 1 ether}(abi.encodeWithSelector(FileStamp.commit.selector, c));
        assertFalse(sent);
    }

    function test_reveal_is_not_payable() public {
        bytes32 hash = keccak256("logo");
        bytes32 salt = keccak256("s");
        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));
        vm.warp(block.timestamp + minAge);

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool sent,) = address(fs).call{value: 1 ether}(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assertFalse(sent);

        (address creator,) = fs.verify(hash);
        assertEq(creator, address(0));
    }

    // ─── Fuzz ─────────────────────────────────────────────────────

    function testFuzz_commit_reveal_records_committer_and_commit_time(
        bytes32 hash,
        bytes32 salt,
        address actor,
        uint64 commitAt,
        uint64 extraWait
    ) public {
        vm.assume(actor != address(0));
        vm.assume(uint160(actor) > 0x10);
        commitAt = uint64(bound(commitAt, 1, type(uint64).max - minAge - 1));

        vm.warp(commitAt);
        vm.prank(actor);
        fs.commit(fs.commitmentFor(hash, actor, salt));

        vm.warp(uint256(commitAt) + minAge + bound(extraWait, 0, 3650 days));
        vm.prank(actor);
        fs.reveal(hash, salt);

        (address creator, uint96 ts) = fs.verify(hash);
        assertEq(creator, actor);
        assertEq(ts, uint96(commitAt));
    }

    function testFuzz_first_revealer_wins(bytes32 hash, address first, address second) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(uint160(first) > 0x10 && uint160(second) > 0x10);
        vm.assume(first != second);

        bytes32 s1 = keccak256("first");
        bytes32 s2 = keccak256("second");

        vm.prank(first);
        fs.commit(fs.commitmentFor(hash, first, s1));
        vm.prank(second);
        fs.commit(fs.commitmentFor(hash, second, s2));

        vm.warp(block.timestamp + minAge);
        vm.prank(first);
        fs.reveal(hash, s1);

        vm.prank(second);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash));
        fs.reveal(hash, s2);

        (address creator,) = fs.verify(hash);
        assertEq(creator, first);
    }

    // No matter the salt an attacker guesses, they cannot reveal a commitment
    // bound to another address.
    function testFuzz_attacker_cannot_reveal_victims_commitment(bytes32 hash, bytes32 salt, address attacker) public {
        vm.assume(attacker != address(0) && attacker != alice);
        vm.assume(uint160(attacker) > 0x10);

        vm.prank(alice);
        fs.commit(fs.commitmentFor(hash, alice, salt));
        vm.warp(block.timestamp + minAge);

        bytes32 attackerCommitment = fs.commitmentFor(hash, attacker, salt);
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, attackerCommitment));
        fs.reveal(hash, salt);
    }
}
