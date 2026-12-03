// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

contract QueueCapacityTest is LifecycleFixture {
    function testPendingAdmits51And101ThenDispatchesInOrder() public {
        contribute(ALICE, "start", PRICE, true);
        uint256 quote = 50 * MIN; // only the 50-wish cap seals these batches
        intake.setPrice(CONTINUE, address(imd), quote);
        for (uint256 i = 1; i <= 101; ++i) {
            contribute(i % 2 == 0 ? ALICE : BOB, wish(i), MIN, false);
            if (i == 51 || i == 101) {
                require(site.nextRound() == 2 && site.openRound() == 2 + i / 50, "wrong queue after rollover");
                require(site.totalSupply() == i + 1, "admission lost a receipt");
            }
        }
        require(intake.nonce() == 1, "concurrent canonical build");
        for (uint256 r = 2; r <= 4; ++r) {
            uint256 count = r == 4 ? 1 : 50;
            (uint256[] memory ids, string[] memory wishes) = site.roundWishes(r);
            require(ids.length == count && wishes.length == count, "wrong archived count");
            for (uint256 j; j < count; ++j) {
                uint256 i = (r - 2) * 50 + j + 1;
                uint256 id = ids[j];
                require(id == i + 1 && site.roundOf(id) == r, "receipt range overwritten");
                require(site.contributorOf(id) == (i % 2 == 0 ? ALICE : BOB), "receipt payer overwritten");
                same(wishes[j], wish(i));
            }
        }

        finish(1, JOB1);
        for (uint256 r = 2; r <= 3; ++r) {
            require(site.activeAttempt() == r && site.attempt(r).round == r, "FIFO dispatch violated");
            require(site.nextRound() == r + 1 && intake.nonce() == r, "sent more than once");
            order(CONTINUE, quote);
            contains(intake.lastBody(), bytes(wish((r - 2) * 50 + 1)));
            finish(r, r % 2 == 0 ? JOB2 : JOB3);
        }
        // The unsealed one-wish tail waits for more credit; sealed batches paid every wish in full.
        require(site.versionCount() == 3 && site.activeAttempt() == 0, "wrong final canonical state");
        require(site.openRound() == 4 && site.nextRound() == 4 && site.totalSupply() == 102, "wrong tail");
        require(site.unspentContribution(2) == 0 && site.unspentContribution(51) == 0, "wrong FIFO spend");
        require(site.unspentContribution(52) == 0 && site.unspentContribution(101) == 0, "wrong second FIFO spend");
        require(site.openPool() == MIN && site.unspentContribution(102) == MIN, "tail credit changed");
    }

    function testSaturatedNeedsProofAndUnknownRecoverAndSkipInOrder() public {
        contribute(ALICE, "start", PRICE, true);
        success(site.attempt(1).requestId, document(JOB1));
        uint256 quote = 50 * MIN; // only the 50-wish cap seals these batches
        intake.setPrice(CONTINUE, address(imd), quote);
        for (uint256 i; i < 101; ++i) contribute(ALICE, "needs proof", MIN, false);
        require(site.openRound() == 4 && site.nextRound() == 2 && !site.dispatch(), "needs proof stopped admission");
        vm.warp(block.timestamp + site.RECOVERY_DELAY());
        for (uint256 i; i < 50; ++i) contribute(BOB, "unknown head", MIN, false);
        require(site.openRound() == 5 && site.nextRound() == 2 && !site.dispatch(), "unknown stopped admission");

        vm.prank(SPONSOR);
        uint256 candidate = site.retry(JOB1, quote);
        require(site.recoveringRound() == 2 && site.nextRound() == 3, "recovery bypassed head");
        vm.warp(block.timestamp + site.RECOVERY_DELAY());
        site.skip();
        require(site.round(2).state == Changeme.RoundState.Skipped && site.nextRound() == 3, "skip consumed next batch");
        success(site.attempt(candidate).requestId, document(JOB2));
        require(site.versionCount() == 1, "skipped candidate became canonical");
        require(site.unspentContribution(2) == MIN && site.unspentContribution(51) == MIN, "skip lost principal");

        vm.prank(SPONSOR);
        uint256 next = site.retry(JOB2, quote);
        require(site.attempt(next).round == 3 && site.nextRound() == 4, "retry bypassed head");
        finish(next, JOB3);
        require(site.attempt(next + 1).round == 4 && site.activeAttempt() == next + 1, "proof did not resume FIFO");
        require(site.openRound() == 5 && site.round(5).wishCount == 1, "tail wish lost");
        archivedWish(2, 49, 51, "needs proof");
        archivedWish(4, 49, 151, "unknown head");
        archivedWish(5, 0, 152, "unknown head");
        account();
    }

    function testOnlyOldestFullBatchCanReceiveExactShortfall() public {
        uint256 quote = 5.25 ether;
        intake.setPrice(OPEN, address(imd), quote);
        for (uint256 i; i < 50; ++i) contribute(ALICE, "old batch", MIN, false);
        contribute(BOB, "new batch", quote, false);
        require(!site.dispatch(), "new batch leapfrogged or funded old batch");
        // BOB's full-quote wish seals round 2 on its own (funding-r3).
        require(site.openPool() > quote && site.nextRound() == 1 && site.openRound() == 3, "wrong initial queue");

        vm.expectRevert(abi.encodeWithSelector(Changeme.ShortfallUnavailable.selector));
        site.fundShortfall(2, quote);
        intake.setPrice(OPEN, address(imd), quote + MIN);
        uint256 balance = imd.balanceOf(SPONSOR);
        vm.prank(SPONSOR);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceAboveMax.selector, 0.35 ether, 0.25 ether));
        site.fundShortfall(1, 0.25 ether);
        require(imd.balanceOf(SPONSOR) == balance && site.nextRound() == 1 && intake.nonce() == 0, "cap rollback");

        vm.prank(SPONSOR);
        site.fundShortfall(1, PRICE);
        require(site.totalSponsored() == 0.35 ether && imd.balanceOf(SPONSOR) == balance - 0.35 ether, "wrong shortfall");
        require(site.totalSupply() == 51 && site.attempt(1).sponsor == SPONSOR, "wrong sponsorship or extra receipt");
        require(site.openPool() == quote && site.unspentContribution(51) == quote, "later principal used");
        require(site.unspentContribution(1) == 0 && site.unspentContribution(50) == 0, "old principal left");
        order(OPEN, quote + MIN);

        finish(1, JOB1);
        require(site.activeAttempt() == 2 && site.attempt(2).round == 2, "second batch did not send");
        order(CONTINUE, PRICE);
        vm.prank(BOB);
        site.transferFrom(BOB, ALICE, 51);
        require(site.ownerOf(51) == ALICE && site.contributorOf(51) == BOB, "original payer lost on transfer");
        require(site.unspentContribution(51) == quote - PRICE, "transferred receipt lost principal");
        account();
    }

    function testMaximumEscapedContinuationBodyWithinCap() public {
        contribute(ALICE, "start", PRICE, true);
        bytes memory text = new bytes(140);
        text[0] = "a";
        for (uint256 i = 1; i < text.length; ++i) text[i] = '"';
        intake.setPrice(CONTINUE, address(imd), 50 * MIN); // one batch of 50 wishes
        for (uint256 i; i < 50; ++i) contribute(BOB, string(text), MIN, false);
        finish(1, JOB1);
        bytes memory body = intake.lastBody();
        require(body.length <= 16_384, "Intake body cap");
        require(site.attempt(2).round == 2 && site.round(2).wishCount == 50, "maximum batch not sent");
        contains(body, bytes('a\\"\\"'));
        order(CONTINUE, 50 * MIN);
        emit log_named_uint("Maximum continuation body bytes", body.length);
    }

    event log_named_uint(string key, uint256 val);

    function finish(uint256 attemptId, string memory job) private {
        bytes memory doc = document(job);
        success(site.attempt(attemptId).requestId, doc);
        site.proveJob(attemptId, doc);
    }

    function wish(uint256 i) private pure returns (string memory) {
        return string(abi.encodePacked("wish ", bytes1(uint8(97 + i / 26)), bytes1(uint8(97 + i % 26))));
    }
}
