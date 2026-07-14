# FileStamp -- Formal Verification Report

**Protocol:** FileStamp
**Date:** 2026-07-07
**Tool:** Halmos v0.3.3 (Z3 SMT Solver)
**Solidity:** ^0.8.30 source (proofs run under Shanghai EVM, optimizer off); deployed with solc 0.8.36 / Prague / optimizer 200
**Protocol type:** Other -- Registry / Notary (commit-reveal proof of creation, write-once)
**Scope:** 1 contract, ~35 nSLOC (`src/FileStamp.sol`)
**Methodology:** Symbolic execution with exhaustive input space exploration, complemented by Forge fuzzing. The property set was derived from an adversarial coverage audit (8 enumeration lenses plus 2 completeness critics) producing 84 master obligations, which this suite maps to 57 symbolic proofs plus out-of-scope items covered by the Forge suite.

---

## Verification Status Legend

| Status | Meaning |
|---|---|
| PROVEN | Z3 exhausted all paths within the `vm.assume` input domain -- no counterexample exists. Mathematical proof. |
| PROVEN (composed) | End-to-end test is FUZZ, but all building-block lemmas are individually PROVEN. Compositional proof. |
| FUZZ | Property verified empirically via Forge fuzz testing (100,000 runs, 0 failures). Not a mathematical proof. |
| COUNTEREXAMPLE | Z3 found concrete input values that violate the assertion. Potential vulnerability -- see Detailed Results. |
| TIMEOUT | Z3 could not resolve within the solver timeout. Reclassified to FUZZ for empirical verification. |

---

## Threat Model

FileStamp is a commit-reveal notary. Stamping a content hash takes two transactions:
`commit(bytes32 commitment)` publishes a blinded commitment, and `reveal(bytes32 hash, bytes32 salt)`,
at least `MIN_COMMIT_AGE` (60 seconds) later, finalizes the record `(msg.sender, uint96(commit time))`
keyed by the content hash. `verify(bytes32 hash)` reads it back. There are no funds, no admin, no
upgradeability, and no external calls. The commitment is `keccak256(abi.encode(hash, msg.sender, salt))`;
binding the caller address into it is the linchpin of the front-running defense.

### Assets at Risk

- **Attestation records** -- the `(creator, timestamp)` pair per hash. The value at risk is the integrity and permanence of each record: once written it must never change or be erased.
- **Authorship claim** -- the guarantee that the address that first held the content is the one recorded. A mempool observer must not be able to steal a hash they see.
- **Write-once guarantee** -- a stamped hash cannot be re-stamped.
- **Read consistency** -- `verify()` and the public `stamps()` getter must always return the true record.

There are no token balances, no ETH custody (no `payable`/`receive`/`fallback`), and no solvency state.

### Actors

- **Committer / revealer** -- runs `commit()` then `reveal()`. Untrusted.
- **Front-runner / mempool observer** -- watches pending transactions and tries to claim a hash by copying a commitment blob or reusing an observed reveal. Adversarial. Neutralized by MEV-1..3 / CF-3.
- **Verifier** -- calls `verify()` / `stamps()` off-chain. Passive.
- **Block proposer** -- orders transactions and nudges `block.timestamp` within consensus tolerance. Semi-trusted; can move the recorded commit time by seconds but cannot reassign authorship (the maturity delay prevents a competing commitment from maturing in time).

No admin, owner, oracle, or governance role exists in the code.

### Trust Assumptions

- `msg.sender` is never `address(0)` for real transactions (EVM guarantee). The zero-address creator edge is reachable only via a test prank and is analyzed as SEN/STMP.
- Content is kept secret until reveal. First registration proves authorship only while the content is secret; users commit and reveal before publishing.
- keccak256 is collision resistant and second-preimage resistant (Halmos models it as an injective uninterpreted function; real-world preimage resistance is a cryptographic assumption, out of SMT scope).
- Content hashes are computed correctly off-chain (the contract stores an opaque `bytes32`).
- Standard finality assumptions; the 60-second maturity window is also the design's reorg margin for commit/reveal ordering.

### Attack Vectors Considered

| Attack Vector | Properties | Mitigated By |
|---|---|---|
| Front-run the commit (copy the blob, land it first) | CF-3, MEV-2 | Commitment binds the committer; a copied blob is unrevealable by the copier, victim still wins |
| Front-run the reveal (reuse observed hash+salt) | CF-3, MEV-1 | Attacker derives a commitment it never made -> reverts UnknownCommitment |
| Race the reveal with a fresh commitment | MAT-1, MEV-3 | A competing commitment cannot mature before the honest reveal lands |
| Overwrite an existing record | STMP-1, REV-1 | Second matured reveal reverts AlreadyStamped(hash) |
| Corrupt a record via a failed reveal | STMP-2, ISO-2 | Reverted reveal leaves the record byte-identical and touches no other slot |
| Wrong recorded principal / time | REC-1 | reveal records exactly msg.sender and the commit time |
| Sentinel confusion (make a record read unstamped) | REC-2, SEN-3 | creator never address(0) after a real reveal; exists bool disambiguates ts=0 |
| uint96 timestamp truncation corrupting the time | CAST-1..3, STMP-4 | Cast lemmas; a truncated (0) commit time still locks via the creator guard |
| Spoofable / wrong revert payload masking a guard | REV-1..4, RP-1..3 | Exact selector+arg on every path; guard precedence pinned |
| Denial of first registration | LIVE-1 | A matured commitment on a fresh hash always reveals |
| Cross-key / cross-mapping corruption | ISO-1..5 | Isolation proofs across hashes, commitments, and the two mappings |
| ETH lock / unexpected surface | CM-7, RV-9, EVM-1 | commit/reveal non-payable; bare ETH and unknown selectors revert |

---

## Results Summary

| Contract | File | Tests | Proven | Fuzz | Status |
|---|---|---|---|---|---|
| FileStampCommitmentLemmasTest | test/dinosat/FileStampCommitmentLemmas.t.sol | 7 | 7 | 4 | ALL PROVEN |
| FileStampCastSafetyTest | test/dinosat/FileStampCastSafety.t.sol | 5 | 5 | 3 | ALL PROVEN |
| FileStampCommitSymbolicTest | test/dinosat/FileStampCommitSymbolic.t.sol | 6 | 6 | 2 | ALL PROVEN |
| FileStampRevealSymbolicTest | test/dinosat/FileStampRevealSymbolic.t.sol | 7 | 7 | 2 | ALL PROVEN |
| FileStampMaturitySymbolicTest | test/dinosat/FileStampMaturitySymbolic.t.sol | 4 | 4 | 2 | ALL PROVEN |
| FileStampImmutabilitySymbolicTest | test/dinosat/FileStampImmutabilitySymbolic.t.sol | 4 | 4 | 2 | ALL PROVEN |
| FileStampIsolationSymbolicTest | test/dinosat/FileStampIsolationSymbolic.t.sol | 4 | 4 | 2 | ALL PROVEN |
| FileStampFrontrunSymbolicTest | test/dinosat/FileStampFrontrunSymbolic.t.sol | 3 | 3 | 2 | ALL PROVEN |
| FileStampRevertReasonSymbolicTest | test/dinosat/FileStampRevertReasonSymbolic.t.sol | 11 | 11 | 2 | ALL PROVEN |
| FileStampSurfaceSymbolicTest | test/dinosat/FileStampSurfaceSymbolic.t.sol | 6 | 6 | 2 | ALL PROVEN |
| **TOTAL** | | **57** | **57** | **23** | ALL PROVEN |

**Verdict:** 57 formal proofs, 23 fuzz-verified companions, 0 counterexamples found.

> No counterexamples. All symbolic proofs passed. The items in Soundness Caveats are scope statements, not code defects.

---

## Detailed Results

### Counterexamples Found

None. Halmos found no input violating any asserted property. (During development one proof,
`commit_oblivious_to_stamp_state`, initially returned a counterexample because its precondition
was too loose -- it allowed the attacker to reuse the victim's exact commitment value. The
precondition was tightened to require a distinct commitment, and the property then proved. This
is recorded for transparency; the final suite has zero counterexamples.)

### FileStampCommitmentLemmasTest
File: `test/dinosat/FileStampCommitmentLemmas.t.sol` -- 7 proven, 4 fuzz-verified

**Proven:**
- `[PASS]` `test_check_binds_committer` (paths: 4, 0.13s) -- CF-3: distinct addresses over the same (hash, salt) give distinct commitments. This is the anti-front-run core.
- `[PASS]` `test_check_binds_hash` (paths: 3, 0.13s) -- CF-4: distinct hashes give distinct commitments.
- `[PASS]` `test_check_binds_salt` (paths: 3, 0.13s) -- CF-5: distinct salts give distinct commitments.
- `[PASS]` `test_check_joint_injectivity` (paths: 3, 0.02s) -- CF-6: equal commitments imply equal (hash, creator, salt) triples; no two distinct triples collide.
- `[PASS]` `test_check_positional_sensitivity` (paths: 3, 0.12s) -- CF-7: swapping hash and salt changes the commitment when they differ; no field aliasing.
- `[PASS]` `test_check_deterministic` (paths: 2, 0.01s) -- CF-1: identical inputs give the identical commitment.
- `[PASS]` `test_check_matches_abi_encode` (paths: 2, 0.01s) -- CF-2: the commitment equals keccak256(abi.encode(hash, creator, salt)), so off-chain clients reproduce it.

**Fuzz-verified:** CF-3, CF-4, CF-5, CF-6 via `test_fuzz_` wrappers (100,000 runs, 0 failures).

### FileStampCastSafetyTest
File: `test/dinosat/FileStampCastSafety.t.sol` -- 5 proven, 3 fuzz-verified

**Proven:**
- `[PASS]` `test_check_cast_lossless_in_domain` (paths: 1, 0.00s) -- CAST-1: for ts <= 2^96-1 the uint96 cast round-trips.
- `[PASS]` `test_check_cast_is_mod_2pow96` (paths: 2, 0.00s) -- CAST-2: the cast equals ts mod 2^96; truncation happens exactly at 2^96.
- `[PASS]` `test_check_cast_boundary_values` (paths: 1, 0.00s) -- CAST-3: 2^96-1 lossless, 2^96 wraps to 0, 2^96+1 wraps to 1.
- `[PASS]` `test_check_maturity_sum_no_overflow` (paths: 3, 0.01s) -- MAT-4: uint256(storedTime) + MIN_COMMIT_AGE never overflows, so the maturity check never Panics.
- `[PASS]` `test_check_maturity_predicate_monotone` (paths: 6, 0.13s) -- MAT-5: the maturity predicate is an unsigned, monotone comparison; mature at the boundary, not mature one second before.

**Fuzz-verified:** CAST-1, CAST-2, MAT-4 (100,000 runs, 0 failures).

### FileStampCommitSymbolicTest
File: `test/dinosat/FileStampCommitSymbolic.t.sol` -- 6 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_commit_records_time_and_exists` (paths: 3, 0.03s) -- CM-1: commit stores (true, uint96(now)), keyed by the value only; no committer is persisted.
- `[PASS]` `test_check_commit_write_once` (paths: 4, 0.04s) -- CM-2: a second commit of the same value reverts from any sender and does not overwrite the stored time.
- `[PASS]` `test_check_fresh_commit_is_live` (paths: 3, 0.02s) -- CM-3: a fresh commit always succeeds.
- `[PASS]` `test_check_commit_zero_value` (paths: 3, 0.03s) -- CM-4: bytes32(0) is an ordinary commitment key.
- `[PASS]` `test_check_commit_alone_does_not_stamp` (paths: 3, 0.04s) -- STMP-6: a commit leaves the hash unstamped; only reveal writes the record.
- `[PASS]` `test_check_commit_oblivious_to_stamp_state` (paths: 5, 0.21s) -- committing for an already-stamped hash still succeeds; commit never reads the stamps mapping.

**Fuzz-verified:** CM-1, CM-2 (100,000 runs, 0 failures).

### FileStampRevealSymbolicTest
File: `test/dinosat/FileStampRevealSymbolic.t.sol` -- 7 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_commit_reveal_roundtrip` (paths: 3, 0.05s) -- E2E-1: a commit of commitmentFor(hash, caller, salt) populates exactly the slot the caller's reveal re-derives; a matured matching commitment always finalizes to stamps[hash] = (caller, commit time).
- `[PASS]` `test_check_reveal_records_caller_and_commit_time` (paths: 4, 0.05s) -- REC-1: reveal stores exactly msg.sender and the commit time (not the reveal time).
- `[PASS]` `test_check_sentinel_never_zero_after_reveal` (paths: 3, 0.05s) -- REC-2: creator is never address(0) after a real reveal.
- `[PASS]` `test_check_verify_matches_getter_after_reveal` (paths: 3, 0.05s) -- REC-3: verify(h) equals the stamps(h) getter.
- `[PASS]` `test_check_unstamped_reads_empty_both_accessors` (paths: 1, 0.01s) -- REC-4: an unstamped hash reads (address(0), 0) via both accessors.
- `[PASS]` `test_check_reveal_does_not_consume_commitment` (paths: 3, 0.05s) -- RV-7: after a reveal the commitment slot still reads exists; it is not cleared.
- `[PASS]` `test_check_commitment_never_expires` (paths: 2, 0.04s) -- RV-6: a reveal an arbitrarily long time after commit still succeeds and records the original commit time.

**Fuzz-verified:** E2E-1, REC-1 (100,000 runs, 0 failures).

### FileStampMaturitySymbolicTest
File: `test/dinosat/FileStampMaturitySymbolic.t.sol` -- 4 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_premature_reveal_reverts_no_stamp` (paths: 4, 0.06s) -- MAT-1: any reveal strictly inside the maturity window reverts and writes no stamp.
- `[PASS]` `test_check_reveal_one_second_before_boundary_reverts` (paths: 5, 0.06s) -- MAT-2a: a reveal at commitTime + 59 reverts (off-by-one).
- `[PASS]` `test_check_reveal_at_exact_boundary_succeeds` (paths: 3, 0.05s) -- MAT-2b: a reveal at exactly commitTime + 60 succeeds.
- `[PASS]` `test_check_same_block_reveal_reverts` (paths: 4, 0.06s) -- MAT-3: a same-block reveal reverts (zero-age commitment).

**Fuzz-verified:** MAT-1, MAT-2b (100,000 runs, 0 failures).

### FileStampImmutabilitySymbolicTest
File: `test/dinosat/FileStampImmutabilitySymbolic.t.sol` -- 4 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_second_reveal_always_reverts` (paths: 8, 0.12s) -- STMP-1: once stamped, a second matured reveal reverts even for a valid competing commitment. First reveal wins.
- `[PASS]` `test_check_failed_reveal_preserves_record` (paths: 9, 0.15s) -- STMP-2: a reverted second reveal leaves the record byte-identical.
- `[PASS]` `test_check_stamp_permanent_across_sequence` (paths: 12, 0.19s) -- STMP-3: a stamp survives a later reveal of another hash plus a failed re-reveal of its own.
- `[PASS]` `test_check_zero_timestamp_record_still_locks` (paths: 7, 0.14s) -- STMP-4: a record whose commit time truncated to 0 is still immutable; the guard is creator, not timestamp.

**Fuzz-verified:** STMP-1, STMP-2 (100,000 runs, 0 failures).

### FileStampIsolationSymbolicTest
File: `test/dinosat/FileStampIsolationSymbolic.t.sol` -- 4 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_stamp_isolates_other_hash` (paths: 9, 0.15s) -- ISO-1: stamping one hash leaves another exactly as it was.
- `[PASS]` `test_check_reverted_reveal_isolated` (paths: 10, 0.20s) -- ISO-2: a reveal that reverts touches no other record.
- `[PASS]` `test_check_commit_isolates_other_commitment` (paths: 4, 0.05s) -- ISO-3: committing one value leaves another commitment slot empty.
- `[PASS]` `test_check_mappings_do_not_alias` (paths: 4, 0.09s) -- ISO-5: the commitments and stamps mappings occupy disjoint storage even for an equal key.

**Fuzz-verified:** ISO-1, ISO-3 (100,000 runs, 0 failures).

### FileStampFrontrunSymbolicTest
File: `test/dinosat/FileStampFrontrunSymbolic.t.sol` -- 3 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_observer_cannot_frontrun_reveal` (paths: 7, 0.20s) -- MEV-1: an attacker reusing an observed (hash, salt) cannot claim the hash; it reverts and the hash stays free.
- `[PASS]` `test_check_copied_commitment_is_useless` (paths: 7, 0.25s) -- MEV-2: an attacker who copies the blinded commitment and commits it first cannot reveal it; the victim reveals and wins with the commit time recorded.
- `[PASS]` `test_check_fresh_commitment_cannot_beat_matured_reveal` (paths: 10, 0.14s) -- MEV-3: a commitment made upon seeing the reveal cannot mature in time; the victim's matured reveal lands first.

**Fuzz-verified:** MEV-1, MEV-2 (100,000 runs, 0 failures).

### FileStampRevertReasonSymbolicTest
File: `test/dinosat/FileStampRevertReasonSymbolic.t.sol` -- 11 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_duplicate_commit_exact_revert` (paths: 3, 0.03s) -- REV-4: duplicate commit reverts exactly AlreadyCommitted(commitment).
- `[PASS]` `test_check_unknown_commitment_exact_revert` (paths: 3, 0.03s) -- REV-3: reveal with no commitment reverts exactly UnknownCommitment(commitment).
- `[PASS]` `test_check_not_mature_exact_revert` (paths: 3, 0.06s) -- REV-2: premature reveal reverts exactly CommitmentNotMature(commitment).
- `[PASS]` `test_check_already_stamped_exact_revert` (paths: 7, 0.13s) -- REV-1: second reveal reverts exactly AlreadyStamped(hash).
- `[PASS]` `test_check_first_reveal_is_live` (paths: 3, 0.04s) -- LIVE-1: first matured reveal on a fresh hash succeeds.
- `[PASS]` `test_check_precedence_existence_before_maturity` (paths: 3, 0.03s) -- RP-1: existence is checked before maturity (UnknownCommitment dominates CommitmentNotMature).
- `[PASS]` `test_check_precedence_maturity_before_stamped` (paths: 9, 0.14s) -- RP-2: maturity is checked before already-stamped (CommitmentNotMature dominates AlreadyStamped).
- `[PASS]` `test_check_precedence_existence_before_stamped` (paths: 10, 0.15s) -- RP-3: existence is checked before already-stamped (UnknownCommitment dominates AlreadyStamped).
- `[PASS]` `test_check_commit_not_payable` (paths: 1, 0.01s) -- CM-7: commit reverts if it carries ETH.
- `[PASS]` `test_check_reveal_not_payable` (paths: 1, 0.01s) -- RV-9: reveal reverts if it carries ETH.
- `[PASS]` `test_check_min_commit_age_pinned` (paths: 1, 0.00s) -- CFG-1: MIN_COMMIT_AGE is pinned at 60.

Because REV-1..4 each pin the exact custom-error selector on every reverting path, and the cast/maturity lemmas prove no arithmetic Panic path exists, the reveal and commit revert sets are closed (no Panic or unexpected revert).

**Fuzz-verified:** REV-3, REV-1 (100,000 runs, 0 failures).

### FileStampSurfaceSymbolicTest
File: `test/dinosat/FileStampSurfaceSymbolic.t.sol` -- 6 proven, 2 fuzz-verified

**Proven:**
- `[PASS]` `test_check_unseen_commitment_reads_empty` (paths: 1, 0.00s) -- SEN-1: an unseen commitment reads (false, 0).
- `[PASS]` `test_check_exists_disambiguates_zero_time_commit` (paths: 2, 0.01s) -- SEN-3: a commit at block.timestamp 0 stores exists=true with time 0, distinguishable from absent.
- `[PASS]` `test_check_verify_is_total` (paths: 1, 0.00s) -- verify(hash) never reverts.
- `[PASS]` `test_check_commitmentFor_is_total` (paths: 2, 0.01s) -- commitmentFor never reverts.
- `[PASS]` `test_check_bare_eth_transfer_reverts` (paths: 1, 0.01s) -- EVM-1a: a plain ETH transfer reverts; the contract holds no ETH.
- `[PASS]` `test_check_unknown_selector_reverts` (paths: 3, 0.01s) -- EVM-1b: a call with an unknown selector reverts (no fallback).

**Fuzz-verified:** verify totality, unknown-selector (100,000 runs, 0 failures).

---

## Properties Verified

### P0 -- Critical

| ID | Property | Function(s) | Status | Technique |
|---|---|---|---|---|
| CF-3 | Commitment binds the committer address | `commitmentFor()` | PROVEN | keccak injectivity |
| CF-6 | Joint injectivity (no triple collisions) | `commitmentFor()` | PROVEN | keccak injectivity |
| CF-7 | Positional sensitivity (no field aliasing) | `commitmentFor()` | PROVEN | keccak injectivity |
| MEV-1 | Observer cannot front-run the reveal | `reveal()` | PROVEN | DIRECT (stateful) |
| MEV-2 | Copied commitment blob is useless | `commit()`, `reveal()` | PROVEN | DIRECT (stateful) |
| MEV-3 | Fresh commitment cannot beat a matured reveal | `commit()`, `reveal()` | PROVEN | DIRECT (sequence) |
| MAT-1 | Premature reveal reverts, side-effect free | `reveal()` | PROVEN | DIRECT (stateful) |
| MAT-2 | Maturity boundary exact (60 succeeds, 59 reverts) | `reveal()` | PROVEN | DIRECT (stateful) |
| MAT-3 | Same-block reveal reverts | `reveal()` | PROVEN | DIRECT (stateful) |
| STMP-1 | Second reveal always reverts (write-once) | `reveal()` | PROVEN | DIRECT (stateful) |
| STMP-4 | Zero-time record still locks (guard is creator) | `reveal()` | PROVEN | DIRECT (boundary) |
| REC-1 | Records exactly msg.sender and commit time | `reveal()`, `verify()` | PROVEN | DIRECT (stateful) |
| REC-2 | Creator never address(0) (sentinel soundness) | `reveal()` | PROVEN | DIRECT (stateful) |
| E2E-1 | Commit-reveal round-trip key stitching | `commit()`, `reveal()` | PROVEN | DIRECT (sequence) |
| REV-1 | Exact AlreadyStamped(hash) | `reveal()` | PROVEN | DIRECT (low-level call) |
| REV-2 | Exact CommitmentNotMature(commitment) | `reveal()` | PROVEN | DIRECT (low-level call) |
| REV-3 | Exact UnknownCommitment(commitment) | `reveal()` | PROVEN | DIRECT (low-level call) |
| REV-4 | Exact AlreadyCommitted(commitment) | `commit()` | PROVEN | DIRECT (low-level call) |
| RP-1..3 | Guard precedence (existence < maturity < stamped) | `reveal()` | PROVEN | DIRECT (low-level call) |
| LIVE-1 | First matured reveal on a fresh hash succeeds | `reveal()` | PROVEN | DIRECT (low-level call) |
| CAST-1 | uint96 cast lossless in domain | `commit()`, `reveal()` | PROVEN | DIRECT |
| CAST-2 | Cast truncation is exactly mod 2^96 | `commit()`, `reveal()` | PROVEN | DIRECT |
| MAT-4 | Maturity addition never overflows (no Panic) | `reveal()` | PROVEN | DIRECT |
| CM-1 | Commit records (true, commit time) | `commit()` | PROVEN | DIRECT (stateful) |
| CM-2 | Commit write-once | `commit()` | PROVEN | DIRECT (stateful) |

### P1 -- High

| ID | Property | Function(s) | Status | Technique |
|---|---|---|---|---|
| STMP-2 | Failed reveal preserves the record | `reveal()`, `verify()` | PROVEN | DIRECT (stateful) |
| STMP-3 | Record permanent across a sequence | `reveal()` | PROVEN | DIRECT (sequence) |
| ISO-1 | Stamping one hash isolates another | `reveal()`, `verify()` | PROVEN | DIRECT (stateful) |
| ISO-2 | Reverted reveal isolated | `reveal()`, `verify()` | PROVEN | DIRECT (stateful) |
| ISO-3 | Commit isolates other commitments | `commit()` | PROVEN | DIRECT (stateful) |
| ISO-5 | Mappings do not alias on an equal key | `commit()`, `reveal()` | PROVEN | DIRECT (stateful) |
| REC-3 | verify() and stamps() getter agree | `verify()`, `stamps()` | PROVEN | DIRECT |
| RV-6 | A commitment never expires | `reveal()` | PROVEN | DIRECT (stateful) |
| RV-7 | Reveal does not consume the commitment | `reveal()` | PROVEN | DIRECT (stateful) |
| CM-3 | Fresh commit is live | `commit()` | PROVEN | DIRECT |
| CM-oblivious | Commit oblivious to stamp state | `commit()` | PROVEN | DIRECT (sequence) |
| MAT-5 | Maturity predicate unsigned and monotone | (arithmetic) | PROVEN | DIRECT |

### P2 -- Medium

| ID | Property | Function(s) | Status | Technique |
|---|---|---|---|---|
| REC-4 | Unstamped hash reads (address(0), 0) | `verify()`, `stamps()` | PROVEN | DIRECT |
| SEN-1 | Unseen commitment reads (false, 0) | `commitments()` | PROVEN | DIRECT |
| SEN-3 | exists disambiguates a zero-time commit | `commit()` | PROVEN | DIRECT (boundary) |
| CF-1 | commitmentFor deterministic | `commitmentFor()` | PROVEN | DIRECT (pure) |
| CF-2 | commitmentFor equals keccak(abi.encode) | `commitmentFor()` | PROVEN | DIRECT (pure) |
| CM-4 | bytes32(0) is an ordinary commitment key | `commit()` | PROVEN | DIRECT |
| CAST-3 | Cast boundary values wrap correctly | (arithmetic) | PROVEN | DIRECT |
| CM-7 / RV-9 | commit and reveal are not payable | `commit()`, `reveal()` | PROVEN | DIRECT (low-level call) |
| EVM-1 | Bare ETH and unknown selectors revert | (dispatch) | PROVEN | DIRECT (low-level call) |
| TOTAL-1 | verify / commitmentFor are total | `verify()`, `commitmentFor()` | PROVEN | DIRECT (low-level call) |

### Cross-Contract

Not applicable. FileStamp is a single, self-contained contract with no external calls, inheritance, or library dependencies.

---

## Coverage Gap Analysis

| Function | Tests | Gap | Reason |
|---|---|---|---|
| `commitmentFor(bytes32,address,bytes32)` | 7 symbolic | None | Determinism, ABI layout, injectivity in each field, joint injectivity, positional sensitivity, totality. |
| `commit(bytes32)` | symbolic in CM/ISO/REV/RP | None | Records time+exists, write-once, liveness, zero key, oblivious to stamp state, isolation, exact revert, not payable. |
| `reveal(bytes32,bytes32)` | symbolic in REV/REC/MAT/STMP/ISO/MEV/RP | None | Round-trip, record content and commit-time, sentinel, maturity gating and off-by-one, write-once, isolation, front-run resistance, exact reverts, guard precedence, not payable, totality of the non-revert path. |
| `verify(bytes32)` / `stamps()` / `commitments()` | REC/SEN | None | Read-after-write, unstamped read, getter agreement, unseen-key reads, totality. |
| `Committed` / `Stamped` events | 0 symbolic | Event topics/data | Out of Halmos scope (`vm.expectEmit` unsupported); covered by the Forge suite (`test_commit_emits_event`, `test_reveal_emits_stamped_with_commit_time`). |

All P0 properties have full symbolic coverage (zero P0 gaps). The documented gaps are tooling limitations of symbolic execution, covered by the Forge suite or listed under Soundness Caveats.

---

## Methodology

### Symbolic Execution
Halmos translates EVM bytecode into SMT constraints. For each `assert()`, Z3 searches for any input
assignment (over the `vm.assume` domain) that violates it; if none exists the property holds for ALL
such inputs. The stateful proofs deploy `FileStamp` in `setUp()` and drive `commit()`/`reveal()`/
`verify()` with symbolic hashes, callers, salts, and timestamps, threading storage across the two-call
commit-reveal sequence. The binding proofs rely on Halmos modeling `keccak256` injectively.

### Proof Techniques Applied

| Technique | Count | Applied to |
|---|---|---|
| Direct stateful symbolic interaction | 34 | CM, RV/REC, MAT, STMP, ISO, MEV, RP, SEN |
| Direct low-level call (exact revert / liveness / totality / payable / dispatch) | 13 | REV-1..4, RP-1..3, LIVE-1, CM-7, RV-9, EVM-1, totality |
| Direct pure symbolic (keccak injectivity, cast/arithmetic lemmas) | 10 | CF-1..7, CAST-1..3, MAT-4/5 |
| Cross-multiplication / boundary / decompose / enumerate / inline mulDiv | 0 | Not required -- no Z3-hostile arithmetic present |

### Z3-Hostile Patterns Detected

| Pattern | Location | Strategy | Result |
|---|---|---|---|
| Math.mulDiv / Math.sqrt | none | -- | Not present |
| Inline assembly | none | -- | Not present |
| Symbolic exponentiation | none | -- | Not present |
| Multi-branch (3+) arithmetic | none | -- | Not present (reveal has three sequential guards, not arithmetic branches) |
| `keccak256(abi.encode(...))` commitment | `FileStamp.sol` commitmentFor | Modeled injectively; binding proofs CF-3/6/7 | PROVEN |
| `uint96` narrowing cast | `FileStamp.sol` commit/reveal | Cast lemmas CAST-1..3, MAT-4 | PROVEN |

Every property is DIRECT-tractable; no FUZZ-only fallback was required.

### Fuzz Testing (Complementary)
- **Pass 1 -- Fuzz wrappers (`test_fuzz_`):** 100,000 runs per test, 23 wrappers, 0 failures. `bound()` maps random inputs into valid ranges for near-zero rejection.
- **Pass 2 -- Halmos tests (`test_check_`) under Forge fuzz:** the symbolic tests were also run under Forge. Tests whose `vm.assume` encodes an equality precondition (e.g. `joint_injectivity`, which assumes two commitments are equal) show high rejection under random sampling, as expected; their `test_fuzz_` companions provide the empirical coverage. This is not a failure.

### Input Domain Bounds

| Variable | Range | Justification |
|---|---|---|
| `hash`, `salt`, `commitment` (bytes32) | full 2^256 domain | Opaque to the contract; symbolic over all values. |
| `creator` / `msg.sender` | any nonzero address | EVM guarantees `msg.sender != address(0)` for real calls; the zero-address edge is analyzed separately (SEN/STMP). |
| commit `block.timestamp` | `[1, 2^96-1]` (and the 2^96 boundary for STMP-4/CAST) | uint96 storage domain; covers every realistic timestamp (max ~2.5e21 years). |
| reveal `block.timestamp` | `>= commit + MIN_COMMIT_AGE` for success paths; `[commit, commit+59]` for the premature-revert paths | The maturity precondition that gates a reveal; the premature window is proven to revert. |

---

## Soundness Caveats

### Proof Domain Boundaries
Formal proofs are valid ONLY within the `vm.assume()` input domains above. The stateful proofs
constrain the commit `block.timestamp` to the `uint96` domain and callers to nonzero addresses; the
`address(0)` creator edge and timestamps at/beyond `2^96` are analyzed by dedicated tests rather than
assumed away.

### Halmos Verification Scope
Halmos verifies single-transaction (and, here, two-call commit-reveal) properties over symbolic
storage. It does NOT verify:
- **Events:** `Committed`/`Stamped` emission is unobservable to Halmos -- covered by the Forge suite.
- **Reentrancy:** not applicable (no external calls in commit/reveal/verify), but out of Halmos scope generally.
- **Gas limits:** all paths explored regardless of gas cost.
- **Deep-reorg reordering below the maturity window:** the 60-second `MIN_COMMIT_AGE` is the design's reorg margin; consensus-level reorg behavior is outside SMT reasoning.
- **Cryptographic hardness:** keccak256 preimage / second-preimage resistance is assumed (modeled as an injective uninterpreted function), not proven.
- **Compiler/deployment divergence:** proofs run under the Halmos profile (Shanghai, optimizer off); deployment uses Prague / optimizer 200. The proven properties are compiler-independent arithmetic and state invariants.

### Compositional Soundness
No decomposition was used -- every property is proven directly and exhaustively over its stated domain.

### Fuzz Limitations
FUZZ results are empirical (100,000 runs). Here they are complementary confirmation of properties that
are ALSO formally proven, so no property relies on fuzzing alone.

---

## Conclusion

**Total properties:** 57 symbolic proofs across 10 contracts (P0/P1/P2), derived from an 84-obligation adversarial coverage audit.
**Formally proven (Halmos/Z3):** 57 -- mathematical proof, no counterexample possible within the stated domains.
**Proven via composition:** 0 -- none required.
**Fuzz-verified (Forge):** 23 companions at 100,000 runs, 0 failures -- complementary to the proofs.
**Counterexamples found:** 0.

No vulnerabilities were discovered during formal verification. FileStamp's guarantees are all formally
proven: front-running resistance (an observer can neither claim a hash from a copied commitment nor
reuse an observed reveal, and cannot race a fresh commitment past the maturity delay), the exact
ordering and payload of every revert path, write-once immutability, faithful (creator, commit-time)
recording, maturity gating with an exact boundary, cross-key and cross-mapping isolation, sentinel
soundness, safe uint96 handling, and the absence of an ETH or unknown-selector surface. The remaining
considerations are scope statements (events, reorg/finality, cryptographic hardness, compiler
divergence), documented above.

---

## Disclaimer

This report was generated with the assistance of DinoSAT, an automated formal verification tool. It is
provided "as is" without warranty of any kind, express or implied. This report does not constitute a
security audit, and does not guarantee the absence of vulnerabilities, bugs, or exploits in the
verified contracts.

Formal proofs are valid only within the documented input domains (vm.assume bounds). Fuzz-verified
properties are empirical observations, not mathematical proofs. Properties outside the scope of this
report are not covered. These include: reentrancy (Halmos models single-call execution, not callback
chains), gas optimization (all paths explored regardless of gas cost), business logic correctness
(requires domain-specific invariants beyond arithmetic), economic incentive alignment (game-theoretic
analysis is outside SMT solving), and cross-contract interactions (Halmos verifies contracts in
isolation).

This tool is free to use. Users assume all risk associated with reliance on this report. The authors
accept no liability for any loss or damage arising from the use of this software or the information
contained in this report.

https://dinosat.com
