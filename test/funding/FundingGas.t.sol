// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LifecycleFixture} from "../lifecycle/Fixture.sol";
import {UnavailablePrice} from "./FundingExit.t.sol";

interface FundingGasVm {
    function cool(address target) external;
}

abstract contract FundingGasFixture is LifecycleFixture {
    event log_named_uint(string key, uint256 value);

    function prepare(uint256 backlog) internal {
        contribute(ALICE, "start", PRICE, true);
        for (uint256 i; i < backlog; ++i) contribute(ALICE, "queued", MIN, false);
        vm.warp(block.timestamp + 1 days);
        vm.etch(address(intake), type(UnavailablePrice).runtimeCode);
    }

    function measure() internal {
        FundingGasVm(address(vm)).cool(address(site));
        FundingGasVm(address(vm)).cool(address(imd));
        vm.prank(ALICE);
        uint256 before = gasleft();
        uint256 amount = site.refund(2);
        uint256 used = before - gasleft();
        emit log_named_uint("cold single-credit refund gas", used);
        require(amount == MIN && used < 180_000, "refund gas bound");
        require(site.totalRefunded() == MIN && site.attemptCount() == 1, "refund bought a job");
        account();
    }
}

contract FundingSingleCreditGasTest is FundingGasFixture {
    function setUp() public override {
        super.setUp();
        prepare(1);
    }

    function testSingleCreditGas() public { measure(); }
}

contract FundingBacklogGasTest is FundingGasFixture {
    function setUp() public override {
        super.setUp();
        prepare(501);
    }

    function testSingleCreditGasWith501WishBacklog() public { measure(); }
}
