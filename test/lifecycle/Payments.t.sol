// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IIntakeReceiver} from "../../src/protocol/IIntakeReceiver.sol";
import {LifecycleFixture} from "./Fixture.sol";

contract LifecyclePaymentsTest is LifecycleFixture {
    function testInstantOpenOnChainOne() public {
        require(block.chainid == 1, "wrong local chain");
        same(site.name(), "changeme");
        same(site.symbol(), "CHANGE");
        contribute(ALICE, "add a sky", PRICE, true);
        order(OPEN, PRICE);
        contains(intake.lastBody(), bytes('"ipfs":"made-by-chat"'));
        contains(intake.lastBody(), bytes("add a sky"));

        bytes32 request = site.attempt(1).requestId;
        (address payer, address target, bytes4 selector, bool complete) = intake.requests(request);
        require(payer == address(site) && target == address(site) && !complete, "request registration");
        require(selector == IIntakeReceiver.onResult.selector, "success selector");
        require(intake.failureSelectorOf(request) == IIntakeReceiver.onFailure.selector, "failure selector");
        require(site.activeAttempt() == 1 && site.attemptOfRequest(request) == 1, "request linkage");
        require(site.openRound() == 2 && site.openPool() == 0, "instant round did not seal");
    }

    function testMinimumAndExactThreshold() public {
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.AmountBelowMinimum.selector, MIN - 1, MIN));
        site.contribute("paint it blue", MIN - 1, PRICE);
        require(site.totalSupply() == 0 && imd.balanceOf(ALICE) == 100 ether, "rejected wish charged");

        for (uint256 i; i < 4; ++i) {
            contribute(ALICE, "paint it blue", MIN, false);
        }
        require(intake.nonce() == 0 && site.openPool() == 4 * MIN, "early dispatch");
        contribute(BOB, "add a cloud", MIN, true);
        order(OPEN, PRICE);
        require(site.round(1).wishCount == 5 && site.round(1).contributed == PRICE, "wrong batch");
        require(site.openPool() == 0 && intake.nonce() == 1, "exact threshold remainder");
        archivedWish(1, 0, 1, "paint it blue");
        archivedWish(1, 4, 5, "add a cloud");
    }

    function testLivePriceCapAndSurplusStaysWithOriginalContribution() public {
        contribute(ALICE, "first", 0.4 ether, false);
        intake.setPrice(OPEN, address(imd), 0.6 ether);
        contribute(BOB, "second", MIN, false);
        require(!site.dispatch(), "dispatch ignored increased quote");
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceAboveMax.selector, 0.6 ether, PRICE));
        site.contribute("too expensive", MIN, PRICE);
        require(site.totalSupply() == 2 && imd.balanceOf(BOB) == 99.9 ether, "price cap rollback");
        require(site.openPool() == PRICE && intake.nonce() == 0, "cap changed pool or request");

        intake.setPrice(OPEN, address(imd), 0.3 ether);
        require(site.dispatch(), "reduced quote did not dispatch");
        order(OPEN, 0.3 ether);
        require(site.openPool() == 0.2 ether, "surplus lost");

        intake.setPrice(CONTINUE, address(imd), 0.3 ether);
        contribute(ALICE, "next", MIN, false);
        success(site.attempt(1).requestId, document(JOB1));
        require(!site.dispatch(), "dispatched without head proof");
        site.proveJob(1, document(JOB1));
        require(site.activeAttempt() == 0 && site.openPool() == 0.3 ether, "old surplus funded next round");
        // funding-r3: the quote fell by more than the last wish's credit, so the send was shared pro rata (3/5).
        require(site.unspentContribution(1) == 0.16 ether && site.unspentContribution(2) == 0.04 ether, "wrong surplus attribution");
        require(site.unspentContribution(3) == MIN, "next wish was charged early");
        contribute(BOB, "another", 0.2 ether, true);
        order(CONTINUE, 0.3 ether);
        require(site.activeAttempt() == 2 && site.openPool() == 0.2 ether, "original surplus changed");
        same(site.attempt(2).parentJobId, JOB1);
    }

    function testOffChainOneDoesNotOrder() public {
        vm.chainId(31337);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(Changeme.PriceUnavailable.selector, OPEN));
        site.contribute("queue a wish", PRICE, PRICE);
        require(site.totalSupply() == 0 && site.openPool() == 0, "wrong-chain payment accepted");
        require(!site.dispatch() && intake.nonce() == 0, "ordered outside chain one");
        vm.chainId(1);
        contribute(ALICE, "queue a wish", PRICE, true);
        order(OPEN, PRICE);
    }

    function testFuzzAccountingAndReceiptUniqueness(bytes32 entropy) public {
        uint256 total;
        uint256 spent;
        uint256 pendingRound = 1;
        uint256 roundFunds;
        string memory parent = JOB1;
        for (uint256 i; i < 12; ++i) {
            uint256 random = uint256(keccak256(abi.encode(entropy, i)));
            uint256 amount = MIN + random % (0.6 ether);
            uint256 quote = MIN + (random >> 128) % (1 ether);
            bytes32 action = spent == 0 ? OPEN : CONTINUE;
            intake.setPrice(action, address(imd), quote);

            address payer = i % 2 == 0 ? ALICE : BOB;
            total += amount;
            roundFunds += amount;
            bool sent = roundFunds >= quote;
            contribute(payer, "keep changing", amount, sent);
            require(site.totalSupply() == i + 1 && site.roundOf(i + 1) == pendingRound, "receipt sequence");
            if (sent) {
                spent += quote;
                order(action, quote);
                uint256 attemptId = site.activeAttempt();
                require(attemptId == pendingRound, "skipped attempt");
                if (action == CONTINUE) same(site.attempt(attemptId).parentJobId, parent);
                parent = attemptId % 2 == 0 ? JOB2 : JOB1;
                bytes memory doc = document(parent);
                success(site.attempt(attemptId).requestId, doc);
                site.proveJob(attemptId, doc);
                ++pendingRound;
                roundFunds = 0;
            }

            require(site.totalContributed() == total && site.totalSpent() == spent, "model totals");
            require(site.openPool() == total - spent && site.totalSponsored() == 0, "model funding");
            require(intake.nonce() == pendingRound - 1, "model order count");
        }

        for (uint256 token = 1; token <= 12; ++token) {
            require(site.ownerOf(token) == (token % 2 == 1 ? ALICE : BOB), "receipt overwritten");
        }
        require(site.balanceOf(ALICE) == 6 && site.balanceOf(BOB) == 6, "extra or missing receipts");
    }
}
