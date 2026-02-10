// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title GigTaskEscrow
 * @notice USDC escrow for GigTask tasks on Base Mainnet. Lifecycle: CREATE -> RESERVE -> RELEASE or CANCEL/REFUND.
 * @dev Task id for the app: bytes32 taskId = keccak256(abi.encodePacked(supabaseTaskIdString)).
 *      Example (JS/ethers): ethers.keccak256(ethers.toUtf8Bytes(taskIdString))
 */
contract GigTaskEscrow is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_CANCEL_GRACE_SECONDS = 300;
    uint16 public constant FEE_BPS_USE_DEFAULT = type(uint16).max;

    enum Status {
        NONE,
        OPEN,
        RESERVED,
        RELEASED,
        REFUNDED,
        CANCELED
    }

    struct TaskEscrow {
        address client;
        address executor;
        uint256 amount;
        Status status;
        uint64 createdAt;
        uint64 reservedAt;
        uint16 feeBps;
    }

    IERC20 public immutable usdc;
    address public feeRecipient;
    uint16 public defaultFeeBps;
    uint256 public cancelGraceSeconds;

    mapping(bytes32 taskId => TaskEscrow) public tasks;

    event TaskCreated(bytes32 indexed taskId, address indexed client, uint256 amountUsdc6, uint16 feeBps);
    event TaskReserved(bytes32 indexed taskId, address indexed client, address indexed executor, uint64 reservedAt);
    event TaskReleased(bytes32 indexed taskId, address indexed client, address indexed executor, uint256 executorAmount, uint256 fee);
    event TaskCanceled(bytes32 indexed taskId, address indexed client, uint256 amount);
    event TaskRefunded(bytes32 indexed taskId, address indexed client, uint256 amount);
    event AdminResolved(bytes32 indexed taskId, bool releaseToExecutor);
    event FeeRecipientSet(address indexed feeRecipient);
    event DefaultFeeBpsSet(uint16 defaultFeeBps);
    event CancelGraceSecondsSet(uint256 cancelGraceSeconds);

    error TaskDoesNotExist();
    error TaskAlreadyExists();
    error InvalidAmount();
    error InvalidExecutor();
    error UnauthorizedClient();
    error InvalidStatus();
    error CancelGraceExceeded();
    error InvalidCancelGraceSeconds();

    constructor(
        address _usdc,
        address _feeRecipient,
        uint16 _defaultFeeBps,
        uint256 _cancelGraceSeconds
    ) Ownable(msg.sender) {
        usdc = IERC20(_usdc);
        feeRecipient = _feeRecipient;
        defaultFeeBps = _defaultFeeBps;
        if (_cancelGraceSeconds == 0 || _cancelGraceSeconds > MAX_CANCEL_GRACE_SECONDS) {
            revert InvalidCancelGraceSeconds();
        }
        cancelGraceSeconds = _cancelGraceSeconds;
    }

    /**
     * @notice Create escrow for a task. Pulls USDC from caller.
     * @param taskId keccak256(abi.encodePacked(supabaseTaskIdString))
     * @param amountUsdc6 Amount in USDC 6-decimal units (e.g. parseUnits("15.50", 6))
     * @param feeBpsOverride Pass FEE_BPS_USE_DEFAULT (0xFFFF) to use defaultFeeBps
     */
    function createTask(bytes32 taskId, uint256 amountUsdc6, uint16 feeBpsOverride) external nonReentrant {
        if (tasks[taskId].status != Status.NONE) revert TaskAlreadyExists();
        if (amountUsdc6 == 0) revert InvalidAmount();

        uint16 feeBps = feeBpsOverride == FEE_BPS_USE_DEFAULT ? defaultFeeBps : feeBpsOverride;

        usdc.safeTransferFrom(msg.sender, address(this), amountUsdc6);

        tasks[taskId] = TaskEscrow({
            client: msg.sender,
            executor: address(0),
            amount: amountUsdc6,
            status: Status.OPEN,
            createdAt: uint64(block.timestamp),
            reservedAt: 0,
            feeBps: feeBps
        });

        emit TaskCreated(taskId, msg.sender, amountUsdc6, feeBps);
    }

    /**
     * @notice Reserve task for an executor (maps to app "CLAIMED").
     */
    function reserveTask(bytes32 taskId, address executor) external {
        TaskEscrow storage t = tasks[taskId];
        if (t.status != Status.OPEN) revert InvalidStatus();
        if (msg.sender != t.client) revert UnauthorizedClient();
        if (executor == address(0)) revert InvalidExecutor();

        t.executor = executor;
        t.status = Status.RESERVED;
        t.reservedAt = uint64(block.timestamp);

        emit TaskReserved(taskId, t.client, executor, t.reservedAt);
    }

    /**
     * @notice Release payment to executor (and fee to feeRecipient). Client-only, status must be RESERVED.
     */
    function releaseTask(bytes32 taskId) external nonReentrant {
        TaskEscrow storage t = tasks[taskId];
        if (t.status != Status.RESERVED) revert InvalidStatus();
        if (msg.sender != t.client) revert UnauthorizedClient();

        uint256 fee = feeRecipient != address(0) ? (t.amount * t.feeBps) / 10_000 : 0;
        uint256 executorAmount = t.amount - fee;

        t.status = Status.RELEASED;

        usdc.safeTransfer(t.executor, executorAmount);
        if (feeRecipient != address(0) && fee > 0) {
            usdc.safeTransfer(feeRecipient, fee);
        }

        emit TaskReleased(taskId, t.client, t.executor, executorAmount, fee);
    }

    /**
     * @notice Cancel/refund: OPEN -> full refund (CANCELED); RESERVED -> full refund only within cancel grace (REFUNDED).
     */
    function cancelTask(bytes32 taskId) external nonReentrant {
        TaskEscrow storage t = tasks[taskId];
        if (msg.sender != t.client) revert UnauthorizedClient();

        if (t.status == Status.OPEN) {
            t.status = Status.CANCELED;
            usdc.safeTransfer(t.client, t.amount);
            emit TaskCanceled(taskId, t.client, t.amount);
            return;
        }

        if (t.status == Status.RESERVED) {
            if (block.timestamp > t.reservedAt + cancelGraceSeconds) revert CancelGraceExceeded();
            t.status = Status.REFUNDED;
            usdc.safeTransfer(t.client, t.amount);
            emit TaskRefunded(taskId, t.client, t.amount);
            return;
        }

        revert InvalidStatus();
    }

    /**
     * @notice Owner-only emergency resolve: RESERVED -> release to executor or refund client; OPEN -> refund client.
     */
    function adminResolve(bytes32 taskId, bool releaseToExecutor) external onlyOwner nonReentrant {
        TaskEscrow storage t = tasks[taskId];
        if (t.status == Status.OPEN) {
            t.status = Status.REFUNDED;
            usdc.safeTransfer(t.client, t.amount);
            emit TaskRefunded(taskId, t.client, t.amount);
            emit AdminResolved(taskId, false);
            return;
        }
        if (t.status == Status.RESERVED) {
            if (releaseToExecutor) {
                uint256 fee = feeRecipient != address(0) ? (t.amount * t.feeBps) / 10_000 : 0;
                uint256 executorAmount = t.amount - fee;
                t.status = Status.RELEASED;
                usdc.safeTransfer(t.executor, executorAmount);
                if (feeRecipient != address(0) && fee > 0) {
                    usdc.safeTransfer(feeRecipient, fee);
                }
                emit TaskReleased(taskId, t.client, t.executor, executorAmount, fee);
            } else {
                t.status = Status.REFUNDED;
                usdc.safeTransfer(t.client, t.amount);
                emit TaskRefunded(taskId, t.client, t.amount);
            }
            emit AdminResolved(taskId, releaseToExecutor);
            return;
        }
        revert InvalidStatus();
    }

    function getTask(bytes32 taskId) external view returns (TaskEscrow memory) {
        return tasks[taskId];
    }

    function computeFee(bytes32 taskId) external view returns (uint256 feeUsdc6) {
        TaskEscrow storage t = tasks[taskId];
        return (t.amount * t.feeBps) / 10_000;
    }

    function setFeeRecipient(address _feeRecipient) external onlyOwner {
        feeRecipient = _feeRecipient;
        emit FeeRecipientSet(_feeRecipient);
    }

    function setDefaultFeeBps(uint16 _defaultFeeBps) external onlyOwner {
        defaultFeeBps = _defaultFeeBps;
        emit DefaultFeeBpsSet(_defaultFeeBps);
    }

    function setCancelGraceSeconds(uint256 _cancelGraceSeconds) external onlyOwner {
        if (_cancelGraceSeconds == 0 || _cancelGraceSeconds > MAX_CANCEL_GRACE_SECONDS) {
            revert InvalidCancelGraceSeconds();
        }
        cancelGraceSeconds = _cancelGraceSeconds;
        emit CancelGraceSecondsSet(_cancelGraceSeconds);
    }
}
