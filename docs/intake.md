# changeme: Ethereum Intake binding

This target supplies an internal payment library, ABI subsets and offline doubles. It deploys nothing. The only eventual production deployment is the changeme ERC-721; the release target owns that deployment. All transaction tests here use local bytecode, with no fork, RPC requirement, account, signing or paid order.

## Evidence and provenance

Reviewed on 2026-12-02:

| Evidence | What it establishes |
| --- | --- |
| [Mainnet Intake verified source and ABI](https://etherscan.io/address/0xa43e6F75ee006411F79Ac1C84120606C2330DE82#code), `src/Intake.sol` | `priceOf`, both request methods, payment forwarding, request IDs, completion events, failure hooks and callback encoding |
| [Mainnet IMD verified source and ABI](https://etherscan.io/address/0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7#code), `src/BridgedFP.sol` and its inherited `ERC20.sol` | ERC-20 boolean approval/transfer returns, allowance consumption and 18 decimals; the token is an OFT, with no permit in this ABI |
| [Official protocol documentation as Markdown](https://imd.fun/docs/llms.txt), sections “Pay onchain”, “Next version”, “What comes back”, “Following it”, “Jobs”, “Publications and sites” | Action versions, offchain admission, callback interpretation, result snapshots, continuation ownership, project head and publication records |
| [Official capabilities](https://api.imd.fun/requests/capabilities) | Ethereum chain ID 1, the two fixed addresses, supported actions and advertised prices |
| [Official public API reference](https://imd.fun/docs/api/#intake) | Public endpoint reference; the source contract is authoritative for Solidity behavior |

SHA-256 of the UTF-8 source text decoded from Etherscan's `data-csource` attribute (not the HTML page): Intake `src/Intake.sol`: `e182cadac8c65d9f8dc0d637654e41bb05d6c124eaad49a180380c0c457d4ee9`; IMD `src/BridgedFP.sol`: `30cf0a98d8e56a63036b672f810e34e32ddb6335e4f2c03ec79713b3cd8931ad`; IMD's inherited `ERC20.sol`: `9f906af4cba6e7e091dc12d45e6687e1239cf82d17678198424250fd64ab96bd`.

Read-only `eth_call` through `https://ethereum-rpc.publicnode.com` returned `500000000000000000` for both job actions on the review date, near block 26,545,510. The capabilities response agreed. These are observations, not constants used for payments. No transactions were sent. The requester's tested payloads, iframe behavior and 200,000 callback gas budget are accepted as given.

## Interface for the next targets

Import `src/protocol/IntakeBinding.sol`. Every library function is internal and compiles into its consumer; no linked library or second deployment is needed. There are no package dependencies or remappings.

| Member | Use |
| --- | --- |
| `IntakeBinding.INTAKE`, `.IMD`, `.CHAIN_ID` | Fixed mainnet addresses and chain ID 1; no setters |
| `.JOB_OPEN`, `.JOB_CONTINUE` | Right-zero-padded `bytes32("job.open@job-1")` and `bytes32("job.continue@job-1")`; **not keccak hashes** |
| `price(bytes32 action) -> uint256` | Fresh `Intake.priceOf(action, IMD)`; reverts for another chain, unsupported action or zero/unavailable price |
| `submit(bytes32 action, bytes body, uint256 expectedPrice) -> bytes32 requestId` | Validates body length, rereads price, checks it equals the budget, clears any old allowance to zero, approves exactly that price, calls `requestWithFailure`, and requires allowance zero afterward |
| `requireCallbackCaller()` | Reverts unless `msg.sender` is the fixed Intake. The consumer must additionally authenticate its own pending ID and reject replay/obsolete attempts |
| `.SUCCESS`, `.REFUSED`, `.FAILED` | Documented status values 0, 1, 2; the actual Intake routes **every nonzero** status to the failure hook |

`submit` pays from `address(this)`, so the changeme contract is the job's payer, not the contributor, transaction origin or website wallet. The controller must obtain its IMD first, guard payment entry points against reentrancy, record each returned request ID against its round/attempt, and implement the two `IIntakeReceiver` callbacks below. Payment and approval changes roll back together on a revert. Neither the current 0.5 IMD job price nor the 0.1 IMD contribution minimum is a price fallback in this library. Contribution accounting and message/body generation belong to the other targets.

The binding deliberately leaves body semantics and project IDs to the order layer. Its production behavior always uses `requestWithFailure`, targets itself and selects the two fixed callback names. `IIntake` also includes plain `request` and writer-only `complete` for ABI decoding and fixture compatibility; changeme must never call `complete`.

```solidity
// Relevant deployed signatures; Callback is (address target, bytes4 selector).
priceOf(bytes32 action, address asset) returns (uint256 amount)
request(bytes32 action, bytes body, Callback callback, address asset, uint256 amount)
    payable returns (bytes32 requestId)
requestWithFailure(bytes32 action, bytes body, Callback callback, bytes4 onFailure,
    address asset, uint256 amount) payable returns (bytes32 requestId)
requests(bytes32 requestId)
    returns (address payer, address callbackTarget, bytes4 callbackSelector, bool completed)
failureSelectorOf(bytes32 requestId) returns (bytes4 selector)
complete(bytes32 requestId, uint8 status, bytes32 resultHash, string uri, bytes args)
```

Intake permits payment above the price and forwards the **whole** amount. Our binding sends exactly the current price. IMD's `approve(address,uint256)` returns `bool`; a finite allowance decreases by the pulled amount in `transferFrom`. Intake pulls directly from the payer to its own `payTo`, rather than retaining funds or requiring a transfer to Intake first. A zero `priceOf` means the action is not sold. Body length is 1–16,384 bytes; JSON validity and ownership are checked by the plane **after** payment. An invalid body can therefore spend the full price without buying a successful build. No refunds exist.

The open body uses the requester's established shape:

```json
{"skill":"build-website","objective":"...","ipfs":"made-by-chat"}
```

The continuation body uses boolean `ipfs`, with the project's newest job ID:

```json
{"skill":"build-website","objective":"...","ipfs":true,"parentJobId":"<project.head>"}
```

The strings above are schema notation, not production values. This binding has no initial project ID, owner, recipient or fake deployment setting. The order layer must generate objectives that treat short plain-text messages as wishes, with the fixed job requirements supplied separately. The iframe is the IPFS copy at `https://imd-ipfs.xyz/ipfs/{CID}/`, sandboxed without `allow-same-origin`; wallet UX belongs only to the changeme bar.

## Callbacks and terminal states

Success is selector `0x4374622e`:

```solidity
onResult(bytes32 requestId, bytes32 resultHash, string uri)
```

Failure is selector `0x5a0df71e`:

```solidity
onFailure(bytes32 requestId, uint8 status, bytes32 reason,
    uint16 agreed, uint16 answered, bytes signature)
```

The writer calls Intake's `complete`; **Intake** calls the receiver. The writer, payee, IMD token and IntakeDelivery are not authorized callback callers for this same-chain binding. Anyone can buy a separate request and name changeme as target, which is why checking the caller alone is insufficient.

`complete.args` is `abi.encode(...)` of the callback parameters **without** the selector. Intake prepends the selector committed in the request. Success passes the Intake request ID, the result document hash and its URI. Failure passes the request ID, a nonzero status, right-padded ASCII reason, two `uint16` panel counts, and dynamic signature bytes (currently empty for failures). Status 1 means admission refusal; 2 means work ended without a result, including cancellation, blocked/superseded work or failure. Job callbacks are not oracle attestations and carry no oracle signature.

For failures, Intake checks that the first two ABI words match the request ID and status when nonempty args and a failure hook are present. Empty failure args suppress the callback. Intake does **not** validate that success args match the outer ID, hash and URI; that pairing is part of the privileged writer's trust. It does not parse the result document or attest a website CID.

Intake sets `requests[id].completed = true` before attempting the callback. It emits:

```solidity
Completed(bytes32 indexed requestId, uint8 status, bytes32 resultHash,
    string uri, bool delivered)
```

`delivered` means the low-level receiver call succeeded; it does not prove correct application state or publication. A revert, out-of-gas callback, missing target code, or empty failure args can leave Intake terminal while changeme still thinks the attempt is pending. Completion cannot be replayed. The getter retains only the completed boolean, not the status/hash/URI; those are in the event and public result records.

The stipend is 200,000 gas, with no ETH. Intake refuses an underfunded writer transaction before starving the callback: it requires `stipend + stipend / 63 + 20_000` gas at its check. Keep callbacks to bounded storage/events and settle work later. Do not fetch ENS, parse large JSON, start a new job or transfer NFTs in the callback. The later round controller must bound any URI storage and keep public retry/skip available after one day; a received failure, dropped callback or never-completed request must not freeze the contract. A completed boolean alone cannot authorize adopting a result or refunding already-forwarded IMD.

## From an Intake request to a project head

Intake derives its ID as `keccak256(abi.encode(block.chainid, address(Intake), ++nonce))`. That is **not** a job UUID. `Requested` contains the full body and indexed request ID, payer and action, so the submission transaction can be indexed even when it originated inside changeme.

1. Use [GET /intake/1/:transactionHash](https://imd.fun/docs/api/#intake) and select the matching `entries[].requestId` (and log index if several requests share a transaction). Verify the entry's Intake, payer and action. `404 unknown_transaction` is possible before indexing.
2. After admission, `entry.admission.result.jobId` is the job UUID; `statusUrl` and `resultUrl` identify the corresponding job routes. A refused request may never create a job.
3. A successful completion's `uri` points to a **result document**, normally `ipfs://{RESULT_DOCUMENT_CID}/result.json`, with the API's `/intake-results/:id` as fallback if pinning is delayed. `resultHash` is the keccak-256 of those exact bytes. Fetch raw bytes and hash them before parsing: reserializing JSON changes the commitment. The result document's top-level `jobId` is the completed job UUID.
4. [GET /jobs/:id](https://imd.fun/docs/api/#jobs) exposes `project.id`, `project.head`, `project.running`, `project.versions` and `paidBy`. `project.head` is the newest completed-or-blocked job, which may differ from the latest **successful** version. Wait for a running continuation to end before ordering another. Send `parentJobId = project.head`, not the root/project ID, Intake ID, site ID or an older success.

Only the address that paid for the original project can continue it; this cannot be changed. Both opening and continuing must originate from changeme itself. A project opened by the requester or another wallet cannot be adopted simply by passing its job ID.

**Onchain limit:** the three success callback arguments contain no explicit job ID or project head. The consumer can authenticate a successful job ID by accepting the exact hash-committed result document as a later calldata proof and parsing its **top-level** `jobId`; matching an arbitrary nested `jobId` substring is unsafe. A fresh `/jobs/:id/result` response can change after completion, so prefer the immutable completion URI and validate its hash. This target does not implement a JSON parser.

The current public API head is an offchain read, not an authenticated onchain field. A failed continuation can advance the head without producing a success document. Neither a previous success proof nor the current ENS record proves that head. The round controller must account for this in recovery (for example, a retry caller supplies the API head and funds the entire new attempt, with incorrect input risking only that caller's new payment). Do not promise that a hash proof for an older success guarantees admission of a continuation, and do not let inability to prove a new head block skipping. No paid probe was made to explore this boundary.

## Publication identity and ENS

The supported per-version publication source is the job's `site` record and the project's publication history: [GET /jobs/:id](https://imd.fun/docs/api/#jobs), [GET /publications](https://api.imd.fun/publications?type=sites&pageSize=1), and [GET /sites/:id](https://imd.fun/docs/api/#publications). A publication's `versions[]` binds `jobId` to `site.{cid,status,ensName}`; detailed site records include `jobId`, `cid`, `ensName`, naming transaction/block, publication timestamps and supersession. Keep each version's own CID for browsing.

As a read-only schema check, the [public job f310ba3c-9087-4a6f-8b51-4739737aeee1](https://api.imd.fun/jobs/f310ba3c-9087-4a6f-8b51-4739737aeee1) exposed those `site` fields and `project.head`. Its [result response](https://api.imd.fun/jobs/f310ba3c-9087-4a6f-8b51-4739737aeee1/result) had top-level `jobId`, `projectId`, `state`, `complete`, `launch`, `source`, `files`, `delivery`, **no site/CID field**. Its publication history retained different site CIDs across versions sharing one ENS name. This is evidence of the API shape, not a changeme project ID or a configured value.

For changeme's built page, `made-by-chat.identitymd.eth` is the current ENS pointer, as established by the requester. Its contenthash encodes the current IPFS location (decode the [ENS contenthash format, EIP-1577](https://eips.ethereum.org/EIPS/eip-1577)). The contenthash's CID belongs in `https://imd-ipfs.xyz/ipfs/{CID}/`. That is a **site** CID, distinct from the result document's CID and from the hexadecimal `resultHash`.

An ENS name moves as versions publish. Reading its current contenthash later can return an older publication before naming completes, or a newer one after another build; merely observing a changed record does not authenticate a round-to-CID mapping. `resultHash` authenticates only the exact result JSON. The currently documented snapshot does not commit the site's CID. A UI may use the API's per-job site history, while an onchain ENS snapshot can only be described as a best-effort observation unless paired with additional verifiable evidence. Publication identity, site availability and publication timing must not gate retry/skip or future payments permanently.

## Offline fixture and checks

`test/doubles/IMDDouble.sol` implements the used ERC-20 signatures, 18 decimals and finite/infinite allowance behavior. Test-only mint and failure controls do not exist on the production token. It omits OFT bridging and metadata administration.

`test/doubles/IntakeDouble.sol` mirrors the relevant deployed ABI, request IDs, body limits, underpayment rejection, direct forwarding, stored callbacks, writer-only one-shot completion, failure envelope check, fixed stipend and completion event. It accepts overpayment like the real Intake; the binding's tests establish exact payment. Fixture initialization, price control and observation fields are test-only. It omits quotes, EIP-712, ownership transfer and offchain admission/building/publication. Its SafeERC20 path is exercised with boolean-returning IMD, not arbitrary adversarial ERC-20 return encodings.

The suite installs only these doubles at the fixed addresses with `vm.etch` and sets the local chain ID to 1. Test consumers, writer/treasury identities, synthetic JSON IDs and synthetic URIs are isolated test fixtures, never production configuration.

```sh
forge test --offline --match-path test/IntakeBinding.t.sol
```

The suite covers exact action/ABI/event encodings, live and retired prices, stale budgets, chain restriction, both payload shapes, allowance reset and full consumption, forwarding, atomic failure rollback, callback caller plus request ownership, replay, both terminal failure statuses, absent failure callbacks, callback revert/OOG, and the writer's minimum gas check. A fuzz test checks exact payment across nonzero `uint96` prices. Passing the fixture suite establishes local integration behavior; it is not independent security review or evidence of a completed live job.

## Release observations that remain after deployment

The release README should record these as observations to make after deployment, not prerequisites that demand a paid order here:

- The real changeme address, bytecode/source verification, and that the deployed consumer uses these immutable mainnet endpoints.
- The requester's first-round transaction and returned request ID, indexed job UUID/project ID, and `paidBy == changeme`.
- The first real completion's exact result bytes/hash/URI, callback delivery and consumer gas use within 200,000 gas. Local fixture delivery is already tested; final controller gas needs its own tests.
- The actual per-job site CID, the ENS naming transaction/contenthash and their publication timing, and whether the publication history retains subsequent versions.
- Continuation admission from changeme using the project's current head, including head behavior after failure, and permissionless one-day recovery in the final controller.

No mainnet transaction or paid order was placed by this target. There is no missing requester address or secret needed to use the binding. The concrete integration limits are the offchain head after failed work and the absence of a site-CID commitment in the documented result snapshot; downstream logic/UI must preserve those trust boundaries.
