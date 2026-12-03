# Result proofs and wish text (target proof-boundary)

Base revision: `11d52068674577b5e3c59c2bac25c5b1645806f6`. Offline only: every check uses the local
IMD/Intake doubles (`test/doubles`). No real transaction, approval or paid build.

Changed paths: `src/Changeme.sol`, `src/orders/WishOrders.sol`, `src/orders/README.md`,
`test/WishOrders.t.sol`, `test/security/ProofBoundary.t.sol`, `test/security/LegacyProofParser.sol`,
`docs/security/PROOF.md`.

## Findings

| ID | Severity | Disposition |
| --- | --- | --- |
| wishes-2 | high | fixed |
| wishes-3 | low | fixed |
| receipt-1 | low | fixed |
| proof size/gas bound | (brief) | fixed: 16,384 bytes, 64 levels, measured |
| liveness-1, funds-1, intake-1, wishes-1, none-1 | high | fixed at base `11d5206`; behavior kept and rechecked here |

### wishes-2 (high): an escaped alias proved the wrong parent

**Original scenario.** `proveJob` compared root keys byte for byte with `jobId`, so a key spelled
`jobId` was treated as a different member. A document such as
`{"jobId":"A…","jobId":"B…"}` is, to any standard JSON reader, one with a duplicate `jobId`
whose last value (`B`) wins. The old parser proved `A`, so the next continuation named a
parent that differs from what an off-chain reader of the same hash-committed document sees.
`LegacyProofParser` (a verbatim copy of the base parser, test-only) returns `A` for both member
orders: `testLegacyParserProvedWrongParentForEscapedAlias`.

**Fix.** The parser rejects every root-level key that contains any backslash escape. It does not
decode them, so an escaped alias cannot name `jobId`. A duplicate literal root `jobId` is still
rejected. The value must be a literal 36-byte lowercase UUID between two quotes, so escaped UUID
characters are rejected even if they decode to a valid UUID. Nested keys and values may use any
valid escape, and nested `jobId` members are ignored.

**Tests** (`test/security/ProofBoundary.t.sol`): `testEscapedAliasAfterLiteralRejected`,
`testEscapedAliasBeforeLiteralRejected`, `testEscapedJobIdKeyAloneRejected`,
`testAnyEscapedRootKeyRejected`, `testEscapedUuidRejected`, `testFullyEscapedUuidRejected`,
`testDuplicateLiteralRootKeyRejected`, `testNestedLiteralKeysIgnored`, `testNestedOnlyRejected`,
`testRootStringValueJobIdIsNotAKey`, `testEscapedNestedKeysAndValuesIgnored`.

### wishes-3 (low): a root closing `]` was accepted

**Original scenario.** The base parser counted `{`/`[` and `}`/`]` as one depth counter. It
accepted `{"jobId":"…"]` and `{"a":[1},"jobId":"…"}` (`testLegacyParserAcceptedRootClosingBracket`).

**Fix.** The parser now validates the whole document with a state machine and a per-level
object/array bitmap. Each close must match its opener. Commas, colons, keys, strings (no raw control
bytes, only `\" \\ \/ \b \f \n \r \t \uXXXX` escapes), `true`/`false`/`null` and number characters
are checked. Only whitespace may follow the root object, and the root must be an object.

**Tests:** `testRootClosingBracketRejected`, `testMismatchedNestedDelimitersRejected`,
`testMismatchedNestedObjectCloseRejected`, `testMalformedDocumentsRejected` (20 cases: empty, blank,
root array, trailing bytes, second root, trailing/leading comma, missing colon, adjacent strings, bad
literals, raw newline, bad escape, bad `\u`, empty array slot, bare word, truncated, unterminated,
37-byte id, uppercase id), `testDepthLimit`, `testValueGrammarAccepted`.

### receipt-1 (low): backslash wishes

**Original scenario.** Wishes could contain `\`. The order encoder escaped it correctly, but it let
a wish spell JSON escape sequences (`\n`, `b`) in receipts, events and any downstream renderer
that unescapes text once too often.

**Fix.** `WishOrders` no longer allows `\` (`InvalidWishByte(index, 0x5c)`). The allowlist is now
`a-z 0-9 space . , ! ? ' - : ; ( ) "`. The double quote is still accepted and is the only byte the
encoder escapes (as `\"`). `ReceiptArt` is unchanged and still escapes `"`/`\` for JSON and
`& < > " '` for XML, keeping full wish metadata and the `#BFE3FF` art. Contracts cannot mint
backslash wishes any more.

**Tests** (`test/WishOrders.t.sol`): `testRejectsBackslashWishes`, `testAllowedWishBytesExactly`
(all 256 byte values: exact accept set, plus encoding of each accepted byte), updated
`testExactContinuationWithMultipleEscapedWishes`, `testMinimumLengthAndAllowedPunctuation`,
`testRejectsWishesWithoutLettersOrDigits`, and `testMaximumBatchFitsIntakeWithWorstCaseEscaping`
(worst case is now 50 wishes of `a` + 139 quotes).

### Proof size and gas bound

`MAX_RESULT_DOC_BYTES` went from 262,144 to **16,384** bytes, and `MAX_JSON_DEPTH` = **64** is new.
The length is checked before hashing. The one public result document checked as a schema sample
(job `f310ba3c…` from `docs/intake.md`) is 802 bytes, so the limit leaves about 20 times
headroom. The scanner is in Yul and skips plain string content 32 bytes at a time.

Measured `proveJob` execution gas for accepted documents at the size limit
(`testWorstAcceptedProofGasIncludingDispatch`, local doubles, calldata intrinsic cost not included):

| Document shape (≈16 KiB) | proof only | proof + automatic dispatch of a full round |
| --- | ---: | ---: |
| one long plain string | 0.51M | 18.85M |
| whitespace | 1.77M | 20.11M |
| `A` escapes in a string | 3.48M | 21.82M |
| `[],` repeated | 7.65M | 25.99M |
| `0,` repeated (worst) | **10.44M** | **28.78M** |

The test requires a proof-only cost below 12M and a total below 30M. The dispatch half sends a full
round of 50 wishes of 140 bytes with maximum escaping, a request body of about 14.9 KB (at most
16,384 bytes, checked). About 10–11M of the dispatch is the local `IntakeDouble` writing that body
to storage, which the real Intake only emits as an event. Calldata for a 16 KiB proof adds at most
about 0.26M intrinsic gas. Automatic dispatch stays coupled to `proveJob` and is counted in the
budget.

## Rechecked: settledAt-based one-day fallback and late proofs (base fix `11d5206`)

- A rejected or never-submitted proof changes nothing: no job id, no parent, no attempt, no pooled
  spend (`_rejected` helper, used by every rejection test, checks `openPool`, `totalSpent`,
  `attemptCount` and head mode).
- Unsupported or unavailable documents keep timed recovery. At `settledAt + 1 day - 1`, `retry`
  reverts `HeadNeedsProof`. At exactly `settledAt + 1 day` the head is `Unknown` and a caller-funded
  `retry(parent)` works without charging contributors (`_timedRecovery`,
  `testUnavailableProofKeepsTimedRecovery`, `testOversizedProofRejectedEvenWithMatchingHash`).
- Delayed settlement: a callback five days after sending still needs a proof and counts the day from
  `settledAt`, not `sentAt`. A proof after the day still records the job and dispatches the waiting
  round from the pool (`testDelayedSettlementCountsFromSettledAt`).
- A silent attempt can be skipped at exactly `sentAt + 1 day`, not one second earlier
  (`testSilentAttemptRecoverableAtExactDelay`).
- A proof submitted after a newer attempt is recorded on the older attempt but neither moves the
  head nor dispatches. The newer attempt's own proof then drives the next continuation
  (`testProofAfterNewerAttemptDoesNotMoveHead`, `testProofBeforeNewerAttempt`).
- `dispatch()` never guesses a parent for an unproven success (`testUnprovableSuccessNeverSpendsPool`).
- Hashes commit exact bytes. Reformatted or extended copies revert `ResultHashMismatch`, and the
  version keeps `keccak256` of the exact bytes (`testHashCommitsExactBytes`).

## ABI and behavior changes for the frontend

- New public constant `MAX_JSON_DEPTH() = 64`. `MAX_RESULT_DOC_BYTES()` is now `16384` (was 262144).
  No function, event or error signature changed.
- `contribute` reverts `InvalidWishByte(i, 0x5c)` for any backslash. Front-end validation should use
  the allowlist `a-z 0-9 space . , ! ? ' - : ; ( ) "`, 1–140 bytes, with at least one letter or digit.
- `proveJob` reverts `BadResultDocument()` for: more than 16,384 bytes, more than 64 levels, any
  invalid JSON, a root that is not an object, an escaped root key, a missing or duplicate root
  `jobId`, or a value that is not a literal lowercase UUID. Submit the exact fetched bytes and do
  not reserialize them. On rejection the UI should offer the timed `retry(parentJobId)` once
  `head()` reports `Unknown`.

## Remaining parser limitations

- Number grammar is checked by character class only (`-1.2.3` is accepted as a value). Literals,
  strings and structure are checked exactly. Numbers never affect structure or the extracted id.
- UTF-8 in strings is not validated (bytes ≥ 0x80 pass through). `\u` escapes are not checked for
  surrogate pairing.
- Escaped root keys are rejected even when harmless. A result document that ever escapes a root key,
  exceeds 16 KiB or nests deeper than 64 cannot be proven. That round then needs the caller-funded
  recovery after one day. Nothing freezes, but automatic continuation is lost for that round.
- The proof authenticates only the result document's `jobId`, not a site CID (see `docs/intake.md`).
