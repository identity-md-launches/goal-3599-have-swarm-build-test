// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

/// @notice Regression tests for liveness-4 (one-day rule for every active status) and funds-2
/// (wrong-parent candidates cannot take the sole recovery slot). See docs/security/RECOVERY.md.
contract RecoveryControlTest is LifecycleFixture {
    address internal constant ATTACKER = address(0xBAD);
    string internal constant WRONG = "99999999-9999-9999-9999-999999999999";

    /// Version 1 proven as JOB1, round 2 sent from the pool with parent JOB1 and then failed.
    function failedRoundTwo(uint8 status) private returns (uint256 readyAt) {
        publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        failure(site.attempt(2).requestId, status);
        readyAt = uint256(site.attempt(2).sentAt) + 1 days;
        imd.mint(ATTACKER, 100 ether);
        vm.prank(ATTACKER);
        imd.approve(address(site), 100 ether);
    }

    function candidate(address sponsor, string memory parent) private returns (uint256 id) {
        uint256 pool = site.openPool();
        uint256 balance = imd.balanceOf(sponsor);
        vm.prank(sponsor);
        id = site.retry(parent, PRICE);
        Changeme.Attempt memory a = site.attempt(id);
        require(a.sponsor == sponsor && !a.parentProven && a.status == Changeme.AttemptStatus.Pending, "candidate");
        require(site.activeAttempt() == 0 && site.newestCandidate() == id, "candidate holds the lock");
        require(site.openPool() == pool && imd.balanceOf(sponsor) == balance - PRICE, "not sponsor-only");
        same(a.parentJobId, parent);
        order(CONTINUE, PRICE);
    }

    function expectHead(Changeme.HeadMode expected, string memory parent) private view {
        (Changeme.HeadMode mode, string memory p) = site.head();
        require(mode == expected, "head mode");
        same(p, parent);
    }

    // funds-2: the attacker front-runs with a wrong UUID; the honest sponsor recovers in the same block.
    function testWrongParentFrontRunDoesNotLockHonestRecovery() public {
        uint256 readyAt = failedRoundTwo(2);
        vm.warp(readyAt);
        uint256 bad = candidate(ATTACKER, WRONG);
        require(site.recoveringRound() == 2 && site.attempt(bad).round == 2, "recovering round");
        expectHead(Changeme.HeadMode.Unknown, "");
        uint256 good = candidate(SPONSOR, JOB2); // same timestamp: no fresh attacker timeout
        failure(site.attempt(bad).requestId, 1); // wrong parent refused
        require(site.attempt(bad).status == Changeme.AttemptStatus.Refused, "bad candidate refused");
        require(site.recoveringRound() == 2, "refused candidate ended recovery");
        expectHead(Changeme.HeadMode.Unknown, "");

        bytes32 req = site.attempt(good).requestId;
        success(req, document(JOB3));
        require(site.recoveringRound() == 0 && site.headAttempt() == good, "honest candidate did not win");
        site.proveJob(good, document(JOB3));
        version(2, 2, good, req, JOB3);
        expectHead(Changeme.HeadMode.Continue, JOB3);
        require(imd.balanceOf(BOB) == 100 ether - PRICE, "contributor charged again");
        require(imd.balanceOf(ATTACKER) == 100 ether - PRICE, "attacker loss is its own");
        require(site.totalSponsored() == 2 * PRICE && site.totalSupply() == 2, "sponsor ledger or receipts");
        archivedWish(2, 0, 2, "add rain");
        account();
    }

    // Repeated malicious candidates never block an honest candidate at any time.
    function testRepeatedMaliciousCandidatesKeepHonestPathOpen() public {
        uint256 readyAt = failedRoundTwo(2);
        vm.warp(readyAt);
        uint256 last;
        for (uint256 i; i < 5; ++i) {
            last = candidate(ATTACKER, WRONG);
            if (i % 2 == 1) failure(site.attempt(last).requestId, 2); // the newest stays silent
            vm.warp(block.timestamp + 6 hours);
        }
        contribute(ALICE, "add sun", PRICE, false); // the pool waits, never spent on a guessed parent
        require(site.openPool() == PRICE && site.activeAttempt() == 0, "pool spent while recovering");
        uint256 good = candidate(SPONSOR, JOB2);
        bytes32 req = site.attempt(good).requestId;
        success(req, document(JOB3));
        site.proveJob(good, document(JOB3)); // proof dispatches the waiting pooled round from JOB3
        version(2, 2, good, req, JOB3);
        uint256 next = site.activeAttempt();
        require(next == good + 1 && site.attempt(next).parentProven && site.attempt(next).round == 3, "pool resumed");
        same(site.attempt(next).parentJobId, JOB3);
        order(CONTINUE, PRICE);
        // the attacker's last pending candidate reports late: stale, closed, nothing moves
        success(site.attempt(last).requestId, document(WRONG));
        require(site.attempt(last).status == Changeme.AttemptStatus.Abandoned, "late candidate not closed");
        require(site.versionCount() == 2 && site.activeAttempt() == next, "late candidate moved state");
    }

    function testHonestSuccessFirstThenWrongCandidateSuccessIsStale() public {
        vm.warp(failedRoundTwo(2));
        uint256 bad = candidate(ATTACKER, WRONG);
        uint256 good = candidate(SPONSOR, JOB2);
        success(site.attempt(good).requestId, document(JOB3));
        success(site.attempt(bad).requestId, document(WRONG));
        require(site.attempt(bad).status == Changeme.AttemptStatus.Abandoned, "loser not closed");
        require(site.versionCount() == 2 && site.headAttempt() == good, "loser became a version");
        account();
    }

    // Residual recovery-r1 (open): the first successful candidate wins even if its parent was wrong.
    // Only the sponsor's own payment backed it; contributors' pool and old versions are untouched.
    function testWrongCandidateSuccessFirstWinsWithSponsorFundsOnly() public {
        vm.warp(failedRoundTwo(2));
        uint256 bad = candidate(ATTACKER, WRONG);
        uint256 good = candidate(SPONSOR, JOB2);
        uint256 pool = site.openPool();
        success(site.attempt(bad).requestId, document(JOB2));
        success(site.attempt(good).requestId, document(JOB3));
        require(site.headAttempt() == bad && site.versionCount() == 2, "first success not canonical");
        require(site.attempt(good).status == Changeme.AttemptStatus.Abandoned, "late honest not closed");
        require(!site.attempt(bad).parentProven && site.openPool() == pool, "contributor funds touched");
        version(1, 1, 1, site.attempt(1).requestId, JOB1);
        account();
    }

    function testReportedFailureRecoveryBeforeAndExactlyAtOneDay() public {
        uint256 readyAt = failedRoundTwo(2);
        vm.warp(readyAt - 1);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.retry(WRONG, PRICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.skip();
        vm.warp(readyAt);
        candidate(ATTACKER, WRONG);
    }

    function testRefusalWaitsOneDayThenSkipsWithoutPayment() public {
        uint256 readyAt = failedRoundTwo(1);
        contribute(ALICE, "add sun", PRICE, false);
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.skip();
        vm.warp(readyAt);
        uint256 sponsored = site.totalSponsored();
        site.skip();
        require(site.totalSponsored() == sponsored && site.round(2).state == Changeme.RoundState.Skipped, "skip");
        require(site.activeAttempt() == 0, "skip sent instead of committing"); // review-l1
        require(site.dispatch(), "dispatch did not send the next round");
        require(site.activeAttempt() == 3 && site.attempt(3).parentProven, "pool did not continue proven head");
        same(site.attempt(3).parentJobId, JOB1);
        order(CONTINUE, PRICE);
    }

    // A recovering round can be skipped for free once its newest candidate had a full day.
    function testSkipRecoveringRoundAfterNewestCandidateDayWithoutPayment() public {
        vm.warp(failedRoundTwo(2));
        candidate(ATTACKER, WRONG);
        vm.warp(block.timestamp + 12 hours);
        uint256 good = candidate(SPONSOR, JOB2);
        uint256 readyAt = uint256(site.attempt(good).sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, good, readyAt));
        site.skip();
        vm.warp(readyAt);
        uint256 sponsored = site.totalSponsored();
        uint256 spent = site.totalSpent();
        vm.prank(BOB);
        site.skip();
        require(site.recoveringRound() == 0 && site.round(2).state == Changeme.RoundState.Skipped, "not skipped");
        require(site.totalSponsored() == sponsored && site.totalSpent() == spent, "skip paid");
        success(site.attempt(good).requestId, document(JOB3)); // too late: stale
        require(site.versionCount() == 1 && site.attempt(good).status == Changeme.AttemptStatus.Abandoned, "late");
        archivedWish(2, 0, 2, "add rain");
        version(1, 1, 1, site.attempt(1).requestId, JOB1);
        account();
    }

    // Silent anchor: candidate recovery at one day; the anchor's late failure report is stale.
    function testSilentAnchorLateFailureIsStaleDuringRecovery() public {
        publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        bytes32 anchor = site.attempt(2).requestId;
        vm.warp(uint256(site.attempt(2).sentAt) + 1 days);
        uint256 good = candidate(SPONSOR, JOB2);
        require(site.attempt(2).status == Changeme.AttemptStatus.Abandoned, "anchor not abandoned");
        failure(anchor, 2);
        require(site.attempt(2).status == Changeme.AttemptStatus.Abandoned && site.recoveringRound() == 2, "stale");
        failure(site.attempt(good).requestId, 2); // the candidate fails: round stays recoverable
        require(site.attempt(good).status == Changeme.AttemptStatus.Failed && site.recoveringRound() == 2, "kept");
        uint256 again = candidate(SPONSOR, JOB2); // retry with no lock or wait
        success(site.attempt(again).requestId, document(JOB3));
        site.proveJob(again, document(JOB3));
        version(2, 2, again, site.attempt(again).requestId, JOB3);
    }

    // An unprovable success is recovered by candidates RECOVERY_DELAY after settlement, never earlier.
    function testUnprovableSuccessCandidateAtSettledPlusOneDay() public {
        contribute(ALICE, "add a sky", PRICE, true);
        success(site.attempt(1).requestId, bytes('{"status":"built"}'));
        contribute(BOB, "add rain", PRICE, false);
        uint256 readyAt = uint256(site.attempt(1).settledAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.HeadNeedsProof.selector, 1));
        site.retry(JOB1, PRICE);
        vm.warp(readyAt);
        uint256 id = candidate(SPONSOR, JOB1);
        require(site.recoveringRound() == 2 && site.openPool() == PRICE, "pool used for a guessed parent");
        success(site.attempt(id).requestId, document(JOB2));
        site.proveJob(id, document(JOB2));
        version(2, 2, id, site.attempt(id).requestId, JOB2);
    }

    // recovery-r3: candidates can create jobs newer than the proven head. A refused continuation must
    // then not keep naming the same parent, or every pooled send repeats the refusal.
    function testRefusalAfterCandidatesMakesHeadUnknown() public {
        vm.warp(failedRoundTwo(2));
        uint256 good = candidate(SPONSOR, JOB2);
        success(site.attempt(good).requestId, document(JOB3));
        contribute(ALICE, "add sun", PRICE, false);
        site.proveJob(good, document(JOB3)); // pooled round 3 continues JOB3
        order(CONTINUE, PRICE);
        uint256 next = site.activeAttempt();
        contribute(ALICE, "add moon", PRICE, false);
        failure(site.attempt(next).requestId, 1); // JOB3 is no longer the project's newest job
        expectHead(Changeme.HeadMode.Unknown, "");
        vm.warp(uint256(site.attempt(next).sentAt) + 1 days);
        uint256 spent = site.totalSpent();
        site.skip();
        require(site.activeAttempt() == 0 && site.totalSpent() == spent, "pool re-sent a refused parent");
        require(site.openPool() == PRICE, "waiting pool changed");
        uint256 again = candidate(SPONSOR, WRONG);
        success(site.attempt(again).requestId, document(JOB2));
        site.proveJob(again, document(JOB2));
        expectHead(Changeme.HeadMode.Continue, JOB2);
    }

    // recovery-r3: an old success proven while its round recovers is not reused after a refusal.
    function testLateProofDuringRecoveryCannotLoopOnRefusedParent() public {
        contribute(ALICE, "add a sky", PRICE, true);
        success(site.attempt(1).requestId, document(JOB1));
        contribute(BOB, "add rain", PRICE, false);
        vm.warp(uint256(site.attempt(1).settledAt) + 1 days);
        candidate(SPONSOR, JOB2);
        contribute(BOB, "add sun", PRICE, false);
        contribute(ALICE, "add moon", PRICE, false);
        site.proveJob(1, document(JOB1)); // head stays Unknown while the round recovers
        expectHead(Changeme.HeadMode.Unknown, "");
        vm.warp(block.timestamp + 1 days);
        site.skip(); // review-l1: commits without sending
        require(site.activeAttempt() == 0, "skip sent");
        require(site.dispatch(), "dispatch did not resume"); // one pooled send from the proven JOB1
        uint256 next = site.activeAttempt();
        require(site.attempt(next).parentProven, "pool did not resume");
        order(CONTINUE, PRICE);
        failure(site.attempt(next).requestId, 1);
        expectHead(Changeme.HeadMode.Unknown, "");
        vm.warp(block.timestamp + 1 days);
        uint256 retried = candidate(SPONSOR, JOB2); // parent is required and sponsor-funded
        require(site.recoveringRound() == site.attempt(next).round && retried == next + 1, "candidate recovery");
    }

    string internal constant NEVER = "77777777-7777-7777-7777-777777777777";
    string internal constant JOB4 = "44444444-4444-4444-4444-444444444444";

    function threeVersionsThenFailure() private returns (uint256 readyAt) {
        publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        success(site.attempt(2).requestId, document(JOB2));
        site.proveJob(2, document(JOB2));
        contribute(BOB, "add sun", PRICE, true);
        success(site.attempt(3).requestId, document(JOB3));
        site.proveJob(3, document(JOB3));
        contribute(BOB, "add moon", PRICE, true);
        failure(site.attempt(4).requestId, 2);
        readyAt = uint256(site.attempt(4).sentAt) + 1 days;
        vm.warp(readyAt);
    }

    // recovery-r1: a parent the chain proved to be an older version is refused before any payment.
    function testRetryRefusesSupersededProvenParents() public {
        threeVersionsThenFailure();
        string[2] memory old = [JOB1, JOB2];
        for (uint256 i = 0; i < 2; i++) {
            uint256 bal = imd.balanceOf(SPONSOR);
            uint256 pulled = site.totalSponsored();
            vm.prank(SPONSOR);
            vm.expectRevert(abi.encodeWithSelector(Changeme.ParentSuperseded.selector, i + 1));
            site.retry(old[i], PRICE);
            require(imd.balanceOf(SPONSOR) == bal && site.totalSponsored() == pulled, "pulled IMD");
        }
        candidate(SPONSOR, JOB3);
    }

    function testRetryAcceptsNewestProvenOrUnseenParent() public {
        uint256 r = threeVersionsThenFailure();
        candidate(SPONSOR, NEVER);
        vm.warp(r);
        candidate(ATTACKER2(), JOB3);
    }

    function ATTACKER2() private returns (address a) {
        a = address(0xB0B2);
        imd.mint(a, 100 ether);
        vm.prank(a);
        imd.approve(address(site), 100 ether);
    }

    // A job proven late is refused unless it is the newest proven; a sent candidate is untouched.
    function testLateProvenJobRefusedUnlessNewestAndSentCandidateUntouched() public {
        publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        success(site.attempt(2).requestId, document(JOB2));
        contribute(BOB, "add sun", PRICE, false);
        uint256 readyAt = uint256(site.attempt(2).settledAt) + 1 days;
        vm.warp(readyAt);
        uint256 sent = candidate(SPONSOR, JOB2); // v2 unproven: accepted as a candidate
        site.proveJob(2, document(JOB2)); // proven late, now the newest proven
        require(site.attempt(sent).status == Changeme.AttemptStatus.Pending, "candidate touched");
        same(site.attempt(sent).parentJobId, JOB2);
        // v1 stays refused; v2 (newest proven) is now the head, so naming it is not accepted either.
        imd.mint(ATTACKER, 100 ether);
        vm.prank(ATTACKER);
        imd.approve(address(site), 100 ether);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ParentSuperseded.selector, 1));
        site.retry(JOB1, PRICE);
    }

    // Late proof of an older version while a newer one is proven: refused from then on.
    function testOlderVersionProvenLateIsRefused() public {
        publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        success(site.attempt(2).requestId, document(JOB2));
        contribute(BOB, "add sun", PRICE, false);
        vm.warp(uint256(site.attempt(2).settledAt) + 1 days);
        uint256 good = candidate(SPONSOR, JOB2);
        success(site.attempt(good).requestId, document(JOB3));
        site.proveJob(good, document(JOB3));
        site.proveJob(2, document(JOB2)); // late, older than the newest proven
        if (site.activeAttempt() == 0) contribute(BOB, "add moon", PRICE, true);
        uint256 next = site.activeAttempt();
        failure(site.attempt(next).requestId, 2);
        vm.warp(uint256(site.attempt(next).sentAt) + 1 days);
        imd.mint(ATTACKER, 100 ether);
        vm.prank(ATTACKER);
        imd.approve(address(site), 100 ether);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ParentSuperseded.selector, 2));
        site.retry(JOB2, PRICE);
    }
}
