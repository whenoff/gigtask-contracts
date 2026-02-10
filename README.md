# gigtask-contracts

Smart contracts for [GigTask](https://github.com/your-org/gigtask) on **Base Mainnet**: USDC escrow for tasks with release/refund and cancel grace.

## What it does

- **GigTaskEscrow**: holds USDC (6 decimals) per task; lifecycle **CREATE → RESERVE → RELEASE** or **CANCEL/REFUND**.
- **Cancel grace**: client can cancel a RESERVED task only within `cancelGraceSeconds` after `reservedAt` (e.g. 60s, max 300s).
- **Admin resolve**: owner can force resolve OPEN (refund) or RESERVED (release to executor or refund to client) for emergencies.
- **Fees**: optional per-task `feeBps` (or global default); when `feeRecipient` is `address(0)`, no fee is taken.

Target chain: **Base Mainnet only** (chainId 8453). USDC: `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`.

## Task ID (for the app)

The contract uses a single identifier derived from the Supabase task UUID string:

```solidity
bytes32 taskId = keccak256(abi.encodePacked(taskIdString));
```

**JavaScript (ethers v6):**

```js
import { keccak256, toUtf8Bytes } from "ethers";
const taskId = keccak256(toUtf8Bytes(supabaseTaskIdString));
```

**ethers v5:**

```js
const taskId = ethers.utils.keccak256(ethers.utils.toUtf8Bytes(supabaseTaskIdString));
```

Use the same `taskId` for `createTask`, `reserveTask`, `releaseTask`, and `cancelTask` so the app and contract stay in sync.

## Commands

- **Tests:** `forge test`
- **Build:** `forge build`
- **Deploy (Base Mainnet):** set env vars then:

```bash
export PRIVATE_KEY=...
export FEE_RECIPIENT=0x...
export DEFAULT_FEE_BPS=100
export CANCEL_GRACE_SECONDS=60
# USDC_ADDRESS defaults to Base mainnet USDC
forge script script/Deploy.s.sol --rpc-url https://mainnet.base.org --broadcast --verify
```

Optional: `USDC_ADDRESS`, `CANCEL_GRACE_SECONDS` (default 60). Verification may require `--verifier-url` and `ETHERSCAN_API_KEY` (or BaseScan) depending on your Foundry setup.

## Security notes

- **MVP**: acceptance and disputes are handled offchain (Supabase + app). The contract only holds funds and enforces release/refund/cancel rules.
- **adminResolve** is a privileged owner action; use only for emergencies.
- Uses OpenZeppelin **ReentrancyGuard** and **SafeERC20**. Recommend an audit before mainnet.

## License

MIT
