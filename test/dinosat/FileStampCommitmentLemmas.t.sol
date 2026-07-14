// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- commitmentFor cryptographic binding (CF)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampCommitmentLemmasTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampCommitmentLemmasTest --match-test "test_check_"
/// @dev The commitment is keccak256(abi.encode(hash, creator, salt)). Halmos models
///      keccak256 as an injective uninterpreted function, so distinct preimages give
///      distinct digests. These lemmas are the cryptographic foundation of the
///      front-running defense: the caller address is bound into the commitment.
contract FileStampCommitmentLemmasTest is Test {
    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  CF-1: commitmentFor is deterministic (pure)
    // ════════════════════════════════════════════════

    /// @notice Proves CF-1: identical inputs always produce the identical commitment.
    /// @dev Technique: T2 pure symbolic
    /// @dev Classification: DIRECT
    function test_check_deterministic(bytes32 hash, address creator, bytes32 salt) public view {
        assert(target.commitmentFor(hash, creator, salt) == target.commitmentFor(hash, creator, salt));
    }

    // ════════════════════════════════════════════════
    //  CF-2: commitmentFor equals keccak256(abi.encode(...))
    // ════════════════════════════════════════════════

    /// @notice Proves CF-2: the on-chain commitment equals the layout an off-chain
    ///         client reproduces with abi.encode, so clients can build it locally.
    /// @dev Technique: T2 pure symbolic
    /// @dev Classification: DIRECT
    function test_check_matches_abi_encode(bytes32 hash, address creator, bytes32 salt) public view {
        assert(target.commitmentFor(hash, creator, salt) == keccak256(abi.encode(hash, creator, salt)));
    }

    // ════════════════════════════════════════════════
    //  CF-3: binds the committer address (anti-front-run core)
    // ════════════════════════════════════════════════

    /// @notice Proves CF-3: two distinct addresses over the same (hash, salt) yield
    ///         distinct commitments, so a reveal cannot be replayed by another party.
    /// @dev Technique: keccak256 injectivity
    /// @dev Classification: DIRECT
    function test_check_binds_committer(bytes32 hash, bytes32 salt, address a, address b) public view {
        vm.assume(a != b);
        assert(target.commitmentFor(hash, a, salt) != target.commitmentFor(hash, b, salt));
    }

    // ════════════════════════════════════════════════
    //  CF-4: binds the hash
    // ════════════════════════════════════════════════

    /// @notice Proves CF-4: distinct hashes over the same (creator, salt) differ.
    /// @dev Technique: keccak256 injectivity
    /// @dev Classification: DIRECT
    function test_check_binds_hash(bytes32 h1, bytes32 h2, address creator, bytes32 salt) public view {
        vm.assume(h1 != h2);
        assert(target.commitmentFor(h1, creator, salt) != target.commitmentFor(h2, creator, salt));
    }

    // ════════════════════════════════════════════════
    //  CF-5: binds the salt
    // ════════════════════════════════════════════════

    /// @notice Proves CF-5: distinct salts over the same (hash, creator) differ.
    /// @dev Technique: keccak256 injectivity
    /// @dev Classification: DIRECT
    function test_check_binds_salt(bytes32 hash, address creator, bytes32 s1, bytes32 s2) public view {
        vm.assume(s1 != s2);
        assert(target.commitmentFor(hash, creator, s1) != target.commitmentFor(hash, creator, s2));
    }

    // ════════════════════════════════════════════════
    //  CF-6: joint injectivity -- equal commitment implies equal triple
    // ════════════════════════════════════════════════

    /// @notice Proves CF-6: if two commitments are equal then all three fields are
    ///         equal. No two distinct (hash, creator, salt) triples collide.
    /// @dev Technique: keccak256 + abi.encode injectivity
    /// @dev Classification: DIRECT
    function test_check_joint_injectivity(bytes32 h1, address c1, bytes32 s1, bytes32 h2, address c2, bytes32 s2)
        public
        view
    {
        vm.assume(target.commitmentFor(h1, c1, s1) == target.commitmentFor(h2, c2, s2));
        assert(h1 == h2);
        assert(c1 == c2);
        assert(s1 == s2);
    }

    // ════════════════════════════════════════════════
    //  CF-7: positional sensitivity -- hash and salt are not interchangeable
    // ════════════════════════════════════════════════

    /// @notice Proves CF-7: swapping the hash and salt positions changes the
    ///         commitment whenever the two values differ, so the field order is
    ///         meaningful and there is no hash/salt aliasing.
    /// @dev Technique: keccak256 injectivity
    /// @dev Classification: DIRECT
    function test_check_positional_sensitivity(bytes32 a, address creator, bytes32 b) public view {
        vm.assume(a != b);
        assert(target.commitmentFor(a, creator, b) != target.commitmentFor(b, creator, a));
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_binds_committer(bytes32 hash, bytes32 salt, address a, address b) public view {
        if (a == b) return;
        assert(target.commitmentFor(hash, a, salt) != target.commitmentFor(hash, b, salt));
    }

    function test_fuzz_binds_hash(bytes32 h1, bytes32 h2, address creator, bytes32 salt) public view {
        if (h1 == h2) return;
        assert(target.commitmentFor(h1, creator, salt) != target.commitmentFor(h2, creator, salt));
    }

    function test_fuzz_binds_salt(bytes32 hash, address creator, bytes32 s1, bytes32 s2) public view {
        if (s1 == s2) return;
        assert(target.commitmentFor(hash, creator, s1) != target.commitmentFor(hash, creator, s2));
    }

    function test_fuzz_joint_injectivity(bytes32 h1, address c1, bytes32 s1, bytes32 h2, address c2, bytes32 s2)
        public
        view
    {
        if (target.commitmentFor(h1, c1, s1) != target.commitmentFor(h2, c2, s2)) return;
        assert(h1 == h2 && c1 == c2 && s1 == s2);
    }
}
