// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- exact revert payloads, guard precedence, liveness (RP)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampRevertReasonSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampRevertReasonSymbolicTest --match-test "test_check_"
/// @dev reveal checks three guards in order: existence, then maturity, then
///      already-stamped. These proofs pin the exact selector and argument of every
///      revert and the precedence between the guards. Halmos models keccak256
///      injectively, so equal digests imply equal payloads.
contract FileStampRevertReasonSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  CFG-1: MIN_COMMIT_AGE is pinned at 60
    // ════════════════════════════════════════════════

    /// @notice Guards the suite against drift in the maturity constant.
    function test_check_min_commit_age_pinned() public view {
        assert(target.MIN_COMMIT_AGE() == 60);
    }

    // ════════════════════════════════════════════════
    //  REV-4: duplicate commit reverts exactly AlreadyCommitted(commitment)
    // ════════════════════════════════════════════════

    /// @notice Proves REV-4: a second commit of the same value reverts with exactly
    ///         AlreadyCommitted(commitment).
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_duplicate_commit_exact_revert(bytes32 commitment, address actor, uint256 t) public {
        vm.assume(actor != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        vm.warp(t);
        vm.prank(actor);
        target.commit(commitment);

        vm.prank(actor);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.commit.selector, commitment));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.AlreadyCommitted.selector, commitment)));
    }

    // ════════════════════════════════════════════════
    //  REV-3: reveal with no commitment reverts exactly UnknownCommitment
    // ════════════════════════════════════════════════

    /// @notice Proves REV-3: revealing a (hash, salt) the caller never committed
    ///         reverts with exactly UnknownCommitment(commitmentFor(hash, caller, salt)).
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_unknown_commitment_exact_revert(bytes32 hash, address caller, bytes32 salt, uint256 t) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        bytes32 commitment = target.commitmentFor(hash, caller, salt);
        vm.warp(t);
        vm.prank(caller);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, commitment)));
    }

    // ════════════════════════════════════════════════
    //  REV-2: premature reveal reverts exactly CommitmentNotMature
    // ════════════════════════════════════════════════

    /// @notice Proves REV-2: a reveal before maturity reverts with exactly
    ///         CommitmentNotMature(commitment).
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_not_mature_exact_revert(bytes32 hash, address caller, bytes32 salt, uint256 t, uint256 tEarly)
        public
    {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);
        vm.assume(tEarly >= t && tEarly < t + MIN_AGE);

        bytes32 commitment = target.commitmentFor(hash, caller, salt);
        vm.warp(t);
        vm.prank(caller);
        target.commit(commitment);

        vm.warp(tEarly);
        vm.prank(caller);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.CommitmentNotMature.selector, commitment)));
    }

    // ════════════════════════════════════════════════
    //  REV-1: second reveal reverts exactly AlreadyStamped(hash)
    // ════════════════════════════════════════════════

    /// @notice Proves REV-1: a second matured reveal reverts with exactly
    ///         AlreadyStamped(hash).
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_already_stamped_exact_revert(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 t
    ) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(s1 != s2);
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(first);
        target.commit(target.commitmentFor(hash, first, s1));
        vm.prank(second);
        target.commit(target.commitmentFor(hash, second, s2));

        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        vm.prank(second);
        (bool ok, bytes memory ret) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, s2));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash)));
    }

    // ════════════════════════════════════════════════
    //  LIVE-1: first matured reveal on a fresh hash always succeeds
    // ════════════════════════════════════════════════

    /// @notice Proves LIVE-1: a matured commitment on a fresh hash reveals without
    ///         reverting and records the caller.
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_first_reveal_is_live(bytes32 hash, address caller, bytes32 salt, uint256 t) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(caller);
        target.commit(target.commitmentFor(hash, caller, salt));
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        (bool ok,) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(ok);
    }

    // ════════════════════════════════════════════════
    //  RP-1: existence is checked before maturity
    // ════════════════════════════════════════════════

    /// @notice Proves RP-1: with no commitment, a reveal at a time that WOULD be
    ///         immature still reverts UnknownCommitment, not CommitmentNotMature.
    ///         Existence dominates maturity.
    /// @dev Technique: T16 stateful, low-level call
    /// @dev Classification: DIRECT
    function test_check_precedence_existence_before_maturity(bytes32 hash, address caller, bytes32 salt, uint256 tEarly)
        public
    {
        vm.assume(caller != address(0));
        // A time inside the would-be maturity window of a zero-time commitment.
        vm.assume(tEarly >= 1 && tEarly < MIN_AGE);

        bytes32 commitment = target.commitmentFor(hash, caller, salt);
        vm.warp(tEarly);
        vm.prank(caller);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, commitment)));
    }

    // ════════════════════════════════════════════════
    //  RP-2: maturity is checked before already-stamped
    // ════════════════════════════════════════════════

    /// @notice Proves RP-2: when a caller's own commitment exists but is immature and
    ///         the hash is already stamped by someone else, the revert is
    ///         CommitmentNotMature, not AlreadyStamped. Maturity dominates stamped.
    /// @dev Technique: T16 stateful, low-level call (sequence)
    /// @dev Classification: DIRECT
    function test_check_precedence_maturity_before_stamped(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 t
    ) public {
        vm.assume(first != address(0) && second != address(0));
        vm.assume(s1 != s2);
        vm.assume(t >= 1 && t <= U96_MAX - 2 * MIN_AGE);

        // first stamps the hash
        vm.warp(t);
        vm.prank(first);
        target.commit(target.commitmentFor(hash, first, s1));
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        // second commits fresh (immature) at the same block, then reveals
        bytes32 c2 = target.commitmentFor(hash, second, s2);
        vm.prank(second);
        target.commit(c2);
        vm.prank(second);
        (bool ok, bytes memory ret) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, s2));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.CommitmentNotMature.selector, c2)));
    }

    // ════════════════════════════════════════════════
    //  RP-3: existence is checked before already-stamped
    // ════════════════════════════════════════════════

    /// @notice Proves RP-3: an attacker with no commitment revealing an already-
    ///         stamped hash reverts UnknownCommitment, not AlreadyStamped. Existence
    ///         dominates stamped.
    /// @dev Technique: T16 stateful, low-level call (sequence)
    /// @dev Classification: DIRECT
    function test_check_precedence_existence_before_stamped(
        bytes32 hash,
        address first,
        address attacker,
        bytes32 s1,
        bytes32 aSalt,
        uint256 t
    ) public {
        vm.assume(first != address(0) && attacker != address(0));
        vm.assume(first != attacker);
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(first);
        target.commit(target.commitmentFor(hash, first, s1));
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);

        bytes32 attackerCommitment = target.commitmentFor(hash, attacker, aSalt);
        vm.prank(attacker);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, aSalt));
        assert(!ok);
        assert(
            keccak256(ret)
                == keccak256(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, attackerCommitment))
        );
    }

    // ════════════════════════════════════════════════
    //  CM-7 / RV-9: commit and reveal are not payable
    // ════════════════════════════════════════════════

    /// @notice Proves commit rejects ETH: a call carrying value reverts.
    /// @dev Technique: T16 low-level call with value
    /// @dev Classification: DIRECT
    function test_check_commit_not_payable(bytes32 commitment) public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(target).call{value: 1}(abi.encodeWithSelector(FileStamp.commit.selector, commitment));
        assert(!ok);
    }

    /// @notice Proves reveal rejects ETH: a call carrying value reverts.
    /// @dev Technique: T16 low-level call with value
    /// @dev Classification: DIRECT
    function test_check_reveal_not_payable(bytes32 hash, bytes32 salt) public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(target).call{value: 1}(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(!ok);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_unknown_commitment_exact_revert(bytes32 hash, address caller, bytes32 salt, uint256 rawT)
        public
    {
        if (caller == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX);
        bytes32 commitment = target.commitmentFor(hash, caller, salt);
        vm.warp(t);
        vm.prank(caller);
        (bool ok, bytes memory ret) =
            address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.UnknownCommitment.selector, commitment)));
    }

    function test_fuzz_already_stamped_exact_revert(
        bytes32 hash,
        address first,
        address second,
        bytes32 s1,
        bytes32 s2,
        uint256 rawT
    ) public {
        if (first == address(0) || second == address(0) || s1 == s2) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        vm.warp(t);
        vm.prank(first);
        target.commit(target.commitmentFor(hash, first, s1));
        vm.prank(second);
        target.commit(target.commitmentFor(hash, second, s2));
        vm.warp(t + MIN_AGE);
        vm.prank(first);
        target.reveal(hash, s1);
        vm.prank(second);
        (bool ok, bytes memory ret) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, s2));
        assert(!ok);
        assert(keccak256(ret) == keccak256(abi.encodeWithSelector(FileStamp.AlreadyStamped.selector, hash)));
    }
}
