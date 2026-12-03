// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../src/Changeme.sol";
import {IntakeBinding} from "../src/protocol/IntakeBinding.sol";
import {WishOrders} from "../src/orders/WishOrders.sol";
import {IMDDouble} from "./doubles/IMDDouble.sol";
import {IntakeDouble} from "./doubles/IntakeDouble.sol";

interface ChangemeVm {
    function chainId(uint256) external;
    function etch(address, bytes calldata) external;
    function prank(address) external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
    function expectRevert(bytes4) external;
}

/// @dev Offline only: IMD and Intake are local doubles etched at the fixed mainnet addresses.
contract ChangemeTest {
    ChangemeVm internal constant vm = ChangemeVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address internal constant IMD = IntakeBinding.IMD;
    address internal constant INTAKE = IntakeBinding.INTAKE;
    bytes32 internal constant OPEN = IntakeBinding.JOB_OPEN;
    bytes32 internal constant CONTINUE = IntakeBinding.JOB_CONTINUE;
    uint256 internal constant PRICE = 0.5 ether;

    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA201);
    address internal constant PAY_TO = address(0xFEE5);

    // Synthetic fixtures (test data only, never production values).
    string internal constant JOB1 = "11111111-2222-4333-8444-555555555555";
    string internal constant JOB2 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee";
    string internal constant NESTED = "99999999-9999-4999-8999-999999999999";

    IMDDouble internal token;
    IntakeDouble internal intake;
    Changeme internal c;

    function setUp() public {
        vm.chainId(1);
        vm.etch(IMD, address(new IMDDouble()).code);
        vm.etch(INTAKE, address(new IntakeDouble()).code);
        token = IMDDouble(IMD);
        intake = IntakeDouble(INTAKE);
        intake.initialize(PAY_TO, address(this)); // this test is the Intake writer
        intake.setPrice(OPEN, IMD, PRICE);
        intake.setPrice(CONTINUE, IMD, PRICE);
        vm.warp(1_000_000);
        c = new Changeme();
    }

    // ------------------------------------------------------------------ helpers

    function _give(address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(c), amount);
    }

    function _contribute(address who, string memory wish, uint256 amount, uint256 maxPrice)
        internal
        returns (uint256 id, bool sent)
    {
        _give(who, amount);
        vm.prank(who);
        (id, sent) = c.contribute(wish, amount, maxPrice);
    }

    function _req(uint256 attemptId) internal view returns (bytes32) {
        return c.attempt(attemptId).requestId;
    }

    function _doc(string memory jobId) internal pure returns (bytes memory) {
        return abi.encodePacked(
            '{"files":[{"jobId":"', NESTED, '"}],"note":"a \\"jobId\\": x", "jobId" : "', jobId, '","state":"done"}'
        );
    }

    function _succeed(uint256 attemptId, string memory jobId) internal returns (bytes32 hash) {
        bytes32 id = _req(attemptId);
        hash = keccak256(_doc(jobId));
        string memory uri = "ipfs://bafyresultdocument/result.json";
        intake.complete(id, 0, hash, uri, abi.encode(id, hash, uri));
    }

    function _fail(uint256 attemptId, uint8 status) internal {
        bytes32 id = _req(attemptId);
        intake.complete(
            id, status, bytes32(0), "", abi.encode(id, status, bytes32("failed"), uint16(3), uint16(3), bytes(""))
        );
    }

    function _contains(bytes memory hay, bytes memory needle) internal pure returns (bool) {
        if (needle.length > hay.length) return false;
        for (uint256 i; i + needle.length <= hay.length; ++i) {
            bool ok = true;
            for (uint256 j; j < needle.length; ++j) {
                if (hay[i + j] != needle[j]) {
                    ok = false;
                    break;
                }
            }
            if (ok) return true;
        }
        return false;
    }

    function _eq(uint256 a, uint256 b, string memory what) internal pure {
        if (a != b) revert(string.concat(what, ": not equal"));
    }

    function _ok(bool v, string memory what) internal pure {
        if (!v) revert(what);
    }

    function _accountingHolds() internal view {
        _eq(c.totalContributed() + c.totalSponsored(), c.openPool() + c.totalSpent(), "every unit accounted");
        _eq(token.balanceOf(address(c)), c.openPool(), "contract holds exactly the unspent pool");
        _eq(token.allowance(address(c), INTAKE), 0, "no standing Intake allowance");
    }

    // ------------------------------------------------------------------ send now

    function test_FullQuoteSendsNowWhenIdle() public {
        (uint256 id, bool sent) = _contribute(ALICE, "make it rain confetti", PRICE, PRICE);
        _ok(sent, "sent now");
        _eq(id, 1, "token id");
        _ok(c.ownerOf(1) == ALICE, "receipt owner");
        _eq(c.roundOf(1), 1, "receipt round");
        Changeme.Attempt memory a = c.attempt(1);
        _ok(a.status == Changeme.AttemptStatus.Pending, "pending");
        _ok(!a.continuation, "first build opens");
        _ok(a.sponsor == address(0), "paid from pool");
        _eq(a.paid, PRICE, "paid quote");
        _eq(c.attemptOfRequest(a.requestId), 1, "request mapped");
        _eq(c.activeAttempt(), 1, "active");
        _ok(intake.lastAction() == OPEN, "job.open");
        _ok(_contains(intake.lastBody(), '"ipfs":"made-by-chat"'), "open body");
        _ok(_contains(intake.lastBody(), "make it rain confetti\\n[/WISHES]"), "wish in body");
        _eq(intake.allowanceAtPull(), PRICE, "approval equals purchase");
        _eq(token.balanceOf(PAY_TO), PRICE, "forwarded");
        _eq(c.openRound(), 2, "new open round");
        _ok(c.round(1).state == Changeme.RoundState.Sent, "round sent");
        _accountingHolds();
    }

    // ------------------------------------------------------------------ batches and surplus

    function test_BatchCrossingDispatchesAtQuoteAndRetainsAttributedSurplus() public {
        (, bool s1) = _contribute(ALICE, "more blue", 0.1 ether, PRICE);
        (, bool s2) = _contribute(BOB, "a cat in the corner", 0.1 ether, PRICE);
        (, bool s3) = _contribute(CAROL, "big letters", 0.2 ether, PRICE);
        _ok(!s1 && !s2 && !s3, "below quote waits");
        _eq(c.openPool(), 0.4 ether, "pool");
        _eq(c.activeAttempt(), 0, "idle");
        (, bool s4) = _contribute(BOB, "and a sun", 0.3 ether, PRICE);
        _ok(s4, "threshold crossing sends");
        _eq(c.openPool(), 0.2 ether, "surplus retained");
        _eq(c.round(1).contributed, 0.7 ether, "round contributed");
        _eq(c.round(1).wishCount, 4, "four wishes");
        _eq(c.totalSpent(), PRICE, "spent exactly the quote");
        (uint256[] memory ids, string[] memory wishes) = c.roundWishes(1);
        _eq(ids.length, 4, "ids");
        _eq(ids[3], 4, "last id");
        _ok(keccak256(bytes(wishes[2])) == keccak256("big letters"), "wish order");
        _eq(c.round(2).firstToken, 5, "next round starts at next token");
        _accountingHolds();
    }

    function test_BelowMinimumInvalidWishAndFullRoundRollsOver() public {
        _give(ALICE, 1 ether);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.AmountBelowMinimum.selector, 0.1 ether - 1, 0.1 ether));
        c.contribute("hello", 0.1 ether - 1, PRICE);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(WishOrders.InvalidWishByte.selector, 0, bytes1("H")));
        c.contribute("Hello", 0.1 ether, PRICE);

        _contribute(ALICE, "first", PRICE, PRICE); // busy now
        for (uint256 i; i < 50; ++i) {
            _contribute(BOB, "queued wish", 0.1 ether, PRICE);
        }
        (uint256 id, bool sent) = _contribute(CAROL, "one more", 0.1 ether, PRICE);
        _ok(!sent, "pending build still holds slot");
        // funding-r3: at a 0.5 quote every five 0.1 wishes seal a batch: rounds 2..11, then round 12.
        _eq(c.roundOf(id), 12, "funded rounds roll over");
    }

    // ------------------------------------------------------------------ concurrency and serialization

    function test_ConcurrentSendsSerializeAndContinueFromProvenHead() public {
        (, bool a) = _contribute(ALICE, "first wish", PRICE, PRICE);
        (, bool b) = _contribute(BOB, "second wish", PRICE, PRICE);
        _ok(a && !b, "second waits while busy");
        _eq(c.round(2).wishCount, 1, "bob in round 2");

        _succeed(1, JOB1);
        _ok(intake.lastDelivered(), "callback delivered within stipend");
        _eq(c.versionCount(), 1, "version 1");
        (Changeme.HeadMode mode,) = c.head();
        _ok(mode == Changeme.HeadMode.NeedsProof, "needs proof");
        _ok(!c.dispatch(), "no dispatch without head");

        c.proveJob(1, _doc(JOB1)); // anyone; also dispatches the waiting round
        Changeme.Attempt memory a2 = c.attempt(2);
        _ok(a2.continuation, "continuation");
        _ok(keccak256(bytes(a2.parentJobId)) == keccak256(bytes(JOB1)), "parent is newest job");
        _ok(intake.lastAction() == CONTINUE, "job.continue");
        _ok(_contains(intake.lastBody(), abi.encodePacked('"ipfs":true,"parentJobId":"', JOB1, '"')), "body parent");
        _ok(!_contains(intake.lastBody(), bytes(NESTED)), "nested jobId ignored");

        (uint256 r, uint256 at, bytes32 rq, bytes32 h, string memory job) = c.version(1);
        _eq(r, 1, "v1 round");
        _eq(at, 1, "v1 attempt");
        _ok(rq == _req(1) && h == keccak256(_doc(JOB1)), "v1 commitments");
        _ok(keccak256(bytes(job)) == keccak256(bytes(JOB1)), "v1 job");
        _accountingHolds();
    }

    function test_ChangedPriceRespectsPayerMaximum() public {
        intake.setPrice(OPEN, IMD, 0.6 ether);
        (, bool s1) = _contribute(ALICE, "hi", PRICE, PRICE);
        _ok(!s1, "pool below raised quote waits, no revert");

        _give(BOB, 0.2 ether);
        uint256 before = token.balanceOf(BOB);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceAboveMax.selector, 0.6 ether, PRICE));
        c.contribute("bump", 0.2 ether, PRICE);
        _eq(token.balanceOf(BOB), before, "nothing charged on revert");

        vm.prank(BOB);
        (, bool s2) = c.contribute("bump", 0.2 ether, 0.6 ether);
        _ok(s2, "sent at accepted quote");
        _eq(c.attempt(1).paid, 0.6 ether, "paid the live quote");
        _eq(c.openPool(), 0.1 ether, "surplus kept for later");
        _accountingHolds();
    }

    function test_PriceDropLetsAnyoneDispatchPool() public {
        intake.setPrice(OPEN, IMD, 1 ether);
        _contribute(ALICE, "wait for it", PRICE, 1 ether);
        _ok(!c.dispatch(), "pool short");
        intake.setPrice(OPEN, IMD, 0.4 ether);
        vm.prank(CAROL);
        _ok(c.dispatch(), "dispatch at lower quote");
        _eq(c.openPool(), 0.1 ether, "surplus");
        _accountingHolds();
    }

    // ------------------------------------------------------------------ callbacks

    function test_CallbacksAuthenticated() public {
        _contribute(ALICE, "x marks the spot", PRICE, PRICE);
        bytes32 id = _req(1);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        c.onResult(id, bytes32(uint256(1)), "u");
        vm.prank(INTAKE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.UnknownRequest.selector, bytes32("other")));
        c.onResult(bytes32("other"), bytes32(uint256(1)), "u");
        vm.prank(INTAKE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.UnknownRequest.selector, bytes32("other")));
        c.onFailure(bytes32("other"), 2, bytes32(0), 0, 0, "");
    }

    function test_OnResultGasBounded() public {
        _contribute(ALICE, "gas check", PRICE, PRICE);
        bytes32 id = _req(1);
        string memory uri = "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi/result.json";
        // intake-2: a direct Intake-sender call for a request Intake has not completed settles nothing.
        vm.prank(INTAKE);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.RequestNotCompleted.selector, id));
        c.onResult(id, keccak256("doc"), uri);
        // The genuine completion is delivered within the double's exact 200,000 gas stipend.
        intake.complete(id, 0, keccak256("doc"), uri, abi.encode(id, keccak256("doc"), uri));
        _ok(intake.lastDelivered(), "onResult within 200,000");
        _eq(c.versionCount(), 1, "settled");
    }

    // ------------------------------------------------------------------ recovery

    function test_FailedOpenRetriedBySponsorWithoutChargingContributors() public {
        _contribute(ALICE, "first", 0.3 ether, PRICE);
        _contribute(BOB, "second", 0.3 ether, PRICE);
        _fail(1, 2);
        _ok(c.attempt(1).status == Changeme.AttemptStatus.Failed, "failed");
        (Changeme.HeadMode mode,) = c.head();
        _ok(mode == Changeme.HeadMode.Unknown, "head unknown after failure");
        uint256 aliceBefore = token.balanceOf(ALICE);
        vm.warp(block.timestamp + 1 days); // liveness-4: a reported failure still waits one day

        _give(CAROL, PRICE);
        vm.prank(CAROL);
        uint256 retryId = c.retry("", PRICE);
        _eq(retryId, 2, "attempt 2");
        Changeme.Attempt memory a = c.attempt(2);
        _ok(a.sponsor == CAROL && a.round == 1 && !a.continuation && !a.parentProven, "sponsored reopen");
        _eq(c.round(1).attemptCount, 2, "two attempts for round 1");
        _eq(token.balanceOf(ALICE), aliceBefore, "contributor not charged");
        _eq(c.totalSponsored(), PRICE, "sponsor funded");
        _eq(c.openPool(), 0.1 ether, "pool untouched by retry");

        _succeed(2, JOB1);
        _eq(c.versionCount(), 1, "built on retry");
        _accountingHolds();
    }

    function test_SilentAttemptSkippedAfterDayAndStaleResultIgnored() public {
        _contribute(ALICE, "slow build", PRICE, PRICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 1, block.timestamp + 1 days));
        c.skip();
        vm.warp(block.timestamp + 1 days);
        vm.prank(BOB);
        c.skip();
        _ok(c.round(1).state == Changeme.RoundState.Skipped, "skipped");
        _ok(c.attempt(1).status == Changeme.AttemptStatus.Abandoned, "abandoned");
        _eq(c.activeAttempt(), 0, "idle");

        _succeed(1, JOB1); // late result for the abandoned attempt
        _ok(intake.lastDelivered(), "stale callback accepted without revert");
        _eq(c.versionCount(), 0, "stale result cannot select a version");
        _ok(c.attempt(1).status == Changeme.AttemptStatus.Abandoned, "still abandoned");
    }

    function test_FailedContinuationKeepsLastGoodVersionAndNeedsFundedHead() public {
        _contribute(ALICE, "v one", PRICE, PRICE);
        _succeed(1, JOB1);
        c.proveJob(1, _doc(JOB1));
        _contribute(BOB, "v two", PRICE, PRICE);
        _fail(2, 2);
        _eq(c.versionCount(), 1, "last good version stays");
        (, uint256 at,,,) = c.version(1);
        _eq(at, 1, "still attempt 1");

        _give(CAROL, PRICE);
        vm.warp(block.timestamp + 1 days);
        vm.prank(CAROL);
        vm.expectRevert(Changeme.ParentRequired.selector);
        c.retry("", PRICE);
        vm.prank(CAROL);
        c.retry(JOB2, PRICE); // caller-supplied API head (the failed job), caller pays
        Changeme.Attempt memory a = c.attempt(3);
        _ok(a.continuation && !a.parentProven && a.round == 2, "funded retry of round 2");
        _ok(_contains(intake.lastBody(), bytes(JOB2)), "names supplied head");
        _accountingHolds();
    }

    function test_RefusedContinuationSkipThenPoolContinuesFromProvenHead() public {
        _contribute(ALICE, "v one", PRICE, PRICE);
        _succeed(1, JOB1);
        c.proveJob(1, _doc(JOB1));
        _contribute(BOB, "v two", PRICE, PRICE);
        _contribute(CAROL, "v three", PRICE, PRICE); // waits in round 3
        _fail(2, 1); // refused: no job created, head unchanged
        vm.warp(block.timestamp + 1 days); // liveness-4: refusal also waits sentAt + one day
        c.skip(); // review-l1: the skip sends nothing ...
        _ok(c.round(2).state == Changeme.RoundState.Skipped, "round 2 skipped");
        _ok(c.activeAttempt() == 0, "skip left the slot idle");
        _ok(c.dispatch(), "dispatch sends round 3"); // ... a separate call sends the next round
        Changeme.Attempt memory a = c.attempt(3);
        _ok(a.round == 3 && a.continuation && a.parentProven, "round 3 from pool");
        _ok(keccak256(bytes(a.parentJobId)) == keccak256(bytes(JOB1)), "proven head reused");
        _accountingHolds();
    }

    function test_ProveJobRejectsWrongOrMalformedDocuments() public {
        _contribute(ALICE, "proof", PRICE, PRICE);
        bytes memory nestedOnly = abi.encodePacked('{"files":[{"jobId":"', NESTED, '"}]}');
        bytes32 id = _req(1);
        intake.complete(id, 0, keccak256(nestedOnly), "u", abi.encode(id, keccak256(nestedOnly), "u"));
        vm.expectRevert(
            abi.encodeWithSelector(Changeme.ResultHashMismatch.selector, keccak256(nestedOnly), keccak256(_doc(JOB1)))
        );
        c.proveJob(1, _doc(JOB1));
        vm.expectRevert(Changeme.BadResultDocument.selector);
        c.proveJob(1, nestedOnly);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotSucceeded.selector, 2));
        c.proveJob(2, nestedOnly);
    }

    function test_RetryNotAllowedWhenPoolCanProceed() public {
        _contribute(ALICE, "waiting", 0.1 ether, PRICE);
        _give(CAROL, PRICE);
        vm.prank(CAROL);
        vm.expectRevert(Changeme.RetryNotNeeded.selector);
        c.retry("", PRICE);
        vm.expectRevert(Changeme.NothingToRecover.selector);
        c.skip();
    }

    function test_ReceiptMetadata() public {
        _contribute(ALICE, "hello world", 0.1 ether, PRICE);
        _ok(keccak256(bytes(c.name())) == keccak256("changeme"), "name");
        _ok(keccak256(bytes(c.symbol())) == keccak256("CHANGE"), "symbol");
        _ok(c.supportsInterface(0x80ac58cd), "erc721");
        _eq(c.receiptOf(1).paid, 0.1 ether, "paid recorded");
        _ok(bytes(c.tokenURI(1)).length > 100, "token uri");
    }
}
