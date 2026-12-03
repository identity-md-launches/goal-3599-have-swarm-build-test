# Callback settlement: findings, fixes and residual trust

Target `callback-settlement` of batch `changeme-remediation`.
Base revision: `c40de38a3f67fc3bb2f4f1526c226b8b82d8ded6`.
All runs used offline local doubles (`test/doubles/IntakeDouble.sol`, `IMDDouble.sol`) etched at the
fixed mainnet addresses. No real transactions were sent and no paid rebuilds were placed.

## Findings and dispositions

| ID | Severity | Disposition |
|----|----------|-------------|
| intake-2 | medium | **Fixed.** A callback settles a request only after four checks: the caller is Intake, the ID is one of this contract's recorded requests, Intake's `requests(id)` shows `payer == this`, `callbackTarget == this`, `callbackSelector == onResult.selector` and `completed == true`, and the attempt is still the active pending one. |
| liveness-6 | medium | **Fixed.** `onResult` copies at most `MAX_CALLBACK_URI_BYTES = 256` URI bytes into `RoundBuilt`, and records the full length in `uriLength`. A long URI no longer rejects an otherwise valid completion. |
| intake-3 | low | **Covered by tests, no code change needed.** If Intake delivers a reduced stipend, the callback runs out of gas and the request ends completed but undelivered. The attempt stays `Pending`, and anyone can retry or skip it one day after it was sent. |
| intake-4 | info | **Covered by tests, no code change needed.** A suppressed (zero) stipend behaves the same as a reduced one, with the same one-day recovery. |

Neither callback parses proofs, dispatches builds or iterates over wishes. Each does a fixed number of
storage writes, one static call to `Intake.requests` (Intake is warm because it is the caller), and
one event.

## Exploit reproductions (on the base revision, before the fix)

These were run against the base revision using a scratch test that was not delivered.

1. **X-for-R (intake-2).** An outsider pays for request X, with its callback set to changeme
   `onResult`. The writer completes X with `args = abi.encode(R, hash, uri)`, where R is changeme's
   pending request. Result: `delivered = 1`, `versionCount = 1`, while
   `Intake.requests(R).completed = 0`. R was settled before it completed.
2. **Long URI (liveness-6).** A genuine completion of R with a 65,536-byte URI gave
   `delivered = 0`: copying the URI into the event did not fit the 200,000 gas stipend.

After the fix, case 1 reverts inside the callback with `RequestNotCompleted(R)`. Intake records it
as undelivered and R stays pending (`testOutsiderSuccessCannotSettlePendingRequest`). Case 2 delivers
and settles (`testOversizedUriSettlesWithCappedEvent`).

## URI retrieval rule

- `RoundBuilt(round, attemptId, version, requestId, resultHash, uri, uriLength)`:
  - If `uriLength <= 256`, `uri` is the full URI the callback received.
  - If `uriLength > 256`, `uri` holds only the first 256 bytes.
- The full URI is the `uri` field of Intake's
  `Completed(bytes32 indexed requestId, uint8 status, bytes32 resultHash, string uri, bool delivered)`
  event. Filter on the same `requestId` (topic 1) at the Intake address; it is emitted in the same
  transaction. It is also in the callback calldata of that transaction.
- The test checks that Intake's `Completed` event carries the full 65,536-byte URI and that
  changeme's event carries the 256-byte prefix with `uriLength = 65536`.
- Note: the URI points to the result document, not necessarily to the site. The site's content is
  still identified by `resultHash` and the proven `jobId`.

## Tests (`test/security/CallbackSettlement.t.sol`, plus changes to existing tests)

| Test | Shows |
|------|-------|
| `testOutsiderSuccessCannotSettlePendingRequest` | The X-for-R exploit is refused, and the genuine completion of R still settles and proves. |
| `testOutsiderFailurePathCannotFailPendingRequest` | Outsider X with `onFailure` as its success selector and R's args is refused. Outsider failure hooks are bound to X by Intake, so changeme sees an unknown ID. |
| `testDirectIntakeSenderCallsNeedIntakeCompletion` | Even a call from the Intake address cannot settle an uncompleted request. The caller check still runs first. |
| `testIntakeRecordMustNameThisContractAndSelector` | A wrong payer, target or selector in Intake's record is each rejected. A correct completed record settles. |
| `testUnknownReplayedAndStaleIds` | An unknown ID reverts. A replay through Intake reverts with `AlreadyCompleted`. A replay of settled R1 carried in another completion is reported as stale, and version 1 and active attempt 2 are unchanged. |
| `testLateReportOfAbandonedAttemptIsStale` | A late success for an abandoned attempt does not create a version or touch the current attempt. |
| `testCompletedButUndeliveredKeepsOneDayRecovery` | If Intake completes R with junk args, R stays pending, `skip` reverts with `NotRecoverableYet` until one day after it was sent, and a retry then rebuilds the round. |
| `testReducedStipendIsUndeliveredAndRecoverable` | intake-3: with a 30,000 gas stipend the callback is undelivered and recoverable after one day. |
| `testSuppressedStipendIsUndeliveredAndRecoverable` | intake-4: with a zero stipend, a failure completion is undelivered and recoverable after one day. |
| `testResidualWriterTrust` | The residual trust described below, shown as passing behaviour. |
| `testOversizedUriSettlesWithCappedEvent`, `testUriAtCapIsEmittedWhole` | The liveness-6 cap and the 256-byte boundary. |
| `testStipendHeadroom` | The smallest stipend that still delivers, found by binary search with changeme, IMD and Intake cooled. |
| `test/Changeme.t.sol::test_OnResultGasBounded` | Changed: it now completes through `IntakeDouble.complete` under the exact 200,000 stipend, and also shows that a direct call for an uncompleted request reverts. |

`test/doubles/IntakeDouble.sol` gained a fixture-only `setCallbackGas(uint64)` (owner only). Nothing
else in the double's completion logic changed.

## Measured stipend headroom (cold accounts and slots, `forge test -vv`)

| Callback | Smallest stipend that delivers |
|----------|-------------------------------|
| first `onResult` (every version slot goes from zero to nonzero) | 101,124 |
| first `onResult` with a 64 KiB URI | 102,828 |
| later `onResult` | 84,024 |
| `onFailure` | 42,262 |
| stale `onResult` | 12,795 |

The worst case is 102,828, which leaves **97,172 gas of headroom** under the 200,000 stipend. The
test requires at least 50,000.

## Residual protocol trust (not fixed; it cannot be fixed on-chain)

- **The writer chooses the result.** `resultHash` and the URI are whatever the writer reports. A
  wrong hash only makes the version unprovable: the head becomes `NeedsProof`, and after one day it
  falls back to caller-funded recovery.
- **Settlement of a request that is completed but not yet delivered can arrive through another
  completion.** Once Intake marks R completed (for example, if the writer passed junk args), a
  later completion of an outsider X whose callback points at changeme can carry R's success or
  failure args, and changeme accepts them while R is still active. The binding prevents
  substitution only while a request is still pending. It cannot see which outer completion
  carried the args. Only the Intake writer can do this, and it is the same trust as choosing R's
  result directly.
- **Delivery depends on the writer.** The writer can complete without delivering (junk args,
  reduced or suppressed stipend). Liveness then rests on the one-day `retry`/`skip`, which nothing
  can block.
- **Intake's `requests` getter is trusted** to reflect its own state. Intake is the fixed, verified
  v2 contract.

## Observations that need the real deployment (for the final README, not local release gates)

- Confirm that mainnet Intake's `requests(id)` returns `(payer, callbackTarget, callbackSelector,
  completed)` in that order, and that `completed` is set before the callback is made, as the double
  does. If `completed` were set only after the callback, every genuine success would revert and
  rely on the one-day recovery. The verified-ABI evidence and the double both show it is set first,
  but this should be checked on the first real completion.
- Confirm that the live `callbackGas()` is 200,000 and record the gas the first real `onResult` uses.
- Confirm that Intake's `Completed` event carries the full URI. Indexers and the site should read
  the full URI from it whenever `uriLength > 256`.

## ABI changes

- Event `RoundBuilt` gained a trailing `uint256 uriLength`. Its `uri` field now holds at most 256
  bytes. New topic0: `RoundBuilt(uint256,uint256,uint256,bytes32,bytes32,string,uint256)`.
- New constant getter `MAX_CALLBACK_URI_BYTES() -> 256`.
- New error `RequestNotCompleted(bytes32)`, declared in `IntakeBinding` and raised by both
  callbacks.
- No function signatures changed.

## Checks

- `forge test`: 139 passed, 0 failed (10 suites).
- `forge build --sizes`: Changeme runtime is 22,696 bytes (limit 23,300; base was 22,272).
- Configuration and `test/Size.t.sol` are unchanged.
