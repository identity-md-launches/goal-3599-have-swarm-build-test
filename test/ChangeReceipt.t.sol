// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ChangeReceipt} from "../src/receipt/ChangeReceipt.sol";
import {ERC721, IERC721Receiver} from "../src/receipt/ERC721.sol";
import {ReceiptArt} from "../src/receipt/ReceiptArt.sol";

interface ReceiptVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function prank(address) external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
}

/// @dev Concrete harness: exposes the internal mint the way the controller will use it.
contract ReceiptHarness is ChangeReceipt {
    function mint(address to, string calldata wish, uint256 round, uint256 paid) external returns (uint256) {
        return _mintReceipt(to, wish, round, paid);
    }
}

contract GoodReceiver is IERC721Receiver {
    address public lastOperator;
    address public lastFrom;
    uint256 public lastId;
    bytes public lastData;

    function onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)
        external
        returns (bytes4)
    {
        lastOperator = operator;
        lastFrom = from;
        lastId = tokenId;
        lastData = data;
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract WrongReceiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0xdeadbeef;
    }
}

contract RevertingReceiver {
    error Nope();

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        revert Nope();
    }
}

contract NoHookContract {}

contract ChangeReceiptTest {
    ReceiptVm internal constant vm = ReceiptVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);

    ReceiptHarness internal nft;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA201);

    function setUp() public {
        nft = new ReceiptHarness();
    }

    // ---------------------------------------------------------------- metadata / interfaces

    function test_NameSymbol() public view {
        _eq(nft.name(), "changeme");
        _eq(nft.symbol(), "CHANGE");
        require(nft.totalSupply() == 0, "supply");
    }

    function test_SupportsInterface() public view {
        require(nft.supportsInterface(0x01ffc9a7), "165");
        require(nft.supportsInterface(0x80ac58cd), "721");
        require(nft.supportsInterface(0x5b5e139f), "metadata");
        require(!nft.supportsInterface(0xffffffff), "ffffffff");
        require(!nft.supportsInterface(0x780e9d63), "enumerable not claimed");
        require(!nft.supportsInterface(0x2a55205a), "no royalties");
    }

    function test_NoPublicMintOrOwnerSurface() public {
        // Selectors that must not exist on the receipt base.
        bytes4[6] memory banned = [
            bytes4(keccak256("mint(address,uint256)")),
            bytes4(keccak256("owner()")),
            bytes4(keccak256("pause()")),
            bytes4(keccak256("burn(uint256)")),
            bytes4(keccak256("royaltyInfo(uint256,uint256)")),
            bytes4(keccak256("upgradeTo(address)"))
        ];
        for (uint256 i; i < banned.length; ++i) {
            (bool ok,) = address(nft).call(abi.encodeWithSelector(banned[i], address(this), 1));
            require(!ok, "unexpected selector");
        }
    }

    // ---------------------------------------------------------------- minting

    function test_MintRecordsOriginalAttribution() public {
        vm.warp(1_800_000_000);
        vm.recordLogs();
        uint256 id = nft.mint(ALICE, "make it rain, please!", 7, 0.1 ether);
        require(id == 1, "first id");
        require(nft.totalSupply() == 1, "supply");
        require(nft.ownerOf(1) == ALICE, "owner");
        require(nft.balanceOf(ALICE) == 1, "balance");
        ChangeReceipt.Receipt memory r = nft.receiptOf(1);
        require(r.contributor == ALICE, "contributor");
        require(r.round == 7, "round");
        require(r.paid == 0.1 ether, "paid");
        require(r.mintedAt == 1_800_000_000, "time");
        _eq(r.wish, "make it rain, please!");
        _eq(nft.wishOf(1), "make it rain, please!");
        require(nft.contributorOf(1) == ALICE, "contributorOf");
        require(nft.roundOf(1) == 7, "roundOf");

        ReceiptVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2, "two logs");
        require(logs[0].topics[0] == keccak256("Transfer(address,address,uint256)"), "transfer topic");
        require(logs[0].topics[1] == bytes32(0), "from zero");
        require(logs[0].topics[2] == bytes32(uint256(uint160(ALICE))), "to alice");
        require(logs[0].topics[3] == bytes32(uint256(1)), "id");
        require(
            logs[1].topics[0] == keccak256("ReceiptMinted(uint256,address,uint256,uint256,string)"), "receipt topic"
        );
        require(logs[1].topics[3] == bytes32(uint256(7)), "round topic");
        (uint256 paid, string memory wish) = abi.decode(logs[1].data, (uint256, string));
        require(paid == 0.1 ether, "log paid");
        _eq(wish, "make it rain, please!");
    }

    function test_SequentialIdsNoCap() public {
        for (uint256 i = 1; i <= 25; ++i) {
            require(nft.mint(i % 2 == 0 ? ALICE : BOB, "more blue", i, 1) == i, "seq");
        }
        require(nft.totalSupply() == 25, "supply");
        require(nft.balanceOf(ALICE) == 12 && nft.balanceOf(BOB) == 13, "balances");
    }

    function test_MintToContractWithoutHookSucceeds() public {
        // Plain mint: a contributor contract cannot block its own receipt or re-enter.
        NoHookContract c = new NoHookContract();
        uint256 id = nft.mint(address(c), "hi", 1, 1);
        require(nft.ownerOf(id) == address(c), "owner");
        RevertingReceiver r = new RevertingReceiver();
        id = nft.mint(address(r), "hi", 1, 1);
        require(nft.ownerOf(id) == address(r), "owner2");
    }

    function test_MintRejects() public {
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidReceiver.selector, address(0)));
        nft.mint(address(0), "x", 1, 1);
        vm.expectRevert(abi.encodeWithSelector(ChangeReceipt.EmptyWish.selector));
        nft.mint(ALICE, "", 1, 1);
        string memory long = string(new bytes(141));
        vm.expectRevert(abi.encodeWithSelector(ChangeReceipt.WishTooLong.selector, 141));
        nft.mint(ALICE, long, 1, 1);
        vm.expectRevert(abi.encodeWithSelector(ChangeReceipt.RoundTooLarge.selector, uint256(type(uint64).max) + 1));
        nft.mint(ALICE, "x", uint256(type(uint64).max) + 1, 1);
        vm.expectRevert(abi.encodeWithSelector(ChangeReceipt.PaidTooLarge.selector, uint256(type(uint128).max) + 1));
        nft.mint(ALICE, "x", 1, uint256(type(uint128).max) + 1);
        // exactly at the limits works
        bytes memory max = new bytes(140);
        for (uint256 i; i < 140; ++i) {
            max[i] = "a";
        }
        nft.mint(ALICE, string(max), type(uint64).max, type(uint128).max);
        require(nft.totalSupply() == 1, "one minted");
    }

    function test_NonexistentTokenQueriesRevert() public {
        bytes memory err = abi.encodeWithSelector(ERC721.ERC721NonexistentToken.selector, 1);
        vm.expectRevert(err);
        nft.ownerOf(1);
        vm.expectRevert(err);
        nft.getApproved(1);
        vm.expectRevert(err);
        nft.tokenURI(1);
        vm.expectRevert(err);
        nft.receiptOf(1);
        vm.expectRevert(err);
        nft.wishOf(1);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidOwner.selector, address(0)));
        nft.balanceOf(address(0));
    }

    // ---------------------------------------------------------------- transfers

    function test_TransferKeepsOriginalAttribution() public {
        nft.mint(ALICE, "add a cat", 3, 5);
        vm.prank(ALICE);
        nft.transferFrom(ALICE, BOB, 1);
        require(nft.ownerOf(1) == BOB, "owner");
        require(nft.balanceOf(ALICE) == 0 && nft.balanceOf(BOB) == 1, "balances");
        require(nft.contributorOf(1) == ALICE, "contributor stays");
        _eq(nft.wishOf(1), "add a cat");
        require(nft.roundOf(1) == 3, "round stays");
        string memory before = nft.tokenURI(1);
        vm.prank(BOB);
        nft.transferFrom(BOB, CAROL, 1);
        _eq(nft.tokenURI(1), before);
    }

    function test_TransferRejects() public {
        nft.mint(ALICE, "x", 1, 1);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InsufficientApproval.selector, BOB, 1));
        nft.transferFrom(ALICE, BOB, 1);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721IncorrectOwner.selector, BOB, 1, ALICE));
        nft.transferFrom(BOB, CAROL, 1);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidReceiver.selector, address(0)));
        nft.transferFrom(ALICE, address(0), 1);
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721NonexistentToken.selector, 2));
        nft.transferFrom(ALICE, BOB, 2);
    }

    function test_SelfTransfer() public {
        nft.mint(ALICE, "x", 1, 1);
        vm.prank(ALICE);
        nft.transferFrom(ALICE, ALICE, 1);
        require(nft.balanceOf(ALICE) == 1 && nft.ownerOf(1) == ALICE, "self");
    }

    // ---------------------------------------------------------------- approvals

    function test_ApproveAndTransferClearsApproval() public {
        nft.mint(ALICE, "x", 1, 1);
        vm.prank(ALICE);
        nft.approve(BOB, 1);
        require(nft.getApproved(1) == BOB, "approved");
        vm.prank(BOB);
        nft.transferFrom(ALICE, CAROL, 1);
        require(nft.ownerOf(1) == CAROL, "owner");
        require(nft.getApproved(1) == address(0), "cleared");
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InsufficientApproval.selector, BOB, 1));
        nft.transferFrom(CAROL, BOB, 1);
    }

    function test_ApproveRejectsStranger() public {
        nft.mint(ALICE, "x", 1, 1);
        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidApprover.selector, BOB));
        nft.approve(BOB, 1);
    }

    function test_OperatorApprovals() public {
        nft.mint(ALICE, "x", 1, 1);
        vm.prank(ALICE);
        nft.setApprovalForAll(BOB, true);
        require(nft.isApprovedForAll(ALICE, BOB), "operator");
        // operator may approve on owner's behalf
        vm.prank(BOB);
        nft.approve(CAROL, 1);
        require(nft.getApproved(1) == CAROL, "op approve");
        vm.prank(BOB);
        nft.transferFrom(ALICE, BOB, 1);
        require(nft.ownerOf(1) == BOB, "op transfer");
        vm.prank(ALICE);
        nft.setApprovalForAll(BOB, false);
        require(!nft.isApprovedForAll(ALICE, BOB), "revoked");
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidOperator.selector, address(0)));
        nft.setApprovalForAll(address(0), true);
    }

    // ---------------------------------------------------------------- safe transfers

    function test_SafeTransferToEOAAndReceiver() public {
        nft.mint(ALICE, "x", 1, 1);
        nft.mint(ALICE, "y", 1, 1);
        vm.prank(ALICE);
        nft.safeTransferFrom(ALICE, BOB, 1);
        require(nft.ownerOf(1) == BOB, "eoa");

        GoodReceiver good = new GoodReceiver();
        vm.prank(ALICE);
        nft.safeTransferFrom(ALICE, address(good), 2, hex"c0ffee");
        require(nft.ownerOf(2) == address(good), "receiver");
        require(good.lastOperator() == ALICE && good.lastFrom() == ALICE && good.lastId() == 2, "hook args");
        require(keccak256(good.lastData()) == keccak256(hex"c0ffee"), "data");
    }

    function test_SafeTransferRejectsBadReceivers() public {
        nft.mint(ALICE, "x", 1, 1);
        WrongReceiver wrong = new WrongReceiver();
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidReceiver.selector, address(wrong)));
        nft.safeTransferFrom(ALICE, address(wrong), 1);

        NoHookContract none = new NoHookContract();
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC721.ERC721InvalidReceiver.selector, address(none)));
        nft.safeTransferFrom(ALICE, address(none), 1);

        RevertingReceiver rev = new RevertingReceiver();
        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(RevertingReceiver.Nope.selector));
        nft.safeTransferFrom(ALICE, address(rev), 1, "");
        require(nft.ownerOf(1) == ALICE, "unchanged");
    }

    // ---------------------------------------------------------------- keepsake metadata

    function test_TokenURIIsOnchainJsonWithWish() public {
        nft.mint(ALICE, "make the cat <bigger> & \"louder\"", 4, 0.5 ether);
        string memory uri = nft.tokenURI(1);
        bytes memory prefix = "data:application/json;base64,";
        require(_startsWith(bytes(uri), prefix), "prefix");
        bytes memory json = _b64decode(_slice(bytes(uri), prefix.length));
        require(_contains(json, '"name":"changeme #1"'), "name");
        require(_contains(json, '"description":"make the cat <bigger> & \\"louder\\""'), "escaped description");
        require(_contains(json, '"trait_type":"round","display_type":"number","value":4}'), "round");
        require(_contains(json, '"value":"500000000000000000"'), "paid");
        require(_contains(json, '"value":"0x00000000000000000000000000000000000a11ce"'), "contributor");

        bytes memory svg = _decodeSvg(json);
        require(_startsWith(svg, '<svg xmlns="http://www.w3.org/2000/svg"'), "svg");
        require(_contains(svg, "#BFE3FF"), "light blue");
        require(_contains(svg, ">make the cat &lt;bigger&gt; &amp; </tspan>"), "escaped svg line 1");
        require(_contains(svg, ">&quot;louder&quot;</tspan>"), "escaped svg line 2");
        require(_contains(svg, "round 4"), "round label");
        require(!_contains(svg, "<bigger>"), "no raw markup");
    }

    function test_ImageWrapsWholeMaximumLengthWish() public {
        bytes memory w = new bytes(140);
        for (uint256 i; i < 140; ++i) {
            w[i] = bytes1(uint8(97 + (i % 26)));
        }
        nft.mint(ALICE, string(w), 1, 1);
        bytes memory svg = _decodeSvg(_b64decode(_slice(bytes(nft.tokenURI(1)), 29)));
        uint256 count;
        for (uint256 i; i + 6 <= svg.length; ++i) {
            if (_eqAt(svg, i, "<tspan")) ++count;
        }
        require(count == 6, "six lines");
        require(!_contains(svg, "..."), "max wish shown in full");
        require(_contains(svg, ">abcdefghijklmnopqrstuvwx</tspan>"), "first line");
        require(_contains(svg, ">qrstuvwxyzabcdefghij</tspan>"), "last line is the tail");
    }

    function test_EscapingOfControlAndNonAscii() public pure {
        bytes memory j = ReceiptArt.escapeJson(string(hex"610a5c22e282ac"));
        require(keccak256(j) == keccak256(bytes('a?\\\\\\"???')), "json");
        bytes memory x = ReceiptArt.escapeXml(hex"273c09");
        require(keccak256(x) == keccak256(bytes("&#39;&lt;?")), "xml");
    }

    function test_Base64Vectors() public pure {
        _eq(ReceiptArt.base64(""), "");
        _eq(ReceiptArt.base64("f"), "Zg==");
        _eq(ReceiptArt.base64("fo"), "Zm8=");
        _eq(ReceiptArt.base64("foo"), "Zm9v");
        _eq(ReceiptArt.base64("foob"), "Zm9vYg==");
        _eq(ReceiptArt.base64("fooba"), "Zm9vYmE=");
        _eq(ReceiptArt.base64("foobar"), "Zm9vYmFy");
        _eq(ReceiptArt.toString(0), "0");
        _eq(ReceiptArt.toString(1234567890), "1234567890");
        _eq(
            ReceiptArt.toString(type(uint256).max),
            "115792089237316195423570985008687907853269984665640564039457584007913129639935"
        );
        _eq(ReceiptArt.toHexString(address(uint160(type(uint160).max))), "0xffffffffffffffffffffffffffffffffffffffff");
    }

    function testFuzz_Base64RoundTrip(bytes memory data) public pure {
        require(keccak256(_b64decode(bytes(ReceiptArt.base64(data)))) == keccak256(data), "base64 round trip");
    }

    function testFuzz_MintTransferAttribution(address to, address next, uint64 round, uint128 paid) public {
        if (to == address(0) || next == address(0)) return;
        uint256 id = nft.mint(to, "fuzz wish", round, paid);
        vm.prank(to);
        nft.transferFrom(to, next, id);
        require(nft.ownerOf(id) == next, "owner");
        ChangeReceipt.Receipt memory r = nft.receiptOf(id);
        require(r.contributor == to && r.round == round && r.paid == paid, "attribution");
        bytes memory json = _b64decode(_slice(bytes(nft.tokenURI(id)), 29));
        require(_contains(json, '"description":"fuzz wish"'), "wish in uri");
    }

    // ---------------------------------------------------------------- helpers

    function _decodeSvg(bytes memory json) internal pure returns (bytes memory) {
        bytes memory imgPrefix = '"image":"data:image/svg+xml;base64,';
        uint256 at = _indexOf(json, imgPrefix);
        require(at != type(uint256).max, "image");
        uint256 start = at + imgPrefix.length;
        uint256 end = start;
        while (json[end] != '"') ++end;
        return _b64decode(_range(json, start, end));
    }

    function _eq(string memory a, string memory b) internal pure {
        require(keccak256(bytes(a)) == keccak256(bytes(b)), string.concat("got: ", a));
    }

    function _startsWith(bytes memory s, bytes memory p) internal pure returns (bool) {
        return s.length >= p.length && _eqAt(s, 0, p);
    }

    function _eqAt(bytes memory s, uint256 at, bytes memory p) internal pure returns (bool) {
        if (at + p.length > s.length) return false;
        for (uint256 i; i < p.length; ++i) {
            if (s[at + i] != p[i]) return false;
        }
        return true;
    }

    function _indexOf(bytes memory s, bytes memory p) internal pure returns (uint256) {
        if (p.length > s.length) return type(uint256).max;
        for (uint256 i; i + p.length <= s.length; ++i) {
            if (_eqAt(s, i, p)) return i;
        }
        return type(uint256).max;
    }

    function _contains(bytes memory s, bytes memory p) internal pure returns (bool) {
        return _indexOf(s, p) != type(uint256).max;
    }

    function _slice(bytes memory s, uint256 from) internal pure returns (bytes memory) {
        return _range(s, from, s.length);
    }

    function _range(bytes memory s, uint256 from, uint256 to) internal pure returns (bytes memory out) {
        out = new bytes(to - from);
        for (uint256 i; i < out.length; ++i) {
            out[i] = s[from + i];
        }
    }

    function _b64val(bytes1 c) internal pure returns (uint256) {
        uint8 v = uint8(c);
        if (v >= 65 && v <= 90) return v - 65;
        if (v >= 97 && v <= 122) return v - 71;
        if (v >= 48 && v <= 57) return v + 4;
        if (c == "+") return 62;
        if (c == "/") return 63;
        revert("bad b64");
    }

    function _b64decode(bytes memory s) internal pure returns (bytes memory out) {
        require(s.length % 4 == 0, "b64 len");
        uint256 pad;
        if (s.length > 0 && s[s.length - 1] == "=") pad++;
        if (s.length > 1 && s[s.length - 2] == "=") pad++;
        out = new bytes((s.length / 4) * 3 - pad);
        uint256 j;
        for (uint256 i; i < s.length; i += 4) {
            uint256 n = (_b64val(s[i]) << 18) | (_b64val(s[i + 1]) << 12)
                | (s[i + 2] == "=" ? 0 : _b64val(s[i + 2]) << 6) | (s[i + 3] == "=" ? 0 : _b64val(s[i + 3]));
            if (j < out.length) out[j++] = bytes1(uint8(n >> 16));
            if (j < out.length) out[j++] = bytes1(uint8(n >> 8));
            if (j < out.length) out[j++] = bytes1(uint8(n));
        }
    }
}
