// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IIMD} from "../../src/protocol/IIMD.sol";
import {IIntake} from "../../src/protocol/IIntake.sol";

/// @notice LOCAL TEST ONLY: request/payment/completion behavior of verified Intake v2.
/// @dev No quote/signature/admin-ownership model. initialize supports vm.etch at the fixed address.
/// It does not validate JSON or simulate the offchain plane: request admission can fail after payment.
contract IntakeDouble is IIntake {
    struct Request {
        address payer;
        address callbackTarget;
        bytes4 callbackSelector;
        bool completed;
    }

    uint256 public constant MAX_BODY_BYTES = 16_384;
    uint64 public callbackGas;
    address public owner;
    address public payTo;
    address public writer;
    uint256 public nonce;
    mapping(bytes32 => mapping(address => uint256)) public priceOf;
    mapping(bytes32 => Request) public requests;
    mapping(bytes32 => bytes4) public failureSelectorOf;

    // Test observations, not part of the deployed ABI.
    bytes32 public lastAction;
    bytes public lastBody;
    address public lastAsset;
    uint256 public lastAmount;
    uint256 public allowanceAtPull;
    bool public lastDelivered;

    error ActionNotSold(bytes32 action, address asset);
    error PriceNotMet(uint256 price, uint256 amount);
    error EmptyBody();
    error BodyTooLong(uint256 length);
    error WrongValue(uint256 expected, uint256 sent);
    error UnknownRequest(bytes32 requestId);
    error AlreadyCompleted(bytes32 requestId);
    error NotWriter();
    error CallbackGasShort(uint256 needed, uint256 left);
    error ZeroAddress();
    error ForwardFailed();
    error FailureHookWithoutTarget();
    error FailureArgsMismatch(bytes32 requestId, uint8 status);
    error SafeERC20FailedOperation(address token);

    function initialize(address payTo_, address writer_) external {
        require(owner == address(0), "already initialized");
        if (payTo_ == address(0) || writer_ == address(0)) revert ZeroAddress();
        owner = msg.sender;
        payTo = payTo_;
        writer = writer_;
        callbackGas = 200_000;
    }

    function setPrice(bytes32 action, address asset, uint256 amount) external {
        require(msg.sender == owner, "not fixture owner");
        priceOf[action][asset] = amount;
    }

    /// @notice Fixture-only: models a reduced or suppressed callback stipend (intake-3 / intake-4).
    function setCallbackGas(uint64 gas_) external {
        require(msg.sender == owner, "not fixture owner");
        callbackGas = gas_;
    }

    function request(bytes32 action, bytes calldata body, Callback calldata callback, address asset, uint256 amount)
        external
        payable
        returns (bytes32 requestId)
    {
        return _request(action, body, callback, bytes4(0), asset, amount);
    }

    function requestWithFailure(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) external payable returns (bytes32 requestId) {
        if (onFailure != bytes4(0) && callback.target == address(0)) {
            revert FailureHookWithoutTarget();
        }
        return _request(action, body, callback, onFailure, asset, amount);
    }

    function _request(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) private returns (bytes32 requestId) {
        uint256 price = priceOf[action][asset];
        if (price == 0) revert ActionNotSold(action, asset);
        if (amount < price) revert PriceNotMet(price, amount);
        if (body.length == 0) revert EmptyBody();
        if (body.length > MAX_BODY_BYTES) revert BodyTooLong(body.length);
        requestId = keccak256(abi.encode(block.chainid, address(this), ++nonce));
        requests[requestId] = Request(msg.sender, callback.target, callback.selector, false);
        if (onFailure != bytes4(0)) failureSelectorOf[requestId] = onFailure;
        if (asset == address(0)) {
            if (msg.value != amount) revert WrongValue(amount, msg.value);
            (bool ok,) = payTo.call{value: amount}("");
            if (!ok) revert ForwardFailed();
        } else {
            if (msg.value != 0) revert WrongValue(0, msg.value);
            _observeAllowance(asset);
            // Real Intake uses SafeERC20, including support for optional return data.
            (bool ok, bytes memory result) = asset.call(abi.encodeCall(IIMD.transferFrom, (msg.sender, payTo, amount)));
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(result, 32), mload(result))
                }
            }
            if (asset.code.length == 0 || (result.length != 0 && !abi.decode(result, (bool)))) {
                revert SafeERC20FailedOperation(asset);
            }
        }
        _observeRequest(action, body, asset, amount);
        emit Requested(requestId, msg.sender, action, body, callback.target, callback.selector, asset, amount);
        if (onFailure != bytes4(0)) emit FailureHookSet(requestId, onFailure);
    }

    function _observeAllowance(address asset) internal virtual {
        allowanceAtPull = IIMD(asset).allowance(msg.sender, address(this));
    }

    function _observeRequest(bytes32 action, bytes calldata body, address asset, uint256 amount) internal virtual {
        lastAction = action;
        lastBody = body;
        lastAsset = asset;
        lastAmount = amount;
    }

    function complete(bytes32 requestId, uint8 status, bytes32 resultHash, string calldata uri, bytes calldata args)
        external
    {
        if (msg.sender != writer) revert NotWriter();
        Request storage stored = requests[requestId];
        if (stored.payer == address(0)) revert UnknownRequest(requestId);
        if (stored.completed) revert AlreadyCompleted(requestId);
        stored.completed = true;
        bytes4 selector = stored.callbackSelector;
        if (status != 0) {
            selector = failureSelectorOf[requestId];
            if (selector != bytes4(0) && args.length != 0) {
                if (args.length < 64 || bytes32(args[0:32]) != requestId || uint256(bytes32(args[32:64])) != status) {
                    revert FailureArgsMismatch(requestId, status);
                }
            } else {
                selector = bytes4(0);
            }
        }
        bool delivered;
        if ((status == 0 || selector != bytes4(0)) && stored.callbackTarget != address(0)) {
            uint256 stipend = callbackGas;
            uint256 needed = stipend + stipend / 63 + 20_000;
            if (gasleft() < needed) revert CallbackGasShort(needed, gasleft());
            bytes memory data = bytes.concat(selector, args);
            address target = stored.callbackTarget;
            if (target.code.length > 0) {
                assembly ("memory-safe") {
                    delivered := call(stipend, target, 0, add(data, 0x20), mload(data), 0, 0)
                }
            }
        }
        lastDelivered = delivered;
        emit Completed(requestId, status, resultHash, uri, delivered);
    }
}
