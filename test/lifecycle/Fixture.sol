// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Changeme} from "../../src/Changeme.sol";
import {IntakeDouble} from "../doubles/IntakeDouble.sol";
import {IMDDouble} from "../doubles/IMDDouble.sol";

interface LifecycleVm {
    function chainId(uint256 id) external;
    function etch(address target, bytes calldata code) external;
    function prank(address sender) external;
    function warp(uint256 time) external;
    function expectRevert(bytes calldata data) external;
}

abstract contract LifecycleFixture {
    LifecycleVm internal constant vm = LifecycleVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    IntakeDouble internal constant intake = IntakeDouble(0xa43e6F75ee006411F79Ac1C84120606C2330DE82);
    IMDDouble internal constant imd = IMDDouble(0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7);
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant SPONSOR = address(0xCA11);
    address internal constant PAYEE = address(0xFEED);
    address internal constant WRITER = address(0xABCD);
    bytes32 internal constant OPEN = "job.open@job-1";
    bytes32 internal constant CONTINUE = "job.continue@job-1";
    uint256 internal constant MIN = 0.1 ether;
    uint256 internal constant PRICE = 0.5 ether;
    string internal constant JOB1 = "11111111-1111-1111-1111-111111111111";
    string internal constant JOB2 = "22222222-2222-2222-2222-222222222222";
    string internal constant JOB3 = "33333333-3333-3333-3333-333333333333";
    string internal constant URI = "https://results.example/round.json";

    Changeme internal site;

    function setUp() public virtual {
        vm.chainId(1);
        vm.warp(2 days);
        vm.etch(address(imd), type(IMDDouble).runtimeCode);
        vm.etch(address(intake), type(IntakeDouble).runtimeCode);
        intake.initialize(PAYEE, WRITER);
        intake.setPrice(OPEN, address(imd), PRICE);
        intake.setPrice(CONTINUE, address(imd), PRICE);
        site = new Changeme();
        fund(ALICE);
        fund(BOB);
        fund(SPONSOR);
    }

    function fund(address payer) private {
        imd.mint(payer, 100 ether);
        vm.prank(payer);
        imd.approve(address(site), 100 ether);
    }

    function contribute(address payer, string memory wish, uint256 amount, bool expectedSent) internal {
        uint256 previousSupply = site.totalSupply();
        uint256 previousBalance = imd.balanceOf(payer);
        uint256 roundId = site.openRound();
        vm.prank(payer);
        (uint256 token, bool sent) = site.contribute(wish, amount, type(uint256).max);
        require(sent == expectedSent, "unexpected dispatch");
        require(token == previousSupply + 1 && site.totalSupply() == token, "one sequential receipt");
        require(site.ownerOf(token) == payer && site.contributorOf(token) == payer, "receipt attribution");
        require(site.roundOf(token) == roundId && site.receiptOf(token).paid == amount, "receipt round or amount");
        same(site.wishOf(token), wish);
        require(imd.balanceOf(payer) == previousBalance - amount, "contributor debit");
        account();
    }

    function document(string memory job) internal pure returns (bytes memory) {
        return abi.encodePacked('{"nested":{"jobId":"ignored"},"jobId":"', job, '"}');
    }

    function success(bytes32 request, bytes memory doc) internal {
        bytes32 hash = keccak256(doc);
        vm.prank(WRITER);
        intake.complete(request, 0, hash, URI, abi.encode(request, hash, URI));
        require(intake.lastDelivered(), "success callback failed within stipend");
    }

    function failure(bytes32 request, uint8 status) internal {
        bytes32 reason = keccak256("fixture failure");
        bytes memory args = abi.encode(request, status, reason, uint16(0), uint16(0), bytes(""));
        vm.prank(WRITER);
        intake.complete(request, status, bytes32(0), "", args);
        require(intake.lastDelivered(), "failure callback failed within stipend");
    }

    function publishFirst() internal returns (bytes32 request) {
        contribute(ALICE, "add a sky", PRICE, true);
        request = site.attempt(1).requestId;
        success(request, document(JOB1));
        site.proveJob(1, document(JOB1));
    }

    function account() internal view {
        require(
            site.totalContributed() + site.totalSponsored() == site.openPool() + site.totalSpent() + site.totalRefunded(),
            "IMD ledger"
        );
        require(imd.balanceOf(address(site)) == site.openPool(), "pool balance");
        require(imd.balanceOf(PAYEE) == site.totalSpent(), "payee balance");
        require(imd.allowance(address(site), address(intake)) == 0, "dirty allowance");
    }

    function order(bytes32 action, uint256 price) internal view {
        require(intake.lastAction() == action && intake.lastAsset() == address(imd), "wrong order");
        require(intake.lastAmount() == price && intake.allowanceAtPull() == price, "payment or allowance not exact");
        account();
    }

    function contains(bytes memory body, bytes memory fragment) internal pure {
        for (uint256 i; i + fragment.length <= body.length; ++i) {
            uint256 j;
            while (j < fragment.length && body[i + j] == fragment[j]) ++j;
            if (j == fragment.length) return;
        }
        revert("order body missing field");
    }

    function same(string memory actual, string memory expected) internal pure {
        require(keccak256(bytes(actual)) == keccak256(bytes(expected)), "unexpected string");
    }

    function version(uint256 id, uint256 roundId, uint256 attemptId, bytes32 request, string memory job) internal view {
        (uint256 r, uint256 a, bytes32 q, bytes32 hash, string memory proved) = site.version(id);
        require(r == roundId && a == attemptId && q == request, "version linkage");
        require(hash == keccak256(document(job)) && site.round(r).version == id, "version commitment");
        same(proved, job);
    }

    function archivedWish(uint256 roundId, uint256 index, uint256 id, string memory wish) internal view {
        (uint256[] memory ids, string[] memory wishes) = site.roundWishes(roundId);
        require(ids[index] == id && site.roundOf(id) == roundId, "archive receipt linkage");
        same(wishes[index], wish);
    }
}
