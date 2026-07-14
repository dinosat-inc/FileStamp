<p align="center">
  <img src="frontend/logo.svg" alt="FileStamp logo" width="96" />
</p>

# FileStamp

FileStamp is an immutable, ownerless Ethereum proof-of-creation registry. Register the hash of
any content to prove you held it at a specific point in time. A stamped hash can
never be overwritten.

Only the hash is stored on-chain, so the underlying content stays private. Each
record is a `(creator, timestamp)` pair keyed by the content hash.

## How it works

Stamping is a two-step commit-reveal so that no one watching the mempool can
front-run your hash and claim authorship of it:

1. `commit(bytes32 commitment)` publishes a blinded commitment,
   `commitmentFor(hash, msg.sender, salt)`. It reveals nothing about the hash,
   and the caller's address is bound in, so only that address can reveal it.
2. `reveal(bytes32 hash, bytes32 salt)`, at least `MIN_COMMIT_AGE` (one minute)
   later, finalizes the stamp. It records `msg.sender` as the creator and the
   **commit** time as the timestamp, the earliest moment you provably held the
   content. First reveal for a hash wins.

Because the commitment is blinded and the reveal has a maturity delay, an
attacker can neither claim a hash from the commit (it is secret) nor race the
reveal (their own commitment cannot mature in time). Stamp before you publish:
first registration proves authorship only while the content is still secret.

- `verify(bytes32 hash)` returns the `(creator, timestamp)` for a hash, or
  `(address(0), 0)` if the hash was never stamped.
- The `stamps` mapping is public, so `stamps(hash)` exposes the same record
  directly.

`commit` emits `Committed(commitment, committer, timestamp)`; a successful
`reveal` emits `Stamped(hash, creator, timestamp)`. Reveal reverts with
`UnknownCommitment`, `CommitmentNotMature`, or `AlreadyStamped` as appropriate.

## Deployment

- Ethereum mainnet: [`0x93C4c17E33d4E528B11B46705f5Ce9d4a88E9229`](https://etherscan.io/address/0x93C4c17E33d4E528B11B46705f5Ce9d4a88E9229)

## Frontend

A static web app to stamp files, check stamps, and browse history lives in
[`frontend/`](frontend/). There is no build step: plain HTML with a vendored copy
of ethers, so it can be served from any static host or IPFS. Run it locally with
`python3 -m http.server` from that directory. See
[frontend/README.md](frontend/README.md) for details.

## Development

Built with [Foundry](https://book.getfoundry.sh/).

```
forge install foundry-rs/forge-std
forge build
forge test
```

## License

Open source under the [MIT License](LICENSE).

© Dinosat Inc. Powered by [dinosat.com](https://dinosat.com).
