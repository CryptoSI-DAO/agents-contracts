// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IFeeRouter {
    function isPaid(address safe) external view returns (bool);
}
