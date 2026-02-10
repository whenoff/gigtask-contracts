// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {GigTaskEscrow} from "../src/GigTaskEscrow.sol";

/**
 * Deploy GigTaskEscrow to Base Mainnet only.
 * Required: set PRIVATE_KEY in env (the deployer wallet key).
 * Env: USDC_ADDRESS (default Base mainnet USDC), FEE_RECIPIENT, DEFAULT_FEE_BPS, CANCEL_GRACE_SECONDS (optional, default 60).
 */
contract Deploy is Script {
    address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    function run() external returns (GigTaskEscrow) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");

        address usdcAddress = vm.envOr("USDC_ADDRESS", BASE_USDC);
        address feeRecipient = vm.envOr("FEE_RECIPIENT", address(0));
        uint16 defaultFeeBps = uint16(vm.envOr("DEFAULT_FEE_BPS", uint256(0)));
        uint256 cancelGraceSeconds = vm.envOr("CANCEL_GRACE_SECONDS", uint256(60));

        vm.startBroadcast(deployerKey);

        GigTaskEscrow escrow = new GigTaskEscrow(
            usdcAddress,
            feeRecipient,
            defaultFeeBps,
            cancelGraceSeconds
        );

        vm.stopBroadcast();

        console2.log("GigTaskEscrow deployed at:", address(escrow));
        return escrow;
    }
}
