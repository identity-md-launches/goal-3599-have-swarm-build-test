// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IIMD} from "./protocol/IIMD.sol";
import {IIntake} from "./protocol/IIntake.sol";
import {IIntakeReceiver} from "./protocol/IIntakeReceiver.sol";
import {IntakeBinding} from "./protocol/IntakeBinding.sol";
import {WishOrders} from "./orders/WishOrders.sol";
import {ChangeReceipt} from "./receipt/ChangeReceipt.sol";

/// @title changeme
/// @notice A website owned by this contract. Anyone adds a short wish and pays IMD; every
/// contribution mints a CHANGE receipt. When the open round's pool covers the live Intake quote
/// (and no build is running) the round is sent to the IMD swarm as one rebuild. Every attempt,
/// round and successful version is kept on-chain forever.
/// @dev One immutable, ownerless contract: no owner, admin, proxy, pause, fee, ERC-20 or pool.
/// See README.md for the full price, batch, recovery and archive rules.
contract Changeme is ChangeReceipt, IIntakeReceiver {
    // ------------------------------------------------------------------ constants

    /// @notice Smallest accepted contribution (0.1 IMD).
    uint256 public constant MIN_ENTRY = 0.1 ether;
    /// @notice Wishes per round, equal to the order encoder's per-request maximum.
    uint256 public constant MAX_ROUND_WISHES = WishOrders.MAX_WISHES;
    /// @notice Delay before recovering a silent attempt or an unproven success.
    uint256 public constant RECOVERY_DELAY = 1 days;
    /// @notice Largest result document `proveJob` accepts (bounds calldata scanning).
    uint256 public constant MAX_RESULT_DOC_BYTES = 262_144;

    // ------------------------------------------------------------------ types

    enum RoundState {
        Open, // collecting wishes (only the newest round)
        Sent, // an attempt for it is pending or awaiting retry/skip
        Built, // an attempt succeeded: it is a version
        Skipped // abandoned by skip(); its wishes stay in the archive
    }

    enum AttemptStatus {
        None,
        Pending, // paid, waiting for the Intake callback
        Succeeded, // onResult accepted while it was the active attempt
        Refused, // onFailure status 1 (admission refused)
        Failed, // onFailure any other nonzero status
        Abandoned // still pending when it was retried or skipped
    }

    /// @notice How the next build names its parent.
    enum HeadMode {
        Open, // no project yet: job.open
        Continue, // continue from a proven newest job
        NeedsProof, // newest success is unproven and still within RECOVERY_DELAY (anyone: proveJob)
        Unknown // failed, silent or overdue proof: only a caller-funded retry may name the head
    }

    struct Round {
        uint64 firstToken; // receipts firstToken .. firstToken + wishCount - 1 hold the wishes
        uint32 wishCount;
        RoundState state;
        uint32 attemptCount;
        uint64 lastAttempt;
        uint64 version; // nonzero once built
        uint128 contributed; // IMD paid by this round's contributors
    }

    struct Attempt {
        // slot 1
        uint64 round;
        AttemptStatus status;
        bool continuation; // job.continue (true) or job.open (false)
        bool parentProven; // parent came from on-chain proof (false: caller supplied it)
        address sponsor; // zero: paid from the contributors' pool; else the caller who paid
        // slot 2
        uint40 sentAt;
        uint40 settledAt;
        uint128 paid;
        uint8 failureStatus;
        // slots 3..
        bytes32 requestId;
        bytes32 resultHash;
        bytes32 failureReason;
        string parentJobId;
        string jobId; // proven from the hash-committed result document
    }

    // ------------------------------------------------------------------ errors

    error Reentrancy();
    error AmountBelowMinimum(uint256 amount, uint256 minimum);
    error RoundFull(uint256 round);
    error PullFailed();
    error PriceAboveMax(uint256 price, uint256 maxPrice);
    error PriceUnavailable(bytes32 action);
    error NothingToRecover();
    error NotRecoverableYet(uint256 attemptId, uint256 readyAt);
    error RetryNotNeeded();
    error EmptyRound(uint256 round);
    error ParentNotAccepted();
    error ParentRequired();
    error HeadNeedsProof(uint256 attemptId);
    error UnknownRequest(bytes32 requestId);
    error UnknownAttempt(uint256 attemptId);
    error NotSucceeded(uint256 attemptId);
    error AlreadyProven(uint256 attemptId);
    error ResultHashMismatch(bytes32 expected, bytes32 actual);
    error BadResultDocument();
    error UnknownVersion(uint256 version);

    // ------------------------------------------------------------------ events

    event Contributed(
        uint256 indexed round, uint256 indexed tokenId, address indexed contributor, uint256 amount, string wish
    );
    event RoundSent(
        uint256 indexed round,
        uint256 indexed attemptId,
        bytes32 indexed requestId,
        bool continuation,
        string parentJobId,
        uint256 price,
        address sponsor
    );
    event RoundBuilt(
        uint256 indexed round,
        uint256 indexed attemptId,
        uint256 indexed version,
        bytes32 requestId,
        bytes32 resultHash,
        string uri
    );
    event AttemptFailed(
        uint256 indexed round, uint256 indexed attemptId, bytes32 indexed requestId, uint8 status, bytes32 reason
    );
    event StaleCallback(uint256 indexed attemptId, bytes32 indexed requestId, bool success);
    event RoundSkipped(uint256 indexed round, uint256 indexed attemptId, address caller);
    event JobProven(uint256 indexed attemptId, uint256 indexed version, string jobId);

    // ------------------------------------------------------------------ state

    uint256 private _lock = 1;

    /// @notice Round currently collecting wishes. Rounds are numbered from 1.
    uint256 public openRound;
    /// @notice Unspent IMD held for the open round and later rounds (never part of a spent attempt).
    uint256 public openPool;
    /// @notice Attempt waiting for a callback or for retry/skip; zero when idle.
    uint256 public activeAttempt;
    /// @notice Attempts are numbered 1..attemptCount, in send order.
    uint256 public attemptCount;
    /// @notice Versions (successful builds) are numbered 1..versionCount; the newest is shown.
    uint256 public versionCount;

    uint256 public totalContributed;
    uint256 public totalSponsored;
    uint256 public totalSpent;

    mapping(uint256 => Round) private _rounds;
    mapping(uint256 => Attempt) private _attempts;
    mapping(uint256 => uint256) private _versionAttempt;
    /// @notice Intake request id to attempt id (zero: not ours).
    mapping(bytes32 => uint256) public attemptOfRequest;

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor() {
        openRound = 1;
        _rounds[1].firstToken = 1;
    }

    // ================================================================== contributing

    /// @notice Add a wish to the open round, paying exactly `amount` IMD (approve this contract first).
    /// Mints one CHANGE receipt. If no build is running and the pool now covers the live quote,
    /// the round is sent at once.
    /// @param maxPrice Highest job quote at which this transaction may send the round; if sending
    /// would need a higher quote the whole transaction reverts and nothing is charged.
    function contribute(string calldata wish, uint256 amount, uint256 maxPrice)
        external
        nonReentrant
        returns (uint256 tokenId, bool sent)
    {
        WishOrders.validateWish(wish);
        if (amount < MIN_ENTRY) revert AmountBelowMinimum(amount, MIN_ENTRY);
        uint256 roundId = openRound;
        Round storage r = _rounds[roundId];
        if (r.wishCount >= MAX_ROUND_WISHES) revert RoundFull(roundId);

        _pull(msg.sender, amount);
        openPool += amount;
        totalContributed += amount;
        r.contributed += uint128(amount);
        r.wishCount += 1;
        tokenId = _mintReceipt(msg.sender, wish, roundId, amount);
        emit Contributed(roundId, tokenId, msg.sender, amount, wish);

        sent = _tryDispatch(maxPrice);
    }

    /// @notice Send the open round from the pool if it is idle, the head is known and the pool
    /// covers the live quote. Anyone may call; it spends only pooled contributions.
    function dispatch() external nonReentrant returns (bool sent) {
        return _tryDispatch(type(uint256).max);
    }

    // ================================================================== recovery

    /// @notice Pay a new attempt yourself, at the live quote (at most `maxPrice`). Allowed when
    /// (a) the active attempt failed, or was sent at least RECOVERY_DELAY ago without reporting:
    ///     the same round is sent again; or
    /// (b) nothing is running but the project head is unknown (including a success still unproven
    ///     RECOVERY_DELAY after settlement),
    ///     or the open round is full and the pool cannot cover the quote: the open round is sent.
    /// Contributors are never charged again. `parentJobId` must be empty unless the head is
    /// unknown; then pass the project's newest job id (empty opens a new project, only allowed
    /// before any version exists). A wrong parent risks only the caller's payment.
    function retry(string calldata parentJobId, uint256 maxPrice) external nonReentrant returns (uint256 attemptId) {
        (HeadMode mode, string memory parent, bool proven) = _head();
        if (mode == HeadMode.NeedsProof) revert HeadNeedsProof(attemptCount);
        bool headUnknown = mode == HeadMode.Unknown;
        if (headUnknown) {
            proven = false;
            if (bytes(parentJobId).length == 0) {
                if (versionCount != 0) revert ParentRequired();
                mode = HeadMode.Open;
            } else {
                mode = HeadMode.Continue;
                parent = parentJobId; // shape checked by the encoder
            }
        } else if (bytes(parentJobId).length != 0) {
            revert ParentNotAccepted();
        }

        bytes32 action = mode == HeadMode.Open ? IntakeBinding.JOB_OPEN : IntakeBinding.JOB_CONTINUE;
        (bool ok, uint256 price) = _livePrice(action);
        if (!ok) revert PriceUnavailable(action);
        if (price > maxPrice) revert PriceAboveMax(price, maxPrice);

        uint256 roundId;
        uint256 active = activeAttempt;
        if (active != 0) {
            _requireRecoverable(active);
            roundId = _attempts[active].round;
            _closeActive(active);
        } else {
            roundId = openRound;
            uint256 count = _rounds[roundId].wishCount;
            if (count == 0) revert EmptyRound(roundId);
            // Idle: only when the head is unknown, or a full round's pool cannot pay the quote.
            if (!headUnknown && !(count >= MAX_ROUND_WISHES && openPool < price)) revert RetryNotNeeded();
            _sealOpenRound(0);
        }
        _pull(msg.sender, price);
        totalSponsored += price;
        attemptId = _send(roundId, mode == HeadMode.Continue, parent, proven, price, msg.sender);
    }

    /// @notice Give up on the active round once it failed, or RECOVERY_DELAY after it was sent.
    /// Its wishes and receipts stay in the archive; the last good version stays selected.
    /// Then the next round is sent from the pool if possible.
    function skip() external nonReentrant {
        uint256 active = activeAttempt;
        if (active == 0) revert NothingToRecover();
        _requireRecoverable(active);
        uint256 roundId = _attempts[active].round;
        _closeActive(active);
        _rounds[roundId].state = RoundState.Skipped;
        emit RoundSkipped(roundId, active, msg.sender);
        _tryDispatch(type(uint256).max);
    }

    /// @notice Prove the job id of a successful attempt with its exact result document
    /// (keccak256 equals the callback's resultHash). Reads the document's top-level "jobId".
    /// The newest attempt's proven job becomes the parent of the next continuation. Anyone may call.
    function proveJob(uint256 attemptId, bytes calldata resultDocument) external nonReentrant {
        Attempt storage a = _attempts[attemptId];
        if (a.status != AttemptStatus.Succeeded) revert NotSucceeded(attemptId);
        if (bytes(a.jobId).length != 0) revert AlreadyProven(attemptId);
        if (resultDocument.length > MAX_RESULT_DOC_BYTES) revert BadResultDocument();
        bytes32 h = keccak256(resultDocument);
        if (h != a.resultHash) revert ResultHashMismatch(a.resultHash, h);
        string memory jobId = _topLevelJobId(resultDocument);
        a.jobId = jobId;
        emit JobProven(attemptId, _rounds[a.round].version, jobId);
        if (attemptId == attemptCount) _tryDispatch(type(uint256).max);
    }

    // ================================================================== Intake callbacks

    /// @dev Bounded work only (a few storage writes); stays far below the 200,000 gas stipend.
    function onResult(bytes32 requestId, bytes32 resultHash, string calldata uri) external {
        IntakeBinding.requireCallbackCaller();
        uint256 id = attemptOfRequest[requestId];
        if (id == 0) revert UnknownRequest(requestId);
        Attempt storage a = _attempts[id];
        if (id != activeAttempt || a.status != AttemptStatus.Pending) {
            emit StaleCallback(id, requestId, true);
            return;
        }
        a.status = AttemptStatus.Succeeded;
        a.settledAt = uint40(block.timestamp);
        a.resultHash = resultHash;
        activeAttempt = 0;
        uint256 v = ++versionCount;
        _versionAttempt[v] = id;
        Round storage r = _rounds[a.round];
        r.state = RoundState.Built;
        r.version = uint64(v);
        emit RoundBuilt(a.round, id, v, requestId, resultHash, uri);
    }

    function onFailure(bytes32 requestId, uint8 status, bytes32 reason, uint16, uint16, bytes calldata) external {
        IntakeBinding.requireCallbackCaller();
        uint256 id = attemptOfRequest[requestId];
        if (id == 0) revert UnknownRequest(requestId);
        Attempt storage a = _attempts[id];
        if (id != activeAttempt || a.status != AttemptStatus.Pending) {
            emit StaleCallback(id, requestId, false);
            return;
        }
        a.status = status == IntakeBinding.REFUSED ? AttemptStatus.Refused : AttemptStatus.Failed;
        a.settledAt = uint40(block.timestamp);
        a.failureStatus = status;
        a.failureReason = reason;
        emit AttemptFailed(a.round, id, requestId, status, reason);
    }

    // ================================================================== reads

    function round(uint256 roundId) external view returns (Round memory) {
        return _rounds[roundId];
    }

    function attempt(uint256 attemptId) external view returns (Attempt memory) {
        if (attemptId == 0 || attemptId > attemptCount) revert UnknownAttempt(attemptId);
        return _attempts[attemptId];
    }

    /// @notice Receipt (NFT) ids and wishes of a round, in order.
    function roundWishes(uint256 roundId) public view returns (uint256[] memory tokenIds, string[] memory wishes) {
        Round storage r = _rounds[roundId];
        tokenIds = new uint256[](r.wishCount);
        wishes = new string[](r.wishCount);
        for (uint256 i; i < r.wishCount; ++i) {
            tokenIds[i] = r.firstToken + i;
            wishes[i] = wishOf(r.firstToken + i);
        }
    }

    /// @notice Immutable record of a version: its round, attempt, Intake request, committed result
    /// document hash and (once proven) job id. The page's CID is the job's own site record.
    function version(uint256 v)
        external
        view
        returns (uint256 roundId, uint256 attemptId, bytes32 requestId, bytes32 resultHash, string memory jobId)
    {
        if (v == 0 || v > versionCount) revert UnknownVersion(v);
        attemptId = _versionAttempt[v];
        Attempt storage a = _attempts[attemptId];
        return (a.round, attemptId, a.requestId, a.resultHash, a.jobId);
    }

    /// @notice How the next build names its parent, and that parent if known.
    function head() external view returns (HeadMode mode, string memory parentJobId) {
        (mode, parentJobId,) = _head();
    }

    // ================================================================== internals

    function _tryDispatch(uint256 maxPrice) private returns (bool) {
        if (activeAttempt != 0) return false;
        uint256 roundId = openRound;
        if (_rounds[roundId].wishCount == 0) return false;
        (HeadMode mode, string memory parent,) = _head();
        if (mode != HeadMode.Open && mode != HeadMode.Continue) return false;
        bytes32 action = mode == HeadMode.Open ? IntakeBinding.JOB_OPEN : IntakeBinding.JOB_CONTINUE;
        (bool ok, uint256 price) = _livePrice(action);
        if (!ok || openPool < price) return false;
        if (price > maxPrice) revert PriceAboveMax(price, maxPrice);
        _sealOpenRound(price);
        _send(roundId, mode == HeadMode.Continue, parent, true, price, address(0));
        return true;
    }

    /// @dev Closes the open round; `spend` leaves the pool and the remainder carries to the next round.
    function _sealOpenRound(uint256 spend) private {
        uint256 roundId = openRound;
        openPool -= spend;
        _rounds[roundId].state = RoundState.Sent;
        uint256 next = roundId + 1;
        openRound = next;
        _rounds[next].firstToken = uint64(totalSupply() + 1);
    }

    function _send(
        uint256 roundId,
        bool continuation,
        string memory parent,
        bool proven,
        uint256 price,
        address sponsor
    ) private returns (uint256 id) {
        (, string[] memory wishes) = roundWishes(roundId);
        bytes32 action;
        bytes memory body;
        if (continuation) {
            (action, body) = WishOrders.continueFrom(parent, wishes);
        } else {
            // Open heads already supply an empty parent.
            (action, body) = WishOrders.open(wishes);
        }
        id = ++attemptCount;
        Round storage r = _rounds[roundId];
        r.attemptCount += 1;
        r.lastAttempt = uint64(id);
        r.state = RoundState.Sent;
        Attempt storage a = _attempts[id];
        a.round = uint64(roundId);
        a.status = AttemptStatus.Pending;
        a.continuation = continuation;
        a.parentProven = proven;
        a.sponsor = sponsor;
        a.sentAt = uint40(block.timestamp);
        a.paid = uint128(price);
        a.parentJobId = parent;
        activeAttempt = id;
        totalSpent += price;

        bytes32 requestId = IntakeBinding.submit(action, body, price);
        a.requestId = requestId;
        attemptOfRequest[requestId] = id;
        emit RoundSent(roundId, id, requestId, continuation, parent, price, sponsor);
    }

    function _closeActive(uint256 active) private {
        Attempt storage a = _attempts[active];
        if (a.status == AttemptStatus.Pending) {
            a.status = AttemptStatus.Abandoned;
            a.settledAt = uint40(block.timestamp);
        }
        activeAttempt = 0;
    }

    function _requireRecoverable(uint256 active) private view {
        Attempt storage a = _attempts[active];
        if (a.status == AttemptStatus.Pending) {
            uint256 readyAt = uint256(a.sentAt) + RECOVERY_DELAY;
            if (block.timestamp < readyAt) revert NotRecoverableYet(active, readyAt);
        }
    }

    /// @dev Derived from the newest attempt only, because builds are serialized.
    function _head() private view returns (HeadMode mode, string memory parent, bool proven) {
        uint256 last = attemptCount;
        if (last == 0) return (HeadMode.Open, "", true);
        Attempt storage a = _attempts[last];
        if (a.status == AttemptStatus.Succeeded) {
            if (bytes(a.jobId).length != 0) return (HeadMode.Continue, a.jobId, true);
            if (block.timestamp < uint256(a.settledAt) + RECOVERY_DELAY) return (HeadMode.NeedsProof, "", false);
        }
        if (a.status == AttemptStatus.Refused && a.parentProven) {
            // Admission refused: no job was created, so the head is what this attempt named.
            if (!a.continuation) return (HeadMode.Open, "", true);
            return (HeadMode.Continue, a.parentJobId, true);
        }
        return (HeadMode.Unknown, "", false);
    }

    function _livePrice(bytes32 action) private view returns (bool ok, uint256 price) {
        if (block.chainid != IntakeBinding.CHAIN_ID) return (false, 0);
        try IIntake(IntakeBinding.INTAKE).priceOf(action, IntakeBinding.IMD) returns (uint256 p) {
            return (p != 0, p);
        } catch {
            return (false, 0);
        }
    }

    /// @dev Pulls exactly `amount` from `from`; only ever the calling payer.
    function _pull(address from, uint256 amount) private {
        IIMD token = IIMD(IntakeBinding.IMD);
        uint256 before = token.balanceOf(address(this));
        if (!token.transferFrom(from, address(this), amount)) revert PullFailed();
        if (token.balanceOf(address(this)) != before + amount) revert PullFailed();
    }

    /// @dev Returns the string value of the root object's own "jobId" member (nested ones ignored).
    function _topLevelJobId(bytes calldata d) private pure returns (string memory jobId) {
        uint256 n = d.length;
        uint256 i;
        while (i < n && _ws(d[i])) ++i;
        if (i >= n || d[i] != "{") revert BadResultDocument();
        uint256 depth;
        bool expectKey;
        bool found;
        for (; i < n; ++i) {
            bytes1 c = d[i];
            if (c == '"') {
                uint256 s = i + 1;
                uint256 j = s;
                while (j < n && d[j] != '"') {
                    j += d[j] == "\\" ? 2 : 1;
                }
                if (j >= n) revert BadResultDocument();
                if (depth == 1 && expectKey) {
                    expectKey = false;
                    if (j - s == 5 && keccak256(d[s:j]) == keccak256("jobId")) {
                        if (found) revert BadResultDocument();
                        uint256 k = j + 1;
                        while (k < n && _ws(d[k])) ++k;
                        if (k >= n || d[k] != ":") revert BadResultDocument();
                        ++k;
                        while (k < n && _ws(d[k])) ++k;
                        if (k + 37 >= n || d[k] != '"' || d[k + 37] != '"') revert BadResultDocument();
                        jobId = string(d[k + 1:k + 37]);
                        _requireUuid(bytes(jobId));
                        found = true;
                    }
                }
                i = j;
            } else if (c == "{" || c == "[") {
                ++depth;
                if (depth == 1) expectKey = true;
            } else if (c == "}" || c == "]") {
                if (depth == 0) revert BadResultDocument();
                --depth;
                if (depth == 0) {
                    // Root object closed: only whitespace may follow.
                    for (uint256 t = i + 1; t < n; ++t) {
                        if (!_ws(d[t])) revert BadResultDocument();
                    }
                    break;
                }
            } else if (c == "," && depth == 1) {
                expectKey = true;
            }
        }
        if (depth != 0 || !found) revert BadResultDocument();
    }

    function _requireUuid(bytes memory v) private pure {
        for (uint256 i; i < 36; ++i) {
            bytes1 c = v[i];
            if (i == 8 || i == 13 || i == 18 || i == 23) {
                if (c != "-") revert BadResultDocument();
            } else if (!((c >= "0" && c <= "9") || (c >= "a" && c <= "f"))) {
                revert BadResultDocument();
            }
        }
    }

    function _ws(bytes1 c) private pure returns (bool) {
        return c == " " || c == "\n" || c == "\r" || c == "\t";
    }
}
