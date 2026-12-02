// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IIMD} from "../src/protocol/IIMD.sol";
import {IIntake} from "../src/protocol/IIntake.sol";
import {IIntakeReceiver} from "../src/protocol/IIntakeReceiver.sol";
import {IntakeBinding} from "../src/protocol/IntakeBinding.sol";
import {IMDDouble} from "./doubles/IMDDouble.sol";
import {IntakeDouble} from "./doubles/IntakeDouble.sol";

interface BindingVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function chainId(uint256) external;
    function etch(address, bytes calldata) external;
    function prank(address) external;
    function expectRevert(bytes4) external;
    function expectRevert(bytes calldata) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
}

/// @dev Test consumer, not the round controller. Demonstrates mandatory request ownership checks.
contract BindingConsumer is IIntakeReceiver {
    mapping(bytes32 => bool) public pending;
    bytes32 public resultHash;
    string public resultUri;
    bytes32 public failureReason;
    bytes32 public failureSignatureHash;
    uint256 public callbackCount;
    address public callbackSender;
    uint8 public resultStatus;
    uint16 public agreed;
    uint16 public answered;

    function quote(bytes32 action) external view returns (uint256) {
        return IntakeBinding.price(action);
    }

    function order(bytes32 action, bytes memory body, uint256 expectedPrice) external returns (bytes32 id) {
        id = IntakeBinding.submit(action, body, expectedPrice);
        pending[id] = true;
    }

    function approveForFixture(uint256 amount) external {
        IIMD(IntakeBinding.IMD).approve(IntakeBinding.INTAKE, amount);
    }

    function onResult(bytes32 id, bytes32 hash, string calldata uri) external {
        _settle(id);
        resultHash = hash;
        resultUri = uri;
    }

    function onFailure(bytes32 id, uint8 status, bytes32 reason, uint16 agreed_, uint16 answered_, bytes calldata sig)
        external
    {
        _settle(id);
        require(status != 0, "success is not failure");
        resultStatus = status;
        failureReason = reason;
        agreed = agreed_;
        answered = answered_;
        failureSignatureHash = keccak256(sig);
    }

    function _settle(bytes32 id) private {
        IntakeBinding.requireCallbackCaller();
        require(pending[id], "not pending");
        delete pending[id];
        callbackSender = msg.sender;
        ++callbackCount;
    }
}

contract CallbackBomb is IIntakeReceiver {
    function onResult(bytes32, bytes32, string calldata) external pure {
        // Exhaust the entire stipend; the Intake must still complete the request.
        assembly ("memory-safe") {
            for {} 1 {} {}
        }
    }

    function onFailure(bytes32, uint8, bytes32, uint16, uint16, bytes calldata) external pure {
        revert("callback refused");
    }
}

/// @dev Adversarial regression fixture: the binding must roll back a pull that leaves allowance.
contract NoPullIntake {
    function priceOf(bytes32, address) external pure returns (uint256) {
        return 0.5 ether;
    }

    function requestWithFailure(bytes32, bytes calldata, IIntake.Callback calldata, bytes4, address, uint256)
        external
        payable
        returns (bytes32)
    {
        return keccak256("local unconsumed allowance regression");
    }
}

contract IntakeBindingTest {
    BindingVm private constant vm = BindingVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant INTAKE = 0xa43e6F75ee006411F79Ac1C84120606C2330DE82;
    address private constant IMD = 0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7;
    bytes32 private constant OPEN = bytes32("job.open@job-1");
    bytes32 private constant CONTINUE = bytes32("job.continue@job-1");
    uint256 private constant PRICE = 0.5 ether;
    // Local fixture identities, never constructor/configuration values for production.
    address private treasury;
    address private writer;
    IMDDouble private token;
    IntakeDouble private intake;
    BindingConsumer private consumer;

    function setUp() public {
        vm.chainId(1);
        vm.etch(IMD, address(new IMDDouble()).code);
        vm.etch(INTAKE, address(new IntakeDouble()).code);
        token = IMDDouble(IMD);
        intake = IntakeDouble(INTAKE);
        treasury = address(new BindingConsumer());
        writer = address(this);
        intake.initialize(treasury, writer);
        intake.setPrice(OPEN, IMD, PRICE);
        intake.setPrice(CONTINUE, IMD, PRICE);
        consumer = new BindingConsumer();
        token.mint(address(consumer), 10 ether);
        token.mint(address(this), 10 ether);
    }

    function _openBody() private pure returns (bytes memory) {
        // Requester's tested shape; no HTTP check or paid probe is made by this suite.
        return bytes('{"skill":"build-website","objective":"A blue page.","ipfs":"made-by-chat"}');
    }

    function _order() private returns (bytes32) {
        return consumer.order(OPEN, _openBody(), PRICE);
    }

    function _completeSuccess(bytes32 id, bytes32 hash, string memory uri) private {
        intake.complete(id, 0, hash, uri, abi.encode(id, hash, uri));
    }

    function _completeFailure(bytes32 id, uint8 status) private {
        intake.complete(
            id, status, bytes32(0), "", abi.encode(id, status, bytes32("failed"), uint16(0), uint16(0), bytes(""))
        );
    }

    function testVerifiedSelectorsAndActionEncoding() public pure {
        require(IIntakeReceiver.onResult.selector == 0x4374622e, "result selector");
        require(IIntakeReceiver.onFailure.selector == 0x5a0df71e, "failure selector");
        require(
            IIntake.request.selector == bytes4(keccak256("request(bytes32,bytes,(address,bytes4),address,uint256)")),
            "request ABI"
        );
        require(
            IIntake.requestWithFailure.selector
                == bytes4(keccak256("requestWithFailure(bytes32,bytes,(address,bytes4),bytes4,address,uint256)")),
            "failure request ABI"
        );
        require(
            IIntake.complete.selector == bytes4(keccak256("complete(bytes32,uint8,bytes32,string,bytes)")),
            "completion ABI"
        );
        require(OPEN == 0x6a6f622e6f70656e406a6f622d31000000000000000000000000000000000000, "open padded not hashed");
        require(
            CONTINUE == 0x6a6f622e636f6e74696e7565406a6f622d310000000000000000000000000000, "continue padded not hashed"
        );
    }

    function testLivePricesAreIndependentAndNotCached() public {
        require(consumer.quote(OPEN) == PRICE, "initial");
        intake.setPrice(OPEN, IMD, 0.7 ether);
        intake.setPrice(CONTINUE, IMD, 0.8 ether);
        require(consumer.quote(OPEN) == 0.7 ether, "open live");
        require(consumer.quote(CONTINUE) == 0.8 ether, "continue live");
        consumer.order(OPEN, _openBody(), 0.7 ether);
        require(intake.lastAmount() == 0.7 ether, "paid live");
    }

    function testExactApprovalPullForwardingAndRequestRecord() public {
        vm.recordLogs();
        bytes32 id = _order();
        BindingVm.Log[] memory logs = vm.getRecordedLogs();
        require(token.decimals() == 18, "decimals");
        require(token.balanceOf(address(consumer)) == 9.5 ether, "payer debit");
        require(token.balanceOf(treasury) == PRICE, "treasury paid");
        require(token.balanceOf(INTAKE) == 0, "Intake never holds payment");
        require(token.allowance(address(consumer), INTAKE) == 0, "allowance consumed");
        require(intake.allowanceAtPull() == PRICE, "exact approval");
        require(token.approvalCalls() == 1, "one exact approval");
        require(intake.lastAction() == OPEN && intake.lastAsset() == IMD, "route");
        require(keccak256(intake.lastBody()) == keccak256(_openBody()), "JSON bytes unchanged");
        require(id == keccak256(abi.encode(uint256(1), INTAKE, uint256(1))), "request ID derivation");
        (address payer, address target, bytes4 selector, bool completed) = intake.requests(id);
        require(payer == address(consumer) && target == address(consumer), "consumer is payer and receiver");
        require(selector == 0x4374622e && intake.failureSelectorOf(id) == 0x5a0df71e, "selectors stored");
        require(!completed && consumer.pending(id), "pending");
        _assertRequestedLog(logs, id);
    }

    function _assertRequestedLog(BindingVm.Log[] memory logs, bytes32 id) private view {
        bool requested;
        bool failureHook;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != INTAKE) continue;
            if (
                logs[i].topics[0]
                    == keccak256("Requested(bytes32,address,bytes32,bytes,address,bytes4,address,uint256)")
            ) {
                require(logs[i].topics.length == 4, "indexed fields");
                require(logs[i].topics[1] == id, "indexed ID");
                require(logs[i].topics[2] == bytes32(uint256(uint160(address(consumer)))), "indexed payer");
                require(logs[i].topics[3] == OPEN, "indexed action");
                (bytes memory body, address target, bytes4 selector, address asset, uint256 amount) =
                    abi.decode(logs[i].data, (bytes, address, bytes4, address, uint256));
                require(keccak256(body) == keccak256(_openBody()), "event body");
                require(target == address(consumer) && selector == 0x4374622e, "event callback");
                require(asset == IMD && amount == PRICE, "event payment");
                requested = true;
            } else if (logs[i].topics[0] == keccak256("FailureHookSet(bytes32,bytes4)")) {
                require(logs[i].topics[1] == id, "failure hook ID");
                require(abi.decode(logs[i].data, (bytes4)) == 0x5a0df71e, "failure hook selector");
                failureHook = true;
            }
        }
        require(requested && failureHook, "request logs present");
    }

    function testContinueBodyUsesBooleanIpfsAndOpaqueParentJobId() public {
        // A local JSON fixture ID, not a mainnet project or deployment configuration.
        bytes memory body = bytes(
            '{"parentJobId":"12345678-1234-4234-8234-123456789abc","skill":"build-website","objective":"More blue.","ipfs":true}'
        );
        bytes32 id = consumer.order(CONTINUE, body, PRICE);
        require(intake.lastAction() == CONTINUE, "continue action");
        require(keccak256(intake.lastBody()) == keccak256(body), "continue body preserved");
        require(consumer.pending(id), "pending continuation");
    }

    function testExistingAllowanceIsZeroedThenExactlyApproved() public {
        consumer.approveForFixture(3 ether);
        vm.recordLogs();
        _order();
        BindingVm.Log[] memory logs = vm.getRecordedLogs();
        uint256 approvals;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == IMD && logs[i].topics[0] == keccak256("Approval(address,address,uint256)")) {
                require(abi.decode(logs[i].data, (uint256)) == (approvals == 0 ? 0 : PRICE), "zero then exact");
                ++approvals;
            }
        }
        require(approvals == 2 && intake.allowanceAtPull() == PRICE, "reset and exact");
        require(token.allowance(address(consumer), INTAKE) == 0, "no remainder");
    }

    function testStalePriceRevertsWithoutApprovalOrPayment() public {
        intake.setPrice(OPEN, IMD, PRICE + 1);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.PriceChanged.selector, PRICE, PRICE + 1));
        _order();
        _assertNoPayment();
    }

    function testZeroPriceIsUnavailable() public {
        intake.setPrice(OPEN, IMD, 0);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.ActionNotSold.selector, OPEN));
        _order();
        _assertNoPayment();
    }

    function testUnsupportedActionAndWrongChainRevert() public {
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.UnsupportedAction.selector, keccak256("job.open@job-1")));
        consumer.order(keccak256("job.open@job-1"), _openBody(), PRICE);
        vm.chainId(11155111);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.WrongChain.selector, uint256(11155111)));
        _order();
        _assertNoPayment();
    }

    function testBindingRejectsEmptyAndOversizeBodies() public {
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.InvalidBodyLength.selector, uint256(0)));
        consumer.order(OPEN, bytes(""), PRICE);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.InvalidBodyLength.selector, uint256(16_385)));
        consumer.order(OPEN, new bytes(16_385), PRICE);
        _assertNoPayment();
    }

    function testMaximumBodySizeAcceptedByOnchainDoor() public {
        // JSON admission is offchain: the contract itself only checks the byte count.
        consumer.order(OPEN, new bytes(16_384), PRICE);
        require(intake.lastBody().length == intake.MAX_BODY_BYTES(), "body cap");
    }

    function testFalseApprovalRevertsAtomically() public {
        token.setFailures(true, false);
        vm.expectRevert(IntakeBinding.ApprovalFailed.selector);
        _order();
        _assertNoPayment();
    }

    function testFalsePullRevertsApprovalAndRequestRecord() public {
        token.setFailures(false, true);
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.SafeERC20FailedOperation.selector, IMD));
        _order();
        _assertNoPayment();
    }

    function testInsufficientBalanceRevertsApprovalAndRequestRecord() public {
        BindingConsumer empty = new BindingConsumer();
        vm.expectRevert(
            abi.encodeWithSelector(IMDDouble.ERC20InsufficientBalance.selector, address(empty), uint256(0), PRICE)
        );
        empty.order(OPEN, _openBody(), PRICE);
        require(token.allowance(address(empty), INTAKE) == 0 && intake.nonce() == 0, "rollback");
    }

    function testUnconsumedAllowanceRevertsEntireOrder() public {
        vm.etch(INTAKE, address(new NoPullIntake()).code);
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.AllowanceNotConsumed.selector, PRICE));
        _order();
        require(token.allowance(address(consumer), INTAKE) == 0, "approval rolled back");
        require(token.balanceOf(address(consumer)) == 10 ether, "funds intact");
    }

    function _assertNoPayment() private view {
        require(token.balanceOf(treasury) == 0, "no treasury payment");
        require(token.balanceOf(address(consumer)) == 10 ether, "no payer debit");
        require(token.allowance(address(consumer), INTAKE) == 0, "no allowance");
        require(token.approvalCalls() == 0 && intake.nonce() == 0, "no state left");
    }

    function testResultWireFormatAndHashCommitmentWithinCallbackStipend() public {
        bytes32 id = _order();
        bytes memory snapshot = bytes(
            '{"jobId":"12345678-1234-4234-8234-123456789abc","state":"completed","complete":true,"source":[],"files":[],"delivery":null}'
        );
        bytes32 hash = keccak256(snapshot);
        string memory uri = "ipfs://bafy-local-result-document/result.json";
        vm.recordLogs();
        _completeSuccess(id, hash, uri);
        _assertCompletedEvent(vm.getRecordedLogs(), id, 0, hash, uri, true);
        require(intake.callbackGas() == 200_000 && intake.lastDelivered(), "within fixed stipend");
        require(consumer.callbackSender() == INTAKE && consumer.callbackCount() == 1, "Intake called once");
        require(consumer.resultHash() == keccak256(snapshot), "document bytes committed");
        require(keccak256(bytes(consumer.resultUri())) == keccak256(bytes(uri)), "result URI");
        require(!consumer.pending(id), "settled");
        (,,, bool completed) = intake.requests(id);
        require(completed, "terminal onchain");
    }

    function testHttpResultUriFallbackUsesIdenticalWireFormat() public {
        bytes32 id = _order();
        string memory uri = "https://api.imd.fun/intake-results/local-fixture";
        _completeSuccess(id, keccak256("snapshot bytes"), uri);
        require(intake.lastDelivered(), "fallback delivered");
        require(keccak256(bytes(consumer.resultUri())) == keccak256(bytes(uri)), "HTTP URI retained");
    }

    function testCallbackCanStore128ByteUriWithinFixedStipend() public {
        bytes32 id = _order();
        bytes memory uri = new bytes(128);
        for (uint256 i; i < uri.length; ++i) {
            uri[i] = bytes1(uint8(97 + i % 26));
        }
        _completeSuccess(id, keccak256("snapshot"), string(uri));
        require(intake.lastDelivered(), "128 byte URI within 200k");
        require(keccak256(bytes(consumer.resultUri())) == keccak256(uri), "full bounded URI stored");
    }

    function testSuccessEnvelopePairingIsTrustedToWriter() public {
        bytes32 first = _order();
        bytes32 second = _order();
        // Verified Intake validates the failure envelope, but not success args.
        // A malicious writer can pair the first request's completion with another pending ID.
        bytes32 hash = keccak256("local mismatched result regression");
        intake.complete(first, 0, hash, "", abi.encode(second, hash, ""));
        (,,, bool firstCompleted) = intake.requests(first);
        (,,, bool secondCompleted) = intake.requests(second);
        require(firstCompleted && !secondCompleted, "outer ID is terminal");
        require(consumer.pending(first) && !consumer.pending(second), "receiver sees inner ID");
        require(intake.lastDelivered(), "pairing rests on writer honesty");
    }

    function testMissingReceiverCodeIsRecordedAsUndelivered() public {
        token.approve(INTAKE, PRICE);
        address noCode = address(uint160(uint256(keccak256("local no-code receiver fixture"))));
        require(noCode.code.length == 0, "fixture has no code");
        bytes32 id = intake.request(OPEN, _openBody(), IIntake.Callback(noCode, 0x4374622e), IMD, PRICE);
        _completeSuccess(id, keccak256("result"), "");
        (,,, bool completed) = intake.requests(id);
        require(completed && !intake.lastDelivered(), "no-code CALL success does not count as delivery");
    }

    function testRefusedAndFailedStatusesUseFailureWireFormat() public {
        bytes32 first = _order();
        intake.complete(
            first,
            1,
            bytes32(0),
            "",
            abi.encode(first, uint8(1), bytes32("body_invalid"), uint16(0), uint16(0), bytes(""))
        );
        require(intake.lastDelivered() && consumer.resultStatus() == 1, "refused delivered");
        require(consumer.failureReason() == bytes32("body_invalid"), "reason is right padded ASCII");
        bytes32 second = _order();
        intake.complete(
            second,
            2,
            bytes32(0),
            "",
            abi.encode(second, uint8(2), bytes32("failed"), uint16(3), uint16(5), bytes("future signature slot"))
        );
        require(intake.lastDelivered() && consumer.resultStatus() == 2, "failure delivered");
        require(consumer.agreed() == 3 && consumer.answered() == 5, "u16 fields");
        require(consumer.failureSignatureHash() == keccak256("future signature slot"), "dynamic signature");
        require(
            consumer.callbackCount() == 2 && !consumer.pending(first) && !consumer.pending(second), "once per request"
        );
    }

    function testNonzeroStatusesAllRouteToFailureHook() public {
        // The Solidity door routes ALL nonzero statuses; only 1 and 2 are currently documented.
        bytes32 id = _order();
        _completeFailure(id, 3);
        require(intake.lastDelivered() && consumer.resultStatus() == 3, "nonzero is failure");
    }

    function testCallbackCallerAndOwnPendingRequestAreBothRequired() public {
        bytes32 id = _order();
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        consumer.onResult(id, keccak256("spoof"), "");
        vm.expectRevert(abi.encodeWithSelector(IntakeBinding.NotIntake.selector, address(this)));
        consumer.onFailure(id, 2, bytes32("failed"), 0, 0, bytes(""));
        // An attacker can pay for a request with our receiver as its callback.
        token.approve(INTAKE, PRICE);
        bytes32 alien = intake.requestWithFailure(
            OPEN, _openBody(), IIntake.Callback(address(consumer), 0x4374622e), 0x5a0df71e, IMD, PRICE
        );
        _completeSuccess(alien, keccak256("alien"), "ipfs://alien/result.json");
        require(!intake.lastDelivered() && consumer.callbackCount() == 0, "alien callback rejected");
        require(consumer.pending(id), "own request untouched");
        _completeSuccess(id, keccak256("own"), "ipfs://own/result.json");
        require(intake.lastDelivered() && consumer.callbackCount() == 1, "own accepted");
        vm.prank(INTAKE);
        vm.expectRevert(abi.encodeWithSignature("Error(string)", "not pending"));
        consumer.onResult(id, keccak256("replay"), "");
    }

    function testOnlyWriterCanCompleteAndOnlyOnce() public {
        bytes32 id = _order();
        vm.prank(treasury);
        vm.expectRevert(IntakeDouble.NotWriter.selector);
        _completeSuccess(id, keccak256("result"), "");
        _completeSuccess(id, keccak256("result"), "");
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.AlreadyCompleted.selector, id));
        _completeSuccess(id, keccak256("another"), "");
        vm.expectRevert(
            abi.encodeWithSelector(IntakeDouble.UnknownRequest.selector, keccak256("unknown local request"))
        );
        _completeSuccess(keccak256("unknown local request"), keccak256("result"), "");
    }

    function testMismatchedFailureEnvelopeRevertsCompletion() public {
        bytes32 id = _order();
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.FailureArgsMismatch.selector, id, uint8(2)));
        intake.complete(id, 2, bytes32(0), "", abi.encode(id, uint8(1)));
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.FailureArgsMismatch.selector, id, uint8(2)));
        intake.complete(id, 2, bytes32(0), "", abi.encode(bytes32("another request"), uint8(2)));
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.FailureArgsMismatch.selector, id, uint8(2)));
        intake.complete(id, 2, bytes32(0), "", hex"01");
        (,,, bool completed) = intake.requests(id);
        require(!completed && consumer.pending(id), "completion changes rolled back");
    }

    function testEmptyFailureArgsCompleteWithoutCallingReceiver() public {
        bytes32 id = _order();
        intake.complete(id, 2, bytes32(0), "", bytes(""));
        (,,, bool completed) = intake.requests(id);
        require(completed && !intake.lastDelivered(), "terminal with no callback");
        require(consumer.pending(id) && consumer.callbackCount() == 0, "consumer needs timeout recovery");
    }

    function testPlainRequestHasNoFailureCallback() public {
        token.approve(INTAKE, PRICE);
        bytes32 id = intake.request(OPEN, _openBody(), IIntake.Callback(address(consumer), 0x4374622e), IMD, PRICE);
        require(intake.failureSelectorOf(id) == bytes4(0), "no hook");
        _completeFailure(id, 1);
        (,,, bool completed) = intake.requests(id);
        require(completed && !intake.lastDelivered() && consumer.callbackCount() == 0, "event-only failure");
    }

    function testCallbackOutOfGasAndRevertDoNotUndoCompletionOrRefund() public {
        CallbackBomb bomb = new CallbackBomb();
        token.approve(INTAKE, 2 * PRICE);
        bytes32 first = intake.requestWithFailure(
            OPEN, _openBody(), IIntake.Callback(address(bomb), 0x4374622e), 0x5a0df71e, IMD, PRICE
        );
        vm.recordLogs();
        _completeSuccess(first, keccak256("result"), "ipfs://local/result.json");
        _assertCompletedEvent(vm.getRecordedLogs(), first, 0, keccak256("result"), "ipfs://local/result.json", false);
        (,,, bool completed) = intake.requests(first);
        require(completed && !intake.lastDelivered(), "OOG does not revert completion");
        bytes32 second = intake.requestWithFailure(
            OPEN, _openBody(), IIntake.Callback(address(bomb), 0x4374622e), 0x5a0df71e, IMD, PRICE
        );
        _completeFailure(second, 2);
        (,,, completed) = intake.requests(second);
        require(completed && !intake.lastDelivered(), "revert does not revert completion");
        require(token.balanceOf(treasury) == 2 * PRICE && token.balanceOf(INTAKE) == 0, "no refund");
    }

    function testTooLittleWriterGasRollsBackRatherThanStarvingCallback() public {
        bytes32 id = _order();
        (bool ok, bytes memory reason) = INTAKE.call{gas: 100_000}(
            abi.encodeCall(
                IIntake.complete, (id, uint8(0), keccak256("result"), "", abi.encode(id, keccak256("result"), ""))
            )
        );
        require(!ok && bytes4(reason) == IntakeDouble.CallbackGasShort.selector, "stipend protected");
        (,,, bool completed) = intake.requests(id);
        require(!completed, "writer can resubmit completion");
    }

    function testRequestDoubleEnforcesVerifiedDoorLimits() public {
        IIntake.Callback memory noCallback = IIntake.Callback(address(0), bytes4(0));
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.PriceNotMet.selector, PRICE, PRICE - 1));
        intake.request(OPEN, _openBody(), noCallback, IMD, PRICE - 1);
        vm.expectRevert(IntakeDouble.EmptyBody.selector);
        intake.request(OPEN, bytes(""), noCallback, IMD, PRICE);
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.BodyTooLong.selector, uint256(16_385)));
        intake.request(OPEN, new bytes(16_385), noCallback, IMD, PRICE);
        vm.expectRevert(IntakeDouble.FailureHookWithoutTarget.selector);
        intake.requestWithFailure(OPEN, _openBody(), noCallback, 0x5a0df71e, IMD, PRICE);
        vm.expectRevert(abi.encodeWithSelector(IntakeDouble.ActionNotSold.selector, OPEN, address(0)));
        intake.request(OPEN, _openBody(), noCallback, address(0), PRICE);
    }

    function testFuzzExactApprovalAtAnyNonzeroLivePrice(uint96 amount) public {
        if (amount == 0) amount = 1;
        intake.setPrice(OPEN, IMD, amount);
        token.mint(address(consumer), amount);
        consumer.order(OPEN, _openBody(), amount);
        require(intake.allowanceAtPull() == amount && intake.lastAmount() == amount, "exact live amount");
        require(token.balanceOf(treasury) == amount, "forwarded live amount");
        require(token.allowance(address(consumer), INTAKE) == 0, "no persistent approval");
    }

    function _assertCompletedEvent(
        BindingVm.Log[] memory logs,
        bytes32 id,
        uint8 status,
        bytes32 hash,
        string memory uri,
        bool delivered
    ) private pure {
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (
                logs[i].emitter != INTAKE
                    || logs[i].topics[0] != keccak256("Completed(bytes32,uint8,bytes32,string,bool)")
            ) continue;
            require(logs[i].topics[1] == id, "completion ID");
            (uint8 s, bytes32 h, string memory u, bool d) = abi.decode(logs[i].data, (uint8, bytes32, string, bool));
            require(s == status && h == hash && d == delivered, "completion fields");
            require(keccak256(bytes(u)) == keccak256(bytes(uri)), "completion URI");
            found = true;
        }
        require(found, "Completed event");
    }
}
