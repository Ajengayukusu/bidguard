// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title AuctionHouse — BidGuard's auction contract on Base Sepolia (chain 84532).
/// @notice Runs one demo auction for a named lot. Anyone can bid directly with
///         `placeBid()`; the authorised BidVault can bid on behalf of a user
///         with `placeBidFor()`, which is the path BidGuard's automatic
///         counter-bids take. Every accepted bid emits `BidPlaced`, the event
///         BidGuardReactive (on Lasna) is subscribed to.
/// @dev Bid rule: a new bid must be at least `highestBid + MIN_INCREMENT`
///      (a fixed step of 0.00005 ETH). Outbid amounts are NOT pushed back;
///      they accrue in `pendingReturns` and are withdrawn by the bidder via
///      `withdrawReturns()` (the standard pull pattern, which keeps
///      `placeBid` free of external calls to arbitrary bidders). The lot is a
///      demo lot recorded on-chain; there is no NFT. `settle()` after the end
///      time sends the winning bid to the lot owner and records the winner.
contract AuctionHouse {
    // ----------------------------------------------------------------- errors

    error NotOwner(address caller);
    error NotBidAgent(address caller);
    error ZeroAddress();
    error AuctionEnded(uint256 endTime, uint256 nowTs);
    error AuctionNotEnded(uint256 endTime, uint256 nowTs);
    error AlreadySettled();
    error BidTooLow(uint256 sent, uint256 required);
    error NothingToWithdraw();
    error TransferFailed(address to, uint256 amount);
    error Reentrant();

    // ----------------------------------------------------------------- events

    /// @notice The event BidGuardReactive subscribes to. `bidder` is indexed
    ///         (arrives as topic1 on Lasna); `amount` + `timestamp` are
    ///         ABI-encoded in the log data.
    event BidPlaced(address indexed bidder, uint256 amount, uint256 timestamp);
    event BidAgentSet(address indexed bidAgent);
    event ReturnsWithdrawn(address indexed bidder, uint256 amount);
    event AuctionSettled(address indexed winner, uint256 amount);

    // -------------------------------------------------------------- constants

    /// @notice Fixed bid step: every new bid must beat the current highest
    ///         bid by at least this much.
    uint256 public constant MIN_INCREMENT = 0.00005 ether;

    // ------------------------------------------------------------------ state

    address public immutable owner;
    /// @notice The demo lot being auctioned, recorded on-chain.
    string public lotName;
    uint256 public endTime;
    bool public settled;

    address public highestBidder;
    uint256 public highestBid;
    uint256 public bidCount;

    /// @notice Outbid funds owed back to each bidder (pull pattern).
    mapping(address => uint256) public pendingReturns;

    /// @notice The only contract allowed to call `placeBidFor` (BidVault).
    address public bidAgent;

    uint256 private _lock = 1;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrant();
        _lock = 2;
        _;
        _lock = 1;
    }

    /// @param lotName_  Human readable name of the demo lot.
    /// @param duration_ Auction length in seconds from deployment.
    constructor(string memory lotName_, uint256 duration_) {
        owner = msg.sender;
        lotName = lotName_;
        endTime = block.timestamp + duration_;
    }

    // -------------------------------------------------------------- admin

    /// @notice Authorise the BidVault to place bids on behalf of its users.
    function setBidAgent(address bidAgent_) external onlyOwner {
        if (bidAgent_ == address(0)) revert ZeroAddress();
        bidAgent = bidAgent_;
        emit BidAgentSet(bidAgent_);
    }

    // -------------------------------------------------------------- bidding

    /// @notice Minimum acceptable next bid right now.
    function minNextBid() public view returns (uint256) {
        return highestBid + MIN_INCREMENT;
    }

    /// @notice Bid directly from the caller's own wallet.
    function placeBid() external payable {
        _placeBid(msg.sender, msg.value);
    }

    /// @notice Bid on behalf of `bidder`, funded by the caller (the BidVault,
    ///         spending from the bidder's pre-funded budget). Only the
    ///         authorised bid agent may call this.
    function placeBidFor(address bidder) external payable {
        if (msg.sender != bidAgent) revert NotBidAgent(msg.sender);
        if (bidder == address(0)) revert ZeroAddress();
        _placeBid(bidder, msg.value);
    }

    function _placeBid(address bidder, uint256 amount) internal {
        if (settled || block.timestamp >= endTime) revert AuctionEnded(endTime, block.timestamp);
        uint256 required = minNextBid();
        if (amount < required) revert BidTooLow(amount, required);

        // Credit the outbid bidder; they pull the refund themselves.
        if (highestBidder != address(0)) {
            pendingReturns[highestBidder] += highestBid;
        }
        highestBidder = bidder;
        highestBid = amount;
        bidCount++;
        emit BidPlaced(bidder, amount, block.timestamp);
    }

    /// @notice Withdraw outbid funds owed to the caller.
    function withdrawReturns() external nonReentrant {
        uint256 amount = pendingReturns[msg.sender];
        if (amount == 0) revert NothingToWithdraw();
        pendingReturns[msg.sender] = 0;
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed(msg.sender, amount);
        emit ReturnsWithdrawn(msg.sender, amount);
    }

    // -------------------------------------------------------------- settle

    /// @notice Close the auction after its end time: the winning bid goes to
    ///         the lot owner and the winner is recorded. Callable by anyone;
    ///         the demo loops do not exercise it (the end time is far in the
    ///         future), it is covered by unit tests instead.
    function settle() external nonReentrant {
        if (block.timestamp < endTime) revert AuctionNotEnded(endTime, block.timestamp);
        if (settled) revert AlreadySettled();
        settled = true;
        address winner = highestBidder;
        uint256 amount = highestBid;
        if (winner != address(0) && amount > 0) {
            (bool ok,) = payable(owner).call{value: amount}("");
            if (!ok) revert TransferFailed(owner, amount);
        }
        emit AuctionSettled(winner, amount);
    }
}
