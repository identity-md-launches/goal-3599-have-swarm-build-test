// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../src/Changeme.sol";

contract SizeTest {
    function test_ChangemeRuntimeSize() public {
        Changeme site = new Changeme();
        require(address(site).code.length <= 23_400, "Changeme runtime exceeds 23,400 bytes");
    }
}
