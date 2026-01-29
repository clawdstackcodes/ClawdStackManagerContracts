// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title IYieldStrategy
 * @notice Interface for yield strategies that the ClawdBot can invest in
 */
interface IYieldStrategy {
    /**
     * @notice Deposit USDC into the strategy
     * @param amount Amount to deposit
     */
    function deposit(uint256 amount) external;
    
    /**
     * @notice Withdraw USDC from the strategy
     * @param amount Amount to withdraw
     */
    function withdraw(uint256 amount) external;
    
    /**
     * @notice Get current balance in the strategy
     * @return Balance in USDC
     */
    function getBalance() external view returns (uint256);
    
    /**
     * @notice Get current APY of the strategy
     * @return APY in basis points (e.g., 500 = 5%)
     */
    function getAPY() external view returns (uint256);
    
    /**
     * @notice Harvest yield from the strategy
     * @return Amount of yield harvested
     */
    function harvestYield() external returns (uint256);
}

/**
 * @title BaseYieldStrategy
 * @notice Base implementation for a yield strategy
 * @dev This is an example - actual strategies would integrate with protocols like Aave, Compound, etc.
 */
abstract contract BaseYieldStrategy is IYieldStrategy {
    IERC20 public immutable usdc;
    address public immutable vault;
    
    uint256 public totalDeposited;
    uint256 public totalYieldEarned;
    
    event Deposited(uint256 amount);
    event Withdrawn(uint256 amount);
    event YieldHarvested(uint256 amount);
    
    error OnlyVault();
    error ZeroAmount();
    error InsufficientBalance();
    
    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }
    
    constructor(address _usdc, address _vault) {
        usdc = IERC20(_usdc);
        vault = _vault;
    }
    
    function getBalance() external view virtual returns (uint256) {
        return totalDeposited + totalYieldEarned;
    }
}

/**
 * @title BaseAaveStrategy
 * @notice strategy that would integrate with Aave on Base
 */
contract BaseAaveStrategy is BaseYieldStrategy {
    address public immutable aavePool;
    IERC20 public immutable aUSDC; // Aave interest-bearing USDC
    
    uint256 public constant BASE_APY = 450; // 4.5% base APY in basis points
    
    constructor(
        address _usdc,
        address _vault,
        address _aavePool,
        address _aUSDC
    ) BaseYieldStrategy(_usdc, _vault) {
        aavePool = _aavePool;
        aUSDC = IERC20(_aUSDC);
        
        // Approve Aave pool to spend USDC
        usdc.approve(_aavePool, type(uint256).max);
    }
    
    function deposit(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        
        // Transfer USDC from vault
        usdc.transferFrom(vault, address(this), amount);
        
        totalDeposited += amount;
        
        emit Deposited(amount);
    }
    
    function withdraw(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        if (amount > totalDeposited + totalYieldEarned) revert InsufficientBalance();
        
        // For now, transfer directly
        usdc.transfer(vault, amount);
        
        if (amount <= totalDeposited) {
            totalDeposited -= amount;
        } else {
            uint256 yieldWithdrawn = amount - totalDeposited;
            totalDeposited = 0;
            totalYieldEarned -= yieldWithdrawn;
        }
        
        emit Withdrawn(amount);
    }
    
    function getAPY() external pure override returns (uint256) {
        return BASE_APY;
    }
    
    function harvestYield() external override onlyVault returns (uint256) {
        uint256 yield = 0;
        
        if (yield > 0) {
            totalYieldEarned += yield;
            emit YieldHarvested(yield);
        }
        
        return yield;
    }
}

contract BaseCompoundStrategy is BaseYieldStrategy {
    address public immutable cUSDC;
    
    uint256 public constant BASE_APY = 380; 
    
    constructor(
        address _usdc,
        address _vault,
        address _cUSDC
    ) BaseYieldStrategy(_usdc, _vault) {
        cUSDC = _cUSDC;
        usdc.approve(_cUSDC, type(uint256).max);
    }
    
    function deposit(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        
        usdc.transferFrom(vault, address(this), amount);
        
        totalDeposited += amount;
        
        emit Deposited(amount);
    }
    
    function withdraw(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        if (amount > totalDeposited + totalYieldEarned) revert InsufficientBalance();
        
        usdc.transfer(vault, amount);
        
        if (amount <= totalDeposited) {
            totalDeposited -= amount;
        } else {
            uint256 yieldWithdrawn = amount - totalDeposited;
            totalDeposited = 0;
            totalYieldEarned -= yieldWithdrawn;
        }
        
        emit Withdrawn(amount);
    }
    
    function getAPY() external pure override returns (uint256) {
        return BASE_APY;
    }
    
    function harvestYield() external override onlyVault returns (uint256) {
        uint256 yield = 0;
        
        if (yield > 0) {
            totalYieldEarned += yield;
            emit YieldHarvested(yield);
        }
        
        return yield;
    }
}
