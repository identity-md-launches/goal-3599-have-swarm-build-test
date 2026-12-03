# Recovery control (target recovery-control)

Base revision: `adba108` (callback-settlement landed). Changed paths: `src/Changeme.sol`,
`test/Changeme.t.sol`, `test/lifecycle/Recovery.t.sol`, `test/security/CallbackSettlement.t.sol`,
`test/security/ProofBoundary.t.sol`, `test/security/RecoveryControl.t.sol` (new), this file.

## Model

Two kinds of attempt exist.

- **Canonical attempt**: its parent is proven on-chain (pooled dispatch, or a sponsored retry while the
  head is known, `parentProven == true`). It holds the single slot `activeAttempt` and becomes
  `headAttempt` when sent. Canonical builds are serialized: at most one runs.
- **Recovery candidate**: sent by `retry(parentJobId, maxPrice)` while the head is `Unknown`; its parent is
  supplied by the caller and is never treated as proof (`parentProven == false`). It is paid only by its
  sponsor. It never takes `activeAttempt`; its round is recorded in `recoveringRound` and any number of
  candidates for that round may run at once.

Invariant: `activeAttempt != 0` implies `recoveringRound == 0` (while a round recovers, the head is
`Unknown`, so neither pooled dispatch nor a canonical retry can start).

## State transitions

| From | Call / report | Condition | To |
|---|---|---|---|
| idle, head Open/Continue | `contribute`/`dispatch`/`proveJob` | pool >= live quote | canonical attempt active |
| canonical active (Pending/Refused/Failed) | `skip()` | `now >= sentAt + 1 day` | round Skipped, Pending -> Abandoned, then pooled dispatch if head known |
| canonical active (any non-success) | `retry("",…)` | head known (proven refusal), `now >= sentAt + 1 day` | new canonical sponsored attempt, same round |
| canonical active (any non-success) | `retry(parent,…)` | head Unknown, `now >= sentAt + 1 day` | active closed (Pending -> Abandoned), `recoveringRound = round`, candidate sent |
| idle, head Unknown (failed or overdue unproven success) | `retry(parent,…)` | open round non-empty | open round sealed, `recoveringRound = it`, candidate sent |
| idle, head known, open round full and pool < quote | `retry("",…)` | — | canonical sponsored attempt for the open round |
| `recoveringRound != 0` | `retry(parent,…)` | none (no lock, no wait) | another candidate for the same round |
| `recoveringRound != 0` | `skip()` | `now >= newestCandidate.sentAt + 1 day` | round Skipped, `recoveringRound = 0`, pending candidates become stale |
| pending canonical or pending candidate of `recoveringRound` | `onResult` | Intake-authenticated (intake-2) | Succeeded, version++, `headAttempt = id`, `activeAttempt = recoveringRound = 0` |
| pending canonical | `onFailure` | authenticated | Refused (status 1) or Failed; stays active until skip/retry after one day |
| pending candidate of `recoveringRound` | `onFailure` | authenticated | Refused/Failed; recovery stays open to other candidates; head unchanged |
| any other attempt | either report | — | `StaleCallback`; a still-Pending one is closed as Abandoned |
| Succeeded, unproven | `proveJob` | doc hash matches | job id recorded; dispatches only if it is `headAttempt` |

## Eligibility timestamps

- Active canonical attempt, whatever it reported (Pending, Refused, Failed): `sentAt + RECOVERY_DELAY`
  (liveness-4). Error `NotRecoverableYet(attemptId, readyAt)`.
- Unproven success (`headAttempt`): `settledAt + RECOVERY_DELAY` before the head becomes `Unknown`
  (unchanged; `HeadNeedsProof(headAttempt)` before).
- New candidate while a round recovers: immediately.
- Free skip of a recovering round: `newestCandidate.sentAt + RECOVERY_DELAY`, so every build gets its
  full day before it is abandoned.

## Trust boundary

- On-chain proof of a parent comes only from `proveJob` (hash-committed result document) or from a
  proven refusal (admission refused: no job created). API values (newest job id) are never proof.
- Contributors' pool is spent only on canonical attempts with a proven parent. Candidates are paid by
  their sponsor alone; a rejected or losing candidate is a sponsor-only loss. Exact approvals and
  receipts are unchanged.
- The first candidate success that Intake delivers becomes the version; the contract cannot check its
  parent (see recovery-r1).

## Finding dispositions

- **liveness-4 (high): fixed.** `_requireRecoverable` now applies `sentAt + 1 day` to every active status.
  A fast refusal/failure (including one a front-runner provokes) no longer opens retry/skip early.
- **funds-2 (medium): fixed (lock), with residual recovery-r1.** A wrong-UUID sponsor no longer acquires
  the sole recovery slot: candidates never hold `activeAttempt`, honest sponsors add their own candidate
  in the same block, and a failing/refused wrong candidate changes nothing. Not a documentation, price or
  rename change: the lock no longer exists for unproven parents.
- **recovery-r1 (medium, OPEN).** The protocol gives no on-chain evidence that a caller-supplied
  parent is the project's newest job. If a wrong-parent candidate is delivered successfully before the
  honest one, it becomes the canonical version (sponsor-funded only; old versions, pool and receipts
  intact; `parentProven == false` marks it). Concurrent candidates may also leave extra jobs in the
  project, so the proven head after recovery may not be the API's newest job. Needs an Intake/API proof
  of parent lineage or a requester decision.
- **recovery-r2 (low, open).** An attacker paying a full job price per candidate can postpone the free
  `skip()` of a recovering round by one day per candidate. Funded recovery remains open at all times.
- All other high/medium findings owned by other targets (queue capacity, funding exit, review) stay open
  as listed on the batch board; nothing here closes them.

## ABI changes for the site

- New views: `recoveringRound() -> uint256`, `newestCandidate() -> uint256`, `headAttempt() -> uint256`.
- `head()` is now derived from `headAttempt` and returns `Unknown` while `recoveringRound != 0`.
- `retry` with an unknown head returns a candidate id; `activeAttempt` stays 0. Show candidates as
  attempts of `recoveringRound` with `parentProven == false`.
- `skip()` also applies to a recovering round; `RoundSkipped.attemptId` is then the newest candidate.
- `HeadNeedsProof(attemptId)` now carries `headAttempt` (was `attemptCount`).
- Losing/late candidates end `Abandoned` when their report arrives (`StaleCallback`).
- Recovery after a refusal or failure now waits `sentAt + 1 day` (was immediate).

## Regression evidence

`forge test`: 148 passed, 0 failed. `test/security/RecoveryControl.t.sol` covers wrong-parent front-run,
repeated malicious candidates, candidate callbacks in both orders, wrong candidate winning first
(recovery-r1), failure/refusal one second before and exactly at one day, skip with no payment for
active and recovering rounds, silent anchors with stale late reports, and unprovable successes at
`settledAt + 1 day`. Runtime size: 22,866 bytes (limit 23,300, `test/Size.t.sol` unchanged).
