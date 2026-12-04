// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";
import {BidVault} from "../src/BidVault.sol";

contract BidVaultTest is Test {
    BidVault internal vault;
    AuctionHouse internal auction;
    address internal user = makeAddr("user");
    address internal executor = makeAddr("executor");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        vault = new BidVault();
        auction = new AuctionHouse("Lot 001, Reactive Genesis Badge", 365 days);
        auction.setBidAgent(address(vault));
        vm.deal(user, 10 ether);
        vm.deal(stranger, 10 ether);
    }

    function test_Deposit_CreditsBudget() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit BidVault.BudgetSet(user, 0.0012 ether);
        vm.prank(user);
        vault.deposit{value: 0.0012 ether}();
        assertEq(vault.balanceOf(user), 0.0012 ether);
        assertEq(address(vault).balance, 0.0012 ether);
    }

    function test_Deposit_ZeroReverts() public {
        vm.prank(user);
        vm.expectRevert(BidVault.ZeroDeposit.selector);
        vault.deposit{value: 0}();
    }

    function test_SetCap_StoresAndEmits() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit BidVault.CapSet(user, 0.0005 ether);
        vm.prank(user);
        vault.setCap(0.0005 ether);
        assertEq(vault.capOf(user), 0.0005 ether);
    }

    function test_Withdraw_LeftoverBudget() public {
        vm.prank(user);
        vault.deposit{value: 0.001 ether}();
        uint256 before = user.balance;
        vm.prank(user);
        vault.withdraw(0.0004 ether);
        assertEq(vault.balanceOf(user), 0.0006 ether);
        assertEq(user.balance, before + 0.0004 ether);

        vm.prank(user);
        vm.expectRevert(
            abi.encodeWithSelector(BidVault.InsufficientBudget.selector, 0.0007 ether, 0.0006 ether)
        );
        vault.withdraw(0.0007 ether);
    }

    function test_SetExecutor_OwnerOnly() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(BidVault.NotOwner.selector, stranger));
        vault.setExecutor(executor);
        vault.setExecutor(executor);
        assertEq(vault.executor(), executor);
    }

    function test_PlaceBidFromBudget_OnlyExecutor() public {
        vm.prank(user);
        vault.deposit{value: 0.001 ether}();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(BidVault.NotExecutor.selector, stranger));
        vault.placeBidFromBudget(user, address(auction), 0.0001 ether);
    }

    function test_PlaceBidFromBudget_SpendsBudget_UserIsBidder() public {
        vault.setExecutor(executor);
        vm.prank(user);
        vault.deposit{value: 0.0012 ether}();

        vm.expectEmit(true, true, false, true, address(vault));
        emit BidVault.BudgetBidPlaced(user, address(auction), 0.00015 ether);
        vm.prank(executor);
        vault.placeBidFromBudget(user, address(auction), 0.00015 ether);

        assertEq(vault.balanceOf(user), 0.0012 ether - 0.00015 ether);
        assertEq(auction.highestBidder(), user);
        assertEq(auction.highestBid(), 0.00015 ether);
        assertEq(address(auction).balance, 0.00015 ether);
    }

    function test_PlaceBidFromBudget_InsufficientBudgetReverts() public {
        vault.setExecutor(executor);
        vm.prank(user);
        vault.deposit{value: 0.0001 ether}();
        vm.prank(executor);
        vm.expectRevert(
            abi.encodeWithSelector(BidVault.InsufficientBudget.selector, 0.0002 ether, 0.0001 ether)
        );
        vault.placeBidFromBudget(user, address(auction), 0.0002 ether);
    }
}
