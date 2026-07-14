// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";

/// @title Halmos Symbolic Proofs -- uint96 timestamp cast and maturity arithmetic (CAST/MAT)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampCastSafetyTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampCastSafetyTest --match-test "test_check_"
/// @dev FileStamp stores uint96(block.timestamp) and gates reveal on
///      block.timestamp < uint256(c.timestamp) + MIN_COMMIT_AGE. These lemmas
///      characterize the narrowing cast and prove the maturity addition is
///      overflow free. uint96 max is ~7.9e28 seconds (~2.5e21 years).
contract FileStampCastSafetyTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant TWO_POW_96 = 2 ** 96;
    uint256 constant MIN_AGE = 60;

    // ════════════════════════════════════════════════
    //  CAST-1: cast is lossless inside the uint96 domain
    // ════════════════════════════════════════════════

    /// @notice Proves CAST-1: for every ts <= type(uint96).max the cast round-trips.
    /// @dev Technique: T2 constant bound, pure symbolic
    /// @dev Classification: DIRECT
    function test_check_cast_lossless_in_domain(uint256 ts) public pure {
        vm.assume(ts <= U96_MAX);
        uint96 narrowed = uint96(ts);
        assert(uint256(narrowed) == ts);
    }

    // ════════════════════════════════════════════════
    //  CAST-2: exact truncation characterization
    // ════════════════════════════════════════════════

    /// @notice Proves CAST-2: for any ts the cast equals ts mod 2^96, so truncation
    ///         happens exactly at ts >= 2^96 and never below.
    /// @dev Technique: T2 pure symbolic
    /// @dev Classification: DIRECT
    function test_check_cast_is_mod_2pow96(uint256 ts) public pure {
        uint96 narrowed = uint96(ts);
        assert(uint256(narrowed) == ts % TWO_POW_96);
        if (ts <= U96_MAX) {
            assert(uint256(narrowed) == ts);
        } else {
            assert(uint256(narrowed) != ts);
        }
    }

    // ════════════════════════════════════════════════
    //  CAST-3: boundary values
    // ════════════════════════════════════════════════

    /// @notice Proves CAST-3: 2^96-1 is lossless, 2^96 wraps to 0, 2^96+1 wraps to 1.
    /// @dev Technique: T2 concrete boundary values
    /// @dev Classification: DIRECT
    function test_check_cast_boundary_values() public pure {
        assert(uint256(uint96(U96_MAX)) == U96_MAX);
        assert(uint256(uint96(TWO_POW_96)) == 0);
        assert(uint256(uint96(TWO_POW_96 + 1)) == 1);
    }

    // ════════════════════════════════════════════════
    //  MAT-4: maturity addition never overflows uint256
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-4: uint256(c.timestamp) + MIN_COMMIT_AGE cannot overflow,
    ///         because the stored time is a uint96 and the sum stays far below 2^256.
    ///         So the maturity comparison never reverts with an arithmetic Panic.
    /// @dev Technique: T2 constant bound
    /// @dev Classification: DIRECT
    function test_check_maturity_sum_no_overflow(uint96 storedTime) public pure {
        uint256 rhs = uint256(storedTime) + MIN_AGE;
        assert(rhs >= MIN_AGE); // no wrap to a small value
        assert(rhs <= U96_MAX + MIN_AGE); // bounded well under uint256 max
    }

    // ════════════════════════════════════════════════
    //  MAT-5: maturity comparison is unsigned and monotone
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-5: the maturity predicate behaves as an unsigned compare.
    ///         If now is at least storedTime + MIN_AGE the commitment is mature, and
    ///         one second earlier it is not. No signed interpretation flips the sign.
    /// @dev Technique: T2 pure symbolic, unsigned arithmetic
    /// @dev Classification: DIRECT
    function test_check_maturity_predicate_monotone(uint96 storedTime, uint256 nowTs) public pure {
        uint256 matureAt = uint256(storedTime) + MIN_AGE;
        // Bound nowTs so the -1 below cannot underflow and stays in a realistic domain.
        vm.assume(nowTs >= matureAt && nowTs <= type(uint128).max);
        bool matureNow = nowTs >= matureAt;
        bool matureEarlier = (nowTs - 1) >= matureAt;
        assert(matureNow); // at or past the boundary: mature
        if (nowTs == matureAt) {
            assert(!matureEarlier); // exactly one second before the boundary: not mature
        }
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_cast_lossless_in_domain(uint256 rawTs) public pure {
        uint256 ts = bound(rawTs, 0, U96_MAX);
        assert(uint256(uint96(ts)) == ts);
    }

    function test_fuzz_cast_is_mod_2pow96(uint256 ts) public pure {
        assert(uint256(uint96(ts)) == ts % TWO_POW_96);
    }

    function test_fuzz_maturity_sum_no_overflow(uint96 storedTime) public pure {
        uint256 rhs = uint256(storedTime) + MIN_AGE;
        assert(rhs >= MIN_AGE && rhs <= U96_MAX + MIN_AGE);
    }
}
