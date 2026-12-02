// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Callback names used by IntakeBinding; Intake accepts payer-chosen selectors.
interface IIntakeReceiver {
    /// @dev uri locates the result document, NOT necessarily the built website.
    function onResult(bytes32 requestId, bytes32 resultHash, string calldata uri) external;

    /// @dev Status is nonzero; signatures are currently empty for job failures.
    function onFailure(
        bytes32 requestId,
        uint8 status,
        bytes32 reason,
        uint16 agreed,
        uint16 answered,
        bytes calldata signature
    ) external;
}
