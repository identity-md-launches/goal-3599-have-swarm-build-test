# Recovery control (target recovery-control)

Base revision of the target: `adba108` (callback-settlement landed). A first pass landed as
`0b38aa4`; the follow-up built on `0b38aa4` adds the recovery-r3 fix. Changed paths over both:
`src/Changeme.sol`, `test/Changeme.t.sol`, `test/lifecycle/Recovery.t.sol`,
`test/security/CallbackSettlement.t.sol`, `test/security/ProofBoundary.t.sol`,
`test/security/RecoveryControl.t.sol`, this file. The follow-up changes only `src/Changeme.sol`,
`test/security/RecoveryControl.t.sol` and this file.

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
| pending canonical continuation | `onFailure` status 1 | `newestCandidate != 0` | Refused; head `Unknown` (recovery-r3), recovered as above with a caller-named parent |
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

## Head after a refusal

- Refused `job.open`: head stays `Open`.
- Refused continuation, no candidate ever sent (`newestCandidate == 0`): head stays `Continue` with
  the same parent, as before.
- Refused continuation after any candidate was sent: head is `Unknown`. The pool waits and a sponsor
  names the parent. This also applies when the refusal had another cause; the contract cannot tell.

## Trust boundary

- On-chain proof of a job id comes only from `proveJob` (hash-committed result document). A proven
  refusal shows only that no job was created. Neither shows that a job is still the project's newest. API values (newest job id) are never proof.
- Contributors' pool is spent only on canonical attempts with a proven parent. Candidates are paid by
  their sponsor alone; a rejected or losing candidate is a sponsor-only loss. Exact approvals and
  receipts are unchanged.
- The first candidate success that Intake delivers becomes the version; the contract cannot check its
  parent (see recovery-r1). Once that winner's job id is proven, pooled rounds continue from it, so
  contributors' money can then follow a lineage that began with a caller-supplied parent.

## Finding dispositions

- **liveness-4 (high): fixed.** `_requireRecoverable` now applies `sentAt + 1 day` to every active status.
  A fast refusal/failure (including one a front-runner provokes) no longer opens retry/skip early.
- **funds-2 (medium): fixed (lock), with residual recovery-r1.** A wrong-UUID sponsor no longer acquires
  the sole recovery slot: candidates never hold `activeAttempt`, honest sponsors add their own candidate
  in the same block, and a failing/refused wrong candidate changes nothing. Not a documentation, price or
  rename change: the lock no longer exists for unproven parents.
- **recovery-r1 (medium, partly fixed; residual open).** The Intake plane's rule ("Continuing a project"
  in https://imd.fun/docs/llms.txt) admits a continuation only from the paying wallet and only from the
  project's newest job. Guard: `proveJob` records `keccak256(jobId) => version` and the newest proven
  version; `retry` with an unknown head reverts `ParentSuperseded(version)` before any payment when the
  named parent equals the proven job id of any version but the newest proven one. Unseen ids, the newest
  proven id and unproven jobs (including a blocked job, which is on no chain) are still sent as
  candidates. The record is written only in `proveJob`, never in a callback (callback gas unchanged). A
  job proven late is refused from then on unless it is the newest proven; a candidate already sent is
  untouched. Remaining: the plane accepting a parent its own rule refuses (a wrong but unseen or
  unproven parent winning as a version) is visible only on a live order; sponsor-funded only, medium.
- **recovery-r3 (medium, fixed).** Found in review of `0b38aa4`. Candidates can create jobs newer
  than the head the contract holds (a losing candidate, or an old success proven while its round
  recovers). A refused continuation kept that same parent as a known head, so every later `skip()`
  or `retry("")` named it again, with no way to supply another: the site could stay stuck while the
  pool paid one refused send per round. Now such a refusal makes the head `Unknown`. The first send
  against a stale parent can still happen once, and is paid from the pool if pooled; whether Intake
  returns that payment is not modelled by the doubles.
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
- `newestCandidate()` is never cleared; read it as current only while `recoveringRound() != 0`.
- After any candidate was sent, a refused continuation reports `head() == Unknown`: `retry` then
  needs a parent (`ParentRequired` if empty once a version exists) and `dispatch` returns false.
- `HeadNeedsProof(attemptId)` now carries `headAttempt` (was `attemptCount`).
- Losing/late candidates end `Abandoned` when their report arrives (`StaleCallback`).
- Recovery after a refusal or failure now waits `sentAt + 1 day` (was immediate).

## Regression evidence

All runs use the offline doubles; no real transaction or paid build.

- `forge test`: 150 passed, 0 failed (11 suites).
- `forge build --sizes`: Changeme runtime 22,875 bytes (limit 23,300; `test/Size.t.sol` and
  configuration unchanged).

`test/security/RecoveryControl.t.sol` covers wrong-parent front-run, repeated malicious candidates,
candidate callbacks in both orders, a wrong candidate winning first (recovery-r1), failure/refusal
one second before and exactly at one day, skip with no payment for active and recovering rounds,
silent anchors with stale late reports, unprovable successes at `settledAt + 1 day`, and
recovery-r3 (`testRefusalAfterCandidatesMakesHeadUnknown`,
`testLateProofDuringRecoveryCannotLoopOnRefusedParent`; both failed on `0b38aa4` with `head mode`).

The root `README.md` still describes the earlier recovery rules (immediate retry after a failure,
refusal always keeps the head). It is outside this target's paths and needs updating by its owner.
