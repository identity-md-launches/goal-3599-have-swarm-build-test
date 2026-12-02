# changeme receipt (src/receipt)

`ChangeReceipt` is the abstract ERC-721 base ("changeme" / "CHANGE") that the single deployed
`Changeme` contract inherits. It is dependency-free (own `ERC721.sol`, `ReceiptArt.sol`).

## Interface for the round controller

```solidity
import {ChangeReceipt} from "./receipt/ChangeReceipt.sol";
contract Changeme is ChangeReceipt, IIntakeReceiver { ... }

// internal, the only mint path; call after taking payment, validate the wish first (WishOrders)
function _mintReceipt(address contributor, string memory wish, uint256 round, uint256 paid)
    internal returns (uint256 tokenId);   // ids 1,2,3,... ; reverts EmptyWish, WishTooLong(>140),
                                          // RoundTooLarge(>uint64), PaidTooLarge(>uint128), zero address
```

- Plain mint (no `onERC721Received` call): a contributor's contract cannot block or re-enter a
  contribution. `safeTransferFrom` does run the receiver check.
- Emits `Transfer(0, contributor, id)` and
  `ReceiptMinted(uint256 indexed tokenId, address indexed contributor, uint256 indexed round, uint256 paid, string wish)`.
- If the controller overrides `supportsInterface` (e.g. to add more interfaces), call `super`.

## Public reads

`name`, `symbol`, `balanceOf`, `ownerOf`, `getApproved`, `isApprovedForAll`, `approve`,
`setApprovalForAll`, `transferFrom`, `safeTransferFrom` (both), `supportsInterface`
(0x01ffc9a7, 0x80ac58cd, 0x5b5e139f), `tokenURI`, `totalSupply`, `MAX_WISH_BYTES` (140),
`receiptOf(id) -> (contributor, round, mintedAt, paid, wish)`, `wishOf`, `contributorOf`, `roundOf`.

Attribution never changes on transfer. `tokenURI` is a base64 JSON data URI with an on-chain SVG
card (#BFE3FF background, the wish wrapped at 24 chars x 6 lines, round, token id); wish bytes are
escaped for XML and JSON, and non-printable bytes render as `?`.

No owner, supply cap, royalties, pause, fees, burn or upgrade path.
