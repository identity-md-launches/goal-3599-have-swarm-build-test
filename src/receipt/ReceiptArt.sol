// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Fully on-chain keepsake rendering for changeme receipts: JSON metadata + SVG image,
/// both base64 data URIs. Every user byte is escaped for its context (XML, then JSON).
library ReceiptArt {
    bytes internal constant B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    uint256 internal constant LINE_CHARS = 24;
    uint256 internal constant MAX_LINES = 6;

    function tokenURI(uint256 tokenId, address contributor, uint256 round, uint256 paid, string memory wish)
        internal
        pure
        returns (string memory)
    {
        string memory id = toString(tokenId);
        string memory svg = image(tokenId, round, wish);
        bytes memory json = abi.encodePacked(
            '{"name":"changeme #',
            id,
            '","description":"',
            escapeJson(wish),
            '","image":"data:image/svg+xml;base64,',
            base64(bytes(svg)),
            '","attributes":[{"trait_type":"round","display_type":"number","value":',
            toString(round),
            '},{"trait_type":"paid (IMD wei)","value":"',
            toString(paid),
            '"},{"trait_type":"contributor","value":"',
            toHexString(contributor),
            '"}]}'
        );
        return string(abi.encodePacked("data:application/json;base64,", base64(json)));
    }

    function image(uint256 tokenId, uint256 round, string memory wish) internal pure returns (string memory) {
        return string(
            abi.encodePacked(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400" font-family="monospace">',
                '<rect width="400" height="400" fill="#BFE3FF"/>',
                '<text x="24" y="44" font-size="22" font-weight="bold" fill="#000">changeme</text>',
                '<text x="376" y="44" font-size="16" text-anchor="end" fill="#000">#',
                toString(tokenId),
                "</text>",
                '<text x="24" y="110" font-size="20" fill="#000">',
                _lines(bytes(wish)),
                "</text>",
                '<text x="24" y="372" font-size="14" fill="#000">round ',
                toString(round),
                "</text></svg>"
            )
        );
    }

    /// @dev Splits the wish into fixed-width tspans; anything beyond MAX_LINES is ellipsised.
    function _lines(bytes memory w) private pure returns (bytes memory out) {
        uint256 n = w.length;
        for (uint256 line; line < MAX_LINES && line * LINE_CHARS < n; ++line) {
            uint256 start = line * LINE_CHARS;
            uint256 end = start + LINE_CHARS;
            bool cut = false;
            if (end > n) end = n;
            if (line == MAX_LINES - 1 && end < n) cut = true;
            bytes memory chunk = new bytes(end - start);
            for (uint256 i; i < chunk.length; ++i) {
                chunk[i] = w[start + i];
            }
            out = abi.encodePacked(
                out,
                '<tspan x="24" dy="',
                line == 0 ? "0" : "28",
                '">',
                escapeXml(chunk),
                cut ? "..." : "",
                "</tspan>"
            );
        }
    }

    function escapeXml(bytes memory s) internal pure returns (bytes memory out) {
        for (uint256 i; i < s.length; ++i) {
            bytes1 c = s[i];
            if (c == "&") out = abi.encodePacked(out, "&amp;");
            else if (c == "<") out = abi.encodePacked(out, "&lt;");
            else if (c == ">") out = abi.encodePacked(out, "&gt;");
            else if (c == '"') out = abi.encodePacked(out, "&quot;");
            else if (c == "'") out = abi.encodePacked(out, "&#39;");
            else if (uint8(c) < 0x20 || uint8(c) > 0x7e) out = abi.encodePacked(out, "?");
            else out = abi.encodePacked(out, c);
        }
    }

    function escapeJson(string memory str) internal pure returns (bytes memory out) {
        bytes memory s = bytes(str);
        for (uint256 i; i < s.length; ++i) {
            bytes1 c = s[i];
            if (c == '"') out = abi.encodePacked(out, '\\"');
            else if (c == "\\") out = abi.encodePacked(out, "\\\\");
            else if (uint8(c) < 0x20 || uint8(c) > 0x7e) out = abi.encodePacked(out, "?");
            else out = abi.encodePacked(out, c);
        }
    }

    function toString(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 len;
        for (uint256 t = v; t != 0; t /= 10) {
            ++len;
        }
        bytes memory b = new bytes(len);
        while (v != 0) {
            b[--len] = bytes1(uint8(48 + v % 10));
            v /= 10;
        }
        return string(b);
    }

    function toHexString(address a) internal pure returns (string memory) {
        bytes memory hexChars = "0123456789abcdef";
        bytes memory b = new bytes(42);
        b[0] = "0";
        b[1] = "x";
        uint160 v = uint160(a);
        for (uint256 i = 41; i > 1; --i) {
            b[i] = hexChars[v & 0xf];
            v >>= 4;
        }
        return string(b);
    }

    function base64(bytes memory data) internal pure returns (string memory) {
        if (data.length == 0) return "";
        bytes memory table = B64;
        uint256 outLen = 4 * ((data.length + 2) / 3);
        bytes memory out = new bytes(outLen);
        uint256 j;
        for (uint256 i; i < data.length; i += 3) {
            uint256 a = uint8(data[i]);
            uint256 b = i + 1 < data.length ? uint8(data[i + 1]) : 0;
            uint256 c = i + 2 < data.length ? uint8(data[i + 2]) : 0;
            uint256 triple = (a << 16) | (b << 8) | c;
            out[j++] = table[(triple >> 18) & 0x3f];
            out[j++] = table[(triple >> 12) & 0x3f];
            out[j++] = i + 1 < data.length ? table[(triple >> 6) & 0x3f] : bytes1("=");
            out[j++] = i + 2 < data.length ? table[triple & 0x3f] : bytes1("=");
        }
        return string(out);
    }
}
