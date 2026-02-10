// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {GigTaskEscrow} from "../src/GigTaskEscrow.sol";
import {MockUSDC} from "./MockUSDC.sol";

contract GigTaskEscrowTest is Test {
    GigTaskEscrow public escrow;
    MockUSDC public usdc;

    address public client;
    address public executor;
    address public feeRecipient;
    address public owner;

    bytes32 constant TASK_ID = keccak256("task-1");
    uint256 constant AMOUNT = 1_000_000; // 1 USDC (6 decimals)
    uint16 constant FEE_BPS = 100; // 1%
    uint16 constant FEE_BPS_USE_DEFAULT = type(uint16).max;

    function setUp() public {
        usdc = new MockUSDC();
        owner = address(this);
        client = makeAddr("client");
        executor = makeAddr("executor");
        feeRecipient = makeAddr("feeRecipient");

        escrow = new GigTaskEscrow(
            address(usdc),
            feeRecipient,
            FEE_BPS,
            60
        );

        usdc.mint(client, 100 * 1e6);
        vm.startPrank(client);
        usdc.approve(address(escrow), type(uint256).max);
        vm.stopPrank();
    }

    function test_createTask() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        assertEq(usdc.balanceOf(address(escrow)), AMOUNT);
        assertEq(usdc.balanceOf(client), 99 * 1e6);

        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(t.client, client);
        assertEq(t.executor, address(0));
        assertEq(t.amount, AMOUNT);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.OPEN));
        assertEq(t.feeBps, FEE_BPS);
    }

    function test_createTask_revert_taskAlreadyExists() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.TaskAlreadyExists.selector);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
    }

    function test_createTask_revert_invalidAmount() public {
        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.InvalidAmount.selector);
        escrow.createTask(TASK_ID, 0, FEE_BPS_USE_DEFAULT);
    }

    function test_reserveTask() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(t.executor, executor);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.RESERVED));
        assertTrue(t.reservedAt > 0);
    }

    function test_reserveTask_onlyClient() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        vm.prank(executor);
        vm.expectRevert(GigTaskEscrow.UnauthorizedClient.selector);
        escrow.reserveTask(TASK_ID, executor);
    }

    function test_reserveTask_revert_invalidExecutor() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.InvalidExecutor.selector);
        escrow.reserveTask(TASK_ID, address(0));
    }

    function test_releaseTask() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        uint256 fee = (AMOUNT * FEE_BPS) / 10_000;
        uint256 executorAmount = AMOUNT - fee;

        vm.prank(client);
        escrow.releaseTask(TASK_ID);

        assertEq(usdc.balanceOf(executor), executorAmount);
        assertEq(usdc.balanceOf(feeRecipient), fee);
        assertEq(usdc.balanceOf(address(escrow)), 0);

        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.RELEASED));
    }

    function test_releaseTask_revert_twice() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);
        vm.prank(client);
        escrow.releaseTask(TASK_ID);

        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.InvalidStatus.selector);
        escrow.releaseTask(TASK_ID);
    }

    function test_cancelTask_OPEN() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        uint256 clientBefore = usdc.balanceOf(client);
        vm.prank(client);
        escrow.cancelTask(TASK_ID);

        assertEq(usdc.balanceOf(client), clientBefore + AMOUNT);
        assertEq(usdc.balanceOf(address(escrow)), 0);
        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.CANCELED));
    }

    function test_cancelTask_RESERVED_withinGrace() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        vm.warp(block.timestamp + 30); // within 60s grace
        uint256 clientBefore = usdc.balanceOf(client);
        vm.prank(client);
        escrow.cancelTask(TASK_ID);

        assertEq(usdc.balanceOf(client), clientBefore + AMOUNT);
        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.REFUNDED));
    }

    function test_cancelTask_RESERVED_afterGrace_reverts() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        vm.warp(block.timestamp + 61);
        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.CancelGraceExceeded.selector);
        escrow.cancelTask(TASK_ID);
    }

    function test_cancelTask_afterRelease_reverts() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);
        vm.prank(client);
        escrow.releaseTask(TASK_ID);

        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.InvalidStatus.selector);
        escrow.cancelTask(TASK_ID);
    }

    function test_reserveAfterCancel_reverts() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.cancelTask(TASK_ID);

        vm.prank(client);
        vm.expectRevert(GigTaskEscrow.InvalidStatus.selector);
        escrow.reserveTask(TASK_ID, executor);
    }

    function test_adminResolve_OPEN_refund() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);

        uint256 clientBefore = usdc.balanceOf(client);
        escrow.adminResolve(TASK_ID, true);

        assertEq(usdc.balanceOf(client), clientBefore + AMOUNT);
        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.REFUNDED));
    }

    function test_adminResolve_RESERVED_release() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        uint256 fee = (AMOUNT * FEE_BPS) / 10_000;
        uint256 executorAmount = AMOUNT - fee;

        escrow.adminResolve(TASK_ID, true);

        assertEq(usdc.balanceOf(executor), executorAmount);
        assertEq(usdc.balanceOf(feeRecipient), fee);
        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.RELEASED));
    }

    function test_adminResolve_RESERVED_refund() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, FEE_BPS_USE_DEFAULT);
        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        uint256 clientBefore = usdc.balanceOf(client);
        escrow.adminResolve(TASK_ID, false);

        assertEq(usdc.balanceOf(client), clientBefore + AMOUNT);
        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(uint256(t.status), uint256(GigTaskEscrow.Status.REFUNDED));
    }

    function test_getTask_computeFee() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, 250); // 2.5% override

        GigTaskEscrow.TaskEscrow memory t = escrow.getTask(TASK_ID);
        assertEq(t.feeBps, 250);
        assertEq(escrow.computeFee(TASK_ID), (AMOUNT * 250) / 10_000);
    }

    function test_feeBpsOverride_atCreate() public {
        vm.prank(client);
        escrow.createTask(TASK_ID, AMOUNT, 50); // 0.5% override, not default

        vm.prank(client);
        escrow.reserveTask(TASK_ID, executor);

        vm.prank(client);
        escrow.releaseTask(TASK_ID);

        uint256 expectedFee = (AMOUNT * 50) / 10_000;
        assertEq(usdc.balanceOf(feeRecipient), expectedFee);
        assertEq(usdc.balanceOf(executor), AMOUNT - expectedFee);
    }

    function test_zeroFeeRecipient_noFeeTransfer() public {
        GigTaskEscrow escrowNoFee = new GigTaskEscrow(address(usdc), address(0), 100, 60);
        usdc.mint(client, 10 * 1e6);
        vm.startPrank(client);
        usdc.approve(address(escrowNoFee), type(uint256).max);
        vm.stopPrank();

        vm.prank(client);
        escrowNoFee.createTask(keccak256("task-no-fee"), AMOUNT, 100);
        vm.prank(client);
        escrowNoFee.reserveTask(keccak256("task-no-fee"), executor);
        vm.prank(client);
        escrowNoFee.releaseTask(keccak256("task-no-fee"));

        assertEq(usdc.balanceOf(executor), AMOUNT);
    }

    function test_setCancelGraceSeconds() public {
        escrow.setCancelGraceSeconds(120);
        assertEq(escrow.cancelGraceSeconds(), 120);
    }

    function test_setCancelGraceSeconds_revert_exceedsMax() public {
        vm.expectRevert(GigTaskEscrow.InvalidCancelGraceSeconds.selector);
        escrow.setCancelGraceSeconds(301);
    }
}
