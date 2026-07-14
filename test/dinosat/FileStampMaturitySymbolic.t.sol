// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- maturity window gating (MAT)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampMaturitySymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampMaturitySymbolicTest --match-test "test_check_"
/// @dev The maturity delay is the guard that makes reveal front-running impossible:
///      a competing commitment cannot mature before the honest reveal lands.
contract FileStampMaturitySymbolicTest is Test {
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

    // ════════════════════════════════════════════════
    //  MAT-1: any premature reveal reverts and writes no stamp
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-1: for any reveal time strictly inside the maturity window
    ///         the call reverts and the hash stays unstamped (side-effect free).
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_premature_reveal_reverts_no_stamp(
        bytes32 hash,
        address caller,
        bytes32 salt,
        uint256 t,
        uint256 tEarly
    ) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);
        vm.assume(tEarly >= t && tEarly < t + MIN_AGE);

        _commit(caller, hash, salt, t);

        vm.warp(tEarly);
        vm.prank(caller);
        try target.reveal(hash, salt) {
            assert(false); // must revert: not mature
        } catch {}

        (address creator, uint96 ts) = target.verify(hash);
        assert(creator == address(0));
        assert(ts == 0);
    }

    // ════════════════════════════════════════════════
    //  MAT-2a: one second before the boundary reverts (off-by-one)
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-2a: a reveal at exactly commitTime + MIN_AGE - 1 reverts.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_reveal_one_second_before_boundary_reverts(bytes32 hash, address caller, bytes32 salt, uint256 t)
        public
    {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        _commit(caller, hash, salt, t);

        vm.warp(t + MIN_AGE - 1);
        vm.prank(caller);
        try target.reveal(hash, salt) {
            assert(false);
        } catch {}
    }

    // ════════════════════════════════════════════════
    //  MAT-2b: exactly at the boundary succeeds
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-2b: a reveal at exactly commitTime + MIN_AGE succeeds.
    /// @dev Technique: T16 stateful symbolic interaction, low-level call
    /// @dev Classification: DIRECT
    function test_check_reveal_at_exact_boundary_succeeds(bytes32 hash, address caller, bytes32 salt, uint256 t)
        public
    {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX - MIN_AGE);

        _commit(caller, hash, salt, t);

        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        (bool ok,) = address(target).call(abi.encodeWithSelector(FileStamp.reveal.selector, hash, salt));
        assert(ok);

        (address creator,) = target.verify(hash);
        assert(creator == caller);
    }

    // ════════════════════════════════════════════════
    //  MAT-3: a same-block reveal reverts
    // ════════════════════════════════════════════════

    /// @notice Proves MAT-3: revealing in the same block as the commit reverts,
    ///         because the commitment has zero age.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_same_block_reveal_reverts(bytes32 hash, address caller, bytes32 salt, uint256 t) public {
        vm.assume(caller != address(0));
        vm.assume(t >= 1 && t <= U96_MAX);

        _commit(caller, hash, salt, t);
        // no warp: same block
        vm.prank(caller);
        try target.reveal(hash, salt) {
            assert(false);
        } catch {}

        (address creator,) = target.verify(hash);
        assert(creator == address(0));
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_premature_reveal_reverts_no_stamp(
        bytes32 hash,
        address caller,
        bytes32 salt,
        uint256 rawT,
        uint256 rawEarly
    ) public {
        if (caller == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX);
        uint256 tEarly = bound(rawEarly, t, t + MIN_AGE - 1);
        _commit(caller, hash, salt, t);
        vm.warp(tEarly);
        vm.prank(caller);
        try target.reveal(hash, salt) {
            assert(false);
        } catch {}
        (address creator,) = target.verify(hash);
        assert(creator == address(0));
    }

    function test_fuzz_reveal_at_exact_boundary_succeeds(bytes32 hash, address caller, bytes32 salt, uint256 rawT)
        public
    {
        if (caller == address(0)) return;
        uint256 t = bound(rawT, 1, U96_MAX - MIN_AGE);
        _commit(caller, hash, salt, t);
        vm.warp(t + MIN_AGE);
        vm.prank(caller);
        target.reveal(hash, salt);
        (address creator,) = target.verify(hash);
        assert(creator == caller);
    }
}
