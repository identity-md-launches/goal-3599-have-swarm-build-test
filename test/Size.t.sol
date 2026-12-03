// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../src/Changeme.sol";

contract SizeTest {
    function test_ChangemeRuntimeSize() public {
        Changeme site = new Changeme();
        require(address(site).code.length <= 23_800, "Changeme runtime exceeds 23,800 bytes");
    }
}
