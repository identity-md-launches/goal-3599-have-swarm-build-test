# Bounded FIFO wish batches

Base revision `b745b22f6ea254a072adf1c71d081746413fec01` (recovery-control landed).

| Finding | Disposition |
| --- | --- |
| liveness-3 (medium) | Fixed. The 50th wish closes admission to that batch and opens a fresh tail. Pending, NeedsProof, Unknown and underfunded heads do not cap aggregate admission. |
| funds-3 (medium) | Fixed. Anyone can fund exactly the shortfall of the oldest full batch and send it atomically at the live quote. |

## Admission, dispatch and recovery

- `openRound()` is the collecting tail. `nextRound()` is the oldest unsent round. The waiting interval is contiguous. Rounds before the tail in that interval are full. When the queue is empty, both cursors name the empty tail.
- Every successful wish payment appends one receipt to the tail. The 50th receipt advances the tail. A partial tail that is sent advances the tail too. Receipt IDs of each round remain contiguous and `roundWishes` returns them in mint order.
- `contribute` attempts immediate dispatch when its own batch is at the head. Its `maxPrice` caps the job quote for that dispatch. A contribution to a later batch only appends. `dispatch()` and the existing automatic dispatch after proof or skip consider one head at a time. A later batch's IMD cannot fund an earlier batch or let it leapfrog.
- Dispatch requires an idle canonical attempt slot and a known head. `retry` and `skip` preserve the existing one-day recovery rules. Starting recovery for a waiting round dequeues the oldest batch exactly once. Subsequent candidates or retries use that same round and are fully sponsor-funded. Callback settlement and version selection retain their prior serialization and stale-callback rules.
- Admission and cursor updates touch a fixed number of records. A send loads and encodes at most one batch of 50 wishes. No call has work proportional to the backlog. Wish validation, the 50-wish and 16,384-byte request limits, fixed mainnet addresses, live quote recheck and exact temporary approval remain in force.

## Funding and refund handoff

- `fundShortfall(roundId, maxShortfall)` requires the specified round to be the current head, exactly 50 wishes, a known project head, no running canonical build and a live quote above that batch's own contributions. The sponsor authorizes at most `maxShortfall` IMD wei and pays precisely `quote - round.contributed`. The sponsor transaction adds no wish and mints no receipt. It reverts atomically if terms change or submission fails. A falling quote at or below the batch's total allows ordinary `dispatch()`.
- For an ordinary dispatch, the quote consumes that batch's principal in receipt mint order. It can consume one receipt partially. A shortfall dispatch consumes the full batch principal and the exact sponsor payment. A fully sponsored recovery does not consume contribution principal.
- Each receipt has a cumulative round-local principal endpoint `_receiptEnd[tokenId]`. `_roundSpent[roundId]` records the contribution-funded portion of its first send and stays unchanged through retries and skips. The receipt's remaining principal is its interval above that spent prefix, capped by its original amount paid. `unspentContribution(tokenId)` reports this amount even for archived rounds. Attribution follows the original `contributorOf(tokenId)` across ERC-721 transfers. For example, if two 0.4 and 0.1 IMD receipts fund a 0.3 IMD quote, each keeps 0.1 IMD attributed to its contributor.
- `openPool()` totals all remaining attributed principal, including archived amounts. Tracked accounting satisfies `totalContributed + totalSponsored = totalSpent + openPool`. Later sends use only the selected batch's contributions. Refund eligibility, withdrawals and claim accounting belong to the funding-exit target. Pending unspent principal can still fund its own batch. After a batch leaves the queue, its remaining principal cannot be spent by dispatch or retry.

## ABI and integration

- Added `nextRound()`, `unspentContribution(uint256)`, `fundShortfall(uint256,uint256)` and `proveJobOnly(uint256,bytes)`.
- Added `ShortfallFunded(round, sponsor, amount)` and `ShortfallUnavailable()`. Removed `RoundFull(uint256)`. An exceeded `fundShortfall` cap reports `PriceAboveMax(actualShortfall, maxShortfall)`. `RoundSent.sponsor` identifies the sponsor for mixed-funded sends as well as fully sponsored retries. The new event identifies the sponsor's exact share.
- `round(...).contributed` and `attempt(...).paid` widen from `uint128` to `uint256`. Selectors are unchanged. Receipt fields and art are unchanged. For dispatch readiness, use the head round and its own contributions instead of the aggregate `openPool`.
- `proveJob` retains automatic dispatch. `proveJobOnly` uses the same validation and records the same proof, and callers can then dispatch in a separate transaction. This also lets the proof settle independently of Intake availability.

## Checks and measurements

- `forge test` passed 160 tests across 17 suites. Existing receipt, callback, lifecycle, proof and size tests remain. Tests that previously depended on surplus carry now independently fund the waiting batch and still check the same parent and recovery transitions.
- `QueueCapacity.t.sol` covers 51 and 101 pending contributions, admission through saturated NeedsProof and Unknown queues, FIFO send/recovery order, stale settlement after skip, wish and receipt identity, shortfall cap and exact payment, and transferred receipt attribution. The longest escaped continuation body measured **14,941 bytes** with 50 wishes.
- `forge build --sizes` reports **23,275 bytes** of deployed Changeme runtime, 25 below the 23,300-byte project ceiling. Existing compiler settings and `test/Size.t.sol` are unchanged.
- `forge test --match-path 'test/queue/*.t.sol' -vv` passed 10 tests. The gas fixture uses the same Intake double for request validation, registration, IMD forwarding and events, with observation-only allowance and body recording compiled out. These are local execution measurements around calls after fixture setup. Transaction intrinsic gas and actual mainnet execution are outside the measurements.

| Measured call | Gas |
| --- | ---: |
| Full 50 × 140-byte quote-heavy continuation with exact shortfall | 8,616,205 |
| Same request with 501 later wishes queued | 8,616,205 |
| Full 50 × 140-byte continuation with late-checked punctuation and exact shortfall | 11,511,854 |
| Worst measured request path, a 140-byte wish closing and sending the late-punctuation batch | 11,904,377 |
| Maximum-size proof with `proveJobOnly` | 10,398,894 |
| Same proof with the full late-punctuation continuation in one call | 21,828,440 |

The measured combined proof and dispatch exceed the 16,777,216 transaction limit. Submit `proveJobOnly` and then `dispatch` separately for that case. The separated path was exercised with the same proof and batch. [EIP-7825](https://eips.ethereum.org/EIPS/eip-7825)

## Scope and unresolved issues

Changed `src/Changeme.sol`, `test/Changeme.t.sol`, `test/doubles/IntakeDouble.sol`, `test/lifecycle/Fixture.sol`, `test/lifecycle/Payments.t.sol`, `test/lifecycle/Recovery.t.sol`, `test/security/ProofBoundary.t.sol`, `test/queue/QueueCapacity.t.sol`, `test/queue/RequestGas.t.sol` and this document. The handoff result is `artifacts/goal/batches/changeme-remediation/items/queue-capacity/result.json`.

The funding-exit target owns withdrawals. Recovery-r1 (caller-supplied parent lineage) and recovery-r2 (candidate-funded skip postponement) remain as described in [RECOVERY.md](RECOVERY.md). Checks used offline doubles. No deployment, paid order or live transaction was performed.

Source files remain in the checkout. Git could not create its index lock because repository metadata is read-only. All reported results come from the local checks.
