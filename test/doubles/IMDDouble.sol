// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IIMD} from "../../src/protocol/IIMD.sol";

/// @notice LOCAL TEST ONLY: the ERC-20 behavior used by mainnet IMD's inherited OZ ERC20.
/// @dev Omits bridging and administration. Mint and failure switches are fixture controls.
contract IMDDouble is IIMD {
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;
    uint256 public approvalCalls;
    bool public failApprove;
    bool public failTransferFrom;
    uint8 public transferMode; // 1 false, 2 revert, 3 no-op, 4 short debit, 5 short receipt
    address public transferHook;
    bytes public transferHookData;
    bytes public hookResult;
    bool public hookSucceeded;

    error ERC20InvalidSender(address sender);
    error ERC20InvalidReceiver(address receiver);
    error ERC20InvalidApprover(address approver);
    error ERC20InvalidSpender(address spender);
    error ERC20InsufficientBalance(address sender, uint256 balance, uint256 needed);
    error ERC20InsufficientAllowance(address spender, uint256 allowance, uint256 needed);

    function mint(address to, uint256 amount) external {
        if (to == address(0)) revert ERC20InvalidReceiver(to);
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function setFailures(bool approve_, bool transferFrom_) external {
        failApprove = approve_;
        failTransferFrom = transferFrom_;
    }

    function setTransferMode(uint8 mode) external {
        transferMode = mode;
    }

    function setTransferHook(address target, bytes calldata data) external {
        transferHook = target;
        transferHookData = data;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        if (failApprove) return false;
        if (spender == address(0)) revert ERC20InvalidSpender(spender);
        allowance[msg.sender][spender] = amount;
        ++approvalCalls;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (transferMode == 1) return false;
        if (transferMode == 2) revert("fixture transfer failure");
        if (transferMode == 3) return true;
        if (transferHook != address(0)) {
            (hookSucceeded, hookResult) = transferHook.call(transferHookData);
        }
        if (transferMode == 4) {
            _transfer(msg.sender, to, amount - 1);
            return true;
        }
        _transfer(msg.sender, to, amount);
        if (transferMode == 5) {
            --balanceOf[to];
            --totalSupply;
        }
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        uint256 available = allowance[from][msg.sender];
        if (available != type(uint256).max) {
            if (available < amount) revert ERC20InsufficientAllowance(msg.sender, available, amount);
            unchecked {
                allowance[from][msg.sender] = available - amount;
            }
        }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) private {
        if (from == address(0)) revert ERC20InvalidSender(from);
        if (to == address(0)) revert ERC20InvalidReceiver(to);
        uint256 available = balanceOf[from];
        if (available < amount) revert ERC20InsufficientBalance(from, available, amount);
        unchecked {
            balanceOf[from] = available - amount;
        }
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}
