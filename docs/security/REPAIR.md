# Repair of the re-review (target repair)

**Result: nothing to repair. The last line of `docs/security/RECHECK.md` is
`OPEN HIGH/MEDIUM: 0`. As the brief requires in that case, `src/` is unchanged. No test,
configuration or `test/Size.t.sol` was changed either.**

- Started from commit `9ab72a95d40360cb9461b4794149cd052f00076d` (trunk after recheck).
- Changed paths: `docs/security/REPAIR.md` only.
- ABI changes in this target: **none**. For the site's notes: the ABI change since the earlier
  review (`30217fe` to `1ac6800`, recorded in RECHECK.md) is one new error
  `ParentSuperseded(uint256)`. `availableFunding` changed from public to external, with the same
  selector. No function or event was added, removed or changed.

## RECHECK findings and their disposition

| id | severity | what changed here | test | status |
|---|---|---|---|---|
| `review-l1` | high (earlier) | nothing: RECHECK found it closed by skip-commit | `test/security/SkipCommit.t.sol` | closed |
| `recovery-r1`, superseded-parent form | medium (earlier) | nothing: RECHECK found it closed by parent-guard (`ParentSuperseded`) | `test/security/RecoveryControl.t.sol` | closed |
| `recovery-r1`, unseen-parent form | medium (earlier) | nothing: it needs the Intake to accept a parent its published rule refuses (`invalid_parent`) | doubles accept any parent, so no offline test can show it | provable only after deployment (README) |
| `funding-r3` | medium (earlier) | nothing: RECHECK found it closed by fair-batches | `test/funding/FairBatches.t.sol` | closed |
| `recheck-1` | low | nothing (fix needs new storage and proof logic, not a line or two; out of this target's case) | none added | open, low: disclose in README (show versions by request id and CID) |
| `recheck-2` | low | nothing | none added | open, low: the site should offer `fundShortfall` for the gap |
| `recheck-3` | low | nothing (src left unchanged as the brief requires when RECHECK shows 0 high/medium) | none added | open, low: one-line fix suggested in RECHECK (cancel only while the round is `Open`) |
| `recheck-4` | info | nothing | none added | open, info: document in the site notes |

Earlier lows still open, unchanged: `recovery-r2` (low), `funds-4` (external state), `funds-5`
(direct transfers are stranded, by design), `receipt-5` (sponsors get no NFT, disclosed).

## Checks run

- `forge build --sizes`: success. Changeme runtime **23,728 bytes** (initcode 23,832; ceiling
  23,800 in `test/Size.t.sol`; target <= 24,200).
- `forge test`: **216 tests passed**, 0 failed, 0 skipped (23 suites).
- `forge test && test -s docs/security/REPAIR.md`: exit 0.

No transaction was sent, no order was placed and nothing was deployed.

OPEN HIGH/MEDIUM: 0
