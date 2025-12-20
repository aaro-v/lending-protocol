// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "./interfaces/IERC20.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {SafeTransferLib} from "./utils/SafeTransferLib.sol";

contract LendingPool {
    using SafeTransferLib for IERC20;

    error ZeroAmount();
    error InsufficientLiquidity();
    error InsufficientBalance();
    error Undercollateralized();
    error NotLiquidatable();
    error OraclePriceMissing();
    error NotOwner();
    error Paused();
    error ZeroAddress();

    event Supply(address indexed user, uint256 amount);
    event WithdrawSupply(address indexed user, uint256 amount);
    event DepositCollateral(address indexed user, uint256 amount);
    event WithdrawCollateral(address indexed user, uint256 amount);
    event Borrow(address indexed user, uint256 amount);
    event Repay(address indexed user, uint256 amount);
    event Liquidate(address indexed liquidator, address indexed user, uint256 repaid, uint256 collateralSeized);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event PausedStateChanged(bool isPaused);

    IERC20 public immutable borrowToken;
    IERC20 public immutable collateralToken;
    IPriceOracle public immutable oracle;

    uint8 public immutable borrowDecimals;
    uint8 public immutable collateralDecimals;

    uint16 public constant LTV_BPS = 7500; // 75%
    uint16 public constant LIQUIDATION_THRESHOLD_BPS = 8000; // 80%
    uint16 public constant LIQUIDATION_BONUS_BPS = 500; // 5%

    mapping(address => uint256) public suppliedBorrow;
    mapping(address => uint256) public collateralOf;
    mapping(address => uint256) public debtOf;
    uint256 public totalDebt;

    address public owner;
    bool public paused;

    uint256 private locked = 1;

    modifier nonReentrant() {
        require(locked == 1, "REENTRANT");
        locked = 2;
        _;
        locked = 1;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert Paused();
        _;
    }

    constructor(address borrowToken_, address collateralToken_, address oracle_) {
        borrowToken = IERC20(borrowToken_);
        collateralToken = IERC20(collateralToken_);
        oracle = IPriceOracle(oracle_);
        borrowDecimals = IERC20(borrowToken_).decimals();
        collateralDecimals = IERC20(collateralToken_).decimals();

        owner = msg.sender;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool isPaused) external onlyOwner {
        paused = isPaused;
        emit PausedStateChanged(isPaused);
    }

    function availableLiquidity() public view returns (uint256) {
        return borrowToken.balanceOf(address(this));
    }

    function collateralValue(address user) public view returns (uint256) {
        uint256 p = oracle.price(address(collateralToken));
        if (p == 0) revert OraclePriceMissing();
        return (collateralOf[user] * p) / (10 ** collateralDecimals);
    }

    function debtValue(address user) public view returns (uint256) {
        uint256 p = oracle.price(address(borrowToken));
        if (p == 0) revert OraclePriceMissing();
        return (debtOf[user] * p) / (10 ** borrowDecimals);
    }

    function maxBorrowValue(address user) public view returns (uint256) {
        return (collateralValue(user) * LTV_BPS) / 10_000;
    }

    function healthFactor(address user) public view returns (uint256) {
        uint256 dv = debtValue(user);
        if (dv == 0) return type(uint256).max;
        uint256 cv = collateralValue(user);
        return (cv * LIQUIDATION_THRESHOLD_BPS * 1e18) / (10_000 * dv);
    }

    function getAccountData(address user)
        external
        view
        returns (
            uint256 collateralAmount,
            uint256 debtAmount,
            uint256 collateralValue1e18,
            uint256 debtValue1e18,
            uint256 maxBorrowValue1e18,
            uint256 healthFactor1e18
        )
    {
        collateralAmount = collateralOf[user];
        debtAmount = debtOf[user];
        collateralValue1e18 = collateralValue(user);
        debtValue1e18 = debtValue(user);
        maxBorrowValue1e18 = (collateralValue1e18 * LTV_BPS) / 10_000;
        healthFactor1e18 = debtValue1e18 == 0
            ? type(uint256).max
            : (collateralValue1e18 * LIQUIDATION_THRESHOLD_BPS * 1e18) / (10_000 * debtValue1e18);
    }

    function supply(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        suppliedBorrow[msg.sender] += amount;
        borrowToken.safeTransferFrom(msg.sender, address(this), amount);
        emit Supply(msg.sender, amount);
    }

    function withdrawSupply(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        if (amount > suppliedBorrow[msg.sender]) revert InsufficientBalance();
        if (amount > availableLiquidity()) revert InsufficientLiquidity();

        suppliedBorrow[msg.sender] -= amount;
        borrowToken.safeTransfer(msg.sender, amount);
        emit WithdrawSupply(msg.sender, amount);
    }

    function depositCollateral(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        collateralOf[msg.sender] += amount;
        collateralToken.safeTransferFrom(msg.sender, address(this), amount);
        emit DepositCollateral(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        if (amount > collateralOf[msg.sender]) revert InsufficientBalance();

        collateralOf[msg.sender] -= amount;
        if (_isUndercollateralized(msg.sender)) {
            collateralOf[msg.sender] += amount;
            revert Undercollateralized();
        }

        collateralToken.safeTransfer(msg.sender, amount);
        emit WithdrawCollateral(msg.sender, amount);
    }

    function borrow(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        if (amount > availableLiquidity()) revert InsufficientLiquidity();

        debtOf[msg.sender] += amount;
        totalDebt += amount;
        if (_isUndercollateralized(msg.sender)) {
            debtOf[msg.sender] -= amount;
            totalDebt -= amount;
            revert Undercollateralized();
        }

        borrowToken.safeTransfer(msg.sender, amount);
        emit Borrow(msg.sender, amount);
    }

    function repay(uint256 amount) external nonReentrant whenNotPaused returns (uint256 repaid) {
        if (amount == 0) revert ZeroAmount();
        uint256 debt = debtOf[msg.sender];
        repaid = amount > debt ? debt : amount;
        debtOf[msg.sender] = debt - repaid;
        totalDebt -= repaid;

        borrowToken.safeTransferFrom(msg.sender, address(this), repaid);
        emit Repay(msg.sender, repaid);
    }

    function liquidate(address user, uint256 repayAmount)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 repaid, uint256 collateralSeized)
    {
        if (repayAmount == 0) revert ZeroAmount();
        if (!_isLiquidatable(user)) revert NotLiquidatable();

        uint256 debt = debtOf[user];
        repaid = repayAmount > debt ? debt : repayAmount;

        (uint256 borrowPrice, uint256 collateralPrice) = _prices();

        uint256 userCollateralValue = (collateralOf[user] * collateralPrice) / (10 ** collateralDecimals);
        uint256 maxRepayValue = (userCollateralValue * 10_000) / (10_000 + LIQUIDATION_BONUS_BPS);
        uint256 maxRepayAmount = (maxRepayValue * (10 ** borrowDecimals)) / borrowPrice;
        if (repaid > maxRepayAmount) repaid = maxRepayAmount;

        uint256 repayValue = (repaid * borrowPrice) / (10 ** borrowDecimals);
        uint256 seizeValue = (repayValue * (10_000 + LIQUIDATION_BONUS_BPS)) / 10_000;
        collateralSeized = (seizeValue * (10 ** collateralDecimals)) / collateralPrice;

        debtOf[user] = debt - repaid;
        totalDebt -= repaid;
        collateralOf[user] -= collateralSeized;

        borrowToken.safeTransferFrom(msg.sender, address(this), repaid);
        collateralToken.safeTransfer(msg.sender, collateralSeized);

        emit Liquidate(msg.sender, user, repaid, collateralSeized);
    }

    function _isUndercollateralized(address user) internal view returns (bool) {
        return debtValue(user) > maxBorrowValue(user);
    }

    function _isLiquidatable(address user) internal view returns (bool) {
        return healthFactor(user) < 1e18;
    }

    function _prices() internal view returns (uint256 borrowPrice, uint256 collateralPrice) {
        borrowPrice = oracle.price(address(borrowToken));
        collateralPrice = oracle.price(address(collateralToken));
        if (borrowPrice == 0 || collateralPrice == 0) revert OraclePriceMissing();
    }
}
