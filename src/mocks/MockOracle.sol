// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IPriceOracle} from "../interfaces/IPriceOracle.sol";

contract MockOracle is IPriceOracle {
    mapping(address => uint256) public prices;

    function setPrice(address asset, uint256 price1e18) external {
        prices[asset] = price1e18;
    }

    function price(address asset) external view override returns (uint256) {
        return prices[asset];
    }
}
