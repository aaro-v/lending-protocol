// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";

import {LendingPool} from "../src/LendingPool.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockOracle} from "../src/mocks/MockOracle.sol";

contract LendingPoolTest is Test {
    MockERC20 internal usd;
    MockERC20 internal eth;
    MockOracle internal oracle;
    LendingPool internal pool;

    address internal lender = address(0xBEEF);
    address internal borrower = address(0xCAFE);
    address internal liquidator = address(0xD00D);

    function setUp() public {
        usd = new MockERC20("Mock USD", "mUSD", 18);
        eth = new MockERC20("Mock ETH", "mETH", 18);
        oracle = new MockOracle();

        oracle.setPrice(address(usd), 1e18);
        oracle.setPrice(address(eth), 2000e18);

        pool = new LendingPool(address(usd), address(eth), address(oracle));

        usd.mint(lender, 1_000_000e18);
        eth.mint(borrower, 100e18);
        usd.mint(liquidator, 1_000_000e18);

        vm.prank(lender);
        usd.approve(address(pool), type(uint256).max);

        vm.prank(borrower);
        eth.approve(address(pool), type(uint256).max);

        vm.prank(borrower);
        usd.approve(address(pool), type(uint256).max);

        vm.prank(liquidator);
        usd.approve(address(pool), type(uint256).max);
    }

    function test_OnlyOwnerCanPause() public {
        vm.prank(lender);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.NotOwner.selector));
        pool.setPaused(true);

        pool.setPaused(true);
        assertTrue(pool.paused());
    }

    function test_PauseBlocksUserActions() public {
        pool.setPaused(true);

        vm.prank(lender);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.Paused.selector));
        pool.supply(1e18);

        vm.prank(borrower);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.Paused.selector));
        pool.depositCollateral(1e18);
    }

    function test_GetAccountDataMatchesViews() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        (
            uint256 collateralAmount,
            uint256 debtAmount,
            uint256 collateralValue1e18,
            uint256 debtValue1e18,
            uint256 maxBorrowValue1e18,
            uint256 healthFactor1e18
        ) = pool.getAccountData(borrower);

        assertEq(collateralAmount, pool.collateralOf(borrower));
        assertEq(debtAmount, pool.debtOf(borrower));
        assertEq(collateralValue1e18, pool.collateralValue(borrower));
        assertEq(debtValue1e18, pool.debtValue(borrower));
        assertEq(maxBorrowValue1e18, pool.maxBorrowValue(borrower));
        assertEq(healthFactor1e18, pool.healthFactor(borrower));
    }

    function test_SupplyAndWithdraw() public {
        vm.prank(lender);
        pool.supply(10_000e18);

        assertEq(pool.suppliedBorrow(lender), 10_000e18);
        assertEq(usd.balanceOf(address(pool)), 10_000e18);

        vm.prank(lender);
        pool.withdrawSupply(2_000e18);

        assertEq(pool.suppliedBorrow(lender), 8_000e18);
        assertEq(usd.balanceOf(address(pool)), 8_000e18);
        assertEq(usd.balanceOf(lender), 1_000_000e18 - 8_000e18);
    }

    function test_BorrowWithinLTV() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        assertEq(pool.debtOf(borrower), 1500e18);
        assertEq(usd.balanceOf(borrower), 1500e18);
    }

    function test_BorrowOverLTVReverts() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        vm.prank(borrower);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.Undercollateralized.selector));
        pool.borrow(1e18);
    }

    function test_WithdrawCollateralWouldBreakHealthFactorReverts() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        vm.prank(borrower);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.Undercollateralized.selector));
        pool.withdrawCollateral(0.1e18);
    }

    function test_RepayThenWithdrawCollateral() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        vm.prank(borrower);
        pool.repay(600e18);

        assertEq(pool.debtOf(borrower), 900e18);

        vm.prank(borrower);
        pool.withdrawCollateral(0.2e18);

        assertEq(pool.collateralOf(borrower), 0.8e18);
        assertEq(eth.balanceOf(borrower), 100e18 - 1e18 + 0.2e18);
    }

    function test_Liquidation() public {
        vm.prank(lender);
        pool.supply(100_000e18);

        vm.prank(borrower);
        pool.depositCollateral(1e18);

        vm.prank(borrower);
        pool.borrow(1500e18);

        oracle.setPrice(address(eth), 1700e18);
        assertLt(pool.healthFactor(borrower), 1e18);

        uint256 repayAmount = 500e18;
        uint256 borrowPrice = oracle.price(address(usd));
        uint256 collateralPrice = oracle.price(address(eth));
        uint256 repayValue = (repayAmount * borrowPrice) / 1e18;
        uint256 seizeValue = (repayValue * (10_000 + pool.LIQUIDATION_BONUS_BPS())) / 10_000;
        uint256 expectedSeize = (seizeValue * 1e18) / collateralPrice;

        vm.prank(liquidator);
        (uint256 repaid, uint256 seized) = pool.liquidate(borrower, repayAmount);

        assertEq(repaid, repayAmount);
        assertEq(seized, expectedSeize);
        assertEq(pool.debtOf(borrower), 1000e18);
        assertEq(pool.collateralOf(borrower), 1e18 - seized);
        assertEq(eth.balanceOf(liquidator), seized);
    }

    function test_LenderWithdrawFailsWhenLiquidityUsed() public {
        vm.prank(lender);
        pool.supply(10_000e18);

        vm.prank(borrower);
        pool.depositCollateral(10e18);

        vm.prank(borrower);
        pool.borrow(9_000e18);

        vm.prank(lender);
        vm.expectRevert(abi.encodeWithSelector(LendingPool.InsufficientLiquidity.selector));
        pool.withdrawSupply(5_000e18);
    }
}
