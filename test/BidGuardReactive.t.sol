// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";
import {BidVault} from "../src/BidVault.sol";
import {BidExecutor} from "../src/BidExecutor.sol";
import {BidGuardReactive} from "../src/BidGuardReactive.sol";
import {MockSystemContract} from "./mocks/MockSystemContract.sol";

contract BidGuardReactiveTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    uint256 internal constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    AuctionHouse internal auction;
    BidGuardReactive internal reactive;
    MockSystemContract internal sys; // the etched copy lives at SYSTEM_ADDR

    address internal user = makeAddr("user");
    address internal rival = makeAddr("rival");
    address internal executorAddr = makeAddr("executor");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        // Etch the mock system contract at the real SYSTEM address BEFORE
        // deploying the reactive contract (its constructor subscribes).
        MockSystemContract mock = new MockSystemContract();
        vm.etch(SYSTEM_ADDR, address(mock).code);
        sys = MockSystemContract(payable(SYSTEM_ADDR));

        auction = new AuctionHouse("Lot 001, Reactive Genesis Badge", 365 days);
        reactive = new BidGuardReactive(address(auction), user, executorAddr);
    }

    function _bidLog(address bidder, uint256 amount) internal view returns (IReactive.LogRecord memory log) {
        log = IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(auction),
            topic0: uint256(keccak256("BidPlaced(address,uint256,uint256)")),
            topic1: uint256(uint160(bidder)),
            topic2: 0,
            topic3: 0,
            data: abi.encode(amount, block.timestamp),
            blockNumber: 12345,
            opCode: 2,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
    }

    // ----------------------------------------------------------- constructor

    function test_Constructor_SubscribesToAuctionBids() public view {
        assertEq(sys.subscribeCalls(), 1);
        assertEq(sys.lastChainId(), 84532);
        assertEq(sys.lastContract(), address(auction));
        assertEq(sys.lastTopic0(), uint256(keccak256("BidPlaced(address,uint256,uint256)")));
        assertEq(sys.lastTopic1(), REACTIVE_IGNORE);
        assertEq(reactive.auction(), address(auction));
        assertEq(reactive.watchedUser(), user);
        assertEq(reactive.executor(), executorAddr);
        assertEq(reactive.owner(), address(this));
    }

    function test_TopicConstant_MatchesAuctionEvent() public {
        vm.recordLogs();
        vm.deal(rival, 1 ether);
        vm.prank(rival);
        auction.placeBid{value: 0.0001 ether}();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertGt(logs.length, 0);
        assertEq(uint256(logs[0].topics[0]), reactive.BID_TOPIC0());
    }

    // ----------------------------------------------------------------- react

    function test_React_RivalBidRequestsCallback() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);

        vm.expectEmit(true, false, false, true, address(reactive));
        emit BidGuardReactive.CallbackRequested(user, 0.0001 ether, executorAddr);
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);

        assertEq(sys.callbackRequests(), 1);
        assertEq(sys.lastCallbackChainId(), 84532);
        assertEq(sys.lastRecipient(), executorAddr);
        assertEq(sys.lastGasLimit(), 1_000_000);
        bytes memory expected =
            abi.encodeWithSignature("executeCounterBid(address,address,uint256)", address(0), user, 0.0001 ether);
        assertEq(sys.lastPayload(), expected);
    }

    function test_React_OwnBidIgnoredSilently() public {
        IReactive.LogRecord memory log = _bidLog(user, 0.00015 ether);
        vm.prank(SYSTEM_ADDR);
        reactive.react(log); // must NOT revert and must NOT request a callback
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_OnlySystem() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, stranger, SYSTEM_ADDR));
        vm.prank(stranger);
        reactive.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_IgnoresWrongTopicSilently() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        log.topic0 = uint256(keccak256("SomeOtherEvent(address,uint256,uint256)"));
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_IgnoresWrongChainSilently() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        log.chainId = 1;
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_IgnoresWrongContractSilently() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        log.contractAddress = stranger;
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_IgnoresShortDataSilently() public {
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        log.data = abi.encode(uint256(1));
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    function test_React_NoRecipientYet_SkipsSilently() public {
        BidGuardReactive pending = new BidGuardReactive(address(auction), user, address(0));
        IReactive.LogRecord memory log = _bidLog(rival, 0.0001 ether);
        vm.prank(SYSTEM_ADDR);
        pending.react(log);
        assertEq(sys.callbackRequests(), 0);
    }

    // ------------------------------------------------------------ setRecipient

    function test_SetRecipient_OwnerOnly_AndTakesEffect() public {
        BidGuardReactive pending = new BidGuardReactive(address(auction), user, address(0));

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(BidGuardReactive.NotOwner.selector, stranger));
        pending.setRecipient(executorAddr);

        pending.setRecipient(executorAddr);
        assertEq(pending.executor(), executorAddr);

        IReactive.LogRecord memory log = _bidLog(rival, 0.0002 ether);
        vm.prank(SYSTEM_ADDR);
        pending.react(log);
        assertEq(sys.callbackRequests(), 1);
        assertEq(sys.lastRecipient(), executorAddr);
    }

    // -------------------------------------------------------------- coverDebt

    function test_CoverDebt_PaysSystemFromBalance() public {
        sys.setDebt(0.03 ether);
        vm.deal(address(reactive), 0.1 ether);
        uint256 sysBefore = SYSTEM_ADDR.balance;
        reactive.coverDebt();
        assertEq(SYSTEM_ADDR.balance, sysBefore + 0.03 ether);
        assertEq(address(reactive).balance, 0.07 ether);
    }
}

/// @notice End-to-end local simulation of the full BidGuard loop:
///         rival bid -> (recorded log) -> system calls react() -> callback
///         payload captured -> sender injected -> proxy delivers -> executor
///         counter-bids from the user's budget. The third act proves the cap:
///         a rival bid that pushes the next required bid over the cap is
///         answered with an on-chain skip, not a bid.
contract BidGuardFullLoopTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    address internal constant BASE_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;

    AuctionHouse internal auction;
    BidVault internal vault;
    BidGuardReactive internal reactive;
    BidExecutor internal exec;
    MockSystemContract internal sys;

    address internal user = makeAddr("user");
    address internal rival = makeAddr("rival");

    uint256 internal constant CAP = 0.0005 ether;
    uint256 internal constant BUDGET = 0.0012 ether;

    function setUp() public {
        MockSystemContract mock = new MockSystemContract();
        vm.etch(SYSTEM_ADDR, address(mock).code);
        sys = MockSystemContract(payable(SYSTEM_ADDR));

        auction = new AuctionHouse("Lot 001, Reactive Genesis Badge", 365 days);
        vault = new BidVault();
        // Deployment order: reactive first (recipient unset), executor second
        // (needs the reactive address), then wire everything.
        reactive = new BidGuardReactive(address(auction), user, address(0));
        exec = new BidExecutor(BASE_PROXY, address(reactive), address(vault), address(auction));
        reactive.setRecipient(address(exec));
        vault.setExecutor(address(exec));
        auction.setBidAgent(address(vault));

        vm.deal(user, 10 ether);
        vm.deal(rival, 10 ether);
        vm.prank(user);
        vault.deposit{value: BUDGET}();
        vm.prank(user);
        vault.setCap(CAP);
    }

    /// @dev The network overwrites the first payload argument (bytes 16..35 of
    ///      the calldata: 4 selector + 12 padding) with the reactive address.
    function _injectSender(bytes memory payload, address sender) internal pure returns (bytes memory) {
        bytes20 b = bytes20(sender);
        for (uint256 i = 0; i < 20; ++i) {
            payload[16 + i] = b[i];
        }
        return payload;
    }

    /// @dev Runs one rival bid through the whole simulated reactive path and
    ///      returns the callback requests count afterwards.
    function _rivalBidAndReact(uint256 amount) internal returns (uint256 callbacks) {
        vm.recordLogs();
        vm.prank(rival);
        auction.placeBid{value: amount}();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint256(logs[0].topics[0]), reactive.BID_TOPIC0());

        IReactive.LogRecord memory log = IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(auction),
            topic0: uint256(logs[0].topics[0]),
            topic1: uint256(logs[0].topics[1]),
            topic2: 0,
            topic3: 0,
            data: logs[0].data,
            blockNumber: block.number,
            opCode: 2,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
        uint256 before = sys.callbackRequests();
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
        callbacks = sys.callbackRequests();
        assertEq(callbacks, before + 1);
        assertEq(sys.lastRecipient(), address(exec));

        bytes memory payload = _injectSender(sys.lastPayload(), address(reactive));
        vm.prank(BASE_PROXY);
        (bool ok, bytes memory err) = address(exec).call(payload);
        if (!ok) revert(string(err));
    }

    function test_FullLoop_TwoCounterBidsThenCapSkip() public {
        // Act 1: rival opens at 0.0001, guard answers 0.00015 within the callback.
        _rivalBidAndReact(0.0001 ether);
        assertEq(auction.highestBidder(), user);
        assertEq(auction.highestBid(), 0.00015 ether);
        assertEq(vault.balanceOf(user), BUDGET - 0.00015 ether);

        // Act 2: rival raises to 0.0002, guard answers 0.00025.
        _rivalBidAndReact(0.0002 ether);
        assertEq(auction.highestBidder(), user);
        assertEq(auction.highestBid(), 0.00025 ether);
        assertEq(vault.balanceOf(user), BUDGET - 0.0004 ether);
        // The user's outbid first counter-bid is refundable via the pull pattern.
        assertEq(auction.pendingReturns(user), 0.00015 ether);

        // Act 3: rival jumps to 0.0005; next required 0.00055 exceeds the cap,
        // so the callback records a skip and the budget stays untouched.
        _rivalBidAndReact(0.0005 ether);
        assertEq(auction.highestBidder(), rival);
        assertEq(auction.highestBid(), 0.0005 ether);
        assertEq(vault.balanceOf(user), BUDGET - 0.0004 ether);
        assertEq(sys.callbackRequests(), 3);
    }

    function test_FullLoop_OwnAutoBidDoesNotRetrigger() public {
        _rivalBidAndReact(0.0001 ether);
        assertEq(auction.highestBidder(), user);

        // Feed the log of the user's OWN automatic bid back into react():
        // the guard must stay silent, or it would bid against itself forever.
        IReactive.LogRecord memory ownLog = IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(auction),
            topic0: reactive.BID_TOPIC0(),
            topic1: uint256(uint160(user)),
            topic2: 0,
            topic3: 0,
            data: abi.encode(0.00015 ether, block.timestamp),
            blockNumber: block.number,
            opCode: 2,
            blockHash: 0,
            txHash: 0,
            logIndex: 0
        });
        uint256 before = sys.callbackRequests();
        vm.prank(SYSTEM_ADDR);
        reactive.react(ownLog);
        assertEq(sys.callbackRequests(), before);
    }
}
