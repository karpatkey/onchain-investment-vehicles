// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice Chainlink-style feed whose answer, update time, decimals and availability the test sets.
contract MockFeed {
    int256 public answer;
    uint256 public updatedAt;
    bool public down;
    uint8 public decimals = 8;

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function setDown(bool down_) external {
        down = down_;
    }

    function setDecimals(uint8 decimals_) external {
        decimals = decimals_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        require(!down, "feed down");
        return (1, answer, updatedAt, updatedAt, 1);
    }
}
