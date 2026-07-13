// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title MockTokenMessengerWithFees
/// @notice Test mock for the external TokenMessengerWithFees contract.
///         Simulates the fee-service deposit flow: pulls burn amount from caller
///         via transferFrom (matching real behavior). Does not validate quotes
///         or collect actual fees — fee validation is tested via MockFeeManager.
contract MockTokenMessengerWithFees {
    using SafeERC20 for IERC20;

    address private immutable _feeManager;

    /// @notice Last deposit parameters, for test assertions.
    uint256 public lastAmount;
    uint32 public lastDestinationDomain;
    bytes32 public lastMintRecipient;
    address public lastBurnToken;
    uint256 public depositCount;

    constructor(address feeManager_) {
        _feeManager = feeManager_;
    }

    /// @notice Returns the FeeManager address. Matches real TokenMessengerWithFees.
    function feeManager() external view returns (address) {
        return _feeManager;
    }

    /// @notice Mock depositForBurnWithFees. Pulls the burn amount from caller
    ///         via transferFrom (simulating real behavior where TokenMessengerWithFees
    ///         pulls tokens). Records parameters for test assertions.
    function depositForBurnWithFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32, // destinationCaller
        bytes calldata // signedQuote
    ) external payable {
        IERC20(burnToken).safeTransferFrom(msg.sender, address(this), amount);
        lastAmount = amount;
        lastDestinationDomain = destinationDomain;
        lastMintRecipient = mintRecipient;
        lastBurnToken = burnToken;
        depositCount++;
    }

    /// @notice Mock depositForBurnWithHookAndFees. Same as above but with hook data.
    function depositForBurnWithHookAndFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32, // destinationCaller
        bytes calldata, // hookData
        bytes calldata // signedQuote
    ) external payable {
        IERC20(burnToken).safeTransferFrom(msg.sender, address(this), amount);
        lastAmount = amount;
        lastDestinationDomain = destinationDomain;
        lastMintRecipient = mintRecipient;
        lastBurnToken = burnToken;
        depositCount++;
    }
}
