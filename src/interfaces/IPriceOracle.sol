// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IPriceOracle {
    /// @notice Returns the price of `asset` in 1e18 units.
    function price(address asset) external view returns (uint256);
}
