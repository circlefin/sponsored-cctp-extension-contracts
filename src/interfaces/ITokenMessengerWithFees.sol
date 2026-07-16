/*
 * Copyright 2026 Circle Internet Group, Inc. All rights reserved.
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
pragma solidity 0.8.28;

import {IFeeManager} from "./IFeeManager.sol";

/// @title ITokenMessengerWithFees
/// @notice Minimal interface for the TokenMessengerWithFees wrapper. When
///         signedQuote is non-empty, CctpExtensionV2 routes through this
///         contract instead of calling TokenMessengerV2 directly, enabling
///         source-chain fee collection. The wrapper pulls the burn amount
///         from the caller, then separately pulls the quoted fee via
///         FeeManager. Both pulls use safeTransferFrom against the caller's
///         token allowance.
///
///         Callers pass a QuoteClaim (or DecodedQuoteClaim) that bundles the
///         fee quote with a refundAddress. The refundAddress is forwarded
///         verbatim to FeeManager and emitted in FeeCollected events so the
///         off-chain refund pipeline can attribute refunds to the actual fee
///         payer rather than the calling contract. address(0) is accepted as
///         an explicit "no refund target".
interface ITokenMessengerWithFees {
    /// @notice Returns the address of the FeeManager contract used by this wrapper.
    /// @return The FeeManager address.
    function feeManager() external view returns (address);

    /// @notice Deposits tokens for burn via CCTP with fees (bytes quote form).
    ///         The claim.refundAddress is forwarded to FeeManager for refund attribution.
    /// @param amount                Net burn amount (exclusive of fees)
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    /// @param claim                 QuoteClaim containing signed quote and refund address
    function depositForBurnWithFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        IFeeManager.QuoteClaim calldata claim
    ) external payable;

    /// @notice Deposits tokens for burn via CCTP with fees (decoded quote form).
    ///         Avoids re-decoding the quote when the caller has already decoded it.
    ///         The claim.refundAddress is forwarded to FeeManager for refund attribution.
    /// @param amount                Net burn amount (exclusive of fees)
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    /// @param claim                 DecodedQuoteClaim containing decoded quote and refund address
    function depositForBurnWithFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        IFeeManager.DecodedQuoteClaim calldata claim
    ) external payable;

    /// @notice Same as depositForBurnWithFees but with destination hook data (bytes quote form).
    ///         The claim.refundAddress is forwarded to FeeManager for refund attribution.
    /// @param amount                Net burn amount (exclusive of fees)
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    /// @param hookData              Hook data for destination chain logic
    /// @param claim                 QuoteClaim containing signed quote and refund address
    function depositForBurnWithHookAndFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        bytes calldata hookData,
        IFeeManager.QuoteClaim calldata claim
    ) external payable;

    /// @notice Same as depositForBurnWithHookAndFees but with decoded quote.
    ///         The claim.refundAddress is forwarded to FeeManager for refund attribution.
    /// @param amount                Net burn amount (exclusive of fees)
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    /// @param hookData              Hook data for destination chain logic
    /// @param claim                 DecodedQuoteClaim containing decoded quote and refund address
    function depositForBurnWithHookAndFees(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        bytes calldata hookData,
        IFeeManager.DecodedQuoteClaim calldata claim
    ) external payable;
}
