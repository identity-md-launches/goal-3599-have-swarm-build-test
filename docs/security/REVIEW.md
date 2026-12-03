# changeme release gate: independent closure of every finding (target closure)

**Result: PASS. Every high and medium finding is closed by a code fix whose original reproduction
now fails, or is refuted on the current code, or, for the one form that needs the Intake plane to
break its own published rule, is listed under "after deployment" in README and not counted.
Nothing was fixed in this target.**

## 1. What was reviewed

| | commit | `src` tree | `test` tree |
|---|---|---|---|
| Reviewed (trunk after skip-commit, parent-guard, fair-batches, recheck, repair) | `64e227cff9cefa1cc9b69a9f781bac89acd172b3` | `7894fa30a15ec2b406424eb32edd1910215ad60c` | `1b25dd7d264f2d60c7a68332a6015594cab8f568` |
| Base of the diff (the commit STATE.md and BOUNDARIES.md reviewed) | `30217fe521d15dace8042184fe12da5eb79ac2f3` | `9f0b89b059ed1cd798821e70efd1ff4e7971a55c` | `dc94130f1365a878b456fb4589169f8ce78323c6` |

Repository tree at the reviewed commit: `99ee75a53e761ecf17c0c8b7480e14ad90d854c9`. The `src` and
`test` trees are the same as at `1ac6800` (what RECHECK.md reviewed): recheck and repair changed only
documents.

The whole `src` and `test` diff `30217fe..64e227c` was read (12 files, +998/-70): in
`src/Changeme.sol` the `ParentSuperseded` guard (`_provenVersion`, `_newestProven`, written only in
`_proveJob`), `skip()` without its trailing `_dispatch`, `_roundCredit`, sealing in `contribute`,
`_retireUnderfunded`, `_payShortfall`, `_retire`, the new `_spendCredit(round, amount, funds)` and
`availableFunding` reading the stored sum; the tests `SkipCommit.t.sol` and `FairBatches.t.sol` (new),
four tests in `RecoveryControl.t.sol`, and the edits in `Changeme.t.sol`, `Size.t.sol`, `FundingExit`,
`FundingModel`, `Payments`, `Recovery`, `QueueCapacity`, `ProofBoundary`.

## 2. Who reviewed what

| Report | Target | Covered |
|---|---|---|
| PROOF, CALLBACKS, RECOVERY, QUEUE, FUNDING | remediation targets (implementers' own reports) | claims only, not evidence here |
| [STATE.md](STATE.md) | review-state, at `30217fe` | lifecycle, queue, accounting ids; named `review-l1`, re-rated `funding-r3` |
| [BOUNDARIES.md](BOUNDARIES.md) | review-boundaries, at `30217fe` | proof, callback and receipt ids; `bnd-1..3` |
| SKIP, RECOVERY (rev.), BATCHES | skip-commit, parent-guard, fair-batches | the three fixes (implementers) |
| [RECHECK.md](RECHECK.md) | recheck, at `1ac6800` | re-review of the three fixes; `recheck-1..4` |
| [REPAIR.md](REPAIR.md) | repair, at `9ab72a9` | nothing to repair |
| this file | closure, at `64e227c` | every id above, re-derived on the current code |

Independence: this run started from `64e227c` and changed only `docs/security/REVIEW.md`,
`docs/security/release.json` and `README.md`. It wrote no production change and no test since
`30217fe` (nor before). Every commit carries the shared `IdentityMD` author identity, so distinct
authorship cannot be shown from git metadata; this is an independent target review, not an attested
external audit. Offline doubles only: no transaction sent, no order placed, nothing deployed.

## 3. Method

- Each high and medium was re-derived on the current code: its original reproduction rebuilt in
  `test/scratch/Closure.t.sol` (deleted before submission; each scenario is stated below so it can be
  rebuilt on `test/lifecycle/Fixture.sol`), plus its durable regression test run by name.
- `forge test --no-match-path 'test/scratch/*' --match-test '<54 names below>'`: **54 named
  regression tests found and passed**, 0 missing, 0 failed.
- `forge test --match-path 'test/scratch/*'`: **10 passed** (reproductions in §4; for fixed items the
  assertion is that the original bad outcome does not happen).
- ABI diff `30217fe` -> `64e227c` by `forge inspect ... abi` on both trees: **added error
  `ParentSuperseded(uint256)`; nothing removed or changed** (`availableFunding` public -> external,
  same selector and signature).
- Intake rules read from https://imd.fun/docs/llms.txt ("Continuing a project (job.continue)" and
  "Refused").

## 4. Register

Severity is the highest earlier rating. "Fixed" means a code change makes the original reproduction
fail today. Line numbers are `src/Changeme.sol` at `64e227c`.

### 4.1 The 25 ids of the first review

| id | sev | code | impact | disposition |
|---|---|---|---|---|
| `liveness-1` | high | `_head` 706-723 (`NeedsProof` only until `settledAt + 1 day`), `retry` 318-362 | unprovable success froze the head | **fixed**. Repro rebuilt (scratch `testUnprovableSuccessRecovers`: success with `{"nojob":1}`, proof reverts, a day later a sponsor candidate builds version 2): no freeze. Tests `testUnavailableProofKeepsTimedRecovery`, `testDelayedSettlementCountsFromSettledAt`, `testUnprovableSuccessCandidateAtSettledPlusOneDay` |
| `funds-1` | high | `refund` 279-303 (no head, quote or Intake read) | queued IMD trapped behind that head | **fixed**. Same scratch test: the queued payer refunds 0.5 IMD a day later with no sponsor. Tests `testRefundDoesNotWaitForSuccessProofDeadline`, `testUnknownAndOverdueProofHeadsCannotBlockWithdrawal` |
| `intake-1` | high | `onResult` 428-448 stores `settledAt`; `_head` timeout | no provable parent after a jobId-less result | **fixed** (timed recovery). Tests `testUnprovableSuccessNeverSpendsPool`, `testUnavailableProofKeepsTimedRecovery` |
| `wishes-1` | high | `retry` 343-357, `refund` | wishes queued behind it stuck | **fixed**. Scratch `testUnprovableSuccessRecovers`. Tests `testUnprovableSuccessCandidateAtSettledPlusOneDay`, `testRefundOrderedFirstRemovesCreditAndWishFromLaterSend` |
| `none-1` | high | `retry` with empty parent before any version | first attempt unprovable stopped the project | **fixed**. Tests `testOversizedProofRejectedEvenWithMatchingHash`, `testUnavailableProofKeepsTimedRecovery`, `testUnprovableSuccessCandidateAtSettledPlusOneDay` |
| `liveness-4` | high | `_requireRecoverable` 698-702 | fast failure made retry/skip immediate | **fixed**. Scratch `testLiveness4`: refused at `sentAt`; at `sentAt+1d-1` skip and retry revert; at `sentAt+1d` skip commits. Tests `testReportedFailureRecoveryBeforeAndExactlyAtOneDay`, `testRefusalWaitsOneDayThenSkipsWithoutPayment`, `testReportedFailureRetryWaitsExactlyOneDayFromSend` |
| `liveness-2` | medium | `refund` 279-303 | credit exit needed a sponsor | **fixed**. Scratch `testUnprovableSuccessRecovers` (refund without sponsor). Test `testRefundExactlyAtDayWithoutApprovalIntakeOrSponsor` |
| `liveness-3` | medium | `contribute` 257, `_advanceTail` | 51st wish denied while a build waits | **fixed**. Scratch `testLiveness3`: 51 wishes of 0.1 admitted behind a pending build. Tests `testPendingAdmits51And101ThenDispatchesInOrder`, `testSaturatedNeedsProofAndUnknownRecoverAndSkipInOrder` |
| `liveness-5` | medium | `_requirePrice` in `contribute` 239-243 | money taken with no sold job | **fixed**. Scratch `testLiveness5`: zero open quote, `contribute` reverts. Tests `testRejectZeroOpenQuoteBeforePayment`, `testRejectZeroContinueQuoteWhilePendingAndNeedsProof`, `testAbsentRevertingAndMalformedPricesRejectNewPaymentsButNeverBlockRefunds` |
| `liveness-6` | medium | `onResult` URI cap 444-447 | long URI broke the 200,000 stipend | **fixed**. Tests `testOversizedUriSettlesWithCappedEvent`, `testStipendHeadroom` (no callback work added since `30217fe`) |
| `funds-2` | medium | `retry` 342-361 (candidates never take `activeAttempt`) | wrong-parent retry locked out honest recovery | **fixed**. Scratch `testFunds2`: a wrong-parent candidate, then an honest one in the same block; the honest success becomes head. Tests `testWrongParentFrontRunDoesNotLockHonestRecovery`, `testRepeatedMaliciousCandidatesKeepHonestPathOpen` |
| `funds-3` | medium | `fundShortfall` 271-273, `_payShortfall`, `_dispatch` | full underfunded batch blocked the queue | **fixed**. Scratch `testFunds3`: quote 10 IMD, 50 x 0.1 seal round 1, the 51st goes to round 2, `fundShortfall(1, 5 IMD)` pulls exactly 5 IMD and sends. Tests `testOnlyOldestFullBatchCanReceiveExactShortfall`, `testFullBatchShortfallUsesMatureUnclaimedCreditFirst` |
| `intake-2` | medium | `_callbackAttempt` 475-480, `IntakeBinding.requireCompletedOwnRequest` | outsider request settled our pending one | **fixed**. Tests `testOutsiderSuccessCannotSettlePendingRequest`, `testOutsiderFailurePathCannotFailPendingRequest`, `testDirectIntakeSenderCallsNeedIntakeCompletion`, `testIntakeRecordMustNameThisContractAndSelector` |
| `wishes-2` | high | `_topLevelJobId` (Yul) | escaped `jobId` alias proved a wrong parent | **fixed**. The original reproduction is durable: `testLegacyParserProvedWrongParentForEscapedAlias` runs it against the pre-fix parser (succeeds there) and the current parser rejects it: `testEscapedAliasAfterLiteralRejected`, `testEscapedAliasBeforeLiteralRejected` |
| `funds-4` | info (unrated) | `_live` 464-472 | a late or losing job can still change off-chain project/ENS state | **after deployment** (README). Contract ignores stale callbacks (`testHonestSuccessFirstThenWrongCandidateSuccessIsStale`); off-chain effect needs a live order |
| `funds-5` | low (unrated) | no sweep by design | IMD sent outside `contribute` is stranded | **accepted low**: an ownerless contract with no sweep cannot have an owner withdrawal; no contributor credit is affected (`testDirectTransfersRemainOutsideCreditAndCannotBeSwept`). README says not to send directly |
| `intake-3` | low | Intake's own `callbackGas` | a lowered stipend stops versions | **accepted low** (privileged Intake setting; skip/retry/refund keep working, `testReducedStipendIsUndeliveredAndRecoverable`); real stipend is after deployment (README) |
| `intake-4` | info | URI cap; zero stipend | long URI / suppressed stipend | **accepted info**; `testSuppressedStipendIsUndeliveredAndRecoverable` |
| `wishes-3` | low | JSON delimiter bitmap | `{"jobId":..]` accepted | **fixed** (`testRootClosingBracketRejected`) |
| `receipt-1` | low | `WishOrders._escapedLength` | backslash in wishes | **fixed** (`testRejectsBackslashWishes`) |
| `receipt-2` | low | none possible | unmoderated text | **accepted low**: moderation needs an owner; wishes cannot leave the order block; site renders text only |
| `receipt-3` | info | ERC-721 self-transfer | none | **refuted** (matches EIP-721) |
| `receipt-4` | info | `tokenURI` gas | bounded | **accepted info** |
| `receipt-5` | info | `retry`, `fundShortfall` mint nothing | sponsors get no NFT | **accepted info**: every wish contribution mints; a sponsorship adds no wish |
| `receipt-6` | info | `mintedAt` uint32, compact JSON | cosmetic | **accepted info** |

### 4.2 Recovery, funding and review ids

| id | sev | code | impact | disposition |
|---|---|---|---|---|
| `review-l1` | high | `skip` 372-388 | skip reverted when the next request reverted, so a refused round could not be skipped | **fixed** (skip-commit). Original repro rebuilt (scratch `testReviewL1Original`): version 1 proven, attempt 2 refused, round 3 fully funded, warp a day, `requestWithFailure` mocked to revert, `skip()`: it now **commits** (attempt slot 0, round 2 `Skipped`, pool unchanged); `dispatch()` reverts atomically under the mock and sends round 3 once cleared. Tests `testSkipCommitsWhenRequestRevertsUnderPositiveQuote`, `testSkipCommitsWhenQuoteReverts`, `testSkipCommitsWhenQuoteIsZero`, `testSkipCommitsWhenApprovalFails`, `testSkipCommitsWithSilentPendingAttempt`, `testSkipCommitsForRecoveringRound` |
| `funding-r3` | medium | `contribute` 252-257, `_spendCredit`, `_retireUnderfunded` | 50 x 0.1 at a 0.5 quote: one round charged five wishes, 45 rode free and refunded | **fixed** (fair-batches). Original repro rebuilt (scratch `testFundingR3Original`): with a build running, 50 x 0.1 seal into ten rounds of five (`openRound == 13`); after the build, round 3 is sent with 5 wishes, all five credits 0, refund reverts `NoCredit`; the sixth wish is in round 4. Tests `testFiftyWishesBehindRunningBuildFormTenFullyPaidRounds`, `testOnlyTheLastReceiptKeepsChange` |
| `recovery-r1` (superseded parent) | medium | `retry` 329-331 | an Unknown-head retry could name an older proven job | **fixed** (parent-guard). Scratch `testRecoveryR1Superseded`: JOB1 and JOB2 proven, attempt 3 skipped, `retry(JOB1)` reverts `ParentSuperseded(1)` before payment; `retry(JOB2)` accepted. Tests `testRetryRefusesSupersededProvenParents`, `testOlderVersionProvenLateIsRefused`, `testLateProvenJobRefusedUnlessNewestAndSentCandidateUntouched` |
| `recovery-r1` (STATE's unseen parent) | medium | `retry` | an arbitrary never-seen parent wins | **after deployment, not counted** (README). Scratch `testRecoveryR1UnseenParentStillRunsOnDoubles` still passes because the doubles accept any parent. The published rule refuses it: "`parentJobId`: the project's newest job"; "Only the wallet that paid for the project (`paidBy` on the parent) ... another wallet is `403 payer_not_owner`"; "What continues: a paid job that is completed ... or blocked, the newest of its project ... Anything else is a `422`"; Refused includes `invalid_parent`. Only a live paid order can show acceptance. Durable `testWrongCandidateSuccessFirstWinsWithSponsorFundsOnly` shows it costs only the sponsor |
| `recovery-r2` | low | `retry` 361 (`newestCandidate` resets skip clock) | paid candidates postpone free skip | **accepted low**: each postponement costs a full job price; refunds unaffected |
| `recovery-r3` | medium | `_head` 718-720 | refused continuation looped on a stale parent after candidates | **fixed**. Tests `testRefusalAfterCandidatesMakesHeadUnknown`, `testLateProofDuringRecoveryCannotLoopOnRefusedParent` (the original refusal-loop sequence now yields head Unknown) |
| `funding-r1` | medium | `_spendCredit` (age-independent) | credit older than a day stopped funding its wish | **fixed**. Tests `testWaitingPastDeadlineCannotBuyAFreeWish`, `testSendOrderedFirstSpendsMatureCreditExactlyOnce` |
| `funding-r2` | medium | same | batch spread over days never reached the quote | **fixed**. Tests `testBatchSpreadOverManyDaysStillSendsAtFullPrice`, `testQueuedMatureCreditFundsNextBatchAfterStallClears` |

### 4.3 Ids named by the re-reviews, and this one

| id | sev | code | impact | disposition |
|---|---|---|---|---|
| `bnd-1` | high | = `review-l1` | | **fixed** (above) |
| `bnd-2` | info | `RoundBuilt` 7-field signature | indexers must use the new topic0 | **accepted info** (site uses current ABI) |
| `bnd-3` | info | label mismatch for `intake-4` | none | **accepted info** |
| `recheck-1` | low | `retry` guard has no record of unproven jobs | an abandoned pre-v1 project head (paid by changeme, so the rules admit it) can win an Unknown-head race | **accepted low**: precondition not attacker-controlled, attacker pays a full job, result is still a build of the wishes, all versions archived. README: show versions by request and CID. Precondition is after deployment |
| `recheck-2` | low | `_retireUnderfunded` | a quote rise after sealing strands the batch until someone pays the gap or it retires a day after its newest receipt | **accepted low**: credit stays refundable; site offers `fundShortfall` |
| `recheck-3` | low | `refund` 288-291 | refunding change of a `Sent` round marks the wish cancelled and drops it from a sponsor's retry | **accepted low**: no funds lost, nothing freezes |
| `recheck-4` | info | `_spendCredit` dust; `RoundSkipped(round,0,…)` ambiguity; sealing contribute reverts while Intake refuses requests | dust / indexing / no commit | **accepted info** |
| `closure-1` (new) | info | `retry` 352 | when the oldest waiting round is wholly cancelled, an Unknown-head `retry` reverts `EmptyRound` until someone calls `dispatch()`, which retires that round first (scratch `testUnprovableSuccessRecovers` shows retry reverts, `dispatch()` retires it, retry then succeeds) | **accepted info**: one extra free call, no freeze; the site should call `dispatch()` before offering retry |

New-fault search on the diff: sealing price is the admission quote (max of open/continue when both are
read); `topUp` only for a sealed round (`roundId < openRound`); `_spendCredit` keeps `take <= rem`,
divides only when `funds >= amount > 0`, and ends with the stored round credit at `funds - amount`;
`_retire` and `_retireUnderfunded` touch one round; the parent guard is written only from a proven
`Succeeded` attempt and cannot refute the newest proven job. No new high or medium found.

## 5. After deployment (in README, not counted)

- `recovery-r1` unseen-parent form: needs the Intake to accept a `job.continue` parent its rule
  refuses (`invalid_parent` / `payer_not_owner` / 422). Only a live paid order can show it.
- Whether a failed or blocked `job.open` leaves a job usable as a parent (`recheck-1` precondition).
- `funds-4`: off-chain project/ENS effect of late or losing jobs.
- Real admission, `Completed` before callback, the 200,000 gas delivery (`intake-3`), full URI
  retrieval, CID publication and ENS timing.

## 6. Checks run

- `forge test`: **216 passed**, 0 failed, 0 skipped (23 suites), without scratch.
- `forge test --no-match-path 'test/scratch/*' --match-test '<54 names>'`: 54 passed (9 suites).
- `forge test --match-path 'test/scratch/*'`: 10 passed.
- `forge build --sizes`: Changeme runtime **23,728 bytes**, initcode 23,832 (ceiling 23,800 in
  `test/Size.t.sol`, target <= 24,200, EIP-170 24,576).
- `forge inspect` ABI on `30217fe` and `64e227c`: only `ParentSuperseded(uint256)` added.
- `forge test && grep -Fxq "OPEN HIGH/MEDIUM: 0" docs/security/REVIEW.md`: exit 0.

OPEN HIGH/MEDIUM: 0
