// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Test} from "forge-std/Test.sol";
import {FileStamp} from "../src/FileStamp.sol";

/**
 * @title FileStampHandler
 * @notice Stateful fuzzing handler for the commit-reveal flow. It drives commits
 *         and matured reveals, records what it believes the contract state should
 *         be, and the invariants then check the contract agrees.
 */
contract FileStampHandler is Test {
    FileStamp public fs;
    uint256 public minAge;

    struct Pending {
        bytes32 commitment;
        bytes32 hash;
        bytes32 salt;
        address committer;
        uint96 commitTime;
    }

    Pending[] public pending;
    mapping(bytes32 => bool) public commitmentSeen;

    bytes32[] public stampedHashes;
    mapping(bytes32 => bool) public isStamped;
    mapping(bytes32 => address) public expectedCreator;
    mapping(bytes32 => uint96) public expectedTimestamp;

    address[] public actors;
    uint256 public revealsAccepted;

    constructor(FileStamp _fs) {
        fs = _fs;
        minAge = _fs.MIN_COMMIT_AGE();
        actors.push(makeAddr("a1"));
        actors.push(makeAddr("a2"));
        actors.push(makeAddr("a3"));
    }

    /// @notice Pick an actor, hash, and salt and publish a commitment.
    function commitNew(uint256 actorSeed, bytes32 hash, bytes32 salt, uint32 timeStep) external {
        if (timeStep > 0) vm.warp(block.timestamp + uint256(timeStep));

        address actor = actors[actorSeed % actors.length];
        bytes32 commitment = fs.commitmentFor(hash, actor, salt);
        bool wasSeen = commitmentSeen[commitment];

        vm.prank(actor);
        try fs.commit(commitment) {
            require(!wasSeen, "commit succeeded on a known commitment");
            commitmentSeen[commitment] = true;
            pending.push(
                Pending({
                    commitment: commitment,
                    hash: hash,
                    salt: salt,
                    committer: actor,
                    commitTime: uint96(block.timestamp)
                })
            );
        } catch {
            require(wasSeen, "commit reverted on a fresh commitment");
        }
    }

    /// @notice Mature and reveal a previously made commitment.
    function revealPending(uint256 pendingSeed) external {
        if (pending.length == 0) return;
        Pending memory p = pending[pendingSeed % pending.length];

        uint256 matureAt = uint256(p.commitTime) + minAge;
        if (block.timestamp < matureAt) vm.warp(matureAt);

        bool wasStamped = isStamped[p.hash];

        vm.prank(p.committer);
        try fs.reveal(p.hash, p.salt) {
            // A reveal only succeeds when the hash was still free.
            require(!wasStamped, "reveal succeeded on an already-stamped hash");
            isStamped[p.hash] = true;
            stampedHashes.push(p.hash);
            expectedCreator[p.hash] = p.committer;
            expectedTimestamp[p.hash] = p.commitTime;
            revealsAccepted++;
        } catch {
            // The only expected failure here is the hash already being taken.
            require(wasStamped, "matured reveal reverted on a free hash");
        }
    }

    /// @notice No-op that only advances the clock, adding entropy.
    function advance(uint32 timeStep) external {
        if (timeStep > 0) vm.warp(block.timestamp + uint256(timeStep));
    }

    function stampedHashesLength() external view returns (uint256) {
        return stampedHashes.length;
    }
}

contract FileStampInvariantTest is Test {
    FileStamp public fs;
    FileStampHandler public handler;

    function setUp() public {
        vm.warp(1_700_000_000);
        fs = new FileStamp();
        handler = new FileStampHandler(fs);

        targetContract(address(handler));

        bytes4[] memory selectors = new bytes4[](3);
        selectors[0] = FileStampHandler.commitNew.selector;
        selectors[1] = FileStampHandler.revealPending.selector;
        selectors[2] = FileStampHandler.advance.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    // Invariant 1: a stamped hash's creator never changes and is never zero.
    function invariant_creatorImmutable() public view {
        uint256 len = handler.stampedHashesLength();
        for (uint256 i = 0; i < len; i++) {
            bytes32 h = handler.stampedHashes(i);
            (address creator,) = fs.verify(h);
            assertEq(creator, handler.expectedCreator(h));
            assertTrue(creator != address(0), "stamped record must have non-zero creator");
        }
    }

    // Invariant 2: a stamped hash's timestamp never changes and equals the
    //              winning commitment's commit time.
    function invariant_timestampImmutable() public view {
        uint256 len = handler.stampedHashesLength();
        for (uint256 i = 0; i < len; i++) {
            bytes32 h = handler.stampedHashes(i);
            (, uint96 ts) = fs.verify(h);
            assertEq(ts, handler.expectedTimestamp(h));
        }
    }

    // Invariant 3: stamps mapping and verify() always agree.
    function invariant_mappingAndVerifyAgree() public view {
        uint256 len = handler.stampedHashesLength();
        for (uint256 i = 0; i < len; i++) {
            bytes32 h = handler.stampedHashes(i);
            (address mC, uint96 mT) = fs.stamps(h);
            (address vC, uint96 vT) = fs.verify(h);
            assertEq(mC, vC);
            assertEq(mT, vT);
        }
    }

    // Invariant 4: a never-stamped hash always reads as (0, 0).
    function invariant_unstampedReadsAsZero() public view {
        bytes32 h = keccak256("INVARIANT_PROBE_HASH_NEVER_USED");
        if (!handler.isStamped(h)) {
            (address creator, uint96 ts) = fs.verify(h);
            assertEq(creator, address(0));
            assertEq(ts, 0);
        }
    }

    // Invariant 5: accepted reveals equal the number of unique stamped hashes.
    function invariant_revealsMatchStamps() public view {
        assertEq(handler.revealsAccepted(), handler.stampedHashesLength());
    }

    // Invariant 6: the contract holds no ETH (no payable surface).
    function invariant_contractHoldsNoEth() public view {
        assertEq(address(fs).balance, 0);
    }
}
