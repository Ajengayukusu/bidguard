// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";
import {BidVault} from "../src/BidVault.sol";
import {BidExecutor} from "../src/BidExecutor.sol";
import {MockSystemContract} from "./mocks/MockSystemContract.sol";

contract BidExecutorTest is Test {
    AuctionHouse internal auction;
    BidVault internal vault;
    BidExecutor internal exec;
    address internal proxy = makeAddr("callbackProxy");
    address internal reactive = makeAddr("bidGuardReactive");
    address internal user = makeAddr("user");
    address internal rival = makeAddr("rival");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant CAP = 0.0005 ether;
    uint256 internal constant BUDGET = 0.0012 ether;

    function setUp() public {
        auction = new AuctionHouse("Lot 001, Reactive Genesis Badge", 365 days);
        vault = new BidVault();
        exec = new BidExecutor(proxy, reactive, address(vault), address(auction));
        vault.setExecutor(address(exec));
        auction.setBidAgent(address(vault));

        vm.deal(user, 10 ether);
        vm.deal(rival, 10 ether);
        vm.prank(user);
        vault.deposit{value: BUDGET}();
        vm.prank(user);
        vault.setCap(CAP);
    }

    function _rivalBid(uint256 amount) internal {
        vm.prank(rival);
        auction.placeBid{value: amount}();
    }

    function test_ExecuteCounterBid_PlacesBidFromBudget() public {
        _rivalBid(0.0001 ether);

        vm.expectEmit(true, false, false, true, address(exec));
        emit BidExecutor.AutoBidPlaced(user, 0.00015 ether, 0.0001 ether);
        vm.prank(proxy);
        exec.executeCounterBid(reactive, user, 0.0001 ether);

        assertEq(auction.highestBidder(), user);
        assertEq(auction.highestBid(), 0.00015 ether);
        assertEq(vault.balanceOf(user), BUDGET - 0.00015 ether);
    }

    function test_ExecuteCounterBid_DirectCallReverts() public {
        _rivalBid(0.0001 ether);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, stranger, proxy));
        vm.prank(stranger);
        exec.executeCounterBid(reactive, user, 0.0001 ether);
    }

    function test_ExecuteCounterBid_WrongReactiveSenderReverts() public {
        _rivalBid(0.0001 ether);
        vm.expectRevert(
            abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, stranger, reactive)
        );
        vm.prank(proxy);
        exec.executeCounterBid(stranger, user, 0.0001 ether);
    }

    function test_ExecuteCounterBid_SkipsWhenNextBidExceedsCap() public {
        _rivalBid(0.0005 ether); // next required: 0.00055 > cap 0.0005

        vm.expectEmit(true, false, false, true, address(exec));
        emit BidExecutor.AutoBidSkipped(user, 0.00055 ether, CAP, "exceeds cap");
        vm.prank(proxy);
        exec.executeCounterBid(reactive, user, 0.0005 ether);

        assertEq(auction.highestBidder(), rival);
        assertEq(vault.balanceOf(user), BUDGET);
    }

    function test_ExecuteCounterBid_SkipsWhenBudgetInsufficient() public {
        // Drain the budget below the next bid while keeping the cap high.
        vm.prank(user);
        vault.setCap(1 ether);
        vm.prank(user);
        vault.withdraw(BUDGET - 0.0001 ether);
        _rivalBid(0.0001 ether); // next required 0.00015 > remaining 0.0001

        vm.expectEmit(true, false, false, true, address(exec));
        emit BidExecutor.AutoBidSkipped(user, 0.00015 ether, 1 ether, "insufficient budget");
        vm.prank(proxy);
        exec.executeCounterBid(reactive, user, 0.0001 ether);
        assertEq(auction.highestBidder(), rival);
    }

    function test_ExecuteCounterBid_SkipsWhenNoCapSet() public {
        address noCapUser = makeAddr("noCapUser");
        vm.deal(noCapUser, 10 ether);
        vm.prank(noCapUser);
        vault.deposit{value: BUDGET}();
        _rivalBid(0.0001 ether);

        vm.expectEmit(true, false, false, true, address(exec));
        emit BidExecutor.AutoBidSkipped(noCapUser, 0.00015 ether, 0, "no cap set");
        vm.prank(proxy);
        exec.executeCounterBid(reactive, noCapUser, 0.0001 ether);
        assertEq(auction.highestBidder(), rival);
    }

    function test_ExecuteCounterBid_SkipsWhenAlreadyHighest() public {
        _rivalBid(0.0001 ether);
        vm.prank(proxy);
        exec.executeCounterBid(reactive, user, 0.0001 ether);
        assertEq(auction.highestBidder(), user);

        vm.expectEmit(true, false, false, true, address(exec));
        emit BidExecutor.AutoBidSkipped(user, 0, CAP, "already highest bidder");
        vm.prank(proxy);
        exec.executeCounterBid(reactive, user, 0.0001 ether);
    }

    function test_Constructor_StoresContractsAndSender() public view {
        assertEq(address(exec.vault()), address(vault));
        assertEq(address(exec.auction()), address(auction));
        assertEq(exec._CALLBACK_SENDER(), reactive);
        assertEq(address(exec._SERVICE_PROVIDER()), proxy);
    }

    function test_CoverDebt_PaysProxyFromBalance() public {
        MockSystemContract mock = new MockSystemContract();
        vm.etch(proxy, address(mock).code);
        MockSystemContract etched = MockSystemContract(payable(proxy));
        etched.setDebt(0.05 ether);

        vm.deal(address(exec), 0.2 ether);
        uint256 proxyBefore = proxy.balance;
        exec.coverDebt();
        assertEq(proxy.balance, proxyBefore + 0.05 ether);
        assertEq(address(exec).balance, 0.15 ether);
    }
}
