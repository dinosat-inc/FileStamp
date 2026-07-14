// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- front-running resistance (MEV)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampFrontrunSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampFrontrunSymbolicTest --match-test "test_check_"
/// @dev The properties the commit-reveal design exists to guarantee: a mempool
///      observer cannot claim a hash they see. They rest on the committer address
///      being bound into the commitment (proven in FileStampCommitmentLemmas).
contract FileStampFrontrunSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  MEV-1: an observer cannot front-run the reveal
    // ════════════════════════════════════════════════

    /// @notice Proves MEV-1: after the victim commits and matures, an attacker who
    ///         reuses the observed (hash, salt) cannot claim the hash. The attacker's
    ///         reveal derives a commitment it never made, so it reverts and no stamp
    ///         is written; the hash stays free for the victim.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_observer_cannot_frontrun_reveal(
        bytes32 hash,
        bytes32 salt,
        address victim,
        address attacker,
        uint256 t
    ) public {
        vm.assume(victim != address(0) && attacker != address(0));
        vm.assume(victim != attacker);
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        vm.warp(t);
        vm.prank(victim);
        target.commit(target.commitmentFor(hash, victim, salt));
        vm.warp(t + MIN_AGE);

        vm.prank(attacker);
        try target.reveal(hash, salt) {
            assert(false); // attacker has no matching commitment
        } catch {}

        (address creator,) = target.verify(hash);
        assert(creator == address(0)); // still free
    }

    // ════════════════════════════════════════════════
    //  MEV-2: copying the commitment blob is useless and harmless
    // ════════════════════════════════════════════════

    /// @notice Proves MEV-2: an attacker who copies the victim's blinded commitment
    ///         and commits it first cannot reveal it (it is bound to the victim). The
    ///         victim reveals against the same stored commitment and wins; the
    ///         recorded time is the commit block time.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_copied_commitment_is_useless(
        bytes32 hash,
        bytes32 salt,
        address victim,
        address attacker,
        uint256 t
    ) public {
        vm.assume(victim != address(0) && attacker != address(0));
        vm.assume(victim != attacker);
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        bytes32 blob = target.commitmentFor(hash, victim, salt);
        vm.warp(t);
        vm.prank(attacker);
        target.commit(blob); // attacker front-runs the commit with the copied blob

        vm.warp(t + MIN_AGE);
        vm.prank(attacker);
        try target.reveal(hash, salt) {
            assert(false); // attacker derives commitmentFor(hash, attacker, salt) != blob
        } catch {}

        vm.prank(victim);
        target.reveal(hash, salt);
        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == victim);
        assert(ts == uint96(t));
    }

    // ════════════════════════════════════════════════
    //  MEV-3: a fresh commitment cannot beat a matured reveal
    // ════════════════════════════════════════════════

    /// @notice Proves MEV-3: an attacker who commits their own claim the instant they
    ///         see the victim's reveal cannot win. Their commitment is not mature; the
    ///         victim's matured reveal lands first and locks the hash, so the
    ///         attacker's later reveal reverts.
    /// @dev Technique: T16 stateful symbolic interaction (sequence)
    /// @dev Classification: DIRECT
    function test_check_fresh_commitment_cannot_beat_matured_reveal(
        bytes32 hash,
        bytes32 vSalt,
        bytes32 aSalt,
        address victim,
        address attacker,
        uint256 t
    ) public {
        vm.assume(victim != address(0) && attacker != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - 2 * MIN_AGE);

        vm.warp(t);
        vm.prank(victim);
        target.commit(target.commitmentFor(hash, victim, vSalt));
        vm.warp(t + MIN_AGE);

        // Attacker commits a fresh claim upon seeing the hash.
        vm.prank(attacker);
        target.commit(target.commitmentFor(hash, attacker, aSalt));

        // Victim's matured reveal lands first.
        vm.prank(victim);
        target.reveal(hash, vSalt);

        // Attacker's commitment matures later, but the hash is taken.
        vm.warp(t + 2 * MIN_AGE);
        vm.prank(attacker);
        try target.reveal(hash, aSalt) {
            assert(false);
        } catch {}

        (address creator,) = target.verify(hash);
        assert(creator == victim);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_observer_cannot_frontrun_reveal(
        bytes32 hash,
        bytes32 salt,
        address victim,
        address attacker,
        uint256 rawT
    ) public {
        if (victim == address(0) || attacker == address(0) || victim == attacker) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        vm.warp(t);
        vm.prank(victim);
        target.commit(target.commitmentFor(hash, victim, salt));
        vm.warp(t + MIN_AGE);
        vm.prank(attacker);
        try target.reveal(hash, salt) {
            assert(false);
        } catch {}
        (address creator,) = target.verify(hash);
        assert(creator == address(0));
    }

    function test_fuzz_copied_commitment_is_useless(
        bytes32 hash,
        bytes32 salt,
        address victim,
        address attacker,
        uint256 rawT
    ) public {
        if (victim == address(0) || attacker == address(0) || victim == attacker) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        bytes32 blob = target.commitmentFor(hash, victim, salt);
        vm.warp(t);
        vm.prank(attacker);
        target.commit(blob);
        vm.warp(t + MIN_AGE);
        vm.prank(victim);
        target.reveal(hash, salt);
        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == victim && ts == uint96(t));
    }
}
