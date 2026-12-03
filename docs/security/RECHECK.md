# Independent re-review of the three fixes (target recheck)

**Result: the three findings STATE.md listed as open (`review-l1` high, `recovery-r1` medium,
`funding-r3` medium) no longer reproduce in their counted form. No new high or medium finding.
Four new low/info findings are below. Nothing was fixed in this target.**

## What was reviewed

| | commit | `src` tree | `test` tree |
|---|---|---|---|
| Reviewed (trunk after skip-commit, parent-guard, fair-batches) | `1ac680023cdad138d0e70feb1d5211fb0cb0af9e` | `7894fa30a15ec2b406424eb32edd1910215ad60c` | `1b25dd7d264f2d60c7a68332a6015594cab8f568` |
| Base of the diff (STATE.md's reviewed commit) | `30217fe521d15dace8042184fe12da5eb79ac2f3` | `9f0b89b059ed1cd798821e70efd1ff4e7971a55c` | `dc94130f1365a878b456fb4589169f8ce78323c6` |

The whole diff of `src` and `test` from `30217fe` to `1ac6800` was read: `src/Changeme.sol`
(+133/-70: `skip()` no longer dispatches; `ParentSuperseded`, `_provenVersion`, `_newestProven`;
`_roundCredit`, sealing in `contribute`, `_retireUnderfunded`, `_payShortfall`, `_retire`, the new
`_spendCredit`, `availableFunding` reading the stored sum), and the test changes
(`test/security/SkipCommit.t.sol` new, `test/funding/FairBatches.t.sol` new,
`test/security/RecoveryControl.t.sol` +4 tests, edits in `Changeme.t.sol`, `Size.t.sol`,
`FundingExit`, `FundingModel`, `Payments`, `Recovery`, `QueueCapacity`, `ProofBoundary`).
`docs/security/STATE.md`, `SKIP.md`, `RECOVERY.md` and `BATCHES.md` were treated as claims and tested.

## Independence

- This run started from `1ac6800` and changes only `docs/security/RECHECK.md`. I wrote none of the
  skip-commit, parent-guard or fair-batches changes, and none of the earlier fixes. No source, test,
  configuration or `test/Size.t.sol` was changed.
- My reproductions and attacks were written fresh in `test/scratch/Recheck.t.sol` (deleted before
  submission; each scenario is described below so it can be rebuilt). They reuse only the shared
  doubles (`test/doubles`), `test/lifecycle/Fixture.sol`, the `SkipIntake` double of
  `SkipCommit.t.sol` and `IntakeGasDouble` of `RequestGas.t.sol`.
- All commits carry the shared `IdentityMD` author identity, so distinct authorship cannot be shown
  from git metadata. This is an independent target review, not an attested external audit.
- Offline doubles only. No transaction was sent, no order placed, nothing deployed.

## The three fixes: original reproductions rebuilt

| id | original reproduction (rebuilt in scratch) | result on `1ac6800` | disposition |
|---|---|---|---|
| `review-l1` (high) | Attempt 1 `job.open` Refused; round 2 funded with 0.5 IMD; warp one day; `priceOf` positive, `requestWithFailure` reverts (`SkipIntake.setRequestReverts(true)`); call `skip()`. | `skip()` commits: attempt closed, `activeAttempt == 0`, round 1 `Skipped`, `openPool` and Intake nonce unchanged. `dispatch()` then reverts atomically with `RequestReverted` and commits nothing; once the Intake heals `dispatch()` sends round 2. | **Closed** (reproduction no longer succeeds). |
| `recovery-r1` (medium), superseded-parent form | Version 1 `JOB1` proven, version 2 `JOB2` proven, attempt 3 silent, warp one day (head `Unknown`); sponsor `retry(JOB1)`. | Reverts `ParentSuperseded(1)` before any payment; `retry(JOB2)` (newest proven) is accepted. | **Closed** for a parent the chain knows is superseded. |
| `recovery-r1`, STATE.md's form (unseen wrong parent) | Same state; sponsor `retry(JOB3)` where `JOB3` never existed; its candidate succeeds as `JOB4` and is proven; the next pooled round is sent with parent `JOB4`, paid from the pool. | **Still succeeds on the doubles**, which accept any parent. The Intake's published rule (`job.continue`: parent must be the project's newest job, paid by the same wallet; otherwise `invalid_parent`/422) refuses it. | **After deployment, not counted.** See `recheck-1` for the variant the rules do accept. |
| `funding-r3` (medium) | One build running; 50 wishes of 0.1 IMD at a 0.5 IMD quote; complete and prove the build. | Wishes seal into ten rounds of five (`openRound == 12`); the dispatched round 2 holds 5 wishes and each of their credits is 0. No wish enters a version while keeping its whole credit. | **Closed** (reproduction no longer succeeds). |

## Attacks on what the fixes added

**Skip under every failure** (`skip()`, `Changeme.sol:372-388`). Three states (refused canonical with
a funded queue; silent canonical; recovering round with a silent candidate) times seven failures
(quote reverts; quote zero; request reverts under a positive quote; `IMD.approve` returns false;
`IMD.transferFrom` returns false; `IMD.transfer` reverts; wrong chain id): all 21 `skip()` calls commit
and leave `activeAttempt == 0 && recoveringRound == 0`. Under quote failures `dispatch()` returns false
without reverting. After a skip under quote or request failure the queued payer refunds in full and the
next `dispatch()` retires the fully cancelled round before any external call. `skip()` makes no
external call (verified in source): SKIP.md's claim holds.

**Sealing at every boundary.** Sealing (`Changeme.sol:252-257`) uses the quote admission read (the
higher of open/continue when both are read). Checked: exact price seals a round of one; 50 wishes seal
an underfunded round; a quote fall after sealing: small fall keeps change on the last receipt only,
large fall is pro rata (0.06 change each at 0.5 to 0.2); a quote rise of 1 wei strands the round
(`recheck-2`); refunds inside a sealed round; `fundShortfall` refuses the unsealed collecting round.
`_spendCredit` (`:624-642`): when the surplus is below the newest credit, the sum of the earlier
credits is below the amount, so every earlier receipt pays in full; in share mode the running ratio
keeps `take <= rem` and ends exactly at zero (the `assert` holds in every run). Long queue: 101 wishes
behind pending and Unknown heads (existing tests) and the fuzz below; every dispatch, retire and
cancelled-retire touches one round only.

**Worst gas** (IntakeGasDouble, observation storage compiled out):
- worst `contribute`: the 50th 140-byte wish of `"` (escaped, maximal body), sealing by count and
  price and sending all 50: **9,304,610 gas**;
- worst `dispatch`: 50 maximal wishes sealed by count, quote fallen so `_spendCredit` runs pro rata
  over 50 receipts: **8,931,054 gas**.
Both are below the mainnet per-transaction cap of 16,777,216 (EIP-7825) and the repository's own
13,000,000 request-gas guard.

**Parent guard** (`:329-331`, `:415-417`). Keyed by `keccak256` of a lowercase-only UUID
(`WishOrders.isJobId`), so no case or shape alias bypasses it. Written only in `proveJob`, never in a
callback. Versions are numbered in callback order and a stale or losing candidate can never be proven
(`proveJob` needs `Succeeded`), so the guard cannot refuse the true newest job of the version lineage.
Its blind spot is a job that was never proven: `recheck-1`.

**Ledger.** A fuzz of 256 runs x 60 random steps (contributions of 0.1 to 0.45 IMD from three payers,
quote moves 0.05 to 1.0 IMD, warps, refunds, success/failure callbacks, proofs, `dispatch`,
`fundShortfall`, `skip`, `retry`) checked after every step: `totalContributed + totalSponsored ==
totalSpent + totalRefunded + openPool`; `openPool == sum(creditOf.remaining)`; for every Open round
`availableFunding == sum of its receipts' credit`; IMD balance == `openPool`; Intake allowance == 0.
No violation.

**Callbacks inside 200,000 gas.** `onResult` was delivered at a 120,000 stipend with a 60,000-byte URI
for a 50-wish round; `onFailure` at an 80,000 stipend with a 30,000-byte detail. The fixes added no
callback work.

**Anything that stops builds or refunds for good.** `refund` reads no quote, head or Intake; it works
after a skip under every Intake failure. An underfunded sealed round is retired at most one day after
its newest receipt; a cancelled round is retired by any `dispatch()`; an Unknown head is recovered by a
sponsored candidate (design, unchanged). No permanent stop found.

## Findings

| id | severity | where | scenario (run on the doubles) | impact | smallest fix |
|---|---|---|---|---|---|
| `recheck-1` | low | `retry`, `Changeme.sol:322-332`; `_live` `:464-472` | Attempt 1 `job.open` goes silent (or fails with a blocked job), so it may still create project A off-chain; after a day a sponsor `retry("")` opens project B, which wins version 1 (attempt 1's late success is stale, never provable). Later a pooled build goes silent and the head is `Unknown`. A stranger calls `retry(JOBA)`, the newest job of project A, paid by this contract, so the Intake's own rule admits it. `JOBA` was never proven, so the guard passes it; if its candidate is delivered first it becomes the version and the next pooled round continues from it. Scratch `testR1_AbandonedOpenProjectHeadPassesGuard` passes. | The site's lineage can switch to an abandoned pre-v1 project. The precondition (a second project before v1) is not under the attacker's control. The attacker pays a full job price and races honest candidates. The result is still a build of the round's wishes, and every version stays archived. No pooled IMD is lost beyond normal builds. | Disclose in README (show versions by request and CID). On-chain: store `resultHash` on a stale success and let `proveJobOnly` mark its job id as superseded. A failed or blocked open would still not be covered. |
| `recheck-2` | low | `contribute` `:257`, `_dispatch` `:570-574`, `_retireUnderfunded` `:590-595` | Five 0.1 IMD wishes seal round 3 at a 0.5 quote behind a running build. The quote becomes 0.5 IMD + 1 wei. After the build, `dispatch()` sends nothing. One day after the newest receipt, `dispatch()` retires round 3 as `Skipped`. Scratch `testSeal_PriceUpOneWeiRetiresRound`. | A batch that reached the full price when it was sealed is not built unless someone pays the gap. New wishes cannot join it. Credit stays refundable and nothing freezes. The quote is an owner setting on the Intake (step changes), so this is rare. | Have the site offer `fundShortfall` for the gap. Or let `contribute` add to a sealed `nextRound` whose credit is below the live quote. |
| `recheck-3` | low | `refund` `:288-291` with `_spendCredit` change | Wishes of 0.2, 0.2, 0.2 at 0.5: receipt 3 pays 0.1 and keeps 0.1 change. Attempt 1 is refused. A day later receipt 3 refunds its change, so it is marked `cancelled` while the round is `Sent`. The sponsored `retry("")` then omits wish 3, although it paid toward attempt 1 (`testSeal_ChangeRefundCancelsPaidWish`). After a pro rata send where every receipt refunds its change, `retry` reverts `EmptyRound`. `skip()` still works (`testSeal_AllChangeRefundedRetryEmptySkipWorks`). | A wish that paid part of a failed send drops out of the sponsor's retry. Its archive flag reads cancelled even if the round is later built. No funds are lost and nothing freezes. | Mark `cancelled` only while the round is `Open` (`state == RoundState.Open`), not `Sent`. |
| `recheck-4` | info | `_spendCredit` `:633`; `_retire` `:605-609`; `contribute` `:259` | (a) In share mode, a quote far below the credit (for example 1 wei) floors the earlier receipts' takes to 0 and the newest credit pays it all. (b) `RoundSkipped(round, 0, caller)` is emitted both for a fully cancelled round and for an underfunded retirement. (c) While the Intake prices an action but refuses requests, the sealing `contribute` into the head round reverts, as do `dispatch` and `proveJob`. `proveJobOnly`, `refund` and `skip` keep working. | (a) Dust only, at realistic quotes. (b) The site cannot tell the two apart from the event; it should read `availableFunding` and the receipts. (c) Nothing is committed and nothing freezes. | (a) none needed. (b) document. (c) document. |

Still open from earlier reports, unchanged by these fixes: `recovery-r2` (low), `funds-4`
(external state), `funds-5` (stranded direct transfers, by design), `receipt-5` (sponsors get no NFT,
disclosed). An `Unknown` head still needs a paying sponsor before the pool spends again (design).

## Claims checked

- SKIP.md: `skip()` makes no external call and commits under every failure: **true**.
- RECOVERY.md: the guard refuses superseded proven parents before payment and is written only in
  `proveJob`: **true**. "Remaining: … visible only on a live order": **incomplete**. A parent the
  rules accept (another project's head paid by this contract) passes; see `recheck-1`.
- BATCHES.md: seal at the quote or at 50; shortfall for any sealed oldest round and never the
  collecting one; retire an underfunded sealed round one day after its newest receipt; pro rata after
  a large fall: **true**. "The surplus of a send is below the newest receipt's credit" holds only while
  the quote is unchanged and no member has refunded. Their own "left open" lows are confirmed.
- ABI from `30217fe` to `1ac6800`: one new error `ParentSuperseded(uint256)`; `availableFunding`
  changed from public to external (same selector). No function or event was added, removed or changed.

## After deployment (not counted)

- `recovery-r1` in STATE.md's form: an arbitrary unseen parent winning needs the Intake to accept a
  parent its published rule refuses (`invalid_parent`). Only a live order can show it.
- Whether a failed `job.open` leaves a blocked job usable as a parent (precondition of `recheck-1`).
- Real admission, the 200,000 gas delivery and callback ordering at the real address.

## Checks run

- `forge test --match-path 'test/scratch/*'`: 39 passed (26 skip, 3 parent, 5 batches incl. 256-run
  fuzz, 5 gas/callback).
- `forge test` (whole tree incl. scratch): 255 passed, 0 failed. Without scratch: 216.
- `forge build --sizes`: Changeme runtime **23,728 bytes** (ceiling 23,800 in `test/Size.t.sol`; target <= 24,200).
- `forge test && test -s docs/security/RECHECK.md`: exit 0.

OPEN HIGH/MEDIUM: 0
