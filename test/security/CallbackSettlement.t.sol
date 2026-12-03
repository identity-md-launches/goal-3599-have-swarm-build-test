// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IIntake} from "../../src/protocol/IIntake.sol";
import {IIntakeReceiver} from "../../src/protocol/IIntakeReceiver.sol";
import {IntakeBinding} from "../../src/protocol/IntakeBinding.sol";
import {IntakeDouble} from "../doubles/IntakeDouble.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";

interface SettlementVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function snapshotState() external returns (uint256);
    function revertToState(uint256) external returns (bool);
    function cool(address) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
}

/// @notice intake-2, liveness-6, intake-3, intake-4: request-bound, bounded callback settlement.
/// @dev Offline only. Every completion goes through IntakeDouble.complete with the writer's own args,
/// exactly as a (possibly dishonest) Intake writer would deliver them.
contract CallbackSettlementTest is LifecycleFixture {
    SettlementVm internal constant hevm = SettlementVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address internal constant OUTSIDER = address(0x0DD);
    uint256 internal constant STIPEND = 200_000;

    event log_named_uint(string key, uint256 val);

    // ------------------------------------------------------------------ helpers

    /// @dev An unrelated payer's request whose callback points at changeme with `selector`.
    function outsiderRequest(bytes4 selector, bytes4 failureHook) internal returns (bytes32 x) {
        imd.mint(OUTSIDER, PRICE);
        vm.prank(OUTSIDER);
        imd.approve(address(intake), PRICE);
        vm.prank(OUTSIDER);
        x = intake.requestWithFailure(
            OPEN, bytes("{}"), IIntake.Callback(address(site), selector), failureHook, address(imd), PRICE
        );
    }

    function writerComplete(bytes32 id, uint8 status, bytes32 hash, string memory uri, bytes memory args)
        internal
        returns (bool delivered)
    {
        vm.prank(WRITER);
        intake.complete(id, status, hash, uri, args);
        delivered = intake.lastDelivered();
    }

    function completedAtIntake(bytes32 id) internal view returns (bool done) {
        (,,, done) = intake.requests(id);
    }

    function pending(uint256 attemptId) internal view returns (bool) {
        return site.activeAttempt() == attemptId && site.attempt(attemptId).status == Changeme.AttemptStatus.Pending;
    }

    function longUri(uint256 n) internal pure returns (string memory) {
        bytes memory b = new bytes(n);
        for (uint256 i; i < n; ++i) {
            b[i] = bytes1(uint8(97 + (i % 26)));
        }
        return string(b);
    }

    // ------------------------------------------------------------------ intake-2: X-for-R

    function testOutsiderSuccessCannotSettlePendingRequest() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        bytes32 x = outsiderRequest(IIntakeReceiver.onResult.selector, bytes4(0));
        bytes32 forged = keccak256("forged result");

        // Before the fix this delivered and created version 1 from X's completion.
        require(!writerComplete(x, 0, forged, URI, abi.encode(r, forged, URI)), "X-for-R delivered");
        require(completedAtIntake(x) && !completedAtIntake(r), "only X completed");
        require(pending(1) && site.versionCount() == 0, "R settled before it completed");

        // The genuine completion of R still settles.
        success(r, document(JOB1));
        require(site.versionCount() == 1 && site.attempt(1).resultHash == keccak256(document(JOB1)), "genuine");
        site.proveJob(1, document(JOB1));
        version(1, 1, 1, r, JOB1);
    }

    function testOutsiderFailurePathCannotFailPendingRequest() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        bytes memory failArgs = abi.encode(r, uint8(2), bytes32("forged"), uint16(0), uint16(0), bytes(""));
        // Outsider chooses changeme's onFailure as its *success* selector: Intake checks no args then.
        bytes32 x1 = outsiderRequest(IIntakeReceiver.onFailure.selector, bytes4(0));
        require(!writerComplete(x1, 0, bytes32(0), "", failArgs), "success-selector X-for-R delivered");
        // Outsider failure hook: Intake binds args to X, so changeme sees an unknown ID.
        bytes32 x2 = outsiderRequest(IIntakeReceiver.onResult.selector, IIntakeReceiver.onFailure.selector);
        bytes memory x2Args = abi.encode(x2, uint8(2), bytes32("forged"), uint16(0), uint16(0), bytes(""));
        require(!writerComplete(x2, 2, bytes32(0), "", x2Args), "unknown failure delivered");
        require(pending(1), "R failed by an outsider completion");
        failure(r, 2);
        require(site.attempt(1).status == Changeme.AttemptStatus.Failed, "genuine failure");
    }

    function testDirectIntakeSenderCallsNeedIntakeCompletion() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.RequestNotCompleted.selector, r));
        site.onResult(r, bytes32(uint256(1)), URI);
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.RequestNotCompleted.selector, r));
        site.onFailure(r, 2, bytes32(0), 0, 0, "");
        // Caller check still comes first.
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        site.onResult(r, bytes32(uint256(1)), URI);
        require(pending(1), "settled without completion");
    }

    function testIntakeRecordMustNameThisContractAndSelector() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        // Mark R completed in the double, then corrupt one recorded field at a time.
        // Request layout: slot0 payer, slot1 target(20) | selector(4) | completed(1).
        bytes32 base = keccak256(abi.encode(r, uint256(5))); // `requests` mapping slot in IntakeDouble
        (address payer, address target, bytes4 sel,) = intake.requests(r);
        require(payer == address(site) && target == address(site), "layout probe");
        require(sel == IIntakeReceiver.onResult.selector, "selector probe");
        bytes32 ok = bytes32(uint256(uint160(address(site))) | (uint256(uint32(sel)) << 160) | (uint256(1) << 192));
        _store(address(intake), bytes32(uint256(base) + 1), ok);
        require(completedAtIntake(r), "slot math");

        _store(address(intake), base, bytes32(uint256(uint160(OUTSIDER))));
        _expectNotCompleted(r);
        _store(address(intake), base, bytes32(uint256(uint160(address(site)))));

        _store(address(intake), bytes32(uint256(base) + 1), bytes32(uint256(uint160(OUTSIDER)) | (uint256(uint32(sel)) << 160) | (uint256(1) << 192)));
        _expectNotCompleted(r);

        _store(address(intake), bytes32(uint256(base) + 1), bytes32(uint256(uint160(address(site))) | (uint256(uint32(IIntakeReceiver.onFailure.selector)) << 160) | (uint256(1) << 192)));
        _expectNotCompleted(r);

        _store(address(intake), bytes32(uint256(base) + 1), ok);
        vm.prank(address(intake));
        site.onResult(r, keccak256("ok"), URI);
        require(site.versionCount() == 1, "valid record settles");
    }

    function _expectNotCompleted(bytes32 r) private {
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.RequestNotCompleted.selector, r));
        site.onResult(r, keccak256("x"), URI);
    }

    function _store(address target, bytes32 slot, bytes32 value) private {
        (bool ok,) = address(vm).call(abi.encodeWithSignature("store(address,bytes32,bytes32)", target, slot, value));
        require(ok, "store");
    }

    // ------------------------------------------------------------------ unknown, replayed, stale

    function testUnknownReplayedAndStaleIds() public {
        bytes32 r1 = publishFirst();
        bytes32 h1 = site.attempt(1).resultHash;
        contribute(BOB, "add rain", PRICE, true);
        bytes32 r2 = site.attempt(2).requestId;

        // Unknown: an outsider's own ID is not ours.
        bytes32 x = outsiderRequest(IIntakeReceiver.onResult.selector, bytes4(0));
        require(!writerComplete(x, 0, h1, URI, abi.encode(x, h1, URI)), "unknown delivered");
        vm.prank(address(intake));
        vm.expectRevert(abi.encodeWithSelector(Changeme.UnknownRequest.selector, x));
        site.onResult(x, h1, URI);

        // Replay through Intake is refused by Intake itself.
        vm.prank(WRITER);
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.AlreadyCompleted.selector, r1));
        intake.complete(r1, 0, h1, URI, abi.encode(r1, h1, URI));

        // Replay of settled R1 smuggled through another completion: stale, no change.
        bytes32 y = outsiderRequest(IIntakeReceiver.onResult.selector, bytes4(0));
        bytes32 evil = keccak256("stale replacement");
        require(writerComplete(y, 0, evil, URI, abi.encode(r1, evil, URI)), "stale path delivered");
        require(site.attempt(1).resultHash == h1 && site.versionCount() == 1, "stale replaced version 1");
        require(pending(2), "stale touched active attempt");

        success(r2, document(JOB2));
        site.proveJob(2, document(JOB2));
        version(1, 1, 1, r1, JOB1);
        version(2, 2, 2, r2, JOB2);
    }

    function testLateReportOfAbandonedAttemptIsStale() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r1 = site.attempt(1).requestId;
        vm.warp(block.timestamp + 1 days);
        vm.prank(SPONSOR);
        site.retry("", type(uint256).max);
        bytes32 r2 = site.attempt(2).requestId;
        require(site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "abandoned");

        bytes32 late = keccak256(document(JOB1));
        require(writerComplete(r1, 0, late, URI, abi.encode(r1, late, URI)), "late delivered");
        require(site.versionCount() == 0 && site.recoveringRound() == 1, "late report replaced current state");
        require(site.attempt(2).status == Changeme.AttemptStatus.Pending, "candidate settled");
        require(site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "late report revived attempt");

        success(r2, document(JOB2));
        site.proveJob(2, document(JOB2));
        version(1, 1, 2, r2, JOB2);
    }

    // ------------------------------------------------------------------ undelivered and stipends

    function testCompletedButUndeliveredKeepsOneDayRecovery() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        bytes32 h = keccak256(document(JOB1));
        // Writer completes R but delivers args naming an unknown ID: completed, never delivered.
        require(!writerComplete(r, 0, h, URI, abi.encode(keccak256("junk"), h, URI)), "junk delivered");
        require(completedAtIntake(r) && pending(1), "undelivered state");
        _recoverAfterOneDay(r);
    }

    function testReducedStipendIsUndeliveredAndRecoverable() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        intake.setCallbackGas(30_000); // intake-3: a reduced stipend
        bytes32 h = keccak256(document(JOB1));
        require(!writerComplete(r, 0, h, URI, abi.encode(r, h, URI)), "reduced stipend delivered");
        require(completedAtIntake(r) && pending(1), "undelivered state");
        intake.setCallbackGas(uint64(STIPEND));
        _recoverAfterOneDay(r);
    }

    function testSuppressedStipendIsUndeliveredAndRecoverable() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        intake.setCallbackGas(0); // intake-4: no stipend at all
        bytes memory args = abi.encode(r, uint8(2), bytes32("failed"), uint16(0), uint16(0), bytes(""));
        require(!writerComplete(r, 2, bytes32(0), "", args), "suppressed stipend delivered");
        require(completedAtIntake(r) && pending(1), "undelivered state");
        intake.setCallbackGas(uint64(STIPEND));
        _recoverAfterOneDay(r);
    }

    function _recoverAfterOneDay(bytes32 r) private {
        uint256 readyAt = uint256(site.attempt(1).sentAt) + 1 days;
        vm.expectRevert(abi.encodeWithSelector(Changeme.NotRecoverableYet.selector, 1, readyAt));
        site.skip();
        vm.warp(readyAt);
        vm.prank(SPONSOR);
        site.retry("", type(uint256).max);
        require(site.recoveringRound() == 1 && site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "retried");
        success(site.attempt(2).requestId, document(JOB2));
        require(site.versionCount() == 1 && site.round(1).version == 1, "recovered round built");
        require(completedAtIntake(r), "first request stays completed");
        account();
    }

    // ------------------------------------------------------------------ residual writer trust

    /// @dev Documented residual: the request binding stops cross-request substitution of a
    /// *pending* request, not a dishonest writer. These succeed by design (docs/security/CALLBACKS.md).
    function testResidualWriterTrust() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        // (1) Once R is completed but undelivered, another completion may carry R's settlement.
        bytes32 h = keccak256(document(JOB1));
        require(!writerComplete(r, 0, h, URI, bytes("")), "empty args delivered");
        bytes32 x = outsiderRequest(IIntakeReceiver.onResult.selector, bytes4(0));
        require(writerComplete(x, 0, h, URI, abi.encode(r, h, URI)), "residual path");
        require(site.versionCount() == 1 && site.attempt(1).resultHash == h, "settled via X after completion");
        // (2) The writer alone chooses the result hash; changeme cannot check it at callback time.
        vm.prank(BOB); // direct call: the fixture ledger check does not model the outsider's payment
        (, bool sent) = site.contribute("add rain", PRICE, type(uint256).max);
        require(!sent, "head needs proof first");
        site.proveJob(1, document(JOB1));
        bytes32 r2 = site.attempt(2).requestId;
        bytes32 wrong = keccak256("writer-chosen document");
        require(writerComplete(r2, 0, wrong, URI, abi.encode(r2, wrong, URI)), "writer hash");
        require(site.attempt(2).resultHash == wrong, "result hash is writer-trusted");
        // A wrong hash is only unprovable: the head falls back to recovery after one day.
        (Changeme.HeadMode mode,) = site.head();
        require(mode == Changeme.HeadMode.NeedsProof, "needs proof");
        vm.warp(block.timestamp + 1 days);
        (mode,) = site.head();
        require(mode == Changeme.HeadMode.Unknown, "falls back to recovery");
    }

    // ------------------------------------------------------------------ liveness-6: URI cap

    function testOversizedUriSettlesWithCappedEvent() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        string memory uri = longUri(65_536);
        bytes32 h = keccak256(document(JOB1));
        hevm.recordLogs();
        require(writerComplete(r, 0, h, uri, abi.encode(r, h, uri)), "oversized URI rejected");
        require(site.versionCount() == 1, "not settled");
        SettlementVm.Log[] memory logs = hevm.getRecordedLogs();
        bytes32 built = keccak256("RoundBuilt(uint256,uint256,uint256,bytes32,bytes32,string,uint256)");
        bytes32 completed = keccak256("Completed(bytes32,uint8,bytes32,string,bool)");
        bool sawBuilt;
        bool sawCompleted;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(site) && logs[i].topics[0] == built) {
                (bytes32 q, bytes32 hh, string memory prefix, uint256 len) =
                    abi.decode(logs[i].data, (bytes32, bytes32, string, uint256));
                require(q == r && hh == h && len == 65_536, "length");
                require(bytes(prefix).length == site.MAX_CALLBACK_URI_BYTES(), "prefix length");
                require(keccak256(bytes(prefix)) == keccak256(bytes(longUri(256))), "prefix bytes");
                sawBuilt = true;
            }
            if (logs[i].emitter == address(intake) && logs[i].topics[0] == completed && logs[i].topics[1] == r) {
                (,, string memory full, bool delivered) = abi.decode(logs[i].data, (uint8, bytes32, string, bool));
                require(keccak256(bytes(full)) == keccak256(bytes(uri)) && delivered, "full URI at Intake");
                sawCompleted = true;
            }
        }
        require(sawBuilt && sawCompleted, "events");
    }

    function testUriAtCapIsEmittedWhole() public {
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        string memory uri = longUri(256);
        bytes32 h = keccak256(document(JOB1));
        hevm.recordLogs();
        require(writerComplete(r, 0, h, uri, abi.encode(r, h, uri)), "cap URI rejected");
        SettlementVm.Log[] memory logs = hevm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(site)) {
                (,, string memory got, uint256 len) = abi.decode(logs[i].data, (bytes32, bytes32, string, uint256));
                require(len == 256 && keccak256(bytes(got)) == keccak256(bytes(uri)), "whole URI");
                return;
            }
        }
        revert("no RoundBuilt");
    }

    // ------------------------------------------------------------------ stipend headroom

    /// @dev Smallest stipend that still delivers, with changeme's account and slots cold (as in the
    /// writer's own transaction). Asserted below 200,000; values are logged for CALLBACKS.md.
    function minStipend(bytes32 id, uint8 status, string memory uri, bytes memory args)
        internal
        returns (uint256 lo)
    {
        lo = 1;
        uint256 hi = STIPEND;
        require(_deliversAt(hi, id, status, uri, args), "does not fit 200,000");
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            if (_deliversAt(mid, id, status, uri, args)) hi = mid;
            else lo = mid + 1;
        }
    }

    function _deliversAt(uint256 g, bytes32 id, uint8 status, string memory uri, bytes memory args)
        private
        returns (bool d)
    {
        uint256 snap = hevm.snapshotState();
        intake.setCallbackGas(uint64(g));
        hevm.cool(address(site));
        hevm.cool(address(imd));
        hevm.cool(address(intake));
        d = writerComplete(id, status, keccak256("h"), uri, args);
        hevm.revertToState(snap);
    }

    function testStipendHeadroom() public {
        // Cold first success (every version slot zero to nonzero).
        contribute(ALICE, "add a sky", PRICE, true);
        bytes32 r = site.attempt(1).requestId;
        bytes32 h = keccak256("h");
        uint256 first = minStipend(r, 0, URI, abi.encode(r, h, URI));
        uint256 fail = minStipend(r, 2, "", abi.encode(r, uint8(2), bytes32("failed"), uint16(3), uint16(5), bytes("")));
        string memory big = longUri(65_536);
        uint256 bigUri = minStipend(r, 0, big, abi.encode(r, h, big));
        emit log_named_uint("cold first onResult min stipend", first);
        emit log_named_uint("cold onFailure min stipend", fail);
        emit log_named_uint("cold first onResult 64KiB URI min stipend", bigUri);

        // Cold subsequent success.
        success(r, document(JOB1));
        site.proveJob(1, document(JOB1));
        contribute(BOB, "add rain", PRICE, true);
        bytes32 r2 = site.attempt(2).requestId;
        uint256 next = minStipend(r2, 0, URI, abi.encode(r2, h, URI));
        emit log_named_uint("cold subsequent onResult min stipend", next);

        // Stale callback cost (settled R replayed via another completion).
        success(r2, document(JOB2));
        bytes32 y = outsiderRequest(IIntakeReceiver.onResult.selector, bytes4(0));
        uint256 stale = minStipend(y, 0, URI, abi.encode(r, h, URI));
        emit log_named_uint("cold stale onResult min stipend", stale);

        uint256 worst = first > next ? first : next;
        if (bigUri > worst) worst = bigUri;
        if (fail > worst) worst = fail;
        emit log_named_uint("headroom under 200,000", STIPEND - worst);
        require(worst <= 150_000, "less than 50,000 gas headroom");
    }
}
