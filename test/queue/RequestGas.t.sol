// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IntakeDouble} from "../doubles/IntakeDouble.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

// Same request registration, validation, payment and logs with the observation-only reads and writes compiled out.
contract IntakeGasDouble is IntakeDouble {
    function _observeAllowance(address) internal pure override {}
    function _observeRequest(bytes32, bytes calldata, address, uint256) internal pure override {}
}

abstract contract RequestGasFixture is LifecycleFixture {
    event log_named_uint(string key, uint256 val);

    function prepare(bytes1 repeated, uint256 firstBatchWishes, uint256 laterWishes, uint256 quote) internal {
        queueWishes(repeated, firstBatchWishes, laterWishes, quote);
        bytes memory doc = document(JOB1);
        success(site.attempt(1).requestId, doc);
        site.proveJob(1, doc);
    }

    function queueWishes(bytes1 repeated, uint256 firstBatchWishes, uint256 laterWishes, uint256 quote) internal {
        super.setUp();
        vm.etch(address(intake), type(IntakeGasDouble).runtimeCode);
        intake.setPrice(CONTINUE, address(imd), quote);
        contribute(ALICE, "start", PRICE, true);
        string memory wish = maxLengthWish(repeated);
        for (uint256 i; i < firstBatchWishes; ++i) contribute(BOB, wish, MIN, false);
        for (uint256 i; i < laterWishes; ++i) contribute(BOB, "later wish", MIN, false);
    }

    function maxLengthWish(bytes1 repeated) internal pure returns (string memory) {
        bytes memory text = new bytes(140);
        text[0] = "a";
        for (uint256 i = 1; i < text.length; ++i) text[i] = repeated;
        return string(text);
    }

    function measure(uint256 expectedTail) internal {
        // Materialize no dynamic receipt/body data in the test before the measured entry point.
        vm.prank(SPONSOR);
        uint256 before = gasleft();
        site.fundShortfall(2, 1 ether);
        uint256 used = before - gasleft();
        emit log_named_uint("Full continuation via fundShortfall, gas", used);
        require(used < 13_000_000, "full request gas regression");
        require(site.nextRound() == 3 && site.openRound() == expectedTail, "dispatch changed tail");
        require(site.attempt(2).paid == 6 ether && intake.nonce() == 2, "not a real double request");
        require(intake.lastBody().length == 0, "observation storage entered gas measurement");
        account();
    }
}

contract MaxBodyRequestGasTest is RequestGasFixture {
    function setUp() public override {
        prepare('"', 50, 0, 6 ether);
    }

    function testMaxEscapedBodyRequestGas() public {
        measure(3);
    }
}

contract BacklogRequestGasTest is RequestGasFixture {
    function setUp() public override {
        prepare('"', 50, 501, 6 ether);
    }

    function testMaxEscapedBodyRequestGasWithBacklog() public {
        measure(13);
    }
}

contract ValidationRequestGasTest is RequestGasFixture {
    function setUp() public override {
        prepare(")", 50, 0, 6 ether);
    }

    function testMaxLengthLateAlphabetCheckRequestGas() public {
        measure(3);
    }
}

contract ContributionRequestGasTest is RequestGasFixture {
    function setUp() public override {
        prepare(")", 49, 0, 50 * MIN);
    }

    function testWorstMeasuredContributionAndRequestGas() public {
        string memory wish = maxLengthWish(")");
        vm.prank(BOB);
        uint256 before = gasleft();
        (uint256 tokenId, bool sent) = site.contribute(wish, MIN, 50 * MIN);
        uint256 used = before - gasleft();
        emit log_named_uint("Full continuation via contribute, gas", used);
        // Per-receipt credit allocation adds bounded storage work; still below the transaction cap.
        require(used < 13_000_000, "contribution and request gas regression");
        require(sent && tokenId == 51 && site.openRound() == 3 && site.nextRound() == 3, "last wish did not send");
        require(site.attempt(2).paid == 50 * MIN && intake.nonce() == 2, "request missing");
        account();
    }
}

contract ProofAndRequestGasTest is RequestGasFixture {
    function setUp() public override {
        queueWishes(")", 50, 0, 50 * MIN);
        success(site.attempt(1).requestId, largeProof());
    }

    function testLargeProofCanBeSeparatedFromFullDispatch() public {
        bytes memory doc = largeProof();
        uint256 before = gasleft();
        site.proveJobOnly(1, doc);
        uint256 proofGas = before - gasleft();
        emit log_named_uint("Maximum-size proof only, gas", proofGas);
        require(proofGas < 12_000_000 && intake.nonce() == 1 && site.nextRound() == 2, "proof-only path failed");
        same(site.attempt(1).jobId, JOB1);
        require(site.dispatch() && site.attempt(2).round == 2, "standalone dispatch failed");
        account();
    }

    function testMeasureLargeProofAndFullDispatchTogether() public {
        bytes memory doc = largeProof();
        uint256 before = gasleft();
        site.proveJob(1, doc);
        uint256 used = before - gasleft();
        emit log_named_uint("Maximum-size proof with full continuation, gas", used);
        require(intake.nonce() == 2 && site.attempt(2).round == 2, "combined path failed");
        account();
    }

    function largeProof() private pure returns (bytes memory) {
        bytes memory prefix = abi.encodePacked('{"jobId":"', JOB1, '","p":[');
        uint256 length = 16_384;
        bytes memory tail = new bytes(length - prefix.length - 2);
        for (uint256 i; i < tail.length; ++i) tail[i] = i % 2 == 0 ? bytes1("0") : bytes1(",");
        if (tail[tail.length - 1] == ",") tail[tail.length - 1] = " ";
        return bytes.concat(prefix, tail, "]}");
    }
}
