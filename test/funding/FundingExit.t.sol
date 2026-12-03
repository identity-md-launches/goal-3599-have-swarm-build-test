// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IntakeDouble} from "../doubles/IntakeDouble.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

contract UnavailablePrice {
    fallback() external { revert("offline"); }
}

contract MalformedPrice {
    fallback() external {
        assembly { mstore(0, 1) return(0, 1) }
    }
}

contract FundingExitTest is LifecycleFixture {
    event log_named_uint(string key, uint256 value);

    function claim(address payer, uint256 tokenId, uint256 expected) internal {
        uint256 before = imd.balanceOf(payer);
        vm.prank(payer);
        require(site.refund(tokenId) == expected, "refund amount");
        require(imd.balanceOf(payer) == before + expected, "payer not paid exactly");
        require(site.unspentContribution(tokenId) == 0, "credit not cleared");
        account();
    }

    function deadline(uint256 tokenId) internal view returns (uint256 at) {
        (, at,) = site.creditOf(tokenId);
    }

    function cancelled(uint256 tokenId) internal view returns (bool value) {
        (,, value) = site.creditOf(tokenId);
    }

    function rejectsContribution() internal {
        uint256 supply = site.totalSupply();
        uint256 balance = imd.balanceOf(ALICE);
        uint256 contributed = site.totalContributed();
        vm.prank(ALICE);
        (bool ok,) = address(site).call(abi.encodeCall(Changeme.contribute, ("unavailable", MIN, PRICE)));
        require(!ok, "payment accepted without quote");
        require(site.totalSupply() == supply && site.totalContributed() == contributed, "admission changed ledger");
        require(imd.balanceOf(ALICE) == balance, "rejected payer debited");
    }

    function testRejectZeroOpenQuoteBeforePayment() public {
        intake.setPrice(OPEN, address(imd), 0);
        rejectsContribution();
        require(!site.dispatch(), "zero-price send");
    }

    function testRejectZeroContinueQuoteWhilePendingAndNeedsProof() public {
        contribute(ALICE, "start", PRICE, true);
        intake.setPrice(CONTINUE, address(imd), 0);
        rejectsContribution();
        success(site.attempt(1).requestId, document(JOB1));
        rejectsContribution();
        site.proveJobOnly(1, document(JOB1));
        rejectsContribution();
        intake.setPrice(CONTINUE, address(imd), PRICE);
        intake.setPrice(OPEN, address(imd), 0);
        contribute(ALICE, "continue only", PRICE, true);
    }

    function testUnknownBeforeFirstVersionRequiresBothQuotes() public {
        contribute(ALICE, "start", PRICE, true);
        intake.setPrice(OPEN, address(imd), 0);
        rejectsContribution();
        intake.setPrice(OPEN, address(imd), PRICE);
        intake.setPrice(CONTINUE, address(imd), 0);
        rejectsContribution();
    }

    function testUnavailableQuotesRejectRetryAndShortfallWithoutPayment() public {
        intake.setPrice(OPEN, address(imd), 6 ether);
        for (uint256 i; i < 50; ++i) contribute(ALICE, "full batch", MIN, false);
        intake.setPrice(OPEN, address(imd), 0);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ShortfallUnavailable.selector));
        site.fundShortfall(1, 6 ether);
        require(site.totalSponsored() == 0 && intake.nonce() == 0, "unavailable shortfall pulled payment");
        intake.setPrice(OPEN, address(imd), PRICE);
        require(site.dispatch(), "restored quote did not send");
        vm.warp(block.timestamp + 1 days);
        intake.setPrice(CONTINUE, address(imd), 0);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceUnavailable.selector, CONTINUE));
        site.retry(JOB1, PRICE);
        vm.etch(address(intake), type(UnavailablePrice).runtimeCode);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceUnavailable.selector, CONTINUE));
        site.retry(JOB1, PRICE);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ShortfallUnavailable.selector));
        site.fundShortfall(2, PRICE);
        require(site.totalSponsored() == 0 && site.activeAttempt() == 1, "failed recovery changed state");
        claim(ALICE, 50, 0.09 ether); // the 0.5 send was shared pro rata over 50 wishes of 0.1

    }

    function testRecoverySubmissionFailureRollsBackSpendAndStillAllowsRefund() public {
        contribute(ALICE, "start", PRICE, true);
        contribute(BOB, "queued", MIN, false);
        vm.warp(deadline(2));
        imd.setFailures(true, false); // payer pull succeeds; Intake approval fails afterwards
        vm.prank(SPONSOR);
        (bool ok,) = address(site).call(abi.encodeCall(Changeme.retry, (JOB1, PRICE)));
        require(!ok && site.totalSponsored() == 0 && site.activeAttempt() == 1, "failed retry mutated ledger");
        imd.setFailures(false, false);
        claim(BOB, 2, MIN);
    }

    function testSubmissionFailureAfterCreditAllocationRollsBackAllSpends() public {
        contribute(ALICE, "unspent", 0.4 ether, false);
        intake.setPrice(OPEN, address(imd), 0.3 ether);
        for (uint256 i; i < 2; ++i) {
            imd.setFailures(i == 0, i == 1); // approval failure, then Intake's token pull failure
            (bool ok,) = address(site).call(abi.encodeCall(Changeme.dispatch, ()));
            require(!ok && site.attemptCount() == 0 && site.nextRound() == 1, "failed send changed queue");
            require(site.unspentContribution(1) == 0.4 ether && site.totalSpent() == 0, "failed send consumed credit");
            account();
        }
        imd.setFailures(false, false);
        vm.warp(deadline(1));
        claim(ALICE, 1, 0.4 ether);
    }

    function testFuzzLargePrincipalAndPartialSpend(uint128 principal, uint128 priceHint) public {
        uint256 amount = principal < MIN ? MIN : principal;
        intake.setPrice(OPEN, address(imd), amount + 1);
        imd.mint(ALICE, amount);
        vm.prank(ALICE);
        imd.approve(address(site), amount);
        contribute(ALICE, "large credit", amount, false);
        uint256 quote = 1 + uint256(priceHint) % amount;
        intake.setPrice(OPEN, address(imd), quote);
        require(site.dispatch(), "large send");
        order(OPEN, quote);
        uint256 remainder = amount - quote;
        require(site.unspentContribution(1) == remainder, "large allocation");
        vm.warp(deadline(1));
        if (remainder != 0) claim(ALICE, 1, remainder);
        else {
            vm.prank(ALICE);
            vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
            site.refund(1);
        }
        require(site.totalSpent() + site.totalRefunded() == amount, "large conservation");
        account();
    }

    function testRefundDeadlineDoesNotTruncateAtReceiptTimestampWidth() public {
        vm.warp(uint256(type(uint32).max) + 10);
        contribute(ALICE, "future", MIN, false);
        uint256 at = block.timestamp + 1 days;
        require(deadline(1) == at, "truncated deadline");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.RefundNotReady.selector, 1, at));
        site.refund(1);
        vm.warp(at);
        claim(ALICE, 1, MIN);
    }

    function testAbsentRevertingAndMalformedPricesRejectNewPaymentsButNeverBlockRefunds() public {
        contribute(ALICE, "return me", MIN, false);
        vm.warp(deadline(1));
        vm.etch(address(intake), "");
        rejectsContribution();
        vm.etch(address(intake), type(UnavailablePrice).runtimeCode);
        rejectsContribution();
        vm.etch(address(intake), type(MalformedPrice).runtimeCode);
        rejectsContribution();
        claim(ALICE, 1, MIN);
        require(cancelled(1), "unbuilt wish not cancelled");
    }

    function testRefundExactlyAtDayWithoutApprovalIntakeOrSponsor() public {
        contribute(ALICE, "first", MIN, false);
        uint256 at = deadline(1);
        vm.warp(at - 1);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.RefundNotReady.selector, 1, at));
        site.refund(1);
        contribute(BOB, "new wish", MIN, false);
        require(deadline(1) == at && deadline(2) == at + 1 days - 1, "deadline restarted");
        vm.prank(ALICE);
        imd.approve(address(site), 0);
        vm.etch(address(intake), type(UnavailablePrice).runtimeCode);
        vm.warp(at);
        vm.prank(ALICE);
        uint256 gasBefore = gasleft();
        uint256 returned = site.refund(1);
        uint256 used = gasBefore - gasleft();
        require(returned == MIN && site.totalRefunded() == MIN, "wrong return");
        account();
        emit log_named_uint("refund execution gas", used);
        require(used < 200_000, "refund is not bounded");
        require(site.totalSupply() == 2 && site.ownerOf(1) == ALICE, "receipt lost");
        same(site.wishOf(1), "first");
        archivedWish(1, 0, 1, "first");
    }

    function testReceiptTransferAndOperatorDoNotTransferCredit() public {
        contribute(ALICE, "keepsake", MIN, false);
        vm.prank(ALICE);
        site.approve(SPONSOR, 1);
        vm.prank(SPONSOR);
        site.transferFrom(ALICE, BOB, 1);
        vm.prank(BOB);
        site.setApprovalForAll(SPONSOR, true);
        vm.warp(deadline(1));
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotContributor.selector, 1));
        site.refund(1);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotContributor.selector, 1));
        site.refund(1);
        claim(ALICE, 1, MIN);
        require(site.ownerOf(1) == BOB && site.contributorOf(1) == ALICE, "receipt or payer changed");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
        site.refund(1);
    }

    function testFIFOPartialSpendAndBuiltSurplusRefund() public {
        intake.setPrice(OPEN, address(imd), 2 ether);
        contribute(ALICE, "first", 0.4 ether, false);
        contribute(BOB, "second", 0.3 ether, false);
        contribute(ALICE, "third", 0.2 ether, false);
        // funding-r3: the quote fell to half the credit; the surplus (0.45) exceeds the last wish's credit
        // (0.2), so every wish pays the same share instead of the first ones paying for all.
        intake.setPrice(OPEN, address(imd), 0.45 ether);
        require(site.dispatch(), "send");
        require(site.unspentContribution(1) == 0.2 ether, "wrong pro rata first");
        require(site.unspentContribution(2) == 0.15 ether, "wrong pro rata second");
        require(site.unspentContribution(3) == 0.1 ether, "wrong pro rata third");
        success(site.attempt(1).requestId, document(JOB1));
        vm.warp(deadline(2));
        claim(ALICE, 1, 0.2 ether);
        claim(BOB, 2, 0.15 ether);
        claim(ALICE, 3, 0.1 ether);
        require(!cancelled(1) && !cancelled(2) && !cancelled(3), "built wishes cancelled");
        require(site.versionCount() == 1 && site.totalSpent() == 0.45 ether, "spent IMD refunded");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
        site.refund(1);
    }

    function testRefundOrderedFirstRemovesCreditAndWishFromLaterSend() public {
        contribute(ALICE, "old zebra", 0.4 ether, false);
        vm.warp(deadline(1));
        claim(ALICE, 1, 0.4 ether);
        intake.setPrice(OPEN, address(imd), MIN);
        require(!site.dispatch() && site.availableFunding(1) == 0, "reclaimed credit spent");
        contribute(BOB, "fresh otter", MIN, true);
        require(!has(intake.lastBody(), "old zebra") && cancelled(1), "reclaimed wish built");
        require(site.totalSpent() == MIN && site.totalRefunded() == 0.4 ether, "double use");
        account();
    }

    function testSendOrderedFirstSpendsMatureCreditExactlyOnce() public {
        contribute(ALICE, "old", 0.4 ether, false);
        vm.warp(deadline(1));
        intake.setPrice(OPEN, address(imd), MIN);
        require(site.availableFunding(1) == 0.4 ether && site.dispatch(), "mature credit not pooled");
        require(site.unspentContribution(1) == 0.3 ether, "wrong spend");
        claim(ALICE, 1, 0.3 ether);
        require(site.totalSpent() == MIN && site.totalRefunded() == 0.3 ether, "double use");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
        site.refund(1);
    }

    function testBatchSpreadOverManyDaysStillSendsAtFullPrice() public {
        for (uint256 i; i < 4; ++i) {
            contribute(i % 2 == 0 ? ALICE : BOB, "slow", MIN, false);
            vm.warp(block.timestamp + 3 days);
        }
        contribute(ALICE, "last", MIN, true);
        require(site.openPool() == 0 && site.totalSpent() == PRICE, "old credit did not pool");
        order(OPEN, PRICE);
    }

    function testWaitingPastDeadlineCannotBuyAFreeWish() public {
        contribute(ALICE, "waiter", MIN, false);
        vm.warp(deadline(1));
        contribute(BOB, "payer", PRICE, true);
        contains(intake.lastBody(), "waiter");
        require(site.unspentContribution(1) == 0, "waiter rode free");
        require(site.unspentContribution(2) == MIN, "payer surplus");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
        site.refund(1);
    }

    function testQueuedMatureCreditFundsNextBatchAfterStallClears() public {
        contribute(ALICE, "start", PRICE, true);
        contribute(BOB, "queued", PRICE, false);
        vm.warp(deadline(2) + 5 days);
        success(site.attempt(1).requestId, document(JOB1));
        site.proveJob(1, document(JOB1));
        require(site.attemptCount() == 2 && site.unspentContribution(2) == 0, "stalled batch not sent");
        order(CONTINUE, PRICE);
    }

    function testCancelledWishExcludedFromFirstSendAndRetryButArchived() public {
        contribute(ALICE, "cancelled zebra", MIN, false);
        vm.warp(deadline(1));
        claim(ALICE, 1, MIN);
        // Adding a fresh wish to the same partial tail must not resurrect the cancelled wish.
        contribute(BOB, "live otter", 0.7 ether, true);
        contains(intake.lastBody(), "live otter");
        require(!has(intake.lastBody(), "cancelled zebra"), "cancelled first send");
        archivedWish(1, 0, 1, "cancelled zebra");
        vm.warp(deadline(2));
        vm.prank(SPONSOR);
        site.retry(JOB1, PRICE);
        require(!has(intake.lastBody(), "cancelled zebra"), "cancelled retry");
        require(deadline(2) == block.timestamp, "retry reset eligibility");
        claim(BOB, 2, 0.2 ether);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.EmptyRound.selector, 1));
        site.retry(JOB1, PRICE);
    }

    function testUnknownAndOverdueProofHeadsCannotBlockWithdrawal() public {
        contribute(ALICE, "start", PRICE, true);
        contribute(BOB, "waiting", MIN, false);
        success(site.attempt(1).requestId, bytes("unprovable"));
        vm.warp(deadline(2));
        (Changeme.HeadMode mode,) = site.head();
        require(mode == Changeme.HeadMode.Unknown, "not overdue");
        claim(BOB, 2, MIN);
        require(site.attemptCount() == 1 && site.totalSponsored() == 0, "refund bought a job");
    }

    function testRefundDoesNotWaitForSuccessProofDeadline() public {
        contribute(ALICE, "start", PRICE, true);
        contribute(BOB, "waiting", MIN, false);
        vm.warp(deadline(2) - 1);
        success(site.attempt(1).requestId, document(JOB1));
        vm.warp(deadline(2));
        (Changeme.HeadMode mode,) = site.head();
        require(mode == Changeme.HeadMode.NeedsProof, "not proof-blocked");
        claim(BOB, 2, MIN);
    }

    function testFullySponsoredRecoveryAndRepeatedCandidatesDoNotConsumeOrResetCredit() public {
        contribute(ALICE, "start", PRICE, true);
        success(site.attempt(1).requestId, document(JOB1));
        contribute(BOB, "cancel this zebra", MIN, false);
        contribute(ALICE, "keep this otter", MIN, false);
        vm.warp(deadline(2));
        vm.prank(SPONSOR);
        uint256 first = site.retry(JOB1, PRICE);
        uint256 at = deadline(2);
        vm.warp(block.timestamp + 12 hours);
        vm.prank(SPONSOR);
        uint256 second = site.retry(JOB1, PRICE);
        require(deadline(2) == at && site.totalSponsored() == 2 * PRICE, "sponsor changed credit");
        claim(BOB, 2, MIN);
        vm.prank(SPONSOR);
        uint256 third = site.retry(JOB1, PRICE);
        require(!has(intake.lastBody(), "cancel this zebra"), "cancelled wish resent");
        contains(intake.lastBody(), "keep this otter");
        claim(ALICE, 3, MIN);
        success(site.attempt(second).requestId, document(JOB2));
        success(site.attempt(first).requestId, document(JOB3));
        success(site.attempt(third).requestId, document(JOB3));
        require(site.versionCount() == 2, "late candidates made versions");
        require(site.totalSupply() == 3 && site.totalRefunded() == 2 * MIN, "sponsorship minted or double refund");
        account();
    }

    function testFullBatchShortfallUsesMatureUnclaimedCreditFirst() public {
        intake.setPrice(OPEN, address(imd), 6 ether);
        for (uint256 i; i < 50; ++i) contribute(i % 2 == 0 ? ALICE : BOB, "batch", MIN, false);
        vm.warp(deadline(1));
        claim(ALICE, 1, MIN);
        uint256 before = imd.balanceOf(SPONSOR);
        vm.prank(SPONSOR);
        site.fundShortfall(1, 1.1 ether);
        require(site.totalSponsored() == 1.1 ether && imd.balanceOf(SPONSOR) == before - 1.1 ether, "wrong shortfall");
        require(site.openPool() == 0 && site.totalSupply() == 50, "credit left or sponsor minted");
        order(OPEN, 6 ether);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 2));
        site.refund(2);
    }

    function testFullBatchRefundHolesAreSkippedInMintOrder() public {
        intake.setPrice(OPEN, address(imd), 10 ether);
        contribute(ALICE, "old cancelled", MIN, false);
        vm.warp(deadline(1));
        claim(ALICE, 1, MIN);
        for (uint256 i; i < 49; ++i) contribute(BOB, "fresh", MIN, false);
        require(site.openRound() == 2 && site.round(1).wishCount == 50, "refunded slots reused");
        vm.prank(SPONSOR);
        site.fundShortfall(1, 5.1 ether);
        require(site.totalSponsored() == 5.1 ether && site.openPool() == 0, "hole was spent twice");
        require(!has(intake.lastBody(), "old cancelled"), "cancelled full-batch wish included");
        order(OPEN, 10 ether);
    }

    function testCancelledBacklogRetiresOneRoundPerCallWithoutIntake() public {
        intake.setPrice(OPEN, address(imd), 20 ether);
        for (uint256 i; i < 101; ++i) contribute(ALICE, "queue", MIN, false);
        vm.warp(deadline(101));
        for (uint256 id = 1; id <= 101; ++id) claim(ALICE, id, MIN);
        vm.etch(address(intake), type(UnavailablePrice).runtimeCode);
        for (uint256 r = 1; r <= 3; ++r) {
            require(site.nextRound() == r, "unbounded dequeue");
            require(!site.dispatch() && site.nextRound() == r + 1, "cancelled head stuck");
            require(site.round(r).state == Changeme.RoundState.Skipped, "cancelled round not archived");
        }
        require(site.openRound() == 4 && site.totalSupply() == 101, "tail or archive damaged");
    }

    function testDirectTransfersRemainOutsideCreditAndCannotBeSwept() public {
        contribute(ALICE, "credited", MIN, false);
        vm.prank(BOB);
        imd.transfer(address(site), 2 ether);
        vm.warp(deadline(1));
        vm.prank(ALICE);
        require(site.refund(1) == MIN, "direct transfer claimed");
        require(imd.balanceOf(address(site)) == 2 ether && site.openPool() == 0, "direct transfer allocated");
        require(site.totalRefunded() == MIN && site.totalContributed() == MIN, "donation in ledger");
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.NoCredit.selector, 1));
        site.refund(1);
        require(!site.dispatch(), "donation funded a job");
    }

    function testOutgoingTransferFailuresRollbackCreditCancellationAndTotals() public {
        contribute(ALICE, "claim", MIN, false);
        vm.warp(deadline(1));
        for (uint8 mode = 1; mode <= 5; ++mode) {
            imd.setTransferMode(mode);
            vm.prank(ALICE);
            (bool ok,) = address(site).call(abi.encodeCall(Changeme.refund, (1)));
            require(!ok && site.unspentContribution(1) == MIN, "failed refund consumed credit");
            require(site.totalRefunded() == 0 && !cancelled(1), "failed refund cancelled wish");
            account();
        }
        imd.setTransferMode(0);
        claim(ALICE, 1, MIN);
    }

    function testRefundReentrancyRejectedAndOnePaymentOnly() public {
        contribute(ALICE, "claim", MIN, false);
        vm.warp(deadline(1));
        imd.setTransferHook(address(site), abi.encodeCall(Changeme.refund, (1)));
        claim(ALICE, 1, MIN);
        require(!imd.hookSucceeded() && bytes4(imd.hookResult()) == Changeme.Reentrancy.selector, "reentrant refund");
        require(site.totalRefunded() == MIN, "double payment");
    }

    function has(bytes memory body, bytes memory fragment) internal pure returns (bool) {
        for (uint256 i; i + fragment.length <= body.length; ++i) {
            uint256 j;
            while (j < fragment.length && body[i + j] == fragment[j]) ++j;
            if (j == fragment.length) return true;
        }
        return false;
    }
}
