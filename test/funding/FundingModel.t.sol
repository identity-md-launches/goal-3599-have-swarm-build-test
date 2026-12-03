// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

/// @dev Independent per-payer conservation model: expected spends are assigned by the scenario,
/// not reconstructed from the contract's credit ledger. Every step checks every receipt and totals.
contract FundingModelTest is LifecycleFixture {
    struct Entry {
        address payer;
        uint256 amount;
        uint256 spent;
        uint256 refunded;
        uint256 at;
        bool cancelled;
    }

    Entry[] private entries;
    uint256 private sponsored;
    uint256 private donated;

    function actor(uint256 seed) private pure returns (address) {
        return seed % 3 == 0 ? ALICE : seed % 3 == 1 ? BOB : SPONSOR;
    }

    function random(bytes32 seed, uint256 i) private pure returns (uint256) {
        return uint256(keccak256(abi.encode(seed, i)));
    }

    function add(uint256 entropy) private returns (uint256 amount) {
        amount = MIN + entropy % (0.3 ether);
        address payer = actor(entropy >> 128);
        vm.prank(payer);
        (uint256 id, bool sent) = site.contribute("model wish", amount, type(uint256).max);
        require(!sent && id == entries.length + 1, "unexpected model admission");
        entries.push(Entry(payer, amount, 0, 0, block.timestamp + 1 days, false));
    }

    function checkModel() private view {
        uint256 paid;
        uint256 spent;
        uint256 refunded;
        uint256 remaining;
        for (uint256 i; i < entries.length; ++i) {
            Entry memory e = entries[i];
            uint256 credit = e.amount - e.spent - e.refunded;
            (uint256 actual, uint256 at, bool wasCancelled) = site.creditOf(i + 1);
            require(actual == credit && at == e.at && wasCancelled == e.cancelled, "per-receipt model");
            require(site.unspentContribution(i + 1) == credit, "credit views disagree");
            require(site.contributorOf(i + 1) == e.payer && site.receiptOf(i + 1).paid == e.amount, "archive model");
            paid += e.amount;
            spent += e.spent;
            refunded += e.refunded;
            remaining += credit;
        }
        require(site.totalSupply() == entries.length, "sponsorship or claim minted");
        require(site.totalContributed() == paid && site.totalSponsored() == sponsored, "paid totals");
        require(site.totalSpent() == spent + sponsored && site.totalRefunded() == refunded, "exit totals");
        require(site.openPool() == remaining, "sum of credits");
        require(paid + sponsored == spent + sponsored + refunded + remaining, "model conservation");
        require(imd.balanceOf(address(site)) == remaining + donated, "balance includes only credits and donations");
        require(imd.balanceOf(PAYEE) == spent + sponsored, "forwarded IMD");
        require(imd.allowance(address(site), address(intake)) == 0, "approval remained");
    }

    function unspent() private view returns (uint256 sum) {
        for (uint256 i; i < entries.length; ++i) sum += entries[i].amount - entries[i].spent - entries[i].refunded;
    }

    function donate(uint256 entropy) private {
        uint256 amount = entropy % (0.7 ether);
        vm.prank(ALICE);
        imd.transfer(address(site), amount);
        donated += amount;
    }

    function reclaim(uint256 i, bool unbuilt, uint256 entropy) private {
        Entry storage e = entries[i];
        uint256 id = i + 1;
        uint256 amount = e.amount - e.spent - e.refunded;
        if (amount == 0) {
            vm.prank(e.payer);
            (bool ok,) = address(site).call(abi.encodeCall(Changeme.refund, (id)));
            require(!ok, "repeated claim or forwarded payment returned");
            return;
        }
        address holder = site.ownerOf(id);
        address next = e.payer == ALICE ? BOB : ALICE;
        vm.prank(holder);
        site.transferFrom(holder, next, id);
        vm.prank(next);
        (bool stole,) = address(site).call(abi.encodeCall(Changeme.refund, (id)));
        require(!stole, "NFT buyer stole payer credit");
        if (entropy % 4 == 0) {
            imd.setTransferMode(uint8(1 + (entropy >> 64) % 5));
            vm.prank(e.payer);
            (bool ok,) = address(site).call(abi.encodeCall(Changeme.refund, (id)));
            require(!ok, "failed token transfer committed a claim");
            checkModel();
            imd.setTransferMode(0);
        }
        uint256 before = imd.balanceOf(e.payer);
        vm.prank(e.payer);
        require(site.refund(id) == amount, "claim amount");
        require(imd.balanceOf(e.payer) == before + amount, "wrong beneficiary");
        e.refunded += amount;
        e.cancelled = unbuilt;
        checkModel();
        vm.prank(e.payer);
        (bool twice,) = address(site).call(abi.encodeCall(Changeme.refund, (id)));
        require(!twice, "double refund");
    }

    function testFuzzMixedPayersPartialSpendsSponsorshipTransfersAndRefundRaces(bytes32 seed) public {
        intake.setPrice(OPEN, address(imd), 100 ether);
        uint256 oldCount = 1 + random(seed, 0) % 7;
        for (uint256 i; i < oldCount; ++i) add(random(seed, i + 1));
        vm.warp(block.timestamp + 1 days);
        // A random set of holes, in reverse order, before the first spend.
        for (uint256 i = oldCount; i != 0; --i) {
            if (random(seed, i + 20) % 2 == 0) reclaim(i - 1, true, random(seed, i + 30));
        }
        uint256 freshCount = 2 + random(seed, 40) % 7;
        for (uint256 i; i < freshCount; ++i) add(random(seed, i + 50));
        uint256 funds = unspent();
        require(site.availableFunding(1) == funds, "unreclaimed credit pools at any age");
        uint256 quote = 1 + random(seed, 60) % funds;
        intake.setPrice(OPEN, address(imd), quote);
        intake.setPrice(CONTINUE, address(imd), quote);
        require(site.dispatch(), "model send");
        // Receipt order; a surplus at least the newest receipt's credit is shared pro rata (funding-r3).
        uint256 left = quote;
        Entry memory newest = entries[entries.length - 1];
        bool share = funds - quote >= newest.amount - newest.refunded;
        for (uint256 i; i < entries.length && left != 0; ++i) {
            uint256 credit = entries[i].amount - entries[i].refunded;
            uint256 used = share ? credit * left / funds : left < credit ? left : credit;
            entries[i].spent = used;
            funds -= credit;
            left -= used;
        }
        require(left == 0, "model funding");
        donate(random(seed, 70));
        checkModel();
        bool built = random(seed, 71) % 2 == 0;
        if (built) success(site.attempt(1).requestId, document(JOB1));
        vm.warp(block.timestamp + 1 days);
        if (!built) {
            // Claims race successful candidates and repeated sponsored retries; credit never changes.
            uint256 count = 1 + random(seed, 72) % 3;
            for (uint256 i; i < count; ++i) {
                vm.prank(SPONSOR);
                site.retry(JOB1, quote);
                sponsored += quote;
                checkModel();
            }
        }
        uint256 offset = random(seed, 73) % entries.length;
        for (uint256 n; n < entries.length; ++n) {
            reclaim((offset + n) % entries.length, !built, random(seed, 80 + n));
        }
        if (!built) {
            uint256 winner = site.attemptCount();
            success(site.attempt(winner).requestId, document(JOB2));
            success(site.attempt(1).requestId, document(JOB1)); // abandoned anchor cannot win
            require(site.versionCount() == 1, "recovery race created two versions");
        }
        checkModel();
        require(site.openPool() == 0 && imd.balanceOf(address(site)) == donated, "unclaimed funds");
    }

    function testFuzzFullBatchShortfallRefundHolesAndQueueRollover(bytes32 seed) public {
        intake.setPrice(OPEN, address(imd), 100 ether);
        uint256 oldCount = 1 + random(seed, 0) % 49;
        for (uint256 i; i < oldCount; ++i) add(random(seed, i + 1));
        vm.warp(block.timestamp + 1 days);
        for (uint256 i; i < oldCount; ++i) {
            if (random(seed, i + 100) % 2 == 0) reclaim(i, true, random(seed, i + 200));
        }
        for (uint256 i = oldCount; i < 50; ++i) add(random(seed, i + 300));
        uint256 funds = unspent(); // only first-round entries exist so far
        uint256 later = 1 + random(seed, 400) % 51;
        for (uint256 i; i < later; ++i) add(random(seed, i + 500));
        require(site.nextRound() == 1 && site.openRound() == 2 + later / 50, "queue rollover");
        uint256 shortfall = 1 + random(seed, 600) % (0.7 ether);
        intake.setPrice(OPEN, address(imd), funds + shortfall);
        vm.prank(SPONSOR);
        site.fundShortfall(1, shortfall);
        sponsored = shortfall;
        for (uint256 i; i < 50; ++i) entries[i].spent = entries[i].amount - entries[i].refunded;
        require(site.nextRound() == 2, "shortfall dequeued more than one");
        donate(random(seed, 601));
        success(site.attempt(1).requestId, document(JOB1));
        checkModel();
        vm.warp(block.timestamp + 1 days);
        uint256 offset = random(seed, 602) % entries.length;
        for (uint256 n; n < entries.length; ++n) {
            uint256 i = (n + offset) % entries.length;
            reclaim(i, i >= 50, random(seed, n + 700));
        }
        // Archive counts never shrink and completely cancelled queued batches retire one at a time.
        require(site.round(1).wishCount == 50 && site.totalSupply() == 50 + later, "archive shrank");
        site.proveJobOnly(1, document(JOB1));
        while (site.nextRound() < site.openRound() || site.round(site.nextRound()).wishCount != 0) {
            uint256 head = site.nextRound();
            require(!site.dispatch() && site.nextRound() == head + 1, "unbounded cancelled dequeue");
        }
        checkModel();
        require(site.openPool() == 0, "rollover stranded credit");
    }
}
