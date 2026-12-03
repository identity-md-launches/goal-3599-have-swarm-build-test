// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IIMD} from "../../src/protocol/IIMD.sol";
import {IIntake} from "../../src/protocol/IIntake.sol";
import {IMDDouble} from "../doubles/IMDDouble.sol";

interface SkipVm {
    function chainId(uint256 id) external;
    function etch(address target, bytes calldata code) external;
    function prank(address sender) external;
    function warp(uint256 time) external;
    function expectRevert(bytes4 selector) external;
    function expectRevert(bytes calldata data) external;
    function expectRevert() external;
}

/// @notice LOCAL TEST ONLY: Intake v2 with independent failure switches on the quote getter and on
/// the request entry point. The verified Intake can keep `priceOf` positive while a request reverts
/// (admission), answer no quote at all, or fail an approval that precedes the request; this double
/// reproduces each case without an off-chain plane.
/// @dev Prices are per action and asset. `priceMode` 0 answers the stored quote, 1 reverts like an
/// unavailable getter, 2 answers zero like an unsold action. `requestReverts` models a request that
/// is rejected after the quote was positive. Nothing here is a deployment.
contract SkipIntake is IIntake {
    struct Record {
        address payer;
        address callbackTarget;
        bytes4 callbackSelector;
        bool completed;
    }

    uint256 public constant MAX_BODY_BYTES = 16_384;
    uint64 public callbackGas;
    uint256 public nonce;
    address public writer;
    address public payTo;

    uint8 public priceMode; // 0 stored, 1 revert, 2 zero
    bool public requestReverts;

    mapping(bytes32 => mapping(address => uint256)) private _quote;
    mapping(bytes32 => Record) public requests;
    mapping(bytes32 => bytes4) public failureSelectorOf;

    // Observations for the tests, not part of the deployed ABI.
    bytes32 public lastAction;
    uint256 public lastAmount;
    address public lastAsset;
    uint256 public allowanceAtPull;
    bool public lastDelivered;

    error PaymentFailed();
    error PriceNotMet(uint256 price, uint256 amount);
    error RequestReverted();
    error NotWriter();
    error UnknownRequest(bytes32 requestId);

    function initialize(address payTo_, address writer_) external {
        payTo = payTo_;
        writer = writer_;
        // Runtime code carries no constructor state: set the stipend here, as IntakeDouble does.
        callbackGas = 200_000;
    }

    function setPrice(bytes32 action, address asset, uint256 amount) external {
        _quote[action][asset] = amount;
    }

    function setPriceMode(uint8 mode) external {
        priceMode = mode;
    }

    function setRequestReverts(bool on) external {
        requestReverts = on;
    }

    function setCallbackGas(uint64 gas_) external {
        callbackGas = gas_;
    }

    function priceOf(bytes32 action, address asset) external view returns (uint256 amount) {
        if (priceMode == 1) revert("fixture quote unavailable");
        if (priceMode == 2) return 0;
        return _quote[action][asset];
    }

    function request(bytes32 action, bytes calldata body, Callback calldata callback, address asset, uint256 amount)
        external
        payable
        returns (bytes32 requestId)
    {
        return _request(action, body, callback, bytes4(0), asset, amount);
    }

    function requestWithFailure(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) external payable returns (bytes32 requestId) {
        if (requestReverts) revert RequestReverted();
        return _request(action, body, callback, onFailure, asset, amount);
    }

    function _request(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) private returns (bytes32 requestId) {
        uint256 price = _quote[action][asset];
        if (price == 0 || priceMode != 0) revert PriceNotMet(price, amount);
        if (amount < price || msg.value != 0) revert PriceNotMet(price, amount);
        if (body.length == 0 || body.length > MAX_BODY_BYTES) revert PaymentFailed();
        allowanceAtPull = IIMD(asset).allowance(msg.sender, address(this));
        if (!IIMD(asset).transferFrom(msg.sender, payTo, amount)) revert PaymentFailed();
        requestId = keccak256(abi.encode(block.chainid, address(this), ++nonce));
        requests[requestId] = Record(msg.sender, callback.target, callback.selector, false);
        if (onFailure != bytes4(0)) failureSelectorOf[requestId] = onFailure;
        lastAction = action;
        lastAsset = asset;
        lastAmount = amount;
        emit Requested(requestId, msg.sender, action, body, callback.target, callback.selector, asset, amount);
    }

    /// @dev Writer-only completion, as in IntakeDouble. The callback selector is the one the payer
    /// registered, so `onResult`/`onFailure` are delivered exactly as changeme expects.
    function complete(bytes32 requestId, uint8 status, bytes32 resultHash, string calldata uri, bytes calldata args)
        external
    {
        if (msg.sender != writer) revert NotWriter();
        Record storage r = requests[requestId];
        if (r.payer == address(0) || r.completed) revert UnknownRequest(requestId);
        r.completed = true;
        bytes4 selector = status == 0 ? r.callbackSelector : failureSelectorOf[requestId];
        address target = r.callbackTarget;
        uint256 stipend = callbackGas;
        bool delivered;
        if (selector != bytes4(0) && target != address(0)) {
            bytes memory data = bytes.concat(selector, args);
            assembly ("memory-safe") {
                delivered := call(stipend, target, 0, add(data, 0x20), mload(data), 0, 0)
            }
        }
        lastDelivered = delivered;
        emit Completed(requestId, status, resultHash, uri, delivered);
    }
}

/// @notice review-l1: `skip()` must commit whatever the Intake does. The skip transition closes the
/// attempt and marks the round Skipped without reading a quote, touching IMD or submitting a request,
/// so the next round is sent by a separate `dispatch()` (or the next `contribute`/`proveJob`).
contract SkipCommitTest {
    SkipVm internal constant vm = SkipVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    SkipIntake internal constant intake = SkipIntake(0xa43e6F75ee006411F79Ac1C84120606C2330DE82);
    IMDDouble internal constant imd = IMDDouble(0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7);

    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA401);
    address internal constant SPONSOR = address(0xCA11);
    address internal constant PAYEE = address(0xFEED);
    address internal constant WRITER = address(0xABCD);
    bytes32 internal constant OPEN = "job.open@job-1";
    bytes32 internal constant CONTINUE = "job.continue@job-1";
    uint256 internal constant PRICE = 0.5 ether;
    string internal constant JOB1 = "11111111-1111-1111-1111-111111111111";
    string internal constant JOB2 = "22222222-2222-2222-2222-222222222222";
    string internal constant JOB3 = "33333333-3333-3333-3333-333333333333";
    string internal constant URI = "https://results.example/round.json";

    Changeme internal site;

    struct Snapshot {
        uint256 pool;
        uint256 supply;
        uint256 spent;
        uint256 sponsored;
        uint256 nonce;
        uint256 attempts;
        bytes32[] credits;
    }

    function setUp() public {
        vm.chainId(1);
        vm.warp(2 days);
        vm.etch(address(imd), type(IMDDouble).runtimeCode);
        vm.etch(address(intake), type(SkipIntake).runtimeCode);
        intake.initialize(PAYEE, WRITER);
        intake.setPrice(OPEN, address(imd), PRICE);
        intake.setPrice(CONTINUE, address(imd), PRICE);
        site = new Changeme();
        fund(ALICE);
        fund(BOB);
        fund(CAROL);
        fund(SPONSOR);
    }

    // ------------------------------------------------------------------ fixtures

    function fund(address payer) private {
        imd.mint(payer, 100 ether);
        vm.prank(payer);
        imd.approve(address(site), 100 ether);
    }

    function contribute(address payer, string memory wish, uint256 amount) private returns (uint256 tokenId, bool sent) {
        vm.prank(payer);
        (tokenId, sent) = site.contribute(wish, amount, type(uint256).max);
    }

    function document(string memory job) private pure returns (bytes memory) {
        return abi.encodePacked('{"jobId":"', job, '"}');
    }

    function success(bytes32 request, string memory job) private {
        bytes memory doc = document(job);
        bytes32 h = keccak256(doc);
        vm.prank(WRITER);
        intake.complete(request, 0, h, URI, abi.encode(request, h, URI));
        require(intake.lastDelivered(), "success callback not delivered");
    }

    function failure(bytes32 request, uint8 status) private {
        bytes memory args = abi.encode(request, status, keccak256("fixture failure"), uint16(0), uint16(0), bytes(""));
        vm.prank(WRITER);
        intake.complete(request, status, bytes32(0), "", args);
        require(intake.lastDelivered(), "failure callback not delivered");
    }

    /// @dev attempt 1 is Refused (head Open), round 2 is funded and waits, then one full day passes.
    /// The one-second boundary is asserted here: skip() still reverts before `sentAt + 1 day`.
    function refusedHeadThenFundedRound() private {
        (uint256 first,) = contribute(ALICE, "add a sky", PRICE);
        require(first == 1 && site.activeAttempt() == 1 && site.attempt(1).round == 1, "round 1 not sent");
        failure(site.attempt(1).requestId, 1);
        require(site.attempt(1).status == Changeme.AttemptStatus.Refused, "attempt 1 not refused");
        (uint256 second, bool sent) = contribute(BOB, "add sun", PRICE);
        require(second == 2 && !sent, "round 2 did not wait");
        require(site.openRound() == 3 && site.nextRound() == 2, "round 2 is not the sealed waiting head");
        require(site.activeAttempt() == 1, "refused attempt lost the slot");

        uint256 readyAt = uint256(site.attempt(1).sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 1, readyAt));
        site.skip(); // one second before the day: still reverts
        require(site.round(1).state == Changeme.RoundState.Sent && site.activeAttempt() == 1, "early skip moved");
        vm.warp(readyAt);
    }

    function snapshot() private view returns (Snapshot memory s) {
        s.pool = site.openPool();
        s.supply = site.totalSupply();
        s.spent = site.totalSpent();
        s.sponsored = site.totalSponsored();
        s.nonce = intake.nonce();
        s.attempts = site.attemptCount();
        s.credits = new bytes32[](s.supply);
        for (uint256 id = 1; id <= s.supply; ++id) {
            (uint256 remaining, uint256 at, bool cancelled) = site.creditOf(id);
            s.credits[id - 1] = keccak256(abi.encode(remaining, at, cancelled));
        }
    }

    function unchanged(Snapshot memory s) private view {
        require(site.openPool() == s.pool, "openPool changed");
        require(site.totalSupply() == s.supply, "receipt supply changed");
        require(site.totalSpent() == s.spent, "totalSpent changed");
        require(site.totalSponsored() == s.sponsored, "totalSponsored changed");
        require(intake.nonce() == s.nonce, "the Intake was called");
        require(site.attemptCount() == s.attempts, "an attempt was sent");
        for (uint256 id = 1; id <= s.supply; ++id) {
            (uint256 remaining, uint256 at, bool cancelled) = site.creditOf(id);
            require(keccak256(abi.encode(remaining, at, cancelled)) == s.credits[id - 1], "a credit changed");
        }
    }

    /// @dev dispatch() is allowed to return false or to revert; it may never move state here.
    function dispatchChangesNothing(Snapshot memory s) private {
        (bool ok, bytes memory ret) = address(site).call(abi.encodeCall(Changeme.dispatch, ()));
        if (ok) require(!abi.decode(ret, (bool)), "dispatch sent a round");
        unchanged(s);
    }

    function assertSkipped(uint256 roundId, uint256 attemptId) private view {
        require(site.round(roundId).state == Changeme.RoundState.Skipped, "round not Skipped");
        require(site.activeAttempt() == 0, "slot not idle");
        require(site.recoveringRound() == 0, "recovery not cleared");
        require(site.attempt(attemptId).sentAt != 0, "attempt missing");
    }

    /// @dev After the Intake answers again, dispatch sends the waiting round 2 as its own call.
    function assertDispatchSendsRoundTwo() private {
        require(site.dispatch(), "dispatch did not send round 2");
        Changeme.Attempt memory a = site.attempt(2);
        require(a.round == 2 && a.status == Changeme.AttemptStatus.Pending, "round 2 attempt missing");
        require(site.activeAttempt() == 2 && site.nextRound() == 3, "wrong canonical state");
        require(intake.lastAmount() == PRICE && intake.allowanceAtPull() == PRICE, "payment or approval not exact");
        require(site.openPool() == 0 && site.totalSpent() == 2 * PRICE, "round 2 credit not spent");
    }

    // ------------------------------------------------------------------ review-l1 cases

    function testSkipCommitsWhenRequestRevertsUnderPositiveQuote() public {
        refusedHeadThenFundedRound();
        intake.setRequestReverts(true); // priceOf stays positive, requestWithFailure reverts
        Snapshot memory s = snapshot();
        site.skip(); // reverts on the pre-fix code: the revert undid the skip
        assertSkipped(1, 1);
        require(site.attempt(1).status == Changeme.AttemptStatus.Refused, "lost refusal history");
        unchanged(s);
        dispatchChangesNothing(s);
        require(site.round(1).state == Changeme.RoundState.Skipped, "skip did not stay committed");

        intake.setRequestReverts(false); // the Intake answers again
        assertDispatchSendsRoundTwo();
    }

    function testSkipCommitsWhenQuoteReverts() public {
        refusedHeadThenFundedRound();
        intake.setPriceMode(1); // priceOf reverts while the stored quote is still positive
        Snapshot memory s = snapshot();
        site.skip();
        assertSkipped(1, 1);
        unchanged(s);
        dispatchChangesNothing(s);

        intake.setPriceMode(0);
        assertDispatchSendsRoundTwo();
    }

    function testSkipCommitsWhenQuoteIsZero() public {
        refusedHeadThenFundedRound();
        intake.setPriceMode(2); // priceOf answers zero: the action is not sold
        Snapshot memory s = snapshot();
        site.skip();
        assertSkipped(1, 1);
        unchanged(s);
        dispatchChangesNothing(s);

        intake.setPriceMode(0);
        assertDispatchSendsRoundTwo();
    }

    function testSkipCommitsWhenApprovalFails() public {
        refusedHeadThenFundedRound();
        imd.setFailures(true, false); // IMD.approve returns false: IntakeBinding.ApprovalFailed
        Snapshot memory s = snapshot();
        site.skip(); // reverts on the pre-fix code inside the dispatch's approval
        assertSkipped(1, 1);
        unchanged(s);
        dispatchChangesNothing(s);

        imd.setFailures(false, false);
        assertDispatchSendsRoundTwo();
    }

    function testSkipCommitsWithSilentPendingAttempt() public {
        (uint256 first,) = contribute(ALICE, "add a sky", PRICE);
        require(first == 1 && site.attempt(1).status == Changeme.AttemptStatus.Pending, "attempt 1 not pending");
        (, bool sent) = contribute(BOB, "add sun", PRICE);
        require(!sent && site.nextRound() == 2, "round 2 did not wait");

        uint256 readyAt = uint256(site.attempt(1).sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 1, readyAt));
        site.skip();
        vm.warp(readyAt);

        Snapshot memory s = snapshot();
        site.skip(); // pre-fix: the silent attempt was closed but round 2 was sent in the same call
        assertSkipped(1, 1);
        require(site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "silent attempt not abandoned");
        unchanged(s);
        dispatchChangesNothing(s);

        // No proven head exists, so dispatch cannot name a parent. The funded round still moves,
        // through the documented caller-named recovery: a sponsor opens a new project.
        vm.prank(SPONSOR);
        uint256 id = site.retry("", PRICE);
        require(id == 2 && site.attempt(2).round == 2 && site.recoveringRound() == 2, "round 2 not recoverable");
        require(site.attempt(2).sponsor == SPONSOR && site.activeAttempt() == 0, "candidate took the lock");
        require(intake.lastAction() == OPEN && intake.lastAmount() == PRICE, "wrong recovery order");
    }

    function testSkipCommitsForRecoveringRound() public {
        (uint256 first,) = contribute(ALICE, "add a sky", PRICE);
        require(first == 1 && site.activeAttempt() == 1, "round 1 not sent");
        success(site.attempt(1).requestId, JOB1);
        site.proveJob(1, document(JOB1));

        (, bool sent) = contribute(BOB, "add rain", PRICE);
        require(sent && site.attempt(2).continuation && site.attempt(2).parentProven, "round 2 not canonical");
        failure(site.attempt(2).requestId, 2); // the proven head attempt failed: head Unknown
        vm.warp(uint256(site.attempt(2).sentAt) + 1 days);
        vm.prank(SPONSOR);
        uint256 candidate = site.retry(JOB2, PRICE); // silent candidate for round 2
        require(candidate == 3 && site.recoveringRound() == 2 && site.activeAttempt() == 0, "no recovery");

        (, sent) = contribute(CAROL, "add sun", PRICE); // round 3 funded, waits behind recovery
        require(!sent && site.nextRound() == 3 && site.openRound() == 4, "round 3 state");

        uint256 readyAt = uint256(site.attempt(candidate).sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, candidate, readyAt));
        site.skip(); // one second before the day: still reverts
        vm.warp(readyAt);
        intake.setRequestReverts(true);

        Snapshot memory s = snapshot();
        site.skip(); // pre-fix: the dispatch after the skip reverted, undoing the skip
        assertSkipped(2, candidate);
        require(site.newestCandidate() == candidate, "candidate history lost");
        require(site.attempt(candidate).status == Changeme.AttemptStatus.Pending, "candidate settled by skip");
        unchanged(s);
        dispatchChangesNothing(s);

        // A late success from the abandoned candidate is stale and cannot become a version.
        intake.setRequestReverts(false);
        success(site.attempt(candidate).requestId, JOB3);
        require(site.versionCount() == 1 && site.attempt(candidate).status == Changeme.AttemptStatus.Abandoned, "late");
        require(site.round(2).state == Changeme.RoundState.Skipped, "late success revived the round");
    }

    /// @dev The commit property itself: even with a healthy Intake, skip() sends nothing.
    function testHealthyIntakeSkipSendsNothing() public {
        refusedHeadThenFundedRound();
        Snapshot memory s = snapshot();
        site.skip(); // pre-fix: this sent round 2 inside the same transaction
        assertSkipped(1, 1);
        unchanged(s);
        assertDispatchSendsRoundTwo(); // the send happens in this separate call
    }

    function testOneSecondBeforeTheDayStillReverts() public {
        (uint256 first,) = contribute(ALICE, "add a sky", PRICE);
        require(first == 1, "no receipt");
        uint256 readyAt = uint256(site.attempt(1).sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 1, readyAt));
        site.skip();
        vm.warp(readyAt);
        site.skip(); // exactly at the day
        require(site.round(1).state == Changeme.RoundState.Skipped, "exact day did not skip");
        require(site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "attempt not abandoned");
    }

    function testSkipWithNothingToRecoverStillReverts() public {
        vm.expectRevert(Changeme.NothingToRecover.selector);
        site.skip();
    }
}
