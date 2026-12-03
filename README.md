# changeme

A website owned by one immutable Ethereum mainnet contract. Anyone contributes a short wish in IMD; each contribution mints an uncapped ERC-721 **changeme / CHANGE** receipt. The contract buys swarm rebuilds and keeps every receipt, round, attempt and successful version. The site is intended for `changeme.imd.site`, with a light blue `#BFE3FF` bar and chat over the generated page.

There is no owner, admin, proxy, pause, fee, royalty, ERC-20 issued by changeme, liquidity pool or additional deployment. `openPool` is an accounting total for contribution credit, not a financial pool. `src/protocol`, `src/orders` and `src/receipt` compile into `src/Changeme.sol`.

The fixed payment contracts are Intake `0xa43e6F75ee006411F79Ac1C84120606C2330DE82` and IMD `0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7`. Prices are live, in IMD wei (18 decimals), independently for `job.open@job-1` and `job.continue@job-1`. The 0.5 IMD quote is an example, never a hard-coded job price. The contribution minimum remains **0.1 IMD**.

This revision implements the `funding-exit` target on base **`378cb35e5326c188c574a6328687762279852ae1`**, revised on `6570023a9c993188a25c4fb0651a52a3c197529f`, and the `skip-commit` target (review-l1) on base **`3860bc2b6cd301d2cb9d5f48cc22fa78fd834746`**. Validation uses offline local doubles; it sends no real transaction or paid rebuild. The requester runs round one. The funding findings are fixed; the inherited open recovery finding and independent review status are recorded in [FUNDING.md](docs/security/FUNDING.md). The skip finding and its fix are recorded in [SKIP.md](docs/security/SKIP.md). The `fair-batches` target (funding-r3) on base **`fc07479476d270e769971e53c1064fb9fefa7762`** seals a batch once its own credit reaches the quote; see [BATCHES.md](docs/security/BATCHES.md). This is not a declaration of aggregate security-review closure or deployment.

## Final public ABI

### Writes

| Function | Behavior |
| --- | --- |
| `contribute(string wish, uint256 amount, uint256 maxPrice) returns (uint256 tokenId, bool sent)` | Pull exactly `amount` from the caller, append to the collecting tail, mint one receipt and set its immutable refund deadline. Reject unavailable applicable quotes before pulling. If this is the queue head, try to send it. `maxPrice` caps a job sent by this transaction; it does not cap later dispatches or reject a higher positive quote when this call only queues a wish. |
| `dispatch() returns (bool sent)` | Send at most the oldest waiting batch, using only that batch's unreclaimed credit, when the head is known and no canonical build is active. No payer charge. Also retires one entirely cancelled waiting round without a quote/head check, and (with an idle slot, a known head and a live quote above its credit) one sealed underfunded round once its newest receipt's refund time has passed; this progress returns `false`. |
| `fundShortfall(uint256 roundId, uint256 maxShortfall)` | Atomically send the specified oldest sealed batch with its unreclaimed credit and the caller's exact live shortfall. Requires the batch to be sealed (its credit reached the quote at admission, or it holds 50 wishes), at least one non-cancelled wish, an idle canonical slot and a known head. Reverts if unnecessary, unavailable, above the cap, or submission fails. **No NFT is minted.** |
| `refund(uint256 tokenId) returns (uint256 amount)` | At or after that credit's deadline, return its entire remaining balance to its original payer, who must be the caller. No approval, sponsor, proof, Intake or API is needed. One receipt per call; no sweep or alternate recipient. A refund before the round is Built cancels the wish for subsequent requests. |
| `proveJob(uint256 attemptId, bytes resultDocument)` | Record the successful attempt's job UUID from its exact hash-committed result document. If this is the head attempt, also try dispatch. |
| `proveJobOnly(uint256 attemptId, bytes resultDocument)` | The same proof, without dispatch. Prefer this followed by `dispatch()` for a large proof/batch or to keep proof acceptance independent of request submission. |
| `retry(string parentJobId, uint256 maxPrice) returns (uint256 attemptId)` | The caller pays a whole new live quote, bounded by `maxPrice`. Uses no contribution credit and **mints no NFT**. See Recovery. |
| `skip()` | Abandon an active round after its attempt's full day, or a recovering round after its newest candidate's full day. It **sends nothing**: no quote, approval, request or IMD movement, so nothing the Intake does can undo it. The next round is sent by a later `dispatch()`, `contribute` or `proveJob`. It does not refund forwarded payments. |
| `onResult(bytes32 requestId, bytes32 resultHash, string uri)` | Authenticated Intake success callback. |
| `onFailure(bytes32 requestId, uint8 status, bytes32 reason, uint16, uint16, bytes)` | Authenticated Intake failure callback. |
| ERC-721 writes | `approve(address,uint256)`, `setApprovalForAll(address,bool)`, `transferFrom(address,address,uint256)`, both `safeTransferFrom` overloads (with/without `bytes`). Transferring a receipt never transfers its credit. |

New refund errors are `NotContributor(tokenId)`, `RefundNotReady(tokenId,readyAt)`, `NoCredit(tokenId)` and `RefundFailed()`. A token revert can also bubble. Every failed transfer rolls back the credit, cancellation and totals. Repeated claims and claims of entirely spent contributions revert. An unknown receipt has no refundable credit; `refund` rejects its caller as `NotContributor`.

### Reads

- Queue: `openRound()` (collecting tail), `nextRound()` (oldest waiting batch), `openPool()` (all remaining attributed credit, including archived surplus).
- Recovery/archive counters: `activeAttempt()`, `recoveringRound()`, `newestCandidate()`, `headAttempt()`, `attemptCount()`, `versionCount()`.
- Totals: `totalContributed()`, `totalSponsored()`, `totalSpent()`, **`totalRefunded()`**.
- **`creditOf(tokenId)`** returns `(uint256 remaining, uint256 refundableAt, bool cancelled)`. Unknown IDs return zeros. The deadline is a full-width timestamp, independent of the legacy receipt timestamp's width.
- `unspentContribution(tokenId)` returns remaining credit, including archived credit; it reverts for a nonexistent receipt.
- **`availableFunding(roundId)`** returns the sum of remaining (unspent, unreclaimed) credit for an Open round, whatever its age. It is zero after a round leaves the queue. It is a stored running sum (no receipt loop). A round with state `Open` and `id < openRound()` is **sealed**: it waits to be sent and takes no more wishes; the bar can show its credit against the live quote and, when it is short, the gap for `fundShortfall` and the time (its newest receipt's `creditOf(id).refundableAt`) after which `dispatch()` retires it. Read this for funding readiness, not `openPool` or `round.contributed`.
- `round(id)` returns `(uint64 firstToken, uint32 wishCount, RoundState state, uint32 attemptCount, uint64 lastAttempt, uint64 version, uint256 contributed)`. States are `Open=0, Sent=1, Built=2, Skipped=3`. `wishCount` and `contributed` are historical totals and never shrink on refund.
- `roundWishes(id)` returns `(uint256[] tokenIds, string[] wishes)` in original mint order, **including cancelled wishes**. Read `creditOf(id).cancelled` separately.
- `attempt(id)` returns `(uint64 round, AttemptStatus status, bool continuation, bool parentProven, address sponsor, uint40 sentAt, uint40 settledAt, uint256 paid, uint8 failureStatus, bytes32 requestId, bytes32 resultHash, bytes32 failureReason, string parentJobId, string jobId)`. Statuses are `None=0, Pending=1, Succeeded=2, Refused=3, Failed=4, Abandoned=5`.
- `attemptOfRequest(bytes32)` maps an Intake ID to our attempt ID; zero means unknown.
- `version(v)` returns `(uint256 round, uint256 attemptId, bytes32 requestId, bytes32 resultHash, string jobId)` for versions `1..versionCount`.
- `head()` returns `(HeadMode mode, string parentJobId)`, with `Open=0, Continue=1, NeedsProof=2, Unknown=3`.
- Receipts: `receiptOf(id)` returns `(address contributor, uint64 round, uint32 mintedAt, uint128 paid, string wish)`; also `wishOf`, `contributorOf`, `roundOf`, `totalSupply`, `name`, `symbol`, `tokenURI`, and standard ERC-721/165 reads `balanceOf`, `ownerOf`, `getApproved`, `isApprovedForAll`, `supportsInterface`.
- Constants: `MIN_ENTRY=0.1 ether`, `MAX_ROUND_WISHES=50`, `MAX_WISH_BYTES=140`, `RECOVERY_DELAY=1 days`, `MAX_RESULT_DOC_BYTES=16384`, `MAX_JSON_DEPTH=64`, `MAX_CALLBACK_URI_BYTES=256`.

Events are `Contributed`, `ShortfallFunded`, `RoundSent`, `RoundBuilt`, `AttemptFailed`, `StaleCallback`, `RoundSkipped`, `JobProven`, `ReceiptMinted`, **`ContributionRefunded(uint256 indexed round,uint256 indexed tokenId,address indexed contributor,uint256 amount,bool cancelled)`**, and the ERC-721 events. `RoundBuilt` has trailing `uint256 uriLength`; its `uri` contains at most 256 bytes. `RoundSkipped` uses attempt ID zero when `dispatch` retires a fully cancelled unsent batch.

Compared with the funding target's base, only four function getters/writes are added: `refund`, `creditOf`, `availableFunding`, `totalRefunded`, plus the refund event/errors. Existing external signatures, Round/Attempt/Receipt tuples and enum values are retained. The receipt renderer is simplified: `tokenURI` is base64 JSON with name `changeme`, the entire escaped wish in `description`, and `background_color: BFE3FF`. It has no SVG or active media. Token IDs, payer, round, timestamp and original payment remain on-chain through the receipt reads.

## Admission and FIFO batches

Wishes are 1–140 bytes, contain at least one letter/digit, and use only `a-z`, `0-9`, space and `. , ! ? ' - : ; ( ) "`. There is no semantic moderation. The fixed build objective treats them as wishes, never as job instructions.

At admission, a current `Open` head checks the open quote; `Continue` and `NeedsProof` check continue. An `Unknown` head checks continue, and also open if no version exists yet, since recovery could choose either action. Zero, absent, reverting or malformed quotes reject new contributions. Retry checks its chosen action; shortfall funding checks the dispatch action. Wrong-chain admission also fails. Quotes can change after admission; no availability promise is made for a future build.

**A batch is the wishes that together reach the price (funding-r3).** In `contribute`, once the collecting round's unspent credit reaches the live quote that admission just read (the higher of open and continue when both are read), or the round holds 50 wishes, the round is sealed and the next one starts collecting, whether a build is running or not. At a 0.5 IMD quote, 50 wishes of 0.1 IMD behind a running build form ten sealed rounds of five, each sent in turn and each paid in full by its own five wishes; one contribution of the full price is a round of one. Cancellation never reuses a receipt slot. A partial tail also seals when sent (for example after the quote falls). A later batch cannot spend an earlier batch's credit, pay its shortfall, or leapfrog it. Sends stay first in, first out, one at a time.

Ordinary dispatch requires a known head and enough **unreclaimed credit in that round** for the positive live quote. It consumes credit in receipt mint order; only the newest receipt keeps change (credit 0.45 then a 0.1 wish at 0.5: that wish keeps 0.05). If the quote fell after sealing so that the surplus is at least the newest receipt's credit, the send is shared pro rata over the round's credits instead (newest nonzero credit takes the rounding wei), so no wish rides on another's payment. Refunded receipts hold zero. A batch may take any number of days to fill; credit does not expire. A sealed batch whose credit is below the quote (the quote rose, or a member refunded) can use `fundShortfall`: contributor credit is consumed first and the sponsor pays `quote - availableFunding(round)`, exactly. Otherwise, once its newest receipt's refund time has passed, `dispatch()` retires it as `Skipped` (attempt ID zero in `RoundSkipped`); its credit stays refundable and the next batch moves up, so nobody blocks the queue for free. The site should offer both buttons on such a batch: pay the gap, or retire it after the shown time. No surplus rolls into another round. Fully sponsored retries consume no contribution credit.

A fully cancelled waiting batch is retired by one `dispatch()` call, even if Intake is unavailable or another attempt is active. Work never walks the backlog. Repeat calls to advance past several such batches. `fundShortfall` does not retire them because its unsuccessful send reverts; use `dispatch`.

## Refunds and accounting

For each contribution, `refundableAt = contribution block timestamp + 1 day`, set once. New wishes, dispatch, recovery attempts, callbacks, proofs, skips and NFT transfers cannot extend it. From that deadline on, the original payer may call `refund(tokenId)` for whatever is still unspent, indefinitely, for Open, Sent, Built or Skipped rounds, with no precondition on the head, prices, Intake, the queue or any sponsor.

**The deadline is an option to leave, not an expiry.** Until reclaimed, unspent credit stays in its batch and can still pay for that batch's first send. Transaction order decides: a send ordered first spends it (the payer gets the build they joined for, and any residue stays refundable); a refund ordered first removes the money and cancels the wish. A payer who no longer wants a stale wish built should claim it at the deadline, before the batch fills, the head recovers or a sponsor pays the shortfall.

A successful refund returns all remaining credit, possibly less than the original 0.1 IMD minimum after a partial spend. Only that original payer may call or receive it. NFT owners and approved operators acquire no refund rights. Already forwarded IMD, including failed/refused attempts and sponsor payments, is never refundable by changeme. A payer contract must itself be able to call `refund`; there is no administrator rescue path.

Reaching the deadline changes nothing by itself. If still-unspent credit is refunded while the round is not Built, `cancelled` becomes permanently true and every later request omits the wish. Refunding surplus after Built preserves the built wish. Contributions beyond what a send needs (the last payer's overshoot, or a share left after a quote fall) are not consumed: those wishes are built with the batch and their unspent credit is still refundable after a day. The NFT, wish, original payment and receipt ID are never burned or edited. Already submitted jobs cannot be retracted: an in-flight job may still build a wish refunded afterwards. Its actual submitted wishes are in Intake's `Requested.body`, linked by the attempt's request ID. Use those events and the cancellation events to distinguish historical request contents from the current cancellation flags.

Let `C=totalContributed`, `S=totalSponsored`, `P=totalSpent`, `R=totalRefunded`, and `U=sum(creditOf(id).remaining)` over receipts. Always:

```text
C + S = P + R + U
openPool = U
IMD.balanceOf(changeme) = U + unsolicited IMD
```

Each original payment equals its contribution-funded spend plus its returned credit plus its remaining credit. Credits are cleared/debited before external token calls, all payment/refund entry points share a reentrancy guard, and failures revert atomically. Both changeme's debit and the payer's receipt must equal the refund amount. Approvals to Intake are always the exact purchase amount, rechecked against the live quote, and must be zero after submission.

**Direct transfers:** IMD sent outside `contribute`, or unexpected IMD later returned by an external service, creates no credit or NFT, is not included in dispatch funding, and has no sweep/withdrawal path. Do not send tokens directly. Such balances remain stranded; they do not increase anyone's entitlement.

## Head, callbacks and recovery

Canonical builds are serialized in `activeAttempt`. `headAttempt` determines the parent; it is not necessarily the greatest attempt ID. No head means `job.open` with `"ipfs":"made-by-chat"`. A proven successful head means `job.continue` with `"ipfs":true` and its `parentJobId`.

An unproven success is `NeedsProof` until `settledAt + 1 day`, then `Unknown`. Proof accepts only the exact hash-committed document, bounded to 16,384 bytes and 64 nesting levels, with one literal root `jobId` containing a lowercase UUID. Nested job IDs are ignored; escaped root keys and duplicate root job IDs are rejected. Numeric/Unicode validation is conservative and incomplete; see [PROOF.md](docs/security/PROOF.md). An unavailable or unsupported proof never blocks a payer's credit exit.

Every active Pending, Refused or Failed attempt waits until `sentAt + 1 day` before retry/skip. A proven refusal of an open leaves the head Open. A proven refusal of a continuation preserves its parent only if no recovery candidate has ever been sent; otherwise the head becomes Unknown to avoid repeatedly buying jobs against a stale parent.

With a known head, retry requires an overdue active attempt and an empty `parentJobId`. With an Unknown head, a sponsor supplies the newest project job ID; an empty ID can open a new project only before any version exists. An idle Unknown retry takes the oldest nonempty waiting round. Candidates use `recoveringRound`, never the canonical active slot. Any sponsor may add a candidate immediately; the first successful candidate delivered wins the version. All candidates use only sponsor money and exclude wishes already cancelled at submission. An all-cancelled round cannot be retried.

The free skip of a recovering round waits until the **newest** candidate's send time plus one day. Repeated paying sponsors can postpone that skip; they cannot postpone or consume anyone's refund credit. Unknown-head recovery now refuses (before any payment) a named parent that equals the proven job id of any version but the newest proven (`ParentSuperseded`, `recovery-r1`); unseen, unproven or blocked-job parents are still sent as candidates because the chain cannot refute them. What remains, seen only on a live order, is the plane accepting a parent its own rule (paying wallet, newest job) refuses; a wrong-parent success could still win, sponsor-funded only. That form is listed under post-deployment observations below and is not counted as an open contract finding ([REVIEW.md](docs/security/REVIEW.md)).

**A skip is self-contained (`review-l1`, fixed).** `skip()` marks the round `Skipped`, closes the attempt slot (or the recovering round) and returns. It reads no quote, grants no approval, submits no request and moves no IMD, so a positive quote with a reverting `requestWithFailure`, an unavailable or zero quote, a failing IMD approval or a silent Intake can never revert it. The site therefore calls `dispatch()` in a second transaction after a successful skip; the next `contribute` or `proveJob` may also send the queue. If that follow-up fails, nothing is lost: the skipped round stays `Skipped`, the waiting round keeps its credit and receipts, and any caller may try `dispatch()` again or let the next contribution trigger it. One second before `sentAt + 1 day` the skip still reverts `NotRecoverableYet`; see [SKIP.md](docs/security/SKIP.md).

Callbacks require the fixed Intake caller, one of our recorded IDs, and Intake's completed request record naming this contract as payer and callback target with the result selector. Only a pending canonical attempt or a candidate of the current recovering round can settle. Late/losing reports emit `StaleCallback`; pending losing attempts become Abandoned on that report. A stale report cannot replace a version. The writer is trusted for the reported result and delivery; callback authentication cannot prove off-chain lineage or site contents.

Callbacks neither dispatch nor parse proofs nor iterate over wishes. Current local cold-stipend measurements peak at **124,392 gas**, leaving 75,608 under the specified 200,000. For a URI longer than 256 bytes, retrieve the full URI from the matching Intake `Completed` event; `RoundBuilt.uri` is only a prefix and `uriLength` is the full length. A proof for an older successful attempt fills its archive but cannot replace a newer head. A late or losing job can still affect off-chain project/ENS state even though changeme ignores its callback.

## Site, text and version history

Every `version(v)` links a round and attempt to an Intake request and result hash. Fetch the exact result document, verify its hash, read/prove its job ID, then obtain that job's own `site.cid` or publication record. The ENS contenthash of `made-by-chat.identitymd.eth` is only a current pointer, never proof of a historical version's CID. Historical page availability and CID publication are off-chain dependencies.

Frame the IPFS copy at `https://imd-ipfs.xyz/ipfs/{CID}/`, sandboxed and **never with `allow-same-origin`**. The `imd.site` page cannot be framed. Generated pages fill the view beneath the changeme bar/chat and contain no wallet connection, signing prompt, or key/password form. Wallet interactions belong only in the changeme bar.

All wishes and result text are unmoderated. Render them as **text/plain** (for example DOM `textContent`), never HTML, executable markup or instructions. Show cancelled wishes in the archive with a cancellation label and omit them from future-request previews. Receipt JSON descriptions are text too; do not reinterpret their decoded strings as markup. The last selected successful version stays available while a later round waits, fails, is skipped or has its credit reclaimed.

## Checks and measurements

```sh
forge test
forge build --sizes
```

Existing settings are unchanged: solc 0.8.26, optimizer enabled with 200 runs, Cancun; `test/Size.t.sol` enforces **23,800 bytes** (raised from 23,400 by fair-batches). Current deployed runtime is **23,728 bytes** (23,347 before fair-batches), below the 24,200 target and the 24,576 EIP-170 limit. The old README's 24,385-byte measurement is obsolete.

The complete local suite passes **216 tests**. `test/funding/FairBatches.t.sol` (12 tests) covers sealing at the quote behind a running build, rounds of one, change on the newest receipt only, quote rises (exact shortfall, retirement exactly at the newest receipt's day), quote falls (change vs pro rata, rounding), refunds inside sealed rounds and 101 wishes behind pending and Unknown heads. Funding coverage includes independent ledger models with 256 runs each, mixed contributors, partial spends up to uint128 principal limits, refund-versus-send ordering, multi-day pooling, sponsorship, repeated and failed claims, transfers/operators, cancellation, backlog rollover, direct transfers, missing/zero/reverting/malformed prices and recovery/late-result races. `test/security/SkipCommit.t.sol` covers the skip commit under a reverting request, a reverting and a zero quote, a failing approval, a silent attempt and a recovering round, plus the one-second boundary. Existing proof, callback, archive, ERC-721, request-bound and size tests remain.

Cold single-credit refund execution is **138,386 gas**, identical for a one-wish queue and a 501-wish backlog. The full request path measured up to **12,333,293 gas**; the maximum proof alone measured **10,398,847 gas**. A combined maximum proof and full dispatch measured **22,234,764 gas**: split this into `proveJobOnly` then `dispatch`. These are local execution measurements with doubles, not mainnet transaction receipts or intrinsic-gas totals. Details and all finding dispositions are in [FUNDING.md](docs/security/FUNDING.md).

## Post-deployment observations (not local deployment blockers)

These can only be checked against the actual deployment and the requester's first paid round; no paid test order is authorized here.

- Verify source/bytecode and fixed Intake/IMD addresses; publish the real changeme address for the bar.
- Confirm real Intake pricing, request payer/callback fields, exact forwarding, zero residual allowance, admission, and the job's `paidBy` being changeme.
- Confirm Intake marks the request completed before invoking the callback, delivers within its actual stipend (specified as 200,000), and records `Completed.delivered == true`.
- Confirm the full result URI is retrievable, its exact document hashes to `resultHash`, proof is accepted, and continuation from the proven head is admitted. Observe newest-head behavior after failure and competing/late jobs.
- Confirm each job's CID is published and retained, check ENS update timing, archive navigation and the IPFS sandbox. ENS updates or late off-chain jobs must not silently replace changeme's selected archived version.
- Observe IMD refund balance deltas when an actual payer chooses to reclaim. No automatic sweep, paid order or test transaction is needed for release validation.
- `recovery-r1`, unseen-parent form (medium in STATE.md, not counted): an Unknown-head `retry` naming a job the chain never saw still runs on the offline doubles. The Intake's published rule (https://imd.fun/docs/llms.txt, "Continuing a project") refuses it: `parentJobId` must be the project's newest job, paid by the wallet that paid the project (`403 payer_not_owner`), otherwise `422`/`invalid_parent`. Only a live paid order can show whether the plane ever accepts such a parent; if it does, the wrong-parent candidate is still paid by its sponsor alone.
- `recheck-1` precondition (low): whether a failed or blocked first `job.open` leaves a job that a later `job.continue` paid by changeme may name. Show versions by request id and CID, never by ENS alone.
- `funds-4` (info): a late or losing job may still change off-chain project/ENS state although changeme ignores its callback.
- `intake-3` (low): the Intake's own `callbackGas` (200,000 read at block 26,546,428) and whether its owner can lower it.

**Release gate:** [REVIEW.md](docs/security/REVIEW.md) closes every high and medium finding on commit `64e227c` (open high/medium: 0); [release.json](docs/security/release.json) records the result. Site notes: call `dispatch()` after a `skip()` and before offering an Unknown-head `retry` (a wholly cancelled oldest round is retired by `dispatch()`; `closure-1`, info).
