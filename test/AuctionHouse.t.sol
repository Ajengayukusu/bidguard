// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";

contract AuctionHouseTest is Test {
    AuctionHouse internal auction;
    address internal owner = address(this);
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal vault = makeAddr("vault");

    uint256 internal constant INC = 0.00005 ether;

    function setUp() public {
        auction = new AuctionHouse("Lot 001, Reactive Genesis Badge", 365 days);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(vault, 10 ether);
    }

    function test_Constructor_RecordsLot() public view {
        assertEq(auction.lotName(), "Lot 001, Reactive Genesis Badge");
        assertEq(auction.owner(), owner);
        assertEq(auction.MIN_INCREMENT(), INC);
        assertGt(auction.endTime(), block.timestamp);
        assertEq(auction.highestBid(), 0);
        assertEq(auction.minNextBid(), INC);
    }

    function test_PlaceBid_FirstBidAtIncrement() public {
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionHouse.BidPlaced(alice, INC, block.timestamp);
        vm.prank(alice);
        auction.placeBid{value: INC}();
        assertEq(auction.highestBidder(), alice);
        assertEq(auction.highestBid(), INC);
        assertEq(auction.bidCount(), 1);
    }

    function test_PlaceBid_BelowIncrementReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.BidTooLow.selector, INC - 1, INC));
        auction.placeBid{value: INC - 1}();
    }

    function test_PlaceBid_MustBeatHighestByIncrement() public {
        vm.prank(alice);
        auction.placeBid{value: 0.0001 ether}();

        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(AuctionHouse.BidTooLow.selector, 0.0001 ether + INC - 1, 0.0001 ether + INC)
        );
        auction.placeBid{value: 0.0001 ether + INC - 1}();

        vm.prank(bob);
        auction.placeBid{value: 0.0001 ether + INC}();
        assertEq(auction.highestBidder(), bob);
        assertEq(auction.highestBid(), 0.00015 ether);
    }

    function test_PlaceBid_OutbidCreditsPendingReturns_PullWithdrawal() public {
        vm.prank(alice);
        auction.placeBid{value: 0.0001 ether}();
        vm.prank(bob);
        auction.placeBid{value: 0.0002 ether}();

        assertEq(auction.pendingReturns(alice), 0.0001 ether);
        uint256 before = alice.balance;
        vm.prank(alice);
        auction.withdrawReturns();
        assertEq(alice.balance, before + 0.0001 ether);
        assertEq(auction.pendingReturns(alice), 0);

        vm.prank(alice);
        vm.expectRevert(AuctionHouse.NothingToWithdraw.selector);
        auction.withdrawReturns();
    }

    function test_PlaceBidFor_OnlyBidAgent_RecordsUserAsBidder() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.NotBidAgent.selector, alice));
        auction.placeBidFor{value: 0.0001 ether}(bob);

        auction.setBidAgent(vault);
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionHouse.BidPlaced(bob, 0.0001 ether, block.timestamp);
        vm.prank(vault);
        auction.placeBidFor{value: 0.0001 ether}(bob);
        assertEq(auction.highestBidder(), bob);
    }

    function test_SetBidAgent_OwnerOnly() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.NotOwner.selector, alice));
        auction.setBidAgent(vault);
    }

    function test_PlaceBid_AfterEndReverts() public {
        vm.warp(auction.endTime() + 1);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(AuctionHouse.AuctionEnded.selector, auction.endTime(), block.timestamp)
        );
        auction.placeBid{value: INC}();
    }

    function test_Settle_PaysOwnerAndRecordsWinner() public {
        vm.prank(alice);
        auction.placeBid{value: 0.0001 ether}();
        vm.prank(bob);
        auction.placeBid{value: 0.0002 ether}();

        vm.expectRevert(
            abi.encodeWithSelector(AuctionHouse.AuctionNotEnded.selector, auction.endTime(), block.timestamp)
        );
        auction.settle();

        vm.warp(auction.endTime() + 1);
        uint256 ownerBefore = owner.balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionHouse.AuctionSettled(bob, 0.0002 ether);
        auction.settle();
        assertTrue(auction.settled());
        assertEq(owner.balance, ownerBefore + 0.0002 ether);

        vm.expectRevert(AuctionHouse.AlreadySettled.selector);
        auction.settle();
    }

    receive() external payable {}
}
