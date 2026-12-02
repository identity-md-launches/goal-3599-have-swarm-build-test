# changeme

A website owned by a contract. Anyone can change it by paying IMD with a short wish. Each wish mints a CHANGE NFT, and the contract pays the IMD swarm to rebuild the site from the wishes. Every version is kept onchain.

- Contract: `src/Changeme.sol`. It is one immutable ERC-721 ("changeme", `CHANGE`) for Ethereum mainnet. It has no owner, admin, proxy, pause, fee, ERC-20 or pool. Supply is uncapped and there are no royalties.
- It pays through the Intake `0xa43e6F75ee006411F79Ac1C84120606C2330DE82` in IMD `0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7`, at the live `priceOf` quote.
- Modules compiled into it: `src/protocol` (Intake binding with exact approvals), `src/orders` (wish validation and job bodies) and `src/receipt` (the ERC-721 receipt and onchain art). Background: `docs/intake.md`.

## Public ABI

### Writes

| Function | Who | What |
| --- | --- | --- |
| `contribute(string wish, uint256 amount, uint256 maxPrice) returns (uint256 tokenId, bool sent)` | anyone | Pulls exactly `amount` (at least `MIN_ENTRY` = 0.1 IMD) from the caller, adds the wish to the open round and mints one receipt. If the contract is idle, the head is known and the pool covers the live quote, it sends the round in the same transaction. If sending would need a quote above `maxPrice`, the whole transaction reverts and nothing is charged. |
| `dispatch() returns (bool sent)` | anyone | Sends the open round from the pool under the same conditions, with no price cap. It spends only pooled funds. |
| `proveJob(uint256 attemptId, bytes resultDocument)` | anyone | Takes the exact result document whose `keccak256` equals the callback's `resultHash`. It reads the root object's own `"jobId"` (a lowercase UUID; nested or duplicate keys are rejected) and stores it. When this is the newest attempt, it also tries `dispatch`. |
| `retry(string parentJobId, uint256 maxPrice) returns (uint256 attemptId)` | anyone, and the caller pays | Pays the live quote (at most `maxPrice`) from the caller's own IMD for a new attempt. See Recovery. |
| `skip()` | anyone | Abandons the active round once it has failed, or one day after it was sent. Then tries `dispatch`. |
| `onResult` / `onFailure` | Intake only | Callbacks. See Callbacks. |
| ERC-721 | holders | `approve`, `setApprovalForAll`, `transferFrom`, `safeTransferFrom`. |

### Reads

- Round and pool state: `openRound`, `openPool`, `activeAttempt`, `attemptCount`, `versionCount`.
- Totals: `totalContributed`, `totalSponsored`, `totalSpent`.
- Constants: `MIN_ENTRY`, `MAX_ROUND_WISHES` (50), `RECOVERY_DELAY` (1 day), `MAX_RESULT_DOC_BYTES`.
- `round(id)` returns `(firstToken, wishCount, state Open|Sent|Built|Skipped, attemptCount, lastAttempt, version, contributed)`.
- `roundWishes(id)` returns `(tokenIds[], wishes[])` in order.
- `attempt(id)` returns `(round, status None|Pending|Succeeded|Refused|Failed|Abandoned, continuation, parentProven, sponsor, sentAt, settledAt, paid, failureStatus, requestId, resultHash, failureReason, parentJobId, jobId)`.
- `attemptOfRequest(requestId)`.
- `version(v)` returns `(round, attemptId, requestId, resultHash, jobId)`.
- `head()` returns `(mode Open|Continue|NeedsProof|Unknown, parentJobId)`.
- Receipts: `receiptOf`, `wishOf`, `contributorOf`, `roundOf`, `tokenURI` (an onchain SVG on #BFE3FF) and `totalSupply`.

Events: `Contributed`, `RoundSent`, `RoundBuilt` (includes the result `uri`), `AttemptFailed`, `StaleCallback`, `RoundSkipped`, `JobProven`, `ReceiptMinted`, and the ERC-721 events.

## Price, batch and surplus rules

- **The quote is always live.** It is read from `Intake.priceOf(action, IMD)` for `job.open` (first build) or `job.continue`. A zero or unavailable quote means the round is not sent. Contributions are still taken.
- **One open round.** Contributions join the newest round, so its receipt IDs are contiguous. A round holds at most 50 wishes, and a 51st contribution reverts with `RoundFull`.
- **Sending.** A round is sent when no attempt is active, the head is known (`Open` or `Continue`), the round has wishes and `openPool >= quote`. Exactly the quote is spent. The remainder of the pool stays in `openPool` and carries into the next round as funding for future batches, separate from the money spent on attempts.
- **Send now.** Paying the full quote while idle sends the open round immediately, together with any wishes already waiting.
- **Concurrent sends.** Ordering follows the transaction order in the block. The first payment that covers the quote sends the round. A later full payment joins the next round and goes out after the current build settles and its job is proven. If nothing has to be proven, it goes out through `skip` or `dispatch`. The second payer is never charged twice.
- **Changed prices.** If the quote rises above the pool, the round waits. Contributions do not revert unless the caller's own transaction would send at a quote above its `maxPrice`. If the quote falls, anyone can call `dispatch`.
- **Accounting.** The contract only pulls from the calling payer, and only the stated `amount` (or the quote, for `retry`). It checks that its balance rises by exactly that much. This holds: `totalContributed + totalSponsored == openPool + totalSpent`, and the IMD balance equals `openPool` unless someone transfers IMD in directly.
- **Exact allowance.** The Intake allowance is set to exactly the purchase before each request, and the contract requires it to be zero afterwards.
- **Payload bound.** Requests are bounded at 50 wishes of 140 bytes each, which fits the 16 KB body limit (see `src/orders/README.md`). A full round that the pool cannot pay can be sent by a funded `retry`, so no batch is left unserviceable.

## Serialization and the project head

Only one attempt is active at a time. The next parent is derived from the newest attempt only:

| Newest attempt | `head()` | Next build |
| --- | --- | --- |
| none | `Open` | `job.open` with `"ipfs":"made-by-chat"` |
| Succeeded, job proven | `Continue(jobId)` | `job.continue` with `parentJobId = jobId` |
| Succeeded, not proven, before `settledAt + RECOVERY_DELAY` | `NeedsProof` | anyone calls `proveJob` with the result document from the callback `uri` |
| Succeeded, still not proven, at or after `settledAt + RECOVERY_DELAY` | `Unknown` | only a caller-funded `retry` can name the newest project job; a late `proveJob` is still accepted |
| Refused (status 1) with a proven parent | the same parent | refusals create no job, so the head is unchanged |
| Failed, Abandoned or Pending | `Unknown` | only a caller-funded `retry` can name the head |

The callback carries no job ID, so the contract cannot learn the head after a failed job or a success whose result cannot be proven. With an `Unknown` head a pooled round cannot go out. Anyone can unblock it by paying for one attempt with `retry(apiHead, maxPrice)`, using `project.head` from `GET /jobs/:id`. A wrong head risks only that caller's payment. Once that attempt succeeds and is proven, pooled dispatch continues.

## Callbacks

Callbacks are accepted only from the fixed Intake and only for request IDs this contract created. Unknown IDs revert. A callback for an attempt that is no longer active, or no longer Pending, is a stale callback: it only emits `StaleCallback` and changes nothing.

`onResult` writes a few storage slots and emits the URI without storing it. Measured at under 150,000 gas, it is within the 200,000 gas stipend.

## Recovery

- **When.** The active attempt can be recovered immediately after a reported failure (`Refused` or `Failed`). If it never reports back, it can be recovered from `sentAt + 1 day`. A successful attempt whose job remains unproven stays `NeedsProof` until `settledAt + 1 day`, then becomes `Unknown` at exactly that timestamp. This covers result documents that are unavailable, exceed `MAX_RESULT_DOC_BYTES`, or have no usable top-level `jobId`. The proof delay starts at settlement, even if the build itself took more than a day. Nothing can freeze the site for good.
- **`skip()`** abandons the round. Its wishes and NFTs remain in the archive. It then tries to send the next round from the pool.
- **`retry(parentJobId, maxPrice)`** resends the same round's wishes when an attempt is active. The caller pays the full live quote, and contributors are never charged again. While idle, `retry` is allowed only when the head is `Unknown`, or when a full round's pool cannot pay. In that case it sends the open round and leaves the pool for later rounds. After an overdue success proof, it sends the open round (including a full one), preserving the already recorded version and successful attempt. `dispatch()` still returns false with an `Unknown` head, and `skip()` still requires an active attempt.
- **`parentJobId`** must be empty unless the head is `Unknown`. When it is `Unknown`, an empty value reopens a project, which is allowed only before any version exists.
- **Late results.** A result that arrives for an abandoned attempt is stale and cannot change the selected version. The last good version stays selected while waiting or recovering.
- **Late proofs.** `proveJob` remains available after the delay. Before a recovery retry, proving the newest success restores the known head and tries pooled dispatch. After a newer attempt exists, proving the older success only fills in its archived job ID: it cannot change the newer head or active attempt, dispatch a round, or create another version.

## Archive reads

- **Every version.** `version(v)` for `v` in `1..versionCount` links round → attempt → Intake `requestId` → `resultHash` → proven `jobId`. The newest version (`versionCount`) is the live site.
- **Every round.** `round(r)` and `roundWishes(r)` give its wishes and NFT IDs. Each attempt and its outcome is in `attempt(a)`.
- **Per-version CID.** The contract never stores a mutable latest pointer. For a version's page:
  1. Fetch the `RoundBuilt.uri` result document.
  2. Check that its `keccak256` equals `resultHash`.
  3. Read its `jobId` (equal to the onchain `jobId` once proven).
  4. Read that job's own `site.cid` from `GET /jobs/:jobId` or the publication history.
  5. Frame `https://imd-ipfs.xyz/ipfs/{CID}/` in an iframe that is sandboxed and never gets `allow-same-origin`.

  The ENS contenthash of `made-by-chat.identitymd.eth` shows only the current site, so it is never archived as a version's content.

## Checks

```sh
forge test
forge build --sizes
```

`foundry.toml` pins solc 0.8.26. To use `forge test --offline` on a fresh machine, install the compiler once while online (for example `svm install 0.8.26`, or run `forge build` once without `--offline`).

The tests run offline against local IMD and Intake doubles etched at the fixed addresses. They cover:

- send-now and exact approval/forwarding
- batch crossing and surplus carry
- minimum, wish and round-full reverts
- concurrent sends with serialized continuation from a proven head
- payer maximum under a raised price, and dispatch after a price drop
- callback authentication and the gas bound
- funded retry after a failed open
- skip of a silent attempt after one day, with the late result ignored
- the last good version kept after a failed continuation
- skip after a refusal, then pooled continuation
- result-document proof rejection
- recovery from an unusable success proof at exactly one day after settlement, with the preceding second blocked
- late proofs before and after recovery, full open round recovery, and preserved pool accounting
- receipt metadata

Runtime size is 24,385 bytes with the repository's optimizer settings, under the project's 24,476-byte ceiling and Ethereum's 24,576-byte limit. `forge build --sizes` reports the current compiled size.

## Post-deployment checks (never block deployment)

- Verify the source on Etherscan and confirm that the bytecode uses the fixed Intake and IMD addresses.
- On the requester's first round, confirm:
  - the `Requested` event's payer is changeme
  - the allowance is zero afterwards
  - the job's `paidBy` is changeme
  - the job is admitted
- Confirm the first real callback is delivered (`Completed.delivered == true`), with its gas use under 200,000.
- Confirm that the real result document hashes to `resultHash`, has a top-level `jobId`, and that `proveJob` accepts it.
- Confirm that a continuation using the proven head is admitted.
- Record how the head behaves after a failed continuation. Recovery is then a funded `retry` with the API head.
- Confirm that the per-job `site.cid` is published, and record when the ENS contenthash updates.
- No paid order is placed by deployment. The requester runs round one.
