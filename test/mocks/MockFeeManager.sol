// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {IFeeManager} from "../../src/interfaces/IFeeManager.sol";

/// @title MockFeeManager
/// @notice Test mock for the external FeeManager contract.
///         Supports configurable fee amounts. Does not validate quote
///         signatures — that is the real FeeManager's responsibility.
/// @dev    `decodeQuote` is `pure` in the real interface, so this mock
///         cannot return storage-based values for it. Tests should use
///         `vm.mockCall` for `decodeQuote` and this contract for
///         `getQuoteTotal` (which is `view`).
contract MockFeeManager {
    uint256 private _totalFee;
    address private _feeToken;

    /// @notice Configure the mock's fee return values.
    /// @param totalFee_ Total fee per burn returned by getQuoteTotal.
    /// @param feeToken_ Fee token address returned by getQuoteTotal.
    function configureFees(uint256 totalFee_, address feeToken_) external {
        _totalFee = totalFee_;
        _feeToken = feeToken_;
    }

    /// @notice Returns the configured total fee and fee token.
    ///         Matches IFeeManager.getQuoteTotal signature.
    function getQuoteTotal(bytes calldata) external view returns (uint256 totalFee, address feeToken) {
        return (_totalFee, _feeToken);
    }

    /// @notice Stub for decodeQuote. Since the real function is `pure`,
    ///         this mock can't return configurable values. Tests should
    ///         use `vm.mockCall` to override this function's return value.
    function decodeQuote(bytes calldata) external pure returns (IFeeManager.Quote memory) {
        revert("MockFeeManager: use vm.mockCall for decodeQuote");
    }
}
