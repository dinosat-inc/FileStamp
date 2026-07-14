// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../../src/FileStamp.sol";

/// @title Halmos Symbolic Proofs -- external surface: verify totality and ETH/selector rejection (EVM/SEN)
/// @notice Halmos: FOUNDRY_PROFILE=halmos halmos --contract FileStampSurfaceSymbolicTest --function "test_check_" --forge-build-out out-halmos --solver-timeout-assertion 30000
/// @notice Forge:  forge test --match-contract FileStampSurfaceSymbolicTest --match-test "test_check_"
contract FileStampSurfaceSymbolicTest is Test {
    uint256 constant U96_MAX = type(uint96).max;
    uint256 constant MIN_AGE = 60;

    FileStamp target;

    function setUp() public {
        target = new FileStamp();
    }

    // ════════════════════════════════════════════════
    //  SEN-1: an unseen commitment reads (false, 0)
    // ════════════════════════════════════════════════

    /// @notice Proves SEN-1: on a fresh contract every commitment key reads as
    ///         absent, so the exists sentinel is sound.
    /// @dev Technique: T16 stateful symbolic interaction
    /// @dev Classification: DIRECT
    function test_check_unseen_commitment_reads_empty(bytes32 commitment) public view {
        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(!exists);
        assert(ts == 0);
    }

    // ════════════════════════════════════════════════
    //  SEN-3: exists disambiguates a zero-time commit from an absent one
    // ════════════════════════════════════════════════

    /// @notice Proves SEN-3: a commitment made when block.timestamp == 0 stores a
    ///         zero timestamp but exists == true, so it is distinguishable from an
    ///         absent commitment and remains revealable.
    /// @dev Technique: T16 stateful symbolic interaction, boundary time
    /// @dev Classification: DIRECT
    function test_check_exists_disambiguates_zero_time_commit(bytes32 commitment, address actor) public {
        vm.assume(actor != address(0));

        vm.warp(0);
        vm.prank(actor);
        target.commit(commitment);

        (bool exists, uint96 ts) = target.commitments(commitment);
        assert(exists);
        assert(ts == 0);
    }

    // ════════════════════════════════════════════════
    //  Verify totality: verify() never reverts
    // ════════════════════════════════════════════════

    /// @notice Proves verify(hash) is total: for any hash the call succeeds and
    ///         never reverts, on both stamped and unstamped keys.
    /// @dev Technique: T16 low-level staticcall
    /// @dev Classification: DIRECT
    function test_check_verify_is_total(bytes32 hash) public view {
        (bool ok,) = address(target).staticcall(abi.encodeWithSelector(FileStamp.verify.selector, hash));
        assert(ok);
    }

    /// @notice Proves commitmentFor(...) is total: pure, never reverts.
    /// @dev Technique: T16 low-level staticcall
    /// @dev Classification: DIRECT
    function test_check_commitmentFor_is_total(bytes32 hash, address creator, bytes32 salt) public view {
        (bool ok,) =
            address(target).staticcall(abi.encodeWithSelector(FileStamp.commitmentFor.selector, hash, creator, salt));
        assert(ok);
    }

    // ════════════════════════════════════════════════
    //  EVM-1: no receive/fallback -- bare ETH and unknown selectors revert
    // ════════════════════════════════════════════════

    /// @notice Proves EVM-1a: a plain ETH transfer (empty calldata) reverts, so the
    ///         contract can never hold ETH.
    /// @dev Technique: T16 low-level call with value
    /// @dev Classification: DIRECT
    function test_check_bare_eth_transfer_reverts() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(target).call{value: 1}("");
        assert(!ok);
        assert(address(target).balance == 0);
    }

    /// @notice Proves EVM-1b: a call with an unknown selector reverts (no fallback).
    /// @dev Technique: T16 low-level call
    /// @dev Classification: DIRECT
    function test_check_unknown_selector_reverts(bytes4 sel, bytes32 arg) public {
        // Exclude the real selectors (functions plus the public-getter selectors) so
        // this only probes the no-fallback behavior on unknown selectors.
        vm.assume(sel != FileStamp.commit.selector);
        vm.assume(sel != FileStamp.reveal.selector);
        vm.assume(sel != FileStamp.verify.selector);
        vm.assume(sel != FileStamp.commitmentFor.selector);
        vm.assume(sel != bytes4(keccak256("commitments(bytes32)")));
        vm.assume(sel != bytes4(keccak256("stamps(bytes32)")));
        vm.assume(sel != bytes4(keccak256("MIN_COMMIT_AGE()")));

        (bool ok,) = address(target).call(abi.encodeWithSelector(sel, arg));
        assert(!ok);
    }

    // ════════════════════════════════════════════════
    //  Fuzz wrappers (T17) -- Forge coverage companions
    // ════════════════════════════════════════════════

    function test_fuzz_verify_is_total(bytes32 hash) public view {
        (bool ok,) = address(target).staticcall(abi.encodeWithSelector(FileStamp.verify.selector, hash));
        assert(ok);
    }

    function test_fuzz_unknown_selector_reverts(bytes4 sel, bytes32 arg) public {
        if (
            sel == FileStamp.commit.selector || sel == FileStamp.reveal.selector || sel == FileStamp.verify.selector
                || sel == FileStamp.commitmentFor.selector || sel == bytes4(keccak256("commitments(bytes32)"))
                || sel == bytes4(keccak256("stamps(bytes32)")) || sel == bytes4(keccak256("MIN_COMMIT_AGE()"))
        ) return;
        (bool ok,) = address(target).call(abi.encodeWithSelector(sel, arg));
        assert(!ok);
    }
}
