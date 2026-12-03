// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

/// @dev funding-r3: a batch is the wishes whose credit together reaches the live quote (or 50 wishes),
/// sealed in contribute() whether or not a build is running. No wish is built on another's payment.
contract FairBatchesTest is LifecycleFixture {
    // ------------------------------------------------------------------ helpers

    function finish(uint256 attemptId, string memory job) private {
        bytes memory doc = document(job);
        success(site.attempt(attemptId).requestId, doc);
        site.proveJob(attemptId, doc);
    }

    function wish(uint256 i) private pure returns (string memory) {
        return string(abi.encodePacked("wish ", bytes1(uint8(97 + i / 26)), bytes1(uint8(97 + i % 26))));
    }

    function payer(uint256 i) private pure returns (address) {
        return i % 2 == 0 ? ALICE : BOB;
    }

    /// Round `r` is sealed (a later round collects), Open and holds `count` wishes worth `credit`.
    function sealedRound(uint256 r, uint256 count, uint256 credit) private view {
        require(site.openRound() > r && site.round(r).state == Changeme.RoundState.Open, "round not sealed");
        require(site.round(r).wishCount == count && site.availableFunding(r) == credit, "sealed round content");
        uint256 sum;
        uint256 first = site.round(r).firstToken;
        for (uint256 t = first; t < first + count; ++t) {
            sum += site.unspentContribution(t);
        }
        require(sum == credit, "round credit is not the sum of its receipts");
    }

    function spent(uint256 r) private view {
        uint256 first = site.round(r).firstToken;
        for (uint256 t = first; t < first + site.round(r).wishCount; ++t) {
            require(site.unspentContribution(t) == 0, "a wish of the batch kept credit");
        }
    }

    function claim(address who, uint256 tokenId, uint256 amount) private {
        uint256 before = imd.balanceOf(who);
        vm.prank(who);
        require(site.refund(tokenId) == amount, "refund amount");
        require(imd.balanceOf(who) == before + amount, "refund recipient");
        account();
    }

    function startBuild() private {
        contribute(ALICE, "start", PRICE, true);
        require(site.activeAttempt() == 1 && site.openRound() == 2 && site.nextRound() == 2, "build not running");
    }

    function fiveWishes() private {
        for (uint256 i; i < 5; ++i) {
            contribute(payer(i), wish(i), MIN, false);
        }
        sealedRound(2, 5, PRICE);
    }

    // ------------------------------------------------------------------ the finding

    /// With a build running, 50 wishes of 0.1 at a 0.5 quote form ten sealed rounds of five, sent in
    /// turn, each consuming all five credits. Before the fix all 50 went out in one send paid by five.
    function testFiftyWishesBehindRunningBuildFormTenFullyPaidRounds() public {
        startBuild();
        for (uint256 i; i < 50; ++i) {
            contribute(payer(i), wish(i), MIN, false);
        }
        require(site.openRound() == 12 && site.nextRound() == 2, "not ten sealed rounds");
        for (uint256 r = 2; r <= 11; ++r) {
            sealedRound(r, 5, PRICE);
            archivedWish(r, 0, 2 + (r - 2) * 5, wish((r - 2) * 5));
        }
        require(site.round(12).wishCount == 0, "tail not empty");

        finish(1, JOB1);
        for (uint256 r = 2; r <= 11; ++r) {
            uint256 id = r; // attempt r sends round r
            require(site.activeAttempt() == id && site.attempt(id).round == r, "FIFO send order");
            require(site.nextRound() == r + 1 && intake.nonce() == id, "one send at a time");
            order(CONTINUE, PRICE);
            spent(r);
            contains(intake.lastBody(), bytes(wish((r - 2) * 5 + 4)));
            finish(id, r % 2 == 0 ? JOB2 : JOB3);
        }
        require(site.versionCount() == 11 && site.activeAttempt() == 0, "not all built");
        require(site.openPool() == 0 && site.totalSpent() == 11 * PRICE, "a wish was built unpaid");
        require(site.totalContributed() == site.totalSpent(), "credit left over");
        account();
    }

    function testFullPriceContributionSealsRoundOfOne() public {
        startBuild();
        contribute(BOB, "whole price", PRICE, false);
        sealedRound(2, 1, PRICE);
        require(site.openRound() == 3, "round of one not sealed");
        contribute(ALICE, "next batch", MIN, false);
        require(site.roundOf(3) == 3 && site.round(3).wishCount == 1, "joined a sealed round");
        finish(1, JOB1);
        require(site.attempt(2).round == 2 && site.unspentContribution(2) == 0, "round of one not sent");
        require(site.nextRound() == 3 && site.unspentContribution(3) == MIN, "later batch spent");
        order(CONTINUE, PRICE);
    }

    function testOnlyTheLastReceiptKeepsChange() public {
        contribute(ALICE, "first", 0.2 ether, false);
        contribute(BOB, "second", 0.15 ether, false);
        contribute(ALICE, "third", MIN, false);
        require(site.availableFunding(1) == 0.45 ether && site.openRound() == 1, "sealed early");
        contribute(BOB, "fourth", MIN, true);
        order(OPEN, PRICE);
        for (uint256 t = 1; t <= 3; ++t) {
            require(site.unspentContribution(t) == 0, "early wish kept credit");
        }
        require(site.unspentContribution(4) == 0.05 ether && site.openPool() == 0.05 ether, "wrong change");
        require(site.openRound() == 2 && site.nextRound() == 2, "queue after send");
        success(site.attempt(1).requestId, document(JOB1));
        vm.warp(block.timestamp + 1 days);
        claim(BOB, 4, 0.05 ether);
        (,, bool cancelled) = site.creditOf(4);
        require(!cancelled, "built wish cancelled by its change refund");
    }

    // ------------------------------------------------------------------ quote moves after sealing

    function testPriceUpAfterSealingShortfallPaysExactGap() public {
        startBuild();
        fiveWishes();
        intake.setPrice(CONTINUE, address(imd), 0.6 ether);
        finish(1, JOB1);
        require(site.attemptCount() == 1 && !site.dispatch(), "underfunded batch sent");
        require(site.nextRound() == 2 && site.round(2).state == Changeme.RoundState.Open, "batch retired early");

        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceAboveMax.selector, MIN, MIN - 1));
        site.fundShortfall(2, MIN - 1);
        uint256 balance = imd.balanceOf(SPONSOR);
        vm.prank(SPONSOR);
        site.fundShortfall(2, MIN);
        require(imd.balanceOf(SPONSOR) == balance - MIN && site.totalSponsored() == MIN, "not the exact gap");
        require(site.attempt(2).round == 2 && site.attempt(2).sponsor == SPONSOR, "sponsored send");
        order(CONTINUE, 0.6 ether);
        spent(2);
        require(site.totalSupply() == 6, "sponsor got a receipt");
    }

    function testPriceUpAfterSealingRetiresAfterLastReceiptsDay() public {
        startBuild();
        contribute(ALICE, "early", 0.3 ether, false);
        vm.warp(block.timestamp + 6 hours);
        contribute(BOB, "late", 0.2 ether, false); // seals round 2; its day ends 6 hours after ALICE's
        sealedRound(2, 2, PRICE);
        uint256 lastDay = block.timestamp + 1 days;
        intake.setPrice(CONTINUE, address(imd), 0.6 ether);
        finish(1, JOB1);

        vm.warp(lastDay - 1);
        require(!site.dispatch() && site.nextRound() == 2, "retired before the last receipt's day");
        require(site.round(2).state == Changeme.RoundState.Open, "state changed early");
        vm.warp(lastDay);
        require(!site.dispatch(), "retiring is not a send");
        require(site.round(2).state == Changeme.RoundState.Skipped && site.nextRound() == 3, "not retired");
        require(site.attemptCount() == 1 && site.totalSpent() == PRICE, "retire spent credit");
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ShortfallUnavailable.selector));
        site.fundShortfall(2, 1 ether);

        // Credit stays refundable and the queue moves on.
        claim(ALICE, 2, 0.3 ether);
        claim(BOB, 3, 0.2 ether);
        contribute(BOB, "next", 0.6 ether, true);
        require(site.attempt(2).round == 3, "queue still blocked");
        order(CONTINUE, 0.6 ether);
    }

    function testUnsealedRoundIsNeitherToppedUpNorRetired() public {
        contribute(ALICE, "lonely", MIN, false);
        vm.warp(block.timestamp + 3 days);
        require(!site.dispatch() && site.round(1).state == Changeme.RoundState.Open, "open round retired");
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.ShortfallUnavailable.selector));
        site.fundShortfall(1, 1 ether);
        contribute(BOB, "company", 0.4 ether, true);
        order(OPEN, PRICE);
        require(site.openPool() == 0, "batch not fully paid");
    }

    function testPriceDownSlightlyKeepsChangeOnLastReceipt() public {
        startBuild();
        fiveWishes();
        intake.setPrice(CONTINUE, address(imd), 0.45 ether);
        finish(1, JOB1);
        order(CONTINUE, 0.45 ether);
        for (uint256 t = 2; t <= 5; ++t) {
            require(site.unspentContribution(t) == 0, "early wish kept credit");
        }
        require(site.unspentContribution(6) == 0.05 ether, "last wish change");
    }

    function testPriceDownByMoreThanLastCreditIsSharedProRata() public {
        startBuild();
        fiveWishes();
        intake.setPrice(CONTINUE, address(imd), 0.25 ether);
        finish(1, JOB1);
        order(CONTINUE, 0.25 ether);
        for (uint256 t = 2; t <= 6; ++t) {
            require(site.unspentContribution(t) == 0.05 ether, "not pro rata");
        }
        require(site.openPool() == 0.25 ether, "pool after shared send");
    }

    function testProRataDustGoesToNewestCredit() public {
        startBuild();
        contribute(ALICE, "a", 0.3 ether, false);
        contribute(BOB, "b", 0.3 ether, false); // seals at 0.6
        intake.setPrice(CONTINUE, address(imd), 0.1 ether + 1);
        finish(1, JOB1);
        order(CONTINUE, 0.1 ether + 1);
        uint256 a = site.unspentContribution(2);
        uint256 b = site.unspentContribution(3);
        require(a + b == 0.5 ether - 1 && a > 0 && b > 0, "shared send lost or created wei");
        require(0.3 ether - a <= 0.3 ether - b && (0.3 ether - b) - (0.3 ether - a) <= 1, "unequal shares");
    }

    // ------------------------------------------------------------------ refunds and stalled heads

    function testPartialRefundInsideSealedRound() public {
        startBuild();
        fiveWishes();
        vm.warp(block.timestamp + 1 days);
        claim(BOB, 3, MIN); // wish 1 of round 2 leaves
        sealedRound(2, 5, 0.4 ether);
        (,, bool cancelled) = site.creditOf(3);
        require(cancelled, "refunded wish not cancelled");
        bytes memory doc = document(JOB1);
        success(site.attempt(1).requestId, doc);
        site.proveJobOnly(1, doc);

        vm.prank(SPONSOR);
        site.fundShortfall(2, MIN);
        order(CONTINUE, PRICE);
        spent(2);
        bytes memory body = intake.lastBody();
        contains(body, bytes(wish(0)));
        contains(body, bytes(wish(4)));
        require(site.totalSponsored() == MIN && site.totalRefunded() == MIN, "gap not exact");
    }

    function testPartialRefundThenRetireFreesQueue() public {
        startBuild();
        fiveWishes();
        contribute(ALICE, "behind", PRICE, false); // round 3, sealed
        vm.warp(block.timestamp + 1 days);
        claim(ALICE, 2, MIN);
        finish(1, JOB1); // proveJob's dispatch retires round 2 at once: its last day has passed
        require(site.round(2).state == Changeme.RoundState.Skipped, "underfunded round kept the queue");
        require(site.nextRound() == 3 && site.dispatch(), "next round not sent");
        require(site.attempt(2).round == 3 && site.unspentContribution(7) == 0, "round 3 not sent");
        for (uint256 t = 3; t <= 6; ++t) {
            claim(payer(t - 2), t, MIN);
        }
    }

    function test101WishesBehindPendingAndUnknownHead() public {
        startBuild();
        for (uint256 i; i < 101; ++i) {
            contribute(payer(i), wish(i % 100), MIN, false);
        }
        require(site.openRound() == 22 && site.nextRound() == 2, "pending: not 20 sealed rounds");
        for (uint256 r = 2; r <= 21; ++r) {
            sealedRound(r, 5, PRICE);
        }
        require(site.round(22).wishCount == 1, "pending tail");

        failure(site.attempt(1).requestId, 2); // the head is now Unknown
        (Changeme.HeadMode mode,) = site.head();
        require(mode == Changeme.HeadMode.Unknown, "head not unknown");
        for (uint256 i; i < 101; ++i) {
            contribute(payer(i), wish(i % 100), MIN, false);
        }
        require(site.openRound() == 42 && site.nextRound() == 2, "unknown: not 40 sealed rounds");
        for (uint256 r = 2; r <= 41; ++r) {
            sealedRound(r, 5, PRICE);
        }
        require(site.round(42).wishCount == 2 && site.totalSupply() == 203, "unknown tail");
        require(!site.dispatch() && intake.nonce() == 1, "sent with unknown head");

        vm.warp(block.timestamp + 1 days);
        vm.prank(SPONSOR);
        uint256 candidate = site.retry("", PRICE); // reopen round 1: no version exists yet
        require(site.recoveringRound() == 1 && site.nextRound() == 2, "candidate round");
        finish(candidate, JOB1);
        require(site.activeAttempt() == 3 && site.attempt(3).round == 2, "FIFO resumes after recovery");
        order(CONTINUE, PRICE);
        spent(2);
        require(site.availableFunding(3) == PRICE && site.nextRound() == 3, "later batch touched");
    }
}
