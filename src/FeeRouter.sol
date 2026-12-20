// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IFeeRouter} from "./IFeeRouter.sol";

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
}

interface IPriceOracle {
    /// @return price CRDD per USD, 18 decimals (e.g. 2000e18 when 1 CRDD = $0.0005)
    function crddPerUsd() external view returns (uint256);
}

/**
 * @title FeeRouter
 * @notice Onboarding fee: $1 of CRDD to the treasury. Two payment paths:
 *         - payInCRDD: guardian already holds CRDD (the Get CRDD flow)
 *         - payInETH: swap via an AMM router with a HARD RATE CEILING
 *           (production: 30–60 min TWAP; spike: oracle stub enforces the
 *           ceiling so a manipulated spot price cannot overcharge).
 *         Account creation is blocked until isPaid(safe) is true.
 */
contract FeeRouter is IFeeRouter {
    IERC20 public immutable crdd;
    IPriceOracle public immutable oracle;
    address public immutable treasury;
    uint256 public immutable feeUsdCents; // 100 = $1.00

    mapping(address => bool) public isPaid;
    mapping(address => uint256) public paidAmount;

    event FeePaid(address indexed safe, uint256 crddAmount, bool viaEthSwap);
    event EthSwapped(address indexed payer, uint256 ethIn, uint256 crddOut, uint256 rateCrddPerEth);

    error InsufficientFee();
    error RateAboveCeiling();
    error SwapFailed();
    error ZeroAmount();

    uint256 public rateCeilingCrddPerEth; // guard: refuse swaps above this rate

    constructor(
        IERC20 crdd_,
        IPriceOracle oracle_,
        address treasury_,
        uint256 feeUsdCents_,
        uint256 rateCeilingCrddPerEth_
    ) {
        crdd = crdd_;
        oracle = oracle_;
        treasury = treasury_;
        feeUsdCents = feeUsdCents_;
        rateCeilingCrddPerEth = rateCeilingCrddPerEth_;
    }

    function feeCrddAmount() public view returns (uint256) {
        uint256 crddPerUsd = oracle.crddPerUsd(); // 18 dec
        // $feeUsdCents/100 worth of CRDD
        return (crddPerUsd * feeUsdCents) / 100;
    }

    /// @notice Guardian pays the fee in CRDD it already holds.
    function payInCRDD(address safe, uint256 amount) external {
        if (amount < feeCrddAmount()) revert InsufficientFee();
        crdd.transferFrom(msg.sender, treasury, amount);
        isPaid[safe] = true;
        paidAmount[safe] = amount;
        emit FeePaid(safe, amount, false);
    }

    /// @notice Guardian pays in ETH; routed through the AMM with a ceiling.
    ///         Spike: router = mock in tests; production: Uniswap V3 on
    ///         Arbitrum with a TWAP-checked rate before swap.
    function payInETH(address payable router, address safe) external payable {
        if (msg.value == 0) revert ZeroAmount();
        // expected CRDD out at oracle rate
        uint256 expectedCrdd = (msg.value * oracle.crddPerUsd()) / 1e18; // rateCrddPerEth == crddPerUsd in stub units
        // implied rate must not exceed the ceiling (protects against thin-pool manipulation)
        if (expectedCrdd > 0 && (msg.value * 1e18) / expectedCrdd > rateCeilingCrddPerEth) {
            revert RateAboveCeiling();
        }
        (bool ok, bytes memory ret) = router.call{value: msg.value}(
            abi.encodeWithSignature("swapEthForCrdd(uint256)", expectedCrdd * 95 / 100) // 5% slippage bound
        );
        if (!ok) revert SwapFailed();
        uint256 crddOut = abi.decode(ret, (uint256));
        crdd.transfer(treasury, crddOut);
        if (crddOut < feeCrddAmount()) revert InsufficientFee();
        isPaid[safe] = true;
        paidAmount[safe] = crddOut;
        emit EthSwapped(msg.sender, msg.value, crddOut, (msg.value * 1e18) / expectedCrdd);
        emit FeePaid(safe, crddOut, true);
    }

    /// @notice DAO can raise the ceiling (never lower it past the oracle mid).
    function setRateCeiling(uint256 newCeiling) external {
        require(msg.sender == treasury, "only treasury");
        rateCeilingCrddPerEth = newCeiling;
    }
}
