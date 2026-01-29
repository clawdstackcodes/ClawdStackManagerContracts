// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/security/Pausable.sol";

/**
 * @title YieldVault
 * @notice Main vault contract for USDC deposits and withdrawals with automated yield generation
 * @dev Handles user deposits/withdrawals and integrates with ClawdBot for yield optimization
 */
contract YieldVault is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // ========== STATE VARIABLES ==========
    
    IERC20 public immutable usdc;
    
    // User balances
    mapping(address => uint256) public userDeposits;
    mapping(address => uint256) public userShares;
    
    // Vault tracking
    uint256 public totalDeposits;
    uint256 public totalShares;
    uint256 public totalYieldEarned;
    
    // Bot address authorized to move funds to yield strategies
    address public clawdBot;
    
    // Minimum deposit amount (e.g., 1 USDC)
    uint256 public minDepositAmount;
    
    // Withdrawal fee (basis points, e.g., 50 = 0.5%)
    uint256 public withdrawalFeeBps;
    uint256 public constant MAX_WITHDRAWAL_FEE_BPS = 500; // Max 5%
    uint256 public constant BPS_DENOMINATOR = 10000;
    
    // Treasury address for fees
    address public treasury;
    
    // Emergency withdrawal flag
    bool public emergencyWithdrawalEnabled;
    
    // ========== EVENTS ==========
    
    event Deposited(address indexed user, uint256 amount, uint256 shares);
    event Withdrawn(address indexed user, uint256 amount, uint256 shares, uint256 fee);
    event YieldHarvested(uint256 amount);
    event ClawdBotUpdated(address indexed oldBot, address indexed newBot);
    event MinDepositAmountUpdated(uint256 oldAmount, uint256 newAmount);
    event WithdrawalFeeUpdated(uint256 oldFee, uint256 newFee);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event EmergencyWithdrawalToggled(bool enabled);
    event FundsMovedToStrategy(address indexed strategy, uint256 amount);
    event FundsReturnedFromStrategy(address indexed strategy, uint256 amount);
    
    // ========== ERRORS ==========
    
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientBalance();
    error InsufficientShares();
    error MinDepositNotMet();
    error UnauthorizedBot();
    error ExcessiveWithdrawalFee();
    error EmergencyWithdrawalNotEnabled();
    error NoSharesIssued();
    
    // ========== CONSTRUCTOR ==========
    
    /**
     * @notice Initialize the vault with USDC address
     * @param _usdc Address of USDC token on Base
     * @param _clawdBot Address of the automated bot
     * @param _treasury Address to receive fees
     */
    constructor(
        address _usdc,
        address _clawdBot,
        address _treasury
    ) Ownable(msg.sender) {
        if (_usdc == address(0) || _clawdBot == address(0) || _treasury == address(0)) {
            revert ZeroAddress();
        }
        
        usdc = IERC20(_usdc);
        clawdBot = _clawdBot;
        treasury = _treasury;
        
        minDepositAmount = 1e6; // 1 USDC (6 decimals)
        withdrawalFeeBps = 50; // 0.5%
    }
    
    // ========== MODIFIERS ==========
    
    modifier onlyClawdBot() {
        if (msg.sender != clawdBot) revert UnauthorizedBot();
        _;
    }
    
    // ========== USER FUNCTIONS ==========
    
    /**
     * @notice Deposit USDC into the vault
     * @param amount Amount of USDC to deposit
     */
    function deposit(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert ZeroAmount();
        if (amount < minDepositAmount) revert MinDepositNotMet();
        
        // Calculate shares to issue
        uint256 shares = _calculateShares(amount);
        
        // Update user balance
        userDeposits[msg.sender] += amount;
        userShares[msg.sender] += shares;
        
        // Update totals
        totalDeposits += amount;
        totalShares += shares;
        
        // Transfer USDC from user
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        
        emit Deposited(msg.sender, amount, shares);
    }
    
    /**
     * @notice Withdraw USDC from the vault
     * @param shares Number of shares to redeem
     */
    function withdraw(uint256 shares) external nonReentrant {
        if (shares == 0) revert ZeroAmount();
        if (userShares[msg.sender] < shares) revert InsufficientShares();
        
        // Calculate amount to withdraw based on current share price
        uint256 amount = _calculateWithdrawalAmount(shares);
        
        // Calculate withdrawal fee
        uint256 fee = (amount * withdrawalFeeBps) / BPS_DENOMINATOR;
        uint256 amountAfterFee = amount - fee;
        
        // Check if vault has enough liquidity
        uint256 availableBalance = usdc.balanceOf(address(this));
        if (availableBalance < amountAfterFee + fee) revert InsufficientBalance();
        
        // Update user balance
        userShares[msg.sender] -= shares;
        totalShares -= shares;
        
        // Note: totalDeposits is not reduced as it tracks historical deposits
        // The share price mechanism handles profit distribution
        
        // Transfer fee to treasury
        if (fee > 0) {
            usdc.safeTransfer(treasury, fee);
        }
        
        // Transfer USDC to user
        usdc.safeTransfer(msg.sender, amountAfterFee);
        
        emit Withdrawn(msg.sender, amountAfterFee, shares, fee);
    }
    
    /**
     * @notice Withdraw all shares
     */
    function withdrawAll() external {
        uint256 shares = userShares[msg.sender];
        if (shares == 0) revert NoSharesIssued();
        
        // Call the withdraw function with all shares
        this.withdraw(shares);
    }
    
    /**
     * @notice Emergency withdraw without fees (only when enabled by admin)
     */
    function emergencyWithdraw() external nonReentrant {
        if (!emergencyWithdrawalEnabled) revert EmergencyWithdrawalNotEnabled();
        
        uint256 shares = userShares[msg.sender];
        if (shares == 0) revert NoSharesIssued();
        
        uint256 amount = _calculateWithdrawalAmount(shares);
        
        // Update balances
        userShares[msg.sender] = 0;
        totalShares -= shares;
        
        // Transfer without fees
        usdc.safeTransfer(msg.sender, amount);
        
        emit Withdrawn(msg.sender, amount, shares, 0);
    }
    
    // ========== VIEW FUNCTIONS ==========
    
    /**
     * @notice Get user's current balance in USDC (including yield)
     * @param user Address of the user
     * @return Current balance value
     */
    function getUserBalance(address user) external view returns (uint256) {
        if (totalShares == 0) return 0;
        return (userShares[user] * getTotalAssets()) / totalShares;
    }
    
    /**
     * @notice Get total assets under management (deposits + yield)
     * @return Total assets in USDC
     */
    function getTotalAssets() public view returns (uint256) {
        return totalDeposits + totalYieldEarned;
    }
    
    /**
     * @notice Get current share price
     * @return Share price in USDC (scaled by 1e18)
     */
    function getSharePrice() external view returns (uint256) {
        if (totalShares == 0) return 1e18;
        return (getTotalAssets() * 1e18) / totalShares;
    }
    
    /**
     * @notice Get available liquidity in the vault
     * @return Available USDC balance
     */
    function getAvailableLiquidity() external view returns (uint256) {
        return usdc.balanceOf(address(this));
    }
    
    /**
     * @notice Calculate how much USDC user would receive for given shares
     * @param shares Number of shares
     * @return USDC amount (after fees)
     */
    function previewWithdrawal(uint256 shares) external view returns (uint256) {
        if (totalShares == 0) return 0;
        
        uint256 amount = (shares * getTotalAssets()) / totalShares;
        uint256 fee = (amount * withdrawalFeeBps) / BPS_DENOMINATOR;
        
        return amount - fee;
    }
    
    // ========== BOT FUNCTIONS ==========
    
    /**
     * @notice Move funds to a yield strategy (called by ClawdBot)
     * @param strategy Address of the yield strategy
     * @param amount Amount to invest
     */
    function moveToStrategy(address strategy, uint256 amount) 
        external 
        onlyClawdBot 
        whenNotPaused 
    {
        if (strategy == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        
        uint256 availableBalance = usdc.balanceOf(address(this));
        if (availableBalance < amount) revert InsufficientBalance();
        
        usdc.safeTransfer(strategy, amount);
        
        emit FundsMovedToStrategy(strategy, amount);
    }
    
    /**
     * @notice Report yield earned from strategies (called by ClawdBot)
     * @param amount Yield amount to report
     */
    function reportYield(uint256 amount) external onlyClawdBot {
        if (amount > 0) {
            totalYieldEarned += amount;
            emit YieldHarvested(amount);
        }
    }
    
    /**
     * @notice Receive funds back from strategy (called by ClawdBot or strategy)
     * @param amount Amount being returned
     */
    function returnFromStrategy(uint256 amount) external {
        // Anyone can send funds back, but we track it
        emit FundsReturnedFromStrategy(msg.sender, amount);
    }
    
    // ========== ADMIN FUNCTIONS ==========
    
    /**
     * @notice Update ClawdBot address
     * @param newBot New bot address
     */
    function updateClawdBot(address newBot) external onlyOwner {
        if (newBot == address(0)) revert ZeroAddress();
        
        address oldBot = clawdBot;
        clawdBot = newBot;
        
        emit ClawdBotUpdated(oldBot, newBot);
    }
    
    /**
     * @notice Update minimum deposit amount
     * @param newMinAmount New minimum deposit
     */
    function updateMinDepositAmount(uint256 newMinAmount) external onlyOwner {
        uint256 oldAmount = minDepositAmount;
        minDepositAmount = newMinAmount;
        
        emit MinDepositAmountUpdated(oldAmount, newMinAmount);
    }
    
    /**
     * @notice Update withdrawal fee
     * @param newFeeBps New fee in basis points
     */
    function updateWithdrawalFee(uint256 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_WITHDRAWAL_FEE_BPS) revert ExcessiveWithdrawalFee();
        
        uint256 oldFee = withdrawalFeeBps;
        withdrawalFeeBps = newFeeBps;
        
        emit WithdrawalFeeUpdated(oldFee, newFeeBps);
    }
    
    /**
     * @notice Update treasury address
     * @param newTreasury New treasury address
     */
    function updateTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert ZeroAddress();
        
        address oldTreasury = treasury;
        treasury = newTreasury;
        
        emit TreasuryUpdated(oldTreasury, newTreasury);
    }
    
    /**
     * @notice Toggle emergency withdrawal mode
     * @param enabled Whether to enable emergency withdrawals
     */
    function toggleEmergencyWithdrawal(bool enabled) external onlyOwner {
        emergencyWithdrawalEnabled = enabled;
        emit EmergencyWithdrawalToggled(enabled);
    }
    
    /**
     * @notice Pause the contract
     */
    function pause() external onlyOwner {
        _pause();
    }
    
    /**
     * @notice Unpause the contract
     */
    function unpause() external onlyOwner {
        _unpause();
    }
    
    // ========== INTERNAL FUNCTIONS ==========
    
    /**
     * @notice Calculate shares to issue for a deposit
     * @param amount Deposit amount
     * @return Number of shares
     */
    function _calculateShares(uint256 amount) internal view returns (uint256) {
        if (totalShares == 0) {
            // Initial deposit: 1:1 ratio
            return amount;
        }
        
        // Calculate based on current share price
        // shares = amount * totalShares / totalAssets
        return (amount * totalShares) / getTotalAssets();
    }
    
    /**
     * @notice Calculate withdrawal amount for given shares
     * @param shares Number of shares
     * @return USDC amount
     */
    function _calculateWithdrawalAmount(uint256 shares) internal view returns (uint256) {
        if (totalShares == 0) return 0;
        
        // amount = shares * totalAssets / totalShares
        return (shares * getTotalAssets()) / totalShares;
    }
}
