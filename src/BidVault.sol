// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AuctionHouse} from "./AuctionHouse.sol";

/// @title BidVault — BidGuard's budget contract on Base Sepolia (chain 84532).
/// @notice A user funds a bidding budget once with `deposit()` and sets a
///         maximum bid cap once with `setCap()`. From then on the authorised
///         executor (BidExecutor), acting on Reactive callbacks, can spend
///         from that budget via `placeBidFromBudget()` — the user never has
///         to be online or sign anything when a rival bid lands. Leftover
///         budget is withdrawable at any time.
/// @dev The vault itself contains no Reactive code. Spending is only possible
///      through the single authorised executor, only up to the user's
///      accounted balance, and the auction enforces the increment rule again
///      on its side, so a misbehaving caller cannot overbid or overspend.
contract BidVault {
    // ----------------------------------------------------------------- errors

    error NotOwner(address caller);
    error NotExecutor(address caller);
    error ZeroAddress();
    error ZeroDeposit();
    error ZeroAmount();
    error InsufficientBudget(uint256 requested, uint256 available);
    error TransferFailed(address to, uint256 amount);
    error Reentrant();

    // ----------------------------------------------------------------- events

    event BudgetSet(address indexed user, uint256 newBalance);
    event CapSet(address indexed user, uint256 cap);
    event Withdrawn(address indexed user, uint256 amount);
    event BudgetBidPlaced(address indexed user, address indexed auction, uint256 amount);
    event ExecutorSet(address indexed executor);

    // ------------------------------------------------------------------ state

    address public immutable owner;
    address public executor;

    /// @notice Accounted bidding budget per user.
    mapping(address => uint256) public balances;
    /// @notice Maximum single counter-bid per user (0 means no cap set, and
    ///         the executor treats an unset cap as "never auto-bid").
    mapping(address => uint256) public caps;

    uint256 private _lock = 1;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    modifier onlyExecutor() {
        if (executor == address(0) || msg.sender != executor) revert NotExecutor(msg.sender);
        _;
    }

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrant();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor() {
        owner = msg.sender;
    }

    // -------------------------------------------------------------- admin

    /// @notice Authorise the BidExecutor contract to spend budgets. Owner only.
    function setExecutor(address executor_) external onlyOwner {
        if (executor_ == address(0)) revert ZeroAddress();
        executor = executor_;
        emit ExecutorSet(executor_);
    }

    // -------------------------------------------------------------- budget

    /// @notice Fund the caller's bidding budget.
    function deposit() external payable {
        if (msg.value == 0) revert ZeroDeposit();
        balances[msg.sender] += msg.value;
        emit BudgetSet(msg.sender, balances[msg.sender]);
    }

    /// @notice Plain transfers are credited to the sender's budget too.
    receive() external payable {
        balances[msg.sender] += msg.value;
        emit BudgetSet(msg.sender, balances[msg.sender]);
    }

    /// @notice Set or change the caller's maximum bid cap.
    function setCap(uint256 cap_) external {
        caps[msg.sender] = cap_;
        emit CapSet(msg.sender, cap_);
    }

    /// @notice Withdraw leftover budget at any time.
    function withdraw(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 bal = balances[msg.sender];
        if (amount > bal) revert InsufficientBudget(amount, bal);
        balances[msg.sender] = bal - amount;
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    function balanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function capOf(address user) external view returns (uint256) {
        return caps[user];
    }

    // -------------------------------------------------------------- spending

    /// @notice Place a bid on `auction` for `user`, paid from the user's
    ///         budget. Called by the authorised executor when the Reactive
    ///         callback fires. The ETH leaves this contract as the bid value;
    ///         the auction records `user` (not this vault) as the bidder, and
    ///         if the bid is later outbid, the refund accrues to the user in
    ///         the auction's `pendingReturns`, withdrawable there.
    function placeBidFromBudget(address user, address auction, uint256 amount)
        external
        nonReentrant
        onlyExecutor
    {
        if (amount == 0) revert ZeroAmount();
        uint256 bal = balances[user];
        if (amount > bal) revert InsufficientBudget(amount, bal);
        balances[user] = bal - amount;
        AuctionHouse(auction).placeBidFor{value: amount}(user);
        emit BudgetBidPlaced(user, auction, amount);
    }
}
