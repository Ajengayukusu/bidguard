// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";

/// @title BidGuardReactive — BidGuard's reactive contract on Lasna (chain 5318007).
/// @notice Subscribes to `BidPlaced` from the AuctionHouse on Base Sepolia.
///         The moment a rival outbids the watched user, it requests a callback
///         (Omni `requestCallbackV_1_0`) to BidExecutor on Base Sepolia, which
///         places the user's counter-bid from their pre-funded BidVault
///         budget. End to end this lands within seconds of the rival bid,
///         with no bot and no keeper watching anything.
/// @dev Omni pattern only: single contract on the Reactive Network, no RVM, no
///      `vm` flag. Filtering in `react()` is done by silently returning, never
///      by reverting (a revert is still billed and logged as
///      `ReactiveContractReverted`). The first payload argument is reserved:
///      the network overwrites it with this contract's address, so we pass
///      `address(0)` as the placeholder.
///      Scoping, stated honestly: this deployment watches ONE user (the demo
///      user's address is a constructor argument) in ONE auction. The origin
///      contracts (BidVault, AuctionHouse) are fully multi-user; a production
///      deployment would run one reactive watcher per guarded user, which is
///      the standard per-user pattern on Reactive.
contract BidGuardReactive is AbstractReactive {
    // -------------------------------------------------------------- constants

    uint256 public constant ORIGIN_CHAIN_ID = 84532; // Base Sepolia
    uint256 public constant DESTINATION_CHAIN_ID = 84532; // Base Sepolia
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    /// @notice topic0 of `BidPlaced(address,uint256,uint256)`.
    uint256 public constant BID_TOPIC0 = uint256(keccak256("BidPlaced(address,uint256,uint256)"));

    // ----------------------------------------------------------------- errors

    error NotOwner(address caller);
    error ZeroAddress();

    // ----------------------------------------------------------------- events

    event RecipientSet(address indexed executor);
    event CallbackRequested(address indexed user, uint256 rivalAmount, address indexed recipient);

    // ------------------------------------------------------------------ state

    address public immutable owner;
    /// @notice Origin contract on Base Sepolia whose bids we watch.
    address public immutable auction;
    /// @notice The guarded user. Bids BY this user (including the automatic
    ///         counter-bids placed for them) never trigger a callback, which
    ///         is what stops the guard from bidding against itself.
    address public immutable watchedUser;
    /// @notice Callback recipient on Base Sepolia (BidExecutor). Settable by
    ///         the owner because of the deployment order: this contract is
    ///         deployed first, the executor second (it needs this address as
    ///         its immutable callback sender), then the recipient is wired here.
    address public executor;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    /// @param auctionOnBase_  AuctionHouse address on Base Sepolia.
    /// @param watchedUser_    The user whose budget BidExecutor will spend.
    /// @param executorOnBase_ BidExecutor address on Base Sepolia; may be
    ///                         `address(0)` at deploy time and set later via
    ///                         `setRecipient`.
    constructor(address auctionOnBase_, address watchedUser_, address executorOnBase_) payable {
        if (auctionOnBase_ == address(0) || watchedUser_ == address(0)) revert ZeroAddress();
        owner = msg.sender;
        auction = auctionOnBase_;
        watchedUser = watchedUser_;
        // forge-lint: disable-next-line(missing-zero-check)
        executor = executorOnBase_; // may intentionally be address(0) until setRecipient()

        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            auctionOnBase_,
            BID_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Set/update the callback recipient (BidExecutor). Owner only.
    function setRecipient(address executor_) external onlyOwner {
        if (executor_ == address(0)) revert ZeroAddress();
        executor = executor_;
        emit RecipientSet(executor_);
    }

    /// @inheritdoc IReactive
    /// @dev Signature uses `calldata` to match `IReactive` in reactive-lib-omni
    ///      v0.1.0 (the docs' `memory` example does not match the pinned lib).
    function react(LogRecord calldata log_) external onlySystem {
        // Silent filtering: return, never revert, on anything that is not
        // exactly a rival bid in our auction.
        if (log_.chainId != ORIGIN_CHAIN_ID) return;
        if (log_.contractAddress != auction) return;
        if (log_.topic0 != BID_TOPIC0) return;
        if (log_.data.length < 64) return;
        address recipient = executor;
        if (recipient == address(0)) return;

        // `bidder` is the indexed event parameter, so it arrives as topic1
        // (an address is stored zero-extended in a topic, so the truncation
        // cast is exact).
        // forge-lint: disable-next-line(unsafe-typecast)
        address bidder = address(uint160(log_.topic1));
        // Our own bids, direct or automatic, must never trigger the guard.
        if (bidder == watchedUser) return;

        // `amount` is the first non-indexed parameter, in the log data.
        (uint256 rivalAmount,) = abi.decode(log_.data, (uint256, uint256));

        bytes memory payload = abi.encodeWithSignature(
            "executeCounterBid(address,address,uint256)",
            address(0), // placeholder, overwritten with this contract's address
            watchedUser,
            rivalAmount
        );

        // Emitted before the external call; if the call reverts, the whole
        // transaction (and this event) is rolled back, so the log stays truthful.
        emit CallbackRequested(watchedUser, rivalAmount, recipient);

        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: DESTINATION_CHAIN_ID,
                recipient: recipient,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
    }

    /// @notice Settle any outstanding debt to the system contract from this
    ///         contract's own balance (AbstractPayer plumbing). Permissionless
    ///         by design: it can only ever pay this contract's own debt to the
    ///         system contract.
    function coverDebt() external {
        _coverDebt();
    }
}
