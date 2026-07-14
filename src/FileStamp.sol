// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/**
 * @title FileStamp
 * @notice Timestamped proof of creation. Only a file's hash is stored, so the
 *         file stays private while you can still prove it is yours.
 * @dev Stamping takes two steps so nobody watching the mempool can steal your
 *      hash: commit a blinded value, wait MIN_COMMIT_AGE, then reveal. Keep the
 *      file secret until you reveal it.
 */
contract FileStamp {
    struct Stamp {
        address creator;
        uint96 timestamp;
    }

    struct Commitment {
        bool exists;
        uint96 timestamp;
    }

    /**
     * @notice Open commitments waiting to be revealed.
     */
    mapping(bytes32 => Commitment) public commitments;

    /**
     * @notice Finalized stamps, keyed by the file hash.
     */
    mapping(bytes32 => Stamp) public stamps;

    /**
     * @notice How long a commitment must age before it can be revealed.
     */
    uint256 public constant MIN_COMMIT_AGE = 1 minutes;

    event Committed(bytes32 indexed commitment, address indexed committer, uint96 timestamp);
    event Stamped(bytes32 indexed hash, address indexed creator, uint96 timestamp);

    error AlreadyCommitted(bytes32 commitment);
    error UnknownCommitment(bytes32 commitment);
    error CommitmentNotMature(bytes32 commitment);
    error AlreadyStamped(bytes32 hash);

    /**
     * @notice Builds the commitment for a hash, creator and salt.
     * @dev The creator is baked in, so only they can reveal it.
     * @param hash Hash of the file to stamp.
     * @param creator Address that will reveal the commitment.
     * @param salt Random value that blinds the commitment.
     * @return The commitment to pass to commit.
     */
    function commitmentFor(bytes32 hash, address creator, bytes32 salt) public pure returns (bytes32) {
        return keccak256(abi.encode(hash, creator, salt));
    }

    /**
     * @notice Records a blinded commitment from commitmentFor. Only settable once.
     * @param commitment The value returned by commitmentFor.
     */
    function commit(bytes32 commitment) external {
        if (commitments[commitment].exists) revert AlreadyCommitted(commitment);

        commitments[commitment] = Commitment({exists: true, timestamp: uint96(block.timestamp)});
        emit Committed(commitment, msg.sender, uint96(block.timestamp));
    }

    /**
     * @notice Reveals a matured commitment and stamps the hash.
     * @dev The stamp keeps the commit time, not the reveal time. First reveal wins.
     * @param hash Hash of the file, the same one used in the commitment.
     * @param salt The salt used in the commitment.
     */
    function reveal(bytes32 hash, bytes32 salt) external {
        bytes32 commitment = commitmentFor(hash, msg.sender, salt);

        Commitment memory c = commitments[commitment];
        if (!c.exists) revert UnknownCommitment(commitment);
        if (block.timestamp < uint256(c.timestamp) + MIN_COMMIT_AGE) revert CommitmentNotMature(commitment);
        if (stamps[hash].creator != address(0)) revert AlreadyStamped(hash);

        stamps[hash] = Stamp({creator: msg.sender, timestamp: c.timestamp});
        emit Stamped(hash, msg.sender, c.timestamp);
    }

    /**
     * @notice Returns the creator and time for a hash, or zeros if never stamped.
     * @param hash Hash to look up.
     * @return creator Address that stamped the hash, or the zero address.
     * @return timestamp Commit time recorded for the hash, or zero.
     */
    function verify(bytes32 hash) external view returns (address creator, uint96 timestamp) {
        Stamp memory s = stamps[hash];
        return (s.creator, s.timestamp);
    }
}
