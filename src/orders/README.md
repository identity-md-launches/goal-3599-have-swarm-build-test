# Rebuild orders

Import `WishOrders` from `src/orders/WishOrders.sol`. The internal pure library is compiled into the controller.

| Helper | Controller use |
| --- | --- |
| `validateWish(string memory wish)` | Validate before collecting payment, recording the wish or minting its receipt. Reverts on invalid input. |
| `open(string[] memory wishes) returns (bytes32 action, bytes memory body)` | Encode the first build with skill `build-website` and IPFS name `made-by-chat`. |
| `continueFrom(string memory parentJobId, string[] memory wishes) returns (bytes32 action, bytes memory body)` | Encode a later build with the same skill, boolean `ipfs: true` and the current project head as `parentJobId`. |

Use the returned action for `IntakeBinding.price(action)` and pass the pair to `IntakeBinding.submit(action, body, expectedPrice)`. Both encoders preserve wish order and revalidate every wish. The controller supplies the latest head and is responsible for its provenance and freshness. The encoder checks only the lowercase hexadecimal UUID shape (8-4-4-4-12). An Intake request ID uses a different format.

Each request takes 1–50 wishes. The controller can use `MAX_WISHES` to bound round accumulation before taking a contribution. Each wish takes 1–140 bytes inclusive (`MAX_WISH_BYTES`) and must contain at least one ASCII lowercase letter or digit. The allowlist consists of lowercase ASCII letters, digits, ASCII space and these punctuation bytes:

```text
. , ! ? ' - : ; ( ) "
```

The objective has a fixed design and safety brief followed by a `[WISHES]` block with one wish per line. Raw wishes cannot contain brackets or line breaks. Backslashes are rejected (finding receipt-1), so no wish can spell a JSON escape such as `\n` or `\u0062`; the only byte the encoder escapes is the double quote, written as `\"`. The brief limits wishes to visible page content and excludes wallet connections, signing prompts and forms asking for keys or passwords. The brief guides the builder. The host's iframe sandbox remains a separate runtime boundary.

The worst-case valid wish expands to 279 bytes in JSON because its required letter or digit occupies one byte. Each delimiter newline takes two bytes in JSON. Both request variants fit the binding's 16,384-byte body limit at the maximum wish count.
