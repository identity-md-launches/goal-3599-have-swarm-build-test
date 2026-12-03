// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IntakeBinding} from "../../src/protocol/IntakeBinding.sol";
import {LifecycleFixture} from "../lifecycle/Fixture.sol";
import {LegacyProofParser} from "./LegacyProofParser.sol";

/// @dev Regressions for proof-boundary findings wishes-2 (high), wishes-3 (low), receipt-1 (low, see
/// WishOrders.t.sol) and the proof size/gas bound, plus rechecks of the settledAt-based one-day fallback
/// (liveness-1/funds-1/intake-1/wishes-1/none-1). Offline doubles only. See docs/security/PROOF.md.
interface SnapshotVm {
    function snapshotState() external returns (uint256);
    function revertToState(uint256) external returns (bool);
}

contract ProofBoundaryTest is LifecycleFixture {
    SnapshotVm internal constant svm = SnapshotVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    string internal constant JA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
    string internal constant JB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
    uint256 internal constant DELAY = 1 days;
    /// Worst accepted proveJob execution gas without a waiting round (parsing and storage only).
    uint256 internal constant PARSE_GAS_BUDGET = 12_000_000;
    /// Worst accepted proveJob execution gas including the automatic dispatch of a maximum 50-wish
    /// round. About 11M of the dispatch is the local Intake double storing the 16 KiB body in
    /// storage (the real Intake only emits it); measured values are in docs/security/PROOF.md.
    uint256 internal constant PROOF_GAS_BUDGET = 30_000_000;

    LegacyProofParser internal legacy;

    // ------------------------------------------------------------------ helpers

    /// Attempt 1 succeeds with `doc` committed; a second round of PRICE waits in the pool.
    function _succeeded(bytes memory doc) internal returns (bytes32 request) {
        contribute(ALICE, "add a sky", PRICE, true);
        request = site.attempt(1).requestId;
        success(request, doc);
        contribute(BOB, "add a moon", PRICE, false); // head needs proof: waits, pooled
        require(site.openPool() == PRICE, "pooled");
    }

    function _mode() internal view returns (Changeme.HeadMode m) {
        (m,) = site.head();
    }

    function _revertsWith(bytes memory call, bytes4 selector) internal {
        (bool ok, bytes memory err) = address(site).call(call);
        require(!ok, "call unexpectedly succeeded");
        require(err.length >= 4 && bytes4(err) == selector, "wrong revert");
    }

    /// A rejected proof changes nothing: no job id, no parent, no attempt, no pooled spend; and the
    /// timed recovery still opens exactly RECOVERY_DELAY after settlement.
    function _rejected(bytes memory doc) internal {
        legacy = new LegacyProofParser();
        _succeeded(doc);
        uint256 spent = site.totalSpent();
        _revertsWith(abi.encodeCall(Changeme.proveJob, (1, doc)), Changeme.BadResultDocument.selector);
        require(bytes(site.attempt(1).jobId).length == 0, "job id recorded");
        require(site.attemptCount() == 1 && site.activeAttempt() == 0, "attempt started");
        require(site.openPool() == PRICE && site.totalSpent() == spent, "pool spent");
        require(_mode() == Changeme.HeadMode.NeedsProof, "head changed");
        _timedRecovery();
    }

    function _timedRecovery() internal {
        uint256 settled = site.attempt(1).settledAt;
        vm.warp(settled + DELAY - 1);
        _revertsWith(abi.encodeCall(Changeme.retry, (JB, type(uint256).max)), Changeme.HeadNeedsProof.selector);
        vm.warp(settled + DELAY);
        require(_mode() == Changeme.HeadMode.Unknown, "unknown after delay");
        uint256 pool = site.openPool();
        vm.prank(SPONSOR);
        site.retry(JB, type(uint256).max);
        require(site.attempt(2).sponsor == SPONSOR && !site.attempt(2).parentProven, "caller-funded retry");
        same(site.attempt(2).parentJobId, JB);
        require(site.openPool() == pool, "contributors not charged");
        account();
    }

    function _accepted(bytes memory doc, string memory expected) internal {
        _succeeded(doc);
        site.proveJob(1, doc);
        same(site.attempt(1).jobId, expected);
        // automatic dispatch of the waiting round names the proven parent
        require(site.attemptCount() == 2 && site.attempt(2).parentProven, "dispatched");
        same(site.attempt(2).parentJobId, expected);
        account();
    }

    function _repeat(bytes memory unit, uint256 count) internal pure returns (bytes memory out) {
        out = new bytes(unit.length * count);
        for (uint256 i; i < count; ++i) {
            for (uint256 j; j < unit.length; ++j) {
                out[i * unit.length + j] = unit[j];
            }
        }
    }

    // ------------------------------------------------------------------ wishes-2: escaped aliases

    function testLegacyParserProvedWrongParentForEscapedAlias() public {
        legacy = new LegacyProofParser();
        bytes memory doc = abi.encodePacked('{"jobId":"', JA, '","jo\\u0062Id":"', JB, '"}');
        // A standard JSON reader (last member wins) sees JB; the old parser proved JA.
        same(legacy.parse(doc), JA);
        bytes memory reversed = abi.encodePacked('{"jo\\u0062Id":"', JB, '","jobId":"', JA, '"}');
        same(legacy.parse(reversed), JA);
    }

    function testEscapedAliasAfterLiteralRejected() public {
        _rejected(abi.encodePacked('{"jobId":"', JA, '","jo\\u0062Id":"', JB, '"}'));
    }

    function testEscapedAliasBeforeLiteralRejected() public {
        _rejected(abi.encodePacked('{"jo\\u0062Id":"', JB, '","jobId":"', JA, '"}'));
    }

    function testEscapedJobIdKeyAloneRejected() public {
        _rejected(abi.encodePacked('{"\\u006aobId":"', JA, '"}'));
    }

    function testAnyEscapedRootKeyRejected() public {
        _rejected(abi.encodePacked('{"no\\nte":1,"jobId":"', JA, '"}'));
    }

    /// 36 raw bytes, but escaped: the value must be a literal UUID.
    function testEscapedUuidRejected() public {
        _rejected(bytes('{"jobId":"\\u0061aa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'));
    }

    /// Escapes that decode to a valid UUID are still rejected.
    function testFullyEscapedUuidRejected() public {
        _rejected(bytes('{"jobId":"\\u0061aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'));
    }

    function testEscapedNestedKeysAndValuesIgnored() public {
        _accepted(
            abi.encodePacked(
                '{"files":[{"jo\\u0062Id":"', JB, '","note":"a \\"jobId\\": \\\\ \\/ \\b\\f\\n\\r\\t \\uABcd"}],"jobId":"', JA, '"}'
            ),
            JA
        );
    }

    // ------------------------------------------------------------------ duplicate / nested literal keys

    function testDuplicateLiteralRootKeyRejected() public {
        _rejected(abi.encodePacked('{"jobId":"', JA, '","jobId":"', JB, '"}'));
    }

    function testNestedLiteralKeysIgnored() public {
        _accepted(
            abi.encodePacked(
                '{"a":{"jobId":"', JB, '","jobId":"', JB, '"},"b":[{"jobId":"', JB, '"}],"jobId":"', JA, '","c":"jobId"}'
            ),
            JA
        );
    }

    function testNestedOnlyRejected() public {
        _rejected(abi.encodePacked('{"a":{"jobId":"', JA, '"}}'));
    }

    function testRootStringValueJobIdIsNotAKey() public {
        _rejected(abi.encodePacked('{"x":"jobId","y":"', JA, '"}'));
    }

    // ------------------------------------------------------------------ wishes-3: delimiters and grammar

    function testLegacyParserAcceptedRootClosingBracket() public {
        legacy = new LegacyProofParser();
        same(legacy.parse(abi.encodePacked('{"jobId":"', JA, '"]')), JA);
        same(legacy.parse(abi.encodePacked('{"a":[1},"jobId":"', JA, '"}')), JA);
    }

    function testRootClosingBracketRejected() public {
        _rejected(abi.encodePacked('{"jobId":"', JA, '"]'));
    }

    function testMismatchedNestedDelimitersRejected() public {
        _rejected(abi.encodePacked('{"a":[1},"jobId":"', JA, '"}'));
    }

    function testMismatchedNestedObjectCloseRejected() public {
        _rejected(abi.encodePacked('{"a":{"b":1],"jobId":"', JA, '"}'));
    }

    function testMalformedDocumentsRejected() public {
        bytes memory j = abi.encodePacked('"', JA, '"');
        bytes[20] memory bad = [
            bytes(""),
            bytes("   "),
            abi.encodePacked("[{", '"jobId":', j, "}]"),
            abi.encodePacked('{"jobId":', j, "}x"),
            abi.encodePacked('{"jobId":', j, "}{}"),
            abi.encodePacked('{"jobId":', j, ",}"),
            abi.encodePacked('{,"jobId":', j, "}"),
            abi.encodePacked('{"a" "jobId":', j, "}"),
            abi.encodePacked('{"jobId" ', j, "}"),
            abi.encodePacked('{"a":tru,"jobId":', j, "}"),
            abi.encodePacked('{"a":nul,"jobId":', j, "}"),
            abi.encodePacked('{"a":"x\ny","jobId":', j, "}"),
            abi.encodePacked('{"a":"\\x","jobId":', j, "}"),
            abi.encodePacked('{"a":"\\u12g4","jobId":', j, "}"),
            abi.encodePacked('{"a":[1,],"jobId":', j, "}"),
            abi.encodePacked('{"a":x,"jobId":', j, "}"),
            abi.encodePacked('{"jobId":', j),
            abi.encodePacked('{"jobId":"', JA),
            abi.encodePacked('{"jobId":"', JA, "-", '"}'),
            abi.encodePacked('{"jobId":"AAAAAAAA-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}')
        ];
        uint256 snap = svm.snapshotState();
        for (uint256 k; k < bad.length; ++k) {
            svm.revertToState(snap);
            _rejected(bad[k]);
        }
    }

    function testDepthLimit() public {
        uint256 max = site.MAX_JSON_DEPTH();
        bytes memory deep = abi.encodePacked(
            '{"a":', _repeat("[", max - 2), "{}", _repeat("]", max - 2), ',"jobId":"', JA, '"}'
        );
        uint256 snap = svm.snapshotState();
        _accepted(deep, JA);
        svm.revertToState(snap);
        _rejected(abi.encodePacked('{"a":', _repeat("[", max - 1), "{}", _repeat("]", max - 1), ',"jobId":"', JA, '"}'));
    }

    function testValueGrammarAccepted() public {
        _accepted(
            abi.encodePacked(
                ' \r\n\t{ "n" : -1.5e+3 , "t":true,"f":false,"z":null,"e":{},"l":[],"s":"\xc3\xa9", "jobId"\t:\n"',
                JA,
                '" } \n'
            ),
            JA
        );
    }

    // ------------------------------------------------------------------ exact bytes, missing, oversized

    function testHashCommitsExactBytes() public {
        bytes memory doc = abi.encodePacked('{"jobId":"', JA, '"}');
        _succeeded(doc);
        bytes memory spaced = abi.encodePacked('{ "jobId":"', JA, '"}');
        _revertsWith(abi.encodeCall(Changeme.proveJob, (1, spaced)), Changeme.ResultHashMismatch.selector);
        _revertsWith(abi.encodeCall(Changeme.proveJob, (1, bytes.concat(doc, " "))), Changeme.ResultHashMismatch.selector);
        require(site.attemptCount() == 1 && site.openPool() == PRICE, "mismatch changed nothing");
        site.proveJob(1, doc);
        same(site.attempt(1).jobId, JA);
        (,,, bytes32 h,) = site.version(1);
        require(h == keccak256(doc), "version commits exact bytes");
        _revertsWith(abi.encodeCall(Changeme.proveJob, (1, doc)), Changeme.AlreadyProven.selector);
    }

    function testMissingJobIdRejected() public {
        _rejected(bytes('{"projectId":"x","state":"done"}'));
    }

    function testOversizedProofRejectedEvenWithMatchingHash() public {
        uint256 max = site.MAX_RESULT_DOC_BYTES();
        bytes memory head = abi.encodePacked('{"jobId":"', JA, '","p":"');
        bytes memory doc = abi.encodePacked(head, _repeat("a", max + 1 - head.length - 2), '"}');
        require(doc.length == max + 1, "size");
        _rejected(doc);
    }

    function testExactMaximumSizeAccepted() public {
        uint256 max = site.MAX_RESULT_DOC_BYTES();
        bytes memory head = abi.encodePacked('{"jobId":"', JA, '","p":"');
        bytes memory doc = abi.encodePacked(head, _repeat("a", max - head.length - 2), '"}');
        require(doc.length == max, "size");
        _accepted(doc, JA);
    }

    /// The proof never arrives (document unavailable): recovery still opens one day after settlement.
    function testUnavailableProofKeepsTimedRecovery() public {
        _succeeded(abi.encodePacked('{"jobId":"', JA, '"}'));
        _timedRecovery();
    }

    // ------------------------------------------------------------------ timing (settledAt fallback)

    function testDelayedSettlementCountsFromSettledAt() public {
        contribute(ALICE, "add a sky", PRICE, true);
        uint256 sent = site.attempt(1).sentAt;
        vm.warp(sent + 5 days); // callback arrives late
        bytes memory doc = abi.encodePacked('{"jobId":"', JA, '"}');
        success(site.attempt(1).requestId, doc);
        uint256 settled = site.attempt(1).settledAt;
        require(settled == sent + 5 days, "settledAt");
        require(_mode() == Changeme.HeadMode.NeedsProof, "fresh success needs proof despite old sentAt");
        contribute(BOB, "add a moon", PRICE, false);
        vm.warp(settled + DELAY - 1);
        require(_mode() == Changeme.HeadMode.NeedsProof, "delay minus one");
        _revertsWith(abi.encodeCall(Changeme.retry, (JB, type(uint256).max)), Changeme.HeadNeedsProof.selector);
        vm.warp(settled + DELAY);
        require(_mode() == Changeme.HeadMode.Unknown, "exact delay");
        // The proof deadline does not extend the earlier contribution's refund deadline.
        site.proveJob(1, doc);
        require(site.attemptCount() == 1 && site.unspentContribution(2) == PRICE, "late proof spent mature credit");
        contribute(ALICE, "fresh funding", PRICE, true);
        require(site.attemptCount() == 2 && site.attempt(2).parentProven && site.attempt(2).sponsor == address(0), "late dispatch");
        same(site.attempt(2).parentJobId, JA);
        account();
    }

    function testSilentAttemptRecoverableAtExactDelay() public {
        contribute(ALICE, "add a sky", PRICE, true);
        uint256 sent = site.attempt(1).sentAt;
        vm.warp(sent + DELAY - 1);
        _revertsWith(abi.encodeCall(Changeme.skip, ()), Changeme.NotRecoverableYet.selector);
        vm.warp(sent + DELAY);
        site.skip();
        require(site.activeAttempt() == 0 && site.attempt(1).status == Changeme.AttemptStatus.Abandoned, "skipped");
        account();
    }

    function testProofAfterNewerAttemptDoesNotMoveHead() public {
        bytes memory doc = abi.encodePacked('{"jobId":"', JA, '"}');
        _succeeded(doc);
        vm.warp(site.attempt(1).settledAt + DELAY);
        vm.prank(SPONSOR);
        site.retry(JB, type(uint256).max); // attempt 2 names JB (caller's risk)
        contribute(ALICE, "add stars", PRICE, false); // next round waits behind attempt 2
        uint256 pool = site.openPool();
        site.proveJob(1, doc); // older attempt: recorded, no dispatch, head unchanged
        same(site.attempt(1).jobId, JA);
        require(site.attemptCount() == 2 && site.recoveringRound() == 2 && site.openPool() == pool, "no effect on newer");
        // newer attempt succeeds: its own proof becomes the head
        bytes memory doc2 = abi.encodePacked('{"jobId":"', JB, '"}');
        success(site.attempt(2).requestId, doc2);
        require(_mode() == Changeme.HeadMode.NeedsProof, "newest needs its own proof");
        site.proveJob(2, doc2);
        require(site.attemptCount() == 3, "dispatched after newest proof");
        same(site.attempt(3).parentJobId, JB);
        account();
    }

    function testProofBeforeNewerAttempt() public {
        _accepted(abi.encodePacked('{"jobId":"', JA, '"}'), JA);
        require(site.activeAttempt() == 2, "newer attempt running");
    }

    function testUnprovableSuccessNeverSpendsPool() public {
        _succeeded(abi.encodePacked('{"jobId":"', JA, '"}'));
        vm.warp(block.timestamp + 30 days);
        site.dispatch();
        require(site.attemptCount() == 1 && site.openPool() == PRICE, "dispatch never guesses a parent");
    }

    // ------------------------------------------------------------------ gas bound with dispatch

    /// Worst accepted proof gas, for several maximum-size document shapes, each including the
    /// automatic dispatch of a full round of 50 maximum-escaping wishes (maximum request body).
    function testWorstAcceptedProofGasIncludingDispatch() public {
        bytes[5] memory units = [bytes("\\u0041"), bytes("a"), bytes(" "), bytes("[],"), bytes("0,")];
        uint256 worst;
        uint256 worstParse;
        uint256 snap = svm.snapshotState();
        for (uint256 k; k < units.length; ++k) {
            svm.revertToState(snap);
            uint256 g = _maxProofGas(units[k], k, true);
            if (g > worst) worst = g;
            svm.revertToState(snap);
            g = _maxProofGas(units[k], k, false);
            if (g > worstParse) worstParse = g;
        }
        emit WorstProofGas(worstParse, worst);
        require(worstParse < PARSE_GAS_BUDGET, "proof parse gas above budget");
        require(worst < PROOF_GAS_BUDGET, "proof gas above budget");
    }

    function _maxProofGas(bytes memory unit, uint256 shape, bool fullRound) internal returns (uint256 used) {
        uint256 max = site.MAX_RESULT_DOC_BYTES();
        bytes memory pre;
        bytes memory post;
        if (shape == 0 || shape == 1) {
            pre = abi.encodePacked('{"jobId":"', JA, '","p":"');
            post = '"}';
        } else if (shape == 2) {
            pre = abi.encodePacked('{"jobId":"', JA, '"');
            post = "}";
        } else {
            pre = abi.encodePacked('{"jobId":"', JA, '","p":[');
            post = "0]}";
        }
        uint256 room = max - pre.length - post.length;
        bytes memory body = _repeat(unit, room / unit.length);
        bytes memory doc = abi.encodePacked(pre, body, post);
        require(doc.length + unit.length > max && doc.length <= max, "near maximum size");

        contribute(ALICE, "add a sky", PRICE, true);
        success(site.attempt(1).requestId, doc);
        bytes memory wish = abi.encodePacked("a", _repeat('"', 139));
        for (uint256 i; i < (fullRound ? 50 : 0); ++i) {
            vm.prank(BOB);
            site.contribute(string(wish), MIN, type(uint256).max);
        }
        uint256 g = gasleft();
        site.proveJob(1, doc);
        used = g - gasleft();
        same(site.attempt(1).jobId, JA);
        if (fullRound) {
            require(site.attemptCount() == 2, "full round dispatched");
            uint256 bodyLen = intake.lastBody().length;
            require(bodyLen <= IntakeBinding.MAX_BODY_BYTES && bodyLen > 14_500, "maximum request body");
        } else {
            require(site.attemptCount() == 1, "nothing waiting");
        }
        emit ProofGas(shape, fullRound, doc.length, used);
    }

    event ProofGas(uint256 shape, bool fullRound, uint256 bytesLength, uint256 gasUsed);
    event WorstProofGas(uint256 parseOnly, uint256 withDispatch);
}
