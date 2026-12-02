// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IntakeBinding} from "../../src/protocol/IntakeBinding.sol";
import {IntakeDouble} from "../doubles/IntakeDouble.sol";
import {LifecycleFixture} from "./Fixture.sol";

contract LifecycleArchiveTest is LifecycleFixture {
    function testTwoVersionsKeepTheirWishesAndThirdUsesNewestJob() public {
        bytes32 first = publishFirst();
        contribute(BOB, "add rain", MIN, false);
        contribute(ALICE, "add wind", PRICE - MIN, true);
        order(CONTINUE, PRICE);
        contains(intake.lastBody(), abi.encodePacked('"parentJobId":"', JOB1, '"'));
        contains(intake.lastBody(), bytes('"ipfs":true'));
        contains(intake.lastBody(), bytes("add rain"));
        contains(intake.lastBody(), bytes("add wind"));

        bytes32 second = site.attempt(2).requestId;
        require(second != first && site.attemptOfRequest(second) == 2, "request IDs collided");
        contribute(BOB, "add snow", PRICE, false);
        success(second, document(JOB2));
        bytes memory wrongDoc = document(JOB1);
        vm.expectRevert(
            abi.encodeWithSelector(Changeme.ResultHashMismatch.selector, keccak256(document(JOB2)), keccak256(wrongDoc))
        );
        site.proveJob(2, wrongDoc);
        require(site.activeAttempt() == 0 && intake.nonce() == 2, "wrong proof dispatched");

        vm.prank(BOB);
        site.proveJob(2, document(JOB2));
        require(site.activeAttempt() == 3 && site.versionCount() == 2, "queued third order");
        contains(intake.lastBody(), abi.encodePacked('"parentJobId":"', JOB2, '"'));
        same(site.attempt(3).parentJobId, JOB2);

        vm.prank(ALICE);
        site.transferFrom(ALICE, BOB, 1);
        require(site.ownerOf(1) == BOB && site.contributorOf(1) == ALICE, "lost original attribution");
        version(1, 1, 1, first, JOB1);
        version(2, 2, 2, second, JOB2);
        require(site.round(1).wishCount == 1 && site.round(2).wishCount == 2, "archive counts");
        archivedWish(1, 0, 1, "add a sky");
        archivedWish(2, 0, 2, "add rain");
        archivedWish(2, 1, 3, "add wind");
    }

    function testCallbackCallerRequestMatchingAndDuplicates() public {
        require(intake.callbackGas() == 200_000, "wrong callback stipend");
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 request = site.attempt(1).requestId;
        bytes32 unknown = keccak256("a different request");
        bytes32 hash = keccak256(document(JOB1));
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        site.onResult(request, hash, URI);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        site.onFailure(request, 2, hash, 0, 0, "");
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(Changeme.UnknownRequest.selector, unknown));
        site.onResult(unknown, hash, URI);
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(Changeme.UnknownRequest.selector, unknown));
        site.onFailure(unknown, 2, hash, 0, 0, "");
        require(site.activeAttempt() == 1 && site.versionCount() == 0, "unauthorized settlement");

        success(request, document(JOB1));
        require(site.activeAttempt() == 0 && site.versionCount() == 1, "valid result did not settle");
        vm.prank(WRITER);
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.AlreadyCompleted.selector, request));
        intake.complete(request, 0, hash, URI, abi.encode(request, hash, URI));

        // Bypass the fixture's replay guard to exercise the receiver's own stale callback handling.
        vm.prank(address(intake));
        site.onResult{gas: 200_000}(request, unknown, URI);
        vm.prank(address(intake));
        site.onFailure{gas: 200_000}(request, 2, unknown, 0, 0, "");
        require(site.versionCount() == 1 && site.attempt(1).resultHash == hash, "replay changed result");
        require(site.attempt(1).status == Changeme.AttemptStatus.Succeeded, "replay changed outcome");
    }
}
