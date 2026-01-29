// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "./Dep.sol";
import "./YieldStrategies.sol";

/**
 * @title ClawdBotManager
 * @notice Manages automated yield optimization across multiple strategies
 * @dev This contract is controlled by the ClawdBot backend system
 */
contract ClawdBotManager is Ownable, ReentrancyGuard {
    
    // ========== STATE VARIABLES ==========
    
    YieldVault public immutable vault;
    
    // Registered strategies
    address[] public strategies;
    mapping(address => bool) public isStrategy;
    mapping(address => StrategyInfo) public strategyInfo;
    
    struct StrategyInfo {
        string name;
        uint256 allocation; // Current USDC allocated
        uint256 totalDeposited; // Total ever deposited
        uint256 totalWithdrawn; // Total ever withdrawn
        uint256 totalYieldHarvested; // Total yield earned
        bool active;
        uint256 lastRebalance;
    }
    
    // Rebalancing parameters
    uint256 public minRebalanceInterval = 1 hours;
    uint256 public lastRebalanceTime;
    uint256 public rebalanceThresholdBps = 100; // 1% APY difference triggers rebalance
    
    // Reserve ratio - keep some liquidity in vault for withdrawals
    uint256 public reserveRatioBps = 1000; // 10%
    uint256 public constant BPS_DENOMINATOR = 10000;
    
    // Bot operators who can trigger rebalancing
    mapping(address => bool) public isBotOperator;
    
    // ========== EVENTS ==========
    
    event StrategyAdded(address indexed strategy, string name);
    event StrategyRemoved(address indexed strategy);
    event StrategyActivated(address indexed strategy);
    event StrategyDeactivated(address indexed strategy);
    event Rebalanced(address indexed fromStrategy, address indexed toStrategy, uint256 amount);
    event YieldHarvested(address indexed strategy, uint256 amount);
    event BotOperatorUpdated(address indexed operator, bool status);
    event ReserveRatioUpdated(uint256 oldRatio, uint256 newRatio);
    event RebalanceThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);
    
    // ========== ERRORS ==========
    
    error StrategyAlreadyExists();
    error StrategyNotFound();
    error ZeroAddress();
    error UnauthorizedOperator();
    error RebalanceTooSoon();
    error InvalidReserveRatio();
    error NoStrategiesActive();
    
    // ========== MODIFIERS ==========
    
    modifier onlyBotOperator() {
        if (!isBotOperator[msg.sender] && msg.sender != owner()) {
            revert UnauthorizedOperator();
        }
        _;
    }
    
    // ========== CONSTRUCTOR ==========
    
    constructor(address _vault) Ownable(msg.sender) {
        if (_vault == address(0)) revert ZeroAddress();
        vault = YieldVault(_vault);
        
        // Owner is automatically a bot operator
        isBotOperator[msg.sender] = true;
    }
    
    // ========== STRATEGY MANAGEMENT ==========
    
    /**
     * @notice Add a new yield strategy
     * @param strategy Address of the strategy contract
     * @param name Human-readable name
     */
    function addStrategy(address strategy, string calldata name) external onlyOwner {
        if (strategy == address(0)) revert ZeroAddress();
        if (isStrategy[strategy]) revert StrategyAlreadyExists();
        
        strategies.push(strategy);
        isStrategy[strategy] = true;
        
        strategyInfo[strategy] = StrategyInfo({
            name: name,
            allocation: 0,
            totalDeposited: 0,
            totalWithdrawn: 0,
            totalYieldHarvested: 0,
            active: true,
            lastRebalance: block.timestamp
        });
        
        emit StrategyAdded(strategy, name);
    }
    
    /**
     * @notice Remove a strategy (must have zero allocation)
     * @param strategy Address of the strategy
     */
    function removeStrategy(address strategy) external onlyOwner {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        if (strategyInfo[strategy].allocation > 0) {
            revert("Strategy has active allocation");
        }
        
        // Remove from array
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i] == strategy) {
                strategies[i] = strategies[strategies.length - 1];
                strategies.pop();
                break;
            }
        }
        
        isStrategy[strategy] = false;
        delete strategyInfo[strategy];
        
        emit StrategyRemoved(strategy);
    }
    
    /**
     * @notice Activate a strategy
     * @param strategy Address of the strategy
     */
    function activateStrategy(address strategy) external onlyOwner {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        strategyInfo[strategy].active = true;
        emit StrategyActivated(strategy);
    }
    
    /**
     * @notice Deactivate a strategy
     * @param strategy Address of the strategy
     */
    function deactivateStrategy(address strategy) external onlyOwner {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        strategyInfo[strategy].active = false;
        emit StrategyDeactivated(strategy);
    }
    
    // ========== YIELD OPTIMIZATION ==========
    
    /**
     * @notice Rebalance funds to the highest yielding strategy
     * @dev Called by ClawdBot backend when it detects better yields
     */
    function rebalance() external onlyBotOperator nonReentrant {
        if (block.timestamp < lastRebalanceTime + minRebalanceInterval) {
            revert RebalanceTooSoon();
        }
        
        // Find best strategy by APY
        (address bestStrategy, uint256 bestAPY) = _findBestStrategy();
        
        if (bestStrategy == address(0)) revert NoStrategiesActive();
        
        // Calculate how much to keep in reserve
        uint256 totalAssets = vault.getTotalAssets();
        uint256 reserveAmount = (totalAssets * reserveRatioBps) / BPS_DENOMINATOR;
        uint256 investableAmount = vault.getAvailableLiquidity() - reserveAmount;
        
        // Move funds from lower-yielding strategies to best strategy
        for (uint256 i = 0; i < strategies.length; i++) {
            address strategy = strategies[i];
            
            if (strategy == bestStrategy || !strategyInfo[strategy].active) {
                continue;
            }
            
            uint256 strategyAPY = IYieldStrategy(strategy).getAPY();
            
            // If APY difference is significant, rebalance
            if (bestAPY > strategyAPY + rebalanceThresholdBps) {
                uint256 allocation = strategyInfo[strategy].allocation;
                
                if (allocation > 0) {
                    // Withdraw from lower-yielding strategy
                    IYieldStrategy(strategy).withdraw(allocation);
                    strategyInfo[strategy].allocation = 0;
                    strategyInfo[strategy].totalWithdrawn += allocation;
                    
                    // Deposit to best strategy
                    vault.moveToStrategy(bestStrategy, allocation);
                    IYieldStrategy(bestStrategy).deposit(allocation);
                    strategyInfo[bestStrategy].allocation += allocation;
                    strategyInfo[bestStrategy].totalDeposited += allocation;
                    
                    emit Rebalanced(strategy, bestStrategy, allocation);
                }
            }
        }
        
        // Invest any available liquidity (above reserve) in best strategy
        if (investableAmount > 0) {
            vault.moveToStrategy(bestStrategy, investableAmount);
            IYieldStrategy(bestStrategy).deposit(investableAmount);
            strategyInfo[bestStrategy].allocation += investableAmount;
            strategyInfo[bestStrategy].totalDeposited += investableAmount;
            
            emit Rebalanced(address(0), bestStrategy, investableAmount);
        }
        
        lastRebalanceTime = block.timestamp;
        strategyInfo[bestStrategy].lastRebalance = block.timestamp;
    }
    
    /**
     * @notice Manually move funds from one strategy to another
     * @param fromStrategy Source strategy
     * @param toStrategy Destination strategy
     * @param amount Amount to move
     */
    function moveAllocation(
        address fromStrategy,
        address toStrategy,
        uint256 amount
    ) external onlyBotOperator nonReentrant {
        if (!isStrategy[fromStrategy] || !isStrategy[toStrategy]) {
            revert StrategyNotFound();
        }
        
        // Withdraw from source
        if (fromStrategy != address(0)) {
            IYieldStrategy(fromStrategy).withdraw(amount);
            strategyInfo[fromStrategy].allocation -= amount;
            strategyInfo[fromStrategy].totalWithdrawn += amount;
        }
        
        // Deposit to destination
        vault.moveToStrategy(toStrategy, amount);
        IYieldStrategy(toStrategy).deposit(amount);
        strategyInfo[toStrategy].allocation += amount;
        strategyInfo[toStrategy].totalDeposited += amount;
        
        emit Rebalanced(fromStrategy, toStrategy, amount);
    }
    
    /**
     * @notice Harvest yield from all strategies
     */
    function harvestAll() external onlyBotOperator nonReentrant {
        for (uint256 i = 0; i < strategies.length; i++) {
            address strategy = strategies[i];
            
            if (!strategyInfo[strategy].active) continue;
            
            uint256 yield = IYieldStrategy(strategy).harvestYield();
            
            if (yield > 0) {
                strategyInfo[strategy].totalYieldHarvested += yield;
                vault.reportYield(yield);
                
                emit YieldHarvested(strategy, yield);
            }
        }
    }
    
    /**
     * @notice Harvest yield from a specific strategy
     * @param strategy Address of the strategy
     */
    function harvestStrategy(address strategy) external onlyBotOperator nonReentrant {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        
        uint256 yield = IYieldStrategy(strategy).harvestYield();
        
        if (yield > 0) {
            strategyInfo[strategy].totalYieldHarvested += yield;
            vault.reportYield(yield);
            
            emit YieldHarvested(strategy, yield);
        }
    }
    
    /**
     * @notice Emergency withdraw from all strategies
     */
    function emergencyWithdrawAll() external onlyOwner nonReentrant {
        for (uint256 i = 0; i < strategies.length; i++) {
            address strategy = strategies[i];
            uint256 allocation = strategyInfo[strategy].allocation;
            
            if (allocation > 0) {
                IYieldStrategy(strategy).withdraw(allocation);
                strategyInfo[strategy].allocation = 0;
                strategyInfo[strategy].totalWithdrawn += allocation;
            }
        }
    }
    
    // ========== VIEW FUNCTIONS ==========
    
    /**
     * @notice Get list of all strategies
     * @return Array of strategy addresses
     */
    function getStrategies() external view returns (address[] memory) {
        return strategies;
    }
    
    /**
     * @notice Get total allocated across all strategies
     * @return Total amount in strategies
     */
    function getTotalAllocated() external view returns (uint256) {
        uint256 total = 0;
        for (uint256 i = 0; i < strategies.length; i++) {
            total += strategyInfo[strategies[i]].allocation;
        }
        return total;
    }
    
    /**
     * @notice Get current APY for each strategy
     * @return addresses Array of strategy addresses
     * @return apys Array of APYs (in basis points)
     */
    function getStrategyAPYs() external view returns (
        address[] memory addresses,
        uint256[] memory apys
    ) {
        addresses = new address[](strategies.length);
        apys = new uint256[](strategies.length);
        
        for (uint256 i = 0; i < strategies.length; i++) {
            addresses[i] = strategies[i];
            if (strategyInfo[strategies[i]].active) {
                apys[i] = IYieldStrategy(strategies[i]).getAPY();
            }
        }
    }
    
    // ========== INTERNAL FUNCTIONS ==========
    
    /**
     * @notice Find the strategy with the highest APY
     * @return bestStrategy Address of best strategy
     * @return bestAPY Highest APY found
     */
    function _findBestStrategy() internal view returns (address bestStrategy, uint256 bestAPY) {
        bestAPY = 0;
        
        for (uint256 i = 0; i < strategies.length; i++) {
            address strategy = strategies[i];
            
            if (!strategyInfo[strategy].active) continue;
            
            uint256 apy = IYieldStrategy(strategy).getAPY();
            
            if (apy > bestAPY) {
                bestAPY = apy;
                bestStrategy = strategy;
            }
        }
    }
    
    // ========== ADMIN FUNCTIONS ==========
    
    /**
     * @notice Update bot operator status
     * @param operator Address of the operator
     * @param status Whether they can operate the bot
     */
    function setBotOperator(address operator, bool status) external onlyOwner {
        if (operator == address(0)) revert ZeroAddress();
        isBotOperator[operator] = status;
        emit BotOperatorUpdated(operator, status);
    }
    
    /**
     * @notice Update reserve ratio
     * @param newRatioBps New reserve ratio in basis points
     */
    function updateReserveRatio(uint256 newRatioBps) external onlyOwner {
        if (newRatioBps > 5000) revert InvalidReserveRatio(); // Max 50%
        
        uint256 oldRatio = reserveRatioBps;
        reserveRatioBps = newRatioBps;
        
        emit ReserveRatioUpdated(oldRatio, newRatioBps);
    }
    
    /**
     * @notice Update rebalance threshold
     * @param newThresholdBps New threshold in basis points
     */
    function updateRebalanceThreshold(uint256 newThresholdBps) external onlyOwner {
        uint256 oldThreshold = rebalanceThresholdBps;
        rebalanceThresholdBps = newThresholdBps;
        
        emit RebalanceThresholdUpdated(oldThreshold, newThresholdBps);
    }
    
    /**
     * @notice Update minimum rebalance interval
     * @param newInterval New interval in seconds
     */
    function updateMinRebalanceInterval(uint256 newInterval) external onlyOwner {
        minRebalanceInterval = newInterval;
    }
}
