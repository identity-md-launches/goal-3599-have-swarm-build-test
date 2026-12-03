# skip() commits without the Intake (target skip-commit)

Base revision of this target: `3860bc2b6cd301d2cb9d5f48cc22fa78fd834746` (wave 5 trunk, before
this target). Changed paths: `src/Changeme.sol`, `test/security/SkipCommit.t.sol`,
`test/Changeme.t.sol`, `test/lifecycle/Recovery.t.sol`, `test/security/RecoveryControl.t.sol`,
this file and `README.md`. No configuration, dependency, order or deployment change.

## Finding (review-l1, high)

`skip()` closed the active attempt, marked its round `Skipped` and then called `_dispatch`, which
reaches `_send` and therefore `IntakeBinding.submit`: a live `priceOf` read, an exact IMD approval
and `requestWithFailure`. Every one of those can fail while the skip condition itself holds. A
revert anywhere in that path reverts the whole transaction, so the skip is undone.

The reachable case is a positive live quote with a reverting request: Intake prices the action but
refuses the submission (admission). `priceOf` answers, `availableFunding` covers the quote, and
`requestWithFailure` reverts; the caller cannot drop the stuck round for free at any point. A
failing `IMD.approve` (returns false, or the token reverts) has the same effect. Because
`skip()` is the only permissionless way out of an attempt that did not complete, a round could be
held open indefinitely by an Intake that prices but does not admit.

The old skip also made a second, quieter promise it did not need: on a healthy Intake it sent the
next round in the same transaction. That is spending a queued batch as a side effect of an
unrelated caller's action, and it is what made the failure above fatal to the skip.

## Reproduction (pre-fix code)

`test/security/SkipCommit.t.sol` builds the state and the doubles can be switched to each failure.
The pre-fix contract is reproduced by restoring the trailing `_dispatch(type(uint256).max, false)`
in `skip()`; on that code these tests fail:

| Test | Pre-fix result | Post-fix result |
|---|---|---|
| `testSkipCommitsWhenRequestRevertsUnderPositiveQuote` | reverts `RequestReverted()` | passes |
| `testSkipCommitsWhenApprovalFails` | reverts `ApprovalFailed()` | passes |
| `testHealthyIntakeSkipSendsNothing` | `slot not idle` (the skip sent round 2) | passes |
| `testSkipCommitsWhenQuoteReverts` | passes (old dispatch returned early) | passes |
| `testSkipCommitsWhenQuoteIsZero` | passes (old dispatch returned early) | passes |
| `testSkipCommitsWithSilentPendingAttempt` | passes (head Unknown: old dispatch returned early) | passes |
| `testSkipCommitsForRecoveringRound` | passes (head Unknown: old dispatch returned early) | passes |

The last four pass on both revisions; they are kept so that reintroducing a send in `skip()` cannot
pass unnoticed, and they pin the committed state for an unavailable quote, a zero quote, a silent
attempt and a recovering round.

Minimum reproduction, in words: attempt 1 is `Refused`, round 2 holds one 0.5 IMD receipt, one day
has passed, `priceOf(job.open@job-1, IMD)` is positive, `requestWithFailure` reverts. Pre-fix,
`skip()` reverts and attempt 1 stays active with round 1 still `Sent`. Post-fix, `skip()` marks
round 1 `Skipped`, closes attempt 1, emits `RoundSkipped` and returns; not one credit and not
`openPool` moves, and `intake.nonce()` does not change.

## Fix

`skip()` ends after `_rounds[roundId].state = RoundState.Skipped` and `emit RoundSkipped(...)`.
It makes no external call at all: no `priceOf`, no `approve`, no `requestWithFailure`, no IMD
transfer. Its only reads are the attempt's `sentAt` (for the one-day rule) and the round's number.
The next round is sent later by whoever wishes, through a call that is allowed to fail on its own:

- `dispatch()` — the ordinary path once the head is known and the Intake answers again;
- `contribute(...)` — admission dispatches the queue head when it becomes fundable;
- `proveJob(...)` — dispatches only when the proof named the head attempt.

No state, error, event or external signature changed. `RoundSkipped(round, attemptId, caller)` uses
the closed attempt's ID (or `newestCandidate` for a recovering round), as before.
`proveJob` and `proveJobOnly` are untouched. The one-day rule is unchanged and is still checked
first: at `sentAt + 1 day - 1` the call reverts `NotRecoverableYet(attemptId, readyAt)`, and a
call with neither an active attempt nor a recovering round still reverts `NothingToRecover()`.

Recovering rounds are closed the same way: `recoveringRound` returns to zero, the round is
`Skipped`, and candidates that are still pending become stale when they report (`StaleCallback`,
closed as `Abandoned` if still pending). `newestCandidate` keeps the last candidate ID.

## Consequences

- A refusal, a failure or a silent attempt can always be abandoned by anyone after its full day,
  whatever the Intake does, with no payment and no approval.
- A skipped round no longer spends the queue: the next round is sent only by an explicit call.
  The site must therefore call `dispatch()` after a successful skip.
- If `dispatch()` fails, nothing is lost: the skipped round stays skipped, the queued round stays
  queued with its credit and receipts, and the caller can retry `dispatch()` at any time, or the
  next `contribute` will try. No credit becomes unreachable.
- Refunds are unaffected: `refund(tokenId)` never relied on `skip()` (no quote, approval, sponsor
  or proof).
- The accounting invariant is untouched. `skip()` moves no IMD: `C + S = P + R + U`, and
  `openPool == U`, before and after.

## Site note

After a successful `skip()` transaction, send a `dispatch()` call in a second transaction (or let
the next contribution do it) and show the round as skipped in the archive either way. Do not
expect the round to be sent by the skip; a skip that lands is complete by itself. `skip()` is still
permissionless, so the bar can offer it to any connected wallet once
`block.timestamp >= attempt(activeAttempt).sentAt + 1 day` (or
`attempt(newestCandidate).sentAt + 1 day` while `recoveringRound != 0`).

## Checks

- `forge test` — 200 passed, 0 failed, 0 skipped (was 191 before this target).
- `forge build --sizes` — `Changeme` runtime **23,179 bytes**, down from 23,191, under the existing
  `test/Size.t.sol` ceiling of 23,300. The ceiling was not raised.
- `forge test --match-path 'test/security/SkipCommit.t.sol'` — 9 passed.

All checks run offline against the local doubles in `test/doubles` and `test/security`; no real
transaction, paid order or deployment was made. Mainnet `priceOf`/`requestWithFailure` behavior is
an external assumption until round one is observed.
