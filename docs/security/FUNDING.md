# Funding exit: liveness-2 and liveness-5

Target `funding-exit`, batch `changeme-remediation`.
Base: **`378cb35e5326c188c574a6328687762279852ae1`** (queue-capacity landed).
All execution uses offline IMD/Intake doubles at the fixed addresses. No real transaction, approval, paid order or deployment was performed.

## Findings and disposition

| ID | Severity | Disposition and implemented control |
| --- | --- | --- |
| liveness-2 | medium | **Fixed.** Every contribution gets a permanent, individual one-day deadline and original-payer credit. At maturity the credit becomes unspendable by jobs, and a single bounded `refund(tokenId)` returns it without inspecting the head, querying Intake, buying a job or obtaining an API response. |
| liveness-5 | medium | **Fixed.** Admission rejects zero/unavailable applicable live prices before taking payment. Previously accepted unspent balances have the same independent exit even if pricing/service never recovers. Prices are not used in the refund path. |
| recovery-r1 | medium, inherited | **OPEN, not closed by this target.** A successful caller-supplied wrong-parent candidate can win the version and later lineage. Recorded by the recovery-control target in RECOVERY.md. Credit maturity/refunds contain the funding lock but do not authenticate off-chain lineage. |
| recovery-r2 | low, inherited | **OPEN for skip timing.** Paying for a new candidate postpones the recovering round's free skip. It does not change or spend mature credit, and therefore cannot postpone this funding exit. |

No new unresolved high/medium funding defect was found in the implementation and local checks. This is not independent review or aggregate release clearance. The board's `review-state`, `review-boundaries` and `closure` targets remain responsible for their independent reviews and release disposition. In particular, documenting recovery-r1 does **not** close it or satisfy the goal's requirement to fix all high/medium findings before deployment.

## Ledger and allocation

The former `_receiptEnd`/`_roundSpent` spent-prefix model could not account for refundable holes in a queued batch. It is replaced by one `Credit` per receipt:

```solidity
struct Credit {
    uint256 remaining;
    uint256 refundableAt;
    bool cancelled;
}
```

The original payer, original amount, round and text remain in the immutable `Receipt`. `refundableAt` uses the full block timestamp plus `RECOVERY_DELAY`; it does not rely on the receipt's legacy uint32 timestamp. The public `creditOf` getter exposes all three fields.

Rules are deterministic:

1. A successful contribution records exactly the received IMD as `remaining`, mints one receipt, and fixes the deadline. The 0.1 IMD minimum and uint128 receipt-amount bound are unchanged. Rejection or a failed immediate send rolls the entire contribution back.
2. Before maturity, a round's first canonical send consumes that round's fresh credits in ascending token ID order. A receipt can be partially spent. Refunded holes and mature credits are skipped. Neither another round's funds nor unsolicited transfers enter the calculation.
3. At `block.timestamp >= refundableAt`, all remaining credit becomes reserved for its payer automatically. `availableFunding` excludes it, even before a claim. This protects the actual exit from a competing dispatch, fresh contribution, price drop or sponsor. Deadlines are never reset by new wishes, transfers, callbacks, proofs, retries or skips.
4. A full batch's shortfall is `live quote - availableFunding(round)`, authorized by `maxShortfall`. Fresh contributor funds are consumed first; the sponsor pays the exact rest. If all credit is mature the sponsor pays the entire quote and all old credit remains claimable. If no shortfall exists, use ordinary dispatch.
5. Every retry/candidate is entirely sponsor-funded and creates no contribution credit. Sponsorship via retry or shortfall adds no wish and **mints no receipt**. Sponsor payments and all other forwarded IMD are final from changeme's perspective, including failed/refused jobs.
6. Unspent surplus stays with the original contribution; it never carries to a new round. After a round is sent, no retry can consume its residual credit. A Built or Skipped round's surplus has the same original refund deadline.
7. A successful refund clears the entire remaining credit, subtracts it from `openPool`, and adds it to `totalRefunded`. Only `receipt.contributor == msg.sender` may claim, and the token recipient is always `msg.sender`. NFT owners, token approvals and ERC-721 operators do not acquire this right.
8. Refunds perform no queue walk, quote lookup, head lookup, proof, Intake request or sponsor interaction. They touch one receipt, one credit, one round's cancellation count and totals, then transfer IMD. Both source and recipient balance deltas must equal the amount. All accounting effects and cancellation roll back on a false, reverting, missing, short or malformed token response. Payment/refund functions share the reentrancy guard.

Let `C`, `S`, `P`, `R` be contributed, sponsored, forwarded and refunded totals, respectively. Let `U` be the sum of all `remaining` values and `D` be unsolicited IMD, including any external service transfer back to the contract:

```text
C + S = P + R + U
openPool = U
IMD balance = U + D
receipt.paid = that receipt's contribution-funded spend + its refund + its remaining
```

The IMD balance relation assumes standard exact token accounting; the fixed token must be able to transfer for a refund to complete. Failure leaves the full entitlement intact. `P` includes both contributor and sponsor payments. Donations never modify C, S, R or U. There is no sweep of D and no mechanism to re-credit an external service's later payment. Cumulative round `contributed` and receipt `paid` retain their historical values after refunds.

For example, fresh credits of 0.4, 0.3 and 0.2 IMD paying a 0.5 quote leave 0, 0.2 and 0.2. If the 0.4 credit had already matured, a 0.5 quote would consume only the next two credits, preserving the entire 0.4 for its payer. Exact deadlines therefore cannot be extended by aggregating old and new funds.

## Admission and price failures

Applicable admission quotes are selected from the current internal head:

| Current mode | Required positive quotes |
| --- | --- |
| Open | open |
| Continue or NeedsProof | continue |
| Unknown, no version yet | continue and open (either recovery action is possible) |
| Unknown, at least one version | continue |

`_livePrice` performs a static call and copies at most one return word. A wrong chain, zero, absent code, reverting call or return length other than 32 bytes means unavailable. Missing/malformed return data no longer escapes through a high-level ABI decoder. `_requirePrice` rejects contributions/retries; dispatch/shortfall report unavailable without taking payment. IntakeBinding still rechecks the exact live quote at submission and requires the exact temporary allowance to be fully consumed. A quote becoming unusable after contribution never affects refund eligibility.

This policy checks the current applicable action, not hypothetical future prices or admission by the off-chain service. A positive quote is not a guarantee of build success. `contribute.maxPrice` still applies only if that transaction actually sends a job; it is not a future-use cap on the contribution.

## Cancellation, archive and queue behavior

A refund while the round is not Built marks that receipt `cancelled` and increments the round's cancelled-wish count. It can cancel an unbuilt wish whose payment was partially spent; only its residual credit is returned. `_wishes(round,false)` excludes cancelled receipts from **every subsequent** first send, retry or recovery candidate. An all-cancelled batch cannot submit an empty job. Maturity alone does not cancel a wish; a sponsor or fresh contributor may still pay for an unclaimed wish without consuming its mature credit.

`roundWishes` uses the unfiltered archive. Original text, payment, payer, NFT ID, round receipt range, wish count and version history are retained. The receipt is not burned. Refunding surplus after Built does not set cancellation. Indexers must show cancelled wishes as archived/cancelled, not as promises of future inclusion.

A refund cannot retract an earlier paid request. Its eventual callback may still succeed, and the job can include a now-cancelled wish if it was submitted before the cancellation. Recover the exact wishes for that attempt/version from Intake's `Requested.body` and request ID, using cancellation-event ordering when displaying history. Later retries omit the cancelled text. This timing is tested for both callback-before-refund and refund-before-callback outcomes.

The queue retains contiguous round/receipt ranges and 50-original-wish rollover. Cancelled slots are never reused. When the oldest waiting round is entirely cancelled, `dispatch` marks it Skipped, emits `RoundSkipped(round,0,caller)` and advances exactly one round, returning false. It does this before checking active attempts, the head or Intake, so an unavailable service cannot prevent tombstone removal. A refund itself never needs this cursor movement. Later dead batches are retired by additional calls, not an unbounded loop. `fundShortfall` reverts if no job can be sent and therefore does not persist this retirement; use `dispatch`.

The queue-capacity and recovery documents describe their earlier bases. Where their spent-prefix or pooled-dispatch examples differ, the final README and this per-receipt maturity model supersede those funding descriptions. Recovery's waiting periods, concurrent candidate selection and callback authentication remain in force.

## ABI and size

Added:

- `refund(uint256) returns (uint256)`.
- `creditOf(uint256) returns (uint256 remaining,uint256 refundableAt,bool cancelled)`.
- `availableFunding(uint256) returns (uint256)` (zero outside Open rounds).
- `totalRefunded() returns (uint256)`.
- `ContributionRefunded(uint256 indexed round,uint256 indexed tokenId,address indexed contributor,uint256 amount,bool cancelled)`.
- Errors `NotContributor(uint256)`, `RefundNotReady(uint256,uint256)`, `NoCredit(uint256)`, `RefundFailed()`.

No existing external selector, tuple layout or enum value was removed or changed. `unspentContribution` retains its selector and now reads remaining credit after spends/refunds. Unknown `creditOf` returns zeros; unknown `unspentContribution` reverts. `RoundSkipped` can now refer to an unsent fully cancelled batch with attempt ID zero. A `false` dispatch result can therefore still mean one cancelled round was retired.

The single deployed runtime is **23,226 bytes**, under the unchanged **23,300** project ceiling. Settings remain solc 0.8.26, optimizer 200, Cancun. `foundry.toml`, remappings, dependencies, configuration and `test/Size.t.sol` are unchanged. No linked/external library or additional deployment was introduced.

Space comes from compact receipt JSON instead of SVG metadata, a shared internal reentrancy entry check and token balance reader, and shared filtered/archive wish enumeration. Metadata keeps the full escaped wish, name and blue background color. Original payer, timestamp, round and amount remain available through receipt reads. The existing pure SVG utilities are not reachable from deployed `tokenURI`. Small static-call helpers validate return lengths; subtraction in `_spendCredit` is unchecked only after taking the minimum of the two operands.

## Checks and regression evidence

Base `forge test`: **160 passed**. Final `forge test`: **187 passed, 0 failed, 0 skipped** across 21 suites. Final `forge build --sizes`: exit 0, Changeme **23,226 bytes**. All execution is local. No test limit or compiler setting was relaxed for contract size.

| Tests | Evidence |
| --- | --- |
| `test/funding/FundingExit.t.sol` (23 tests, including a 256-run fuzz property) | Exact deadline and preceding second, immutable deadlines, original payer versus owner/operator, repeated claims, FIFO partial spends, Built surplus, Unknown/NeedsProof/overdue heads, absent/zero/reverting/malformed quotes, retries/shortfalls, cancelled request filtering, all-cancelled retirement, failed token transfers and reentrancy, direct transfers, uint128-sized amounts, full-width refund deadlines. |
| `test/funding/FundingModel.t.sol` (2 properties, 256 runs each) | Independent expected per-receipt spends/refunds, mixed original payers, arbitrary claim order, expired credit and refund holes, partial spends, sponsorship and competing candidates, NFT transfers, failed outgoing transfers, repeated claims, donations, 51–101 receipts and multiple round rollover. Each state transition checks remaining balances, deadlines, cancellation, immutable attribution, totals, payee balance and allowance. |
| `test/funding/FundingGas.t.sol` (2 tests) | Single-receipt exit with unavailable Intake and both one-wish and 501-wish queues; cold account/storage measurement, bounded by 180,000 execution gas. |
| Existing lifecycle, queue and security suites | All original test coverage retained. Recovery/late-proof fixtures now distinguish fresh funds from protected mature funds; mature-credit assertions were added. Unknown-head and callback/proof authentication checks remain. Wrong-chain admission now explicitly rejects payment. |
| Existing receipt tests | ERC-721 transfers/approvals, immutable original attribution, full maximum-length text, escaped JSON, base64 round trips and no active metadata media. Removed SVG metadata assertions were replaced with checks of the new compact rendering and retained attribution reads. |
| Existing request gas tests | Full 50 × 140-byte bodies, quote-heavy/late-punctuation worst cases, backlog-independent sends, separate large proof and dispatch. The bounded request gas guard is now 13M (was 12M) to cover the added per-receipt allocation; measured paths remain below it. |

Current measured execution/stipend values:

| Operation | Gas |
| --- | ---: |
| Cold single-credit refund, one waiting wish | 138,386 |
| Same refund, 501-wish backlog | 138,386 |
| Full quote-heavy continuation with shortfall | 9,135,999 |
| Same send, 501 later wishes | 9,135,999 |
| Full late-punctuation continuation with shortfall | 12,031,656 |
| 50th maximum-length contribution plus send | 12,444,793 |
| Maximum-size proof only | 10,398,847 |
| Maximum-size proof plus full continuation | 22,348,264 |
| Worst measured cold success callback minimum stipend, including 64 KiB URI | 124,392 |

These are local measurements, not live mainnet gas receipts. Transaction intrinsic gas is excluded. Refund work is independent of queue length; a payer with several receipts makes several independent claims. Large proofs and sends should use `proveJobOnly` followed by `dispatch` in separate transactions. The callback remains within the specified 200,000 stipend with 75,608 gas headroom. It never performs credit allocation or refunds.

Commands run for the final evidence: `forge test`, `forge build --sizes`, `forge test --match-path 'test/funding/*.t.sol'`, `forge test --match-path 'test/queue/RequestGas.t.sol' -vv`, and `forge test --match-test testStipendHeadroom -vv`. During implementation, the unchanged size test rejected larger drafts; renderer/shared-code changes repaired that. Lifecycle tests that tried to spend mature funds were updated to assert credit protection and separately exercise dispatch with fresh funding. All such intermediate failures are repaired in the final suite.

`forge build --sizes` also emits advisory lint warnings; exit 0 does not mean a warning-free lint run. The payment warnings were reviewed: every internal `_pull(from,...)` call binds `from` to the current caller, the shared `_enter` guard precedes external token calls, and outer contribution/send/refund functions emit the ledger events. There is no arbitrary third-party debit or unguarded funding entry point. Timestamp comparisons deliberately implement the one-day boundary. Yul character-class shifts are intentional bitmap membership tests; Solidity locals default to zero; base64's division intentionally rounds groups of three up before multiplying by four; packed encoding builds delimited text, not an ambiguous authentication hash. Existing integer-width limitations and parser limitations remain as listed below. No lint/configuration suppression was added. These observations do not replace independent security review.

## Remaining issues, trust and post-deployment observations

- **Recovery-r1 (medium) is still open**, as above: the contract has no authenticated API-head/lineage evidence for a caller-supplied recovery parent. A wrong-parent success can win, and later pooled builds can follow its proven job. Refunds do not solve this. The inherited regression explicitly demonstrates it. This must not be reported as aggregate high/medium closure.
- **Recovery-r2 (low):** candidate-funded skip postponement remains. Individual credit exit is independent of that timer and is now protected from it.
- **Intake writer trust:** the writer chooses success/failure, result hash and delivery. A completed-but-undelivered request can later receive arguments through another completion. The contract checks its own completed request record but cannot identify which outer completion carried the arguments. Reduced/suppressed callback stipends leave pending attempts recoverable after a day (`intake-3`/`intake-4`); mature credit exits independently.
- **Proof limits:** the inherited parser does not fully validate numeric grammar or UTF-8/surrogate pairs. It intentionally rejects escaped root keys, oversized/deep documents and nonliteral UUIDs. Unusable proofs lose automatic continuation but do not affect credit exits. Result proof authenticates a job ID, not a CID or lineage.
- **Direct transfers and late results:** unsolicited/external-return IMD is stranded, without credit or sweep. Cancellation cannot retract a job already paid for; late or losing jobs can alter the off-chain project/ENS even when their callbacks are stale. Archive UIs must distinguish paid request contents from later cancellation flags and the contract's selected version from the mutable ENS pointer.
- **Token/payer availability:** the fixed IMD must successfully transfer for a claim; failures preserve credit. Only the original payer can claim, including when that payer is a contract or has transferred its NFT. There is no key-loss or incompatible-payer rescue. The receipt's old uint32 `mintedAt` wraps in 2106; the full-width credit deadline, used for all spending/refund decisions, does not truncate there (regression included).
- **Unmoderated text/plain:** the byte allowlist and fixed build brief do not moderate meaning or guarantee model compliance. Wish/receipt/result text must be rendered as text/plain, never HTML or instructions. The generated page must keep wallets/signing/key/password forms out; wallet interaction belongs only to the separate bar. IPFS frames must stay sandboxed without `allow-same-origin`.
- **Deployment-only observations:** actual Intake admission and `paidBy`, completed-before-callback ordering, exact live token forwarding/allowance, the real callback stipend/delivery, result retrieval/proof compatibility, newest-job behavior, CID persistence and ENS timing need the real address and requester's first round. They are listed in README as observations, not local gates. No paid order was placed to obtain them. Independent contract review and unresolved medium findings remain distinct from these deployment-only observations.

## Changed paths

- `src/Changeme.sol`
- `src/receipt/ChangeReceipt.sol`, `src/receipt/ReceiptArt.sol`, `src/receipt/README.md`
- `test/funding/FundingExit.t.sol`, `test/funding/FundingModel.t.sol`, `test/funding/FundingGas.t.sol`
- `test/Changeme.t.sol`, `test/ChangeReceipt.t.sol`, `test/doubles/IMDDouble.sol`
- `test/lifecycle/Fixture.sol`, `test/lifecycle/Payments.t.sol`, `test/lifecycle/Recovery.t.sol`
- `test/queue/QueueCapacity.t.sol`, `test/queue/RequestGas.t.sol`
- `test/security/ProofBoundary.t.sol`, `test/security/RecoveryControl.t.sol`
- `README.md`, `docs/security/FUNDING.md`

The separate result is `artifacts/goal/batches/changeme-remediation/items/funding-exit/result.json`. Source changes stay within the assigned paths. Configuration, `test/Size.t.sol`, unrelated security reports, protocols and order generation are untouched.
