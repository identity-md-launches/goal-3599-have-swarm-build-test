// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "./Fixture.sol";

contract LifecycleRecoveryTest is LifecycleFixture {
    function testSilentRetryAtOneDayKeepsOldReportFromSettlingNewAttempt() public {
        bytes32 published = publishFirst();
        contribute(BOB, "make it rain", PRICE, true);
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
        require(site.activeAttempt() == 3 && site.versionCount() == 1, "delayed result settled retry");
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

    // Characterize the landed controller: an explicit failure bypasses the silent-attempt delay.
    function testReportedFailureAllowsRetryAtOneDayMinusOneSecond() public {
        bytes32 published = publishFirst();
        contribute(BOB, "add rain", PRICE, true);
        Changeme.Attempt memory failed = site.attempt(2);
        failure(failed.requestId, 2);
        require(site.attempt(2).status == Changeme.AttemptStatus.Failed, "failure status");
        require(site.attempt(2).failureReason == keccak256("fixture failure"), "failure reason");
        vm.warp(uint256(failed.sentAt) + 1 days - 1);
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
        contribute(ALICE, "add sun", PRICE, false);
        failure(site.attempt(2).requestId, 1);
        require(site.attempt(2).status == Changeme.AttemptStatus.Refused, "refusal status");

        vm.prank(BOB);
        site.skip();
        require(site.activeAttempt() == 3 && site.totalSponsored() == 0, "pooled recovery after refusal");
        require(site.attempt(3).round == 3 && site.attempt(3).parentProven, "wrong round or parent");
        same(site.attempt(3).parentJobId, JOB1);
        version(1, 1, 1, published, JOB1);
        order(CONTINUE, PRICE);
    }

    // Current behavior: a successful callback with an unusable proof has no timeout escape.
    function testUnusableSuccessProofLeavesQueuedRoundBlockedAfterOneDay() public {
        contribute(ALICE, "add rain", PRICE, true);
        contribute(BOB, "add sun", PRICE, false);
        Changeme.Attempt memory first = site.attempt(1);
        bytes memory missingJobId = bytes('{"status":"built"}');
        success(first.requestId, missingJobId);
        vm.expectRevert(abi.encodeWithSelector(Changeme.BadResultDocument.selector));
        site.proveJob(1, missingJobId);

        vm.warp(uint256(first.sentAt) + 1 days);
        require(!site.dispatch(), "dispatch accepted an unproven head");
        vm.expectRevert(abi.encodeWithSelector(Changeme.HeadNeedsProof.selector, 1));
        site.retry(JOB1, PRICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NothingToRecover.selector));
        site.skip();

        require(site.openPool() == PRICE && site.activeAttempt() == 0, "queued state changed");
        require(site.versionCount() == 1 && intake.nonce() == 1, "unexpected version or payment");
        account();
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
