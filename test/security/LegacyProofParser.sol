// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @dev Verbatim copy of the result-document parser at base revision
/// 11d52068674577b5e3c59c2bac25c5b1645806f6 (Changeme._topLevelJobId). Test-only: it exists so the
/// regressions can show the original defects (wishes-2, wishes-3) next to the fixed behavior.
contract LegacyProofParser {
    error BadResultDocument();

    function parse(bytes calldata d) external pure returns (string memory jobId) {
        uint256 n = d.length;
        uint256 i;
        while (i < n && _ws(d[i])) ++i;
        if (i >= n || d[i] != "{") revert BadResultDocument();
        uint256 depth;
        bool expectKey;
        bool found;
        for (; i < n; ++i) {
            bytes1 c = d[i];
            if (c == '"') {
                uint256 s = i + 1;
                uint256 j = s;
                while (j < n && d[j] != '"') {
                    j += d[j] == "\\" ? 2 : 1;
                }
                if (j >= n) revert BadResultDocument();
                if (depth == 1 && expectKey) {
                    expectKey = false;
                    if (j - s == 5 && keccak256(d[s:j]) == keccak256("jobId")) {
                        if (found) revert BadResultDocument();
                        uint256 k = j + 1;
                        while (k < n && _ws(d[k])) ++k;
                        if (k >= n || d[k] != ":") revert BadResultDocument();
                        ++k;
                        while (k < n && _ws(d[k])) ++k;
                        if (k + 37 >= n || d[k] != '"' || d[k + 37] != '"') revert BadResultDocument();
                        jobId = string(d[k + 1:k + 37]);
                        found = true;
                    }
                }
                i = j;
            } else if (c == "{" || c == "[") {
                ++depth;
                if (depth == 1) expectKey = true;
            } else if (c == "}" || c == "]") {
                if (depth == 0) revert BadResultDocument();
                --depth;
                if (depth == 0) {
                    for (uint256 t = i + 1; t < n; ++t) {
                        if (!_ws(d[t])) revert BadResultDocument();
                    }
                    break;
                }
            } else if (c == "," && depth == 1) {
                expectKey = true;
            }
        }
        if (depth != 0 || !found) revert BadResultDocument();
    }

    function _ws(bytes1 c) private pure returns (bool) {
        return c == " " || c == "\n" || c == "\r" || c == "\t";
    }
}
