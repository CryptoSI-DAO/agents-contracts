// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {FeeRouter} from "../src/FeeRouter.sol";

interface IERC20 {
    function approve(address spender, uint256 amount) external returns (bool);
}

/// Settle the fee for Carl's Safe 0xD255…fd1e8 from the treasury — the 1,414
/// CRDD stranded there by the 2027-01-01 derivation bug pays his fee, so his
/// next click registers without any payment.
contract PayCarlsSafe is Script {
    function run() external {
        FeeRouter router = FeeRouter(0xD4DB4C1F68869865af1483F9F7AE9FB8Ff143333);
        IERC20 crdd = IERC20(0x19b93b82c6aF5901181a2392F794B4039aaD36EC);
        address carlSafe = 0xD25590D61dc52CD99Ca9B46e6FbCe722F5Efd1E8;
        // flat testnet fee (Carl's design: 1,414 CRDD)
        uint256 fee = 1414e18;

        vm.startBroadcast();
        crdd.approve(address(router), fee);
        router.payInCRDD(carlSafe, fee);
        vm.stopBroadcast();

        console.log("paid", fee, "CRDD for safe:", carlSafe);
        console.log("isPaid:", router.isPaid(carlSafe));
    }
}
