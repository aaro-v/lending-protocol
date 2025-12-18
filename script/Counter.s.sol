// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script} from "forge-std/Script.sol";

import {LendingPool} from "../src/LendingPool.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockOracle} from "../src/mocks/MockOracle.sol";

contract DeployLendingPool is Script {
    function run() public {
        vm.startBroadcast();

        MockERC20 borrowToken = new MockERC20("Mock USD", "mUSD", 18);
        MockERC20 collateralToken = new MockERC20("Mock ETH", "mETH", 18);
        MockOracle oracle = new MockOracle();

        oracle.setPrice(address(borrowToken), 1e18);
        oracle.setPrice(address(collateralToken), 2000e18);

        new LendingPool(address(borrowToken), address(collateralToken), address(oracle));

        vm.stopBroadcast();
    }
}
