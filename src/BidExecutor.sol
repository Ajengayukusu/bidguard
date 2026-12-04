// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {AuctionHouse} from "./AuctionHouse.sol";
import {BidVault} from "./BidVault.sol";

/// @title BidExecutor — BidGuard's callback receiver on Base Sepolia (chain 84532).
/// @notice Receives callbacks from BidGuardReactive (Lasna) via the official
///         Reactive callback proxy for Base Sepolia
///         (0x476F44b11F5C942c58f4c8E3d0300E5710743585) and answers a rival bid
///         with the guarded user's counter-bid, paid from their BidVault
///         budget. When the next required bid would exceed the user's cap (or
///         their remaining budget), it records the skip on-chain instead of
///         bidding, so the guard's restraint is as provable as its speed.
/// @dev Omni callback pattern: BOTH guards are required on the handler:
///      `onlyServiceProvider` (msg.sender must be the callback proxy) and
///      `onlyCallbackSender(reactive_)` (the first payload argument, which the
///      Reactive Network overwrites with the reactive contract's address, must
///      be our BidGuardReactive). The expected reactive address is immutable
///      (inherited `_CALLBACK_SENDER`), so deployment order matters:
///      reactive first, then this executor, then `BidGuardReactive.setRecipient`.
contract BidExecutor is AbstractCallback {
    // ----------------------------------------------------------------- events

    event AutoBidPlaced(address indexed user, uint256 amount, uint256 rivalAmount);
    event AutoBidSkipped(address indexed user, uint256 nextBid, uint256 cap, string reason);

    error ZeroAddress();

    // ------------------------------------------------------------------ state

    /// @notice The budget vault this executor is authorised to spend from.
    BidVault public immutable vault;
    /// @notice The auction this executor bids in.
    AuctionHouse public immutable auction;

    /// @param callbackProxy_    Base Sepolia callback proxy.
    /// @param reactiveContract_ Address of BidGuardReactive on Lasna.
    /// @param vault_            Deployed BidVault address on Base Sepolia.
    /// @param auction_          Deployed AuctionHouse address on Base Sepolia.
    constructor(address callbackProxy_, address reactiveContract_, address vault_, address auction_)
        payable
        AbstractCallback(IPayable(payable(callbackProxy_)), reactiveContract_)
    {
        if (
            callbackProxy_ == address(0) || reactiveContract_ == address(0) || vault_ == address(0)
                || auction_ == address(0)
        ) {
            revert ZeroAddress();
        }
        vault = BidVault(payable(vault_));
        auction = AuctionHouse(auction_);
    }

    /// @notice Callback handler invoked by the proxy after a rival bid.
    /// @dev The first parameter is a placeholder in the payload sent by the
    ///      reactive contract (it passes `address(0)`); the Reactive Network
    ///      overwrites the first 160 bits of the payload with the reactive
    ///      contract's own address before delivery, which is what
    ///      `onlyCallbackSender` authenticates.
    /// @param user        The guarded user whose budget would be spent.
    /// @param rivalAmount The rival bid that triggered this callback.
    function executeCounterBid(address reactive_, address user, uint256 rivalAmount)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        uint256 cap = vault.capOf(user);

        // If the auction has already moved past the triggering bid (or our
        // user is somehow highest already), answer the CURRENT state, not
        // the stale trigger.
        if (auction.highestBidder() == user) {
            emit AutoBidSkipped(user, 0, cap, "already highest bidder");
            return;
        }
        uint256 base = rivalAmount;
        uint256 currentHighest = auction.highestBid();
        if (currentHighest > base) base = currentHighest;
        uint256 nextBid = base + auction.MIN_INCREMENT();

        if (cap == 0) {
            emit AutoBidSkipped(user, nextBid, cap, "no cap set");
            return;
        }
        if (nextBid > cap) {
            emit AutoBidSkipped(user, nextBid, cap, "exceeds cap");
            return;
        }
        if (nextBid > vault.balanceOf(user)) {
            emit AutoBidSkipped(user, nextBid, cap, "insufficient budget");
            return;
        }

        vault.placeBidFromBudget(user, address(auction), nextBid);
        emit AutoBidPlaced(user, nextBid, rivalAmount);
    }

    /// @notice Settle any outstanding debt to the callback proxy from this
    ///         contract's own balance (AbstractPayer plumbing). Permissionless
    ///         by design: it can only ever pay this contract's own debt to its
    ///         own service provider.
    function coverDebt() external {
        _coverDebt();
    }
}
