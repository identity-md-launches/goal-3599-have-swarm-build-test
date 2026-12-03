// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "./Fixture.sol";

contract LifecycleRecoveryTest is LifecycleFixture {
    function testSilentRetryAtOneDayKeepsOldReportFromSettlingNewAttempt() public {
        bytes32 published = publishFirst();
        contribute(BOB, "make it rain", PRICE, true);
        vm.warp(block.timestamp + 1); // queued credit is still fresh at the older attempt's deadline
        contribute(ALICE, "bring back sun", PRICE, false);
        Changeme.Attempt memory silent = site.attempt(2);
        uint256 readyAt = uint256(silent.sentAt) + 1 days;

        vm.warp(readyAt - 1);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.retry(JOB2, PRICE);
        require(imd.balanceOf(SPONSOR) == 100 ether && site.activeAttempt() == 2, "early retry changed state");
        version(1, 1, 1, published, JOB1);

        vm.warp(readyAt);
        require(sponsoredRetry(JOB2, 0.6 ether) == 3, "retry attempt ID");
        require(site.attempt(2).status == Changeme.AttemptStatus.Abandoned, "silent attempt not abandoned");
        require(site.attempt(3).round == 2 && site.round(2).attemptCount == 2, "retry lost original round");
        same(site.attempt(3).parentJobId, JOB2);
        contains(intake.lastBody(), bytes("make it rain"));
        require(site.openPool() == PRICE && site.totalSupply() == 3, "retry spent queued funds or minted");

        success(silent.requestId, document(JOB2));
        require(site.activeAttempt() == 0 && site.recoveringRound() == 2, "candidate took the lock");
        require(site.versionCount() == 1, "delayed result settled retry");
        version(1, 1, 1, published, JOB1);

        bytes32 replacement = site.attempt(3).requestId;
        success(replacement, document(JOB3));
        intake.setPrice(CONTINUE, address(imd), PRICE);
        site.proveJob(3, document(JOB3));
        version(2, 2, 3, replacement, JOB3);
        require(site.activeAttempt() == 4 && site.attempt(4).round == 3, "next round did not dispatch");
        same(site.attempt(4).parentJobId, JOB3);
        archivedWish(2, 0, 2, "make it rain");
        archivedWish(3, 0, 3, "bring back sun");
        order(CONTINUE, PRICE);
    }

    function testSilentSkipAtOneDayIgnoresLateSuccessAndAllowsNextRound() public {
        bytes32 published = publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        contribute(ALICE, "add sun", MIN, false);
        Changeme.Attempt memory silent = site.attempt(2);
        uint256 readyAt = uint256(silent.sentAt) + 1 days;

        vm.warp(readyAt - 1);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.skip();

        vm.warp(readyAt);
        vm.prank(BOB);
        site.skip();
        require(site.round(2).state == Changeme.RoundState.Skipped && site.activeAttempt() == 0, "skip state");
        require(site.attempt(2).status == Changeme.AttemptStatus.Abandoned, "skip did not abandon");
        success(silent.requestId, document(JOB2));
        require(site.versionCount() == 1 && site.activeAttempt() == 0, "late success published a version");
        version(1, 1, 1, published, JOB1);
        archivedWish(2, 0, 2, "add rain");

        require(sponsoredRetry(JOB2, PRICE) == 3 && site.attempt(3).round == 3, "next round did not recover");
        require(site.openPool() == MIN && site.totalSupply() == 3, "queued contribution charged twice");
        bytes32 recovered = site.attempt(3).requestId;
        success(recovered, document(JOB3));
        site.proveJob(3, document(JOB3));
        version(2, 3, 3, recovered, JOB3);
        archivedWish(3, 0, 3, "add sun");
    }

    // liveness-4: an explicit failure no longer bypasses the one-day delay.
    function testReportedFailureRetryWaitsExactlyOneDayFromSend() public {
        bytes32 published = publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        Changeme.Attempt memory failed = site.attempt(2);
        failure(failed.requestId, 2);
        require(site.attempt(2).status == Changeme.AttemptStatus.Failed, "failure status");
        require(site.attempt(2).failureReason == keccak256("fixture failure"), "failure reason");
        uint256 readyAt = uint256(failed.sentAt) + 1 days;
        vm.warp(readyAt - 1);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.retry(JOB2, PRICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.skip();
        require(site.activeAttempt() == 2 && imd.balanceOf(SPONSOR) == 100 ether, "early recovery changed state");
        vm.warp(readyAt);
        require(sponsoredRetry(JOB2, PRICE) == 3 && site.attempt(3).round == 2, "failed retry");
        require(site.attempt(2).status == Changeme.AttemptStatus.Failed, "lost failure history");
        require(imd.balanceOf(BOB) == 100 ether - PRICE, "contributor paid for retry");
        require(site.versionCount() == 1 && site.totalSupply() == 2, "retry published or minted");
        version(1, 1, 1, published, JOB1);
    }

    function testReportedFailureAllowsSkipAtOneDay() public {
        bytes32 published = publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        Changeme.Attempt memory failed = site.attempt(2);
        failure(failed.requestId, 2);
        vm.warp(uint256(failed.sentAt) + 1 days - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, uint256(failed.sentAt) + 1 days));
        site.skip();
        vm.warp(uint256(failed.sentAt) + 1 days);
        vm.prank(ALICE);
        site.skip();
        require(site.round(2).state == Changeme.RoundState.Skipped && site.activeAttempt() == 0, "failed skip");
        require(site.attempt(2).status == Changeme.AttemptStatus.Failed, "lost failure history");
        require(site.versionCount() == 1, "failed round published");
        version(1, 1, 1, published, JOB1);
        account();
    }

    function testAdmissionRefusalPreservesProvenHeadForPooledNextRound() public {
        bytes32 published = publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        vm.warp(block.timestamp + 1); // leave the next contribution fresh at the skip boundary
        contribute(ALICE, "add sun", PRICE, false);
        failure(site.attempt(2).requestId, 1);
        require(site.attempt(2).status == Changeme.AttemptStatus.Refused, "refusal status");
        uint256 readyAt = uint256(site.attempt(2).sentAt) + 1 days;
        vm.warp(readyAt - 1); // liveness-4: a refusal waits a full day too
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.skip();
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 2, readyAt));
        site.retry("", PRICE);
        vm.warp(readyAt);
        vm.prank(BOB);
        site.skip();
        require(site.activeAttempt() == 3 && site.totalSponsored() == 0, "pooled recovery after refusal");
        require(site.attempt(3).round == 3 && site.attempt(3).parentProven, "wrong round or parent");
        same(site.attempt(3).parentJobId, JOB1);
        version(1, 1, 1, published, JOB1);
        order(CONTINUE, PRICE);
    }

    function testUnusableSuccessProofRecoversExactlyOneDayAfterSettlement() public {
        contribute(ALICE, "add rain", PRICE, true);
        contribute(BOB, "add sun", PRICE, false);
        Changeme.Attempt memory first = site.attempt(1);
        bytes memory missingJobId = bytes('{"status":"built"}');
        // A slow build must still get a full day to publish its proof after settlement.
        vm.warp(uint256(first.sentAt) + 2 days);
        success(first.requestId, missingJobId);
        uint256 readyAt = uint256(site.attempt(1).settledAt) + site.RECOVERY_DELAY();
        vm.expectRevert(abi.encodeWithSelector(Changeme.BadResultDocument.selector));
        site.proveJob(1, missingJobId);

        vm.warp(readyAt - 1);
        expectHead(Changeme.HeadMode.NeedsProof, "");
        require(!site.dispatch(), "dispatch accepted an unproven head");
        vm.expectRevert(abi.encodeWithSelector(Changeme.HeadNeedsProof.selector, 1));
        site.retry(JOB1, PRICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NothingToRecover.selector));
        site.skip();
        require(site.openPool() == PRICE && site.activeAttempt() == 0, "queued state changed");
        require(site.versionCount() == 1 && intake.nonce() == 1, "unexpected version or payment");
        account();

        vm.warp(readyAt);
        expectHead(Changeme.HeadMode.Unknown, "");
        require(!site.dispatch(), "unknown head spent pooled funds");
        vm.expectRevert(abi.encodeWithSelector(Changeme.ParentRequired.selector));
        site.retry("", PRICE);
        require(sponsoredRetry(JOB1, 0.6 ether) == 2, "unproven success did not recover");
        require(site.recoveringRound() == 2 && site.attempt(2).round == 2, "open round not sent");
        require(site.activeAttempt() == 0, "candidate took the lock");
        same(site.attempt(2).parentJobId, JOB1);
        contains(intake.lastBody(), bytes("add sun"));
        require(site.openRound() == 3 && site.openPool() == PRICE, "retry spent queued funds");
        require(site.totalSupply() == 2 && site.versionCount() == 1, "retry minted or published");
        require(imd.balanceOf(BOB) == 100 ether - PRICE, "contributor charged twice");
        require(site.round(1).state == Changeme.RoundState.Built, "built round changed");
        require(site.attempt(1).status == Changeme.AttemptStatus.Succeeded, "success history changed");
        (uint256 r, uint256 a, bytes32 q, bytes32 h, string memory job) = site.version(1);
        require(r == 1 && a == 1 && q == first.requestId && h == keccak256(missingJobId), "lost version");
        same(job, "");
        archivedWish(1, 0, 1, "add rain");
        archivedWish(2, 0, 2, "add sun");
        account();
    }

    function testLateProofAfterRecoveryRetryDoesNotDisturbPendingAttempt() public {
        lateProofAfterRecovery(false);
    }

    function testLateProofAfterRecoveryRetryDoesNotReplaceNewerProvenHead() public {
        lateProofAfterRecovery(true);
    }

    function lateProofAfterRecovery(bool proveNewerFirst) private {
        contribute(ALICE, "add rain", PRICE, true);
        bytes32 first = site.attempt(1).requestId;
        success(first, document(JOB1));
        contribute(BOB, "add sun", PRICE, false);
        vm.warp(uint256(site.attempt(1).settledAt) + site.RECOVERY_DELAY());
        // The API's newest job can differ from the old result document's job.
        require(sponsoredRetry(JOB2, PRICE) == 2, "recovery retry");
        bytes32 second = site.attempt(2).requestId;
        contribute(ALICE, "add wind", PRICE, false);
        // Hold pooled dispatch while proving the newer job, so the old proof can be
        // checked against both a pending retry and an idle, proven newer head.
        intake.setPrice(CONTINUE, address(imd), PRICE + 2 * MIN);
        if (proveNewerFirst) {
            success(second, document(JOB3));
            site.proveJob(2, document(JOB3));
            expectHead(Changeme.HeadMode.Continue, JOB3);
            intake.setPrice(CONTINUE, address(imd), PRICE);
        }
        uint256 pool = site.openPool();
        uint256 spent = site.totalSpent();
        uint256 active = site.activeAttempt();

        vm.prank(BOB);
        site.proveJob(1, document(JOB1));
        version(1, 1, 1, first, JOB1);
        require(site.activeAttempt() == active && site.attemptCount() == 2, "old proof disturbed new attempt");
        require(site.openPool() == pool && site.totalSpent() == spent && intake.nonce() == 2, "old proof spent");
        same(site.attempt(2).parentJobId, JOB2);
        require(!site.attempt(2).parentProven, "old proof changed caller-supplied parent");
        if (proveNewerFirst) {
            expectHead(Changeme.HeadMode.Continue, JOB3);
        } else {
            expectHead(Changeme.HeadMode.Unknown, "");
            require(site.attempt(2).status == Changeme.AttemptStatus.Pending, "retry no longer pending");
            success(second, document(JOB3));
            expectHead(Changeme.HeadMode.NeedsProof, "");
            site.proveJob(2, document(JOB3));
        }
        version(2, 2, 2, second, JOB3);
        require(site.versionCount() == 2 && site.totalSupply() == 3, "archive counts changed");
        // The next pooled build must continue from the newer job, even after the old proof.
        intake.setPrice(CONTINUE, address(imd), PRICE);
        require(site.dispatch(), "pooled dispatch did not resume");
        require(site.activeAttempt() == 3 && site.attempt(3).parentProven, "next attempt not proven");
        same(site.attempt(3).parentJobId, JOB3);
        order(CONTINUE, PRICE);
    }

    function testFullOpenRoundRecoversFromOverdueSuccessProof() public {
        contribute(ALICE, "add rain", PRICE, true);
        success(site.attempt(1).requestId, document(JOB1));
        uint256 count = site.MAX_ROUND_WISHES();
        for (uint256 i; i < count; ++i) {
            contribute(BOB, "add sun", MIN, false);
        }
        contribute(BOB, "one more", MIN, false);
        uint256 readyAt = uint256(site.attempt(1).settledAt) + site.RECOVERY_DELAY();
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Changeme.HeadNeedsProof.selector, 1));
        site.retry(JOB1, PRICE);

        vm.warp(readyAt);
        expectHead(Changeme.HeadMode.Unknown, "");
        require(!site.dispatch(), "full round spent pool with unknown head");
        require(sponsoredRetry(JOB1, PRICE) == 2, "full open round did not recover");
        require(site.openRound() == 3 && site.recoveringRound() == 2 && site.activeAttempt() == 0, "full round not sealed");
        require(site.round(2).wishCount == count && site.round(2).attemptCount == 1, "full round altered");
        require(site.openPool() == (count + 1) * MIN && site.totalSupply() == count + 2, "pool or receipts changed");
        require(imd.balanceOf(BOB) == 100 ether - (count + 1) * MIN, "full batch charged again");
        for (uint256 i; i < count; ++i) {
            archivedWish(2, i, i + 2, "add sun");
        }
        contribute(ALICE, "add wind", PRICE, false);
        bytes32 second = site.attempt(2).requestId;
        success(second, document(JOB2));
        site.proveJob(2, document(JOB2));
        require(site.activeAttempt() == 3 && site.attempt(3).round == 3, "next round did not dispatch");
        require(site.openPool() == (count + 1) * MIN, "mature principal changed");
        same(site.attempt(3).parentJobId, JOB2);
        version(2, 2, 2, second, JOB2);
        order(CONTINUE, PRICE);
    }

    function testOverdueProofProtectsMatureCreditAndResumesWithFreshFunding() public {
        contribute(ALICE, "add rain", PRICE, true);
        bytes32 first = site.attempt(1).requestId;
        success(first, document(JOB1));
        contribute(BOB, "add sun", PRICE, false);
        vm.warp(uint256(site.attempt(1).settledAt) + site.RECOVERY_DELAY());
        expectHead(Changeme.HeadMode.Unknown, "");
        site.proveJob(1, document(JOB1));
        version(1, 1, 1, first, JOB1);
        require(site.activeAttempt() == 0 && site.unspentContribution(2) == PRICE, "late proof consumed mature credit");
        contribute(ALICE, "fresh funding", PRICE, true);
        require(site.activeAttempt() == 2 && site.totalSponsored() == 0, "late proof did not dispatch from pool");
        require(site.openPool() == PRICE && site.attempt(2).parentProven, "pooled continuation changed");
        same(site.attempt(2).parentJobId, JOB1);
        order(CONTINUE, PRICE);
    }

    function expectHead(Changeme.HeadMode expectedMode, string memory expectedParent) private view {
        (Changeme.HeadMode mode, string memory parent) = site.head();
        require(mode == expectedMode, "unexpected head mode");
        same(parent, expectedParent);
    }

    function sponsoredRetry(string memory parent, uint256 quote) private returns (uint256 id) {
        intake.setPrice(CONTINUE, address(imd), quote);
        uint256 balance = imd.balanceOf(SPONSOR);
        uint256 sponsored = site.totalSponsored();
        vm.prank(SPONSOR);
        id = site.retry(parent, quote);
        Changeme.Attempt memory attempt = site.attempt(id);
        require(attempt.sponsor == SPONSOR && attempt.paid == quote && !attempt.parentProven, "sponsor record");
        require(
            imd.balanceOf(SPONSOR) == balance - quote && site.totalSponsored() == sponsored + quote, "sponsor debit"
        );
        order(CONTINUE, quote);
    }
}
