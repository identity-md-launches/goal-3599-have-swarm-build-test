# Fair batches: no wish is built on another's payment (target fair-batches, funding-r3)

Base revision: `fc07479476d270e769971e53c1064fb9fefa7762` (trunk after skip-commit and parent-guard).
Changed paths: `src/Changeme.sol`, `test/funding/FairBatches.t.sol` (new), `test/Size.t.sol`,
`test/Changeme.t.sol`, `test/funding/FundingExit.t.sol`, `test/funding/FundingModel.t.sol`,
`test/lifecycle/Payments.t.sol`, `test/lifecycle/Recovery.t.sol`, `test/queue/QueueCapacity.t.sol`,
`test/security/ProofBoundary.t.sol`, `test/security/SkipCommit.t.sol`, this file and `README.md`.
No configuration, dependency, order or deployment change. No real transaction or paid order was made.

## Finding (funding-r3, medium in STATE.md)

Behind a running build the collecting round took up to 50 wishes, but a send spent only the first
credits up to the quote (`_spendCredit`, receipt order). At a 0.5 IMD quote, 50 wishes of 0.1 IMD were
all built from five payments; the other 45 kept their whole 0.1 as credit and could refund it in full a
day later while keeping their NFTs and archived wishes. The cost of the batch fell on the earliest
payers, contrary to the 0.1 IMD minimum per message.

## Fix

1. **Seal at the price.** `contribute()` keeps a per-round running credit (`_roundCredit`, the sum of
   `creditOf(t).remaining` over the round's receipts; updated on contribution, send and refund). After
   recording the wish, if that credit reaches the live quote admission already read (the higher of
   `job.open` and `job.continue` when both are read: Unknown head before any version), or the round
   holds 50 wishes, the round is sealed (`_advanceTail`) and the next round collects. This happens
   whether or not a build is running. A sealed round is `state == Open && id < openRound()`.
2. **FIFO, one at a time, own credit.** `_dispatch` is unchanged in order: only `nextRound`, only with an
   idle canonical slot and a known head, paid only from that round's credit in receipt order. With
   sealing at the quote, the surplus of a send is below the newest receipt's credit, so every earlier
   wish pays its whole credit and only the newest keeps change (0.45 + 0.1 at 0.5: change 0.05 on the
   last receipt).
3. **Shortfall for any sealed round.** `fundShortfall` now serves the oldest waiting round whenever it is
   sealed, not only at 50 wishes, so a quote rise after sealing or a member's refund cannot strand it.
   It still refuses the unsealed collecting round, so a sponsor cannot carry a half-funded open batch.
4. **Retire an underfunded sealed round.** When `dispatch()` (or the dispatch inside `contribute` /
   `proveJob`) finds the oldest round sealed, the slot idle, the head known, the quote live and above the
   round's credit, and the round's newest receipt's `refundableAt` reached, it marks the round `Skipped`,
   advances `nextRound` and emits `RoundSkipped(round, 0, caller)`. It sends nothing and moves no IMD; all
   of the round's credit stays refundable to its payers. Before that time, anyone may pay the exact gap.
   So nobody holds the queue for free: an underfunded batch is either topped up or retired after at most
   one day from its last wish.
5. **Quote down after sealing: pro rata.** If the quote falls so that `credit - quote` is at least the
   newest receipt's credit, plain receipt order would leave later wishes built for free. `_spendCredit`
   then charges each receipt `remaining * left / creditLeft` in order (the last nonzero credit takes the
   rounding remainder, at most a few wei), so each wish pays the same share. Otherwise (a small fall) the
   rule of point 2 applies. The same rule applies to an unsealed round sent after a quote fall.

`availableFunding(round)` now reads the stored sum instead of looping over up to 50 receipts.

## ABI

No function, event or error was added, removed or changed in signature. Behaviour changes:
`contribute` seals rounds at the quote; `fundShortfall` accepts any sealed oldest round;
`dispatch` may retire a sealed underfunded round (returns `false`, `RoundSkipped` with attempt 0);
credit spending is pro rata after a large quote fall. `availableFunding` is now `external` (same selector).

## Tests

`test/funding/FairBatches.t.sol`, 12 tests; 10 fail on the base contract and all pass after:
ten sealed rounds of five behind a running build, each sent in turn and consuming all five credits;
a round of one; change only on the last receipt (0.05); quote up: `dispatch()` sends nothing,
`fundShortfall` pays exactly 0.1 (cap 0.1 - 1 reverts), and separately the round is retired exactly at
its newest receipt's day (not one second before), its credit refunded and the next round sent; an
unsealed round is neither topped up nor retired; quote down slightly (change) and by more than the last
credit (pro rata, 0.05 each) and rounding wei; a refund inside a sealed round followed by an exact
shortfall (cancelled wish omitted) or by retirement; 101 wishes behind a pending head and 101 more
behind an Unknown head (20 and then 40 sealed rounds of five), recovery and FIFO resumption.

Updated existing tests to the new batching: tests that need one 50-wish batch now set the quote to
5 IMD first; tests that dispatched an unsealed round after a large quote fall now expect the pro rata
split; `FundingModel`'s independent per-receipt ledger model applies the same receipt-order / pro rata
rule and still checks `C + S = P + R + U` and the balance identities on every step (256 runs each).

## Checks

- `forge test`: 216 passed, 0 failed, 0 skipped.
- `forge build --sizes`: Changeme runtime 23,728 bytes (23,347 at base); `test/Size.t.sol` ceiling raised
  from 23,400 to 23,800, under the 24,200 target.

## Left open

- `recovery-r1` (medium, unchanged by this target) and `recovery-r2` (low) as described in STATE.md.
- Low: a sealed round that a member partly refunds after its day can be retired at once by anyone; the
  remaining members' credit stays refundable, but their wishes are not built unless they rejoin.
- Low: pro rata products `remaining * left` are exact for any realistic IMD supply (no overflow below
  about 2^128 IMD wei per operand).
