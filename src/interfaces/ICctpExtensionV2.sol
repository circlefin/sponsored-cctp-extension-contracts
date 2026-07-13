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

/// @title ICctpExtensionV2
/// @notice Interface for CctpExtensionV2 contract that enables sponsored
///         cross-chain token transfers via CCTP using batch EIP-3009
///         receiveWithAuthorization with nonce-bound deposit parameters.
///
///         Two routing modes with separate entry points:
///         - Standard: routes directly to TokenMessengerV2 via
///           batchSponsorDepositForBurn.
///         - Fee-quoted: routes to TokenMessengerWithFees via
///           batchSponsorQuotedDepositForBurn.
interface ICctpExtensionV2 {
    // ========================= Structs =========================

    /// @notice EIP-3009 authorization data with explicit `from` field.
    ///         The depositor is identified by `from` and may or may not
    ///         be the caller (msg.sender).
    /// @param from              Depositor address (EIP-3009 signer)
    /// @param amount            Total amount to pull via receiveWithAuthorization
    /// @param authValidAfter    The time after which the authorization is valid (unix time)
    /// @param authValidBefore   The time before which the authorization is valid (unix time)
    /// @param authNonce         Deterministically derived from (from, amount,
    ///                          authValidAfter, authValidBefore, depositData)
    /// @param v                 v of the authorization signature
    /// @param r                 r of the authorization signature
    /// @param s                 s of the authorization signature
    struct ReceiveWithAuthorizationDataWithFrom {
        address from;
        uint256 amount;
        uint256 authValidAfter;
        uint256 authValidBefore;
        bytes32 authNonce;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    /// @notice Standard deposit parameters for a sponsored EIP-3009 transfer.
    ///         Routes directly to TokenMessengerV2.depositForBurn. Fees are
    ///         deducted on the destination chain via maxFee.
    /// @param amount                Amount per depositForBurn call. Must evenly
    ///                              divide authData.amount for 1:N batching.
    /// @param destinationDomain     Domain of the destination chain
    /// @param mintRecipient         Recipient on the destination chain
    /// @param destinationCaller     Authorized caller on the destination domain.
    ///                              bytes32(0) means any address can relay.
    /// @param maxFee                Maximum CCTP destination-chain fee
    /// @param minFinalityThreshold  Minimum finality threshold for attestation
    /// @param hookData              Optional hook data for destination chain logic
    struct SponsoredDepositForBurnData {
        uint256 amount;
        uint32 destinationDomain;
        bytes32 mintRecipient;
        bytes32 destinationCaller;
        uint256 maxFee;
        uint32 minFinalityThreshold;
        bytes hookData;
    }

    /// @notice Fee-quoted deposit parameters for a sponsored EIP-3009 transfer.
    ///         Routes through TokenMessengerWithFees for source-chain fee
    ///         collection before burning via CCTP.
    /// @param amount                Amount per depositForBurn call (net burn,
    ///                              exclusive of fees). For reusable quotes,
    ///                              `amount + quotedFee` must evenly divide
    ///                              `authData.amount` for 1:N batching.
    /// @param destinationDomain     Domain of the destination chain
    /// @param mintRecipient         Recipient on the destination chain
    /// @param destinationCaller     Authorized caller on the destination domain.
    ///                              bytes32(0) means any address can relay.
    /// @param signedQuote           Version-prefixed ABI-encoded signed fee quote.
    ///                              Must contain only FORWARD and/or PRE_FINALITY
    ///                              items. Included in the authNonce derivation so
    ///                              the user's EIP-3009 signature covers the fee.
    /// @param hookData              Hook data for destination chain logic. Must be
    ///                              non-empty if the quote contains a FORWARD item
    ///                              to prevent implicit default hook generation.
    struct SponsoredQuotedDepositForBurnData {
        uint256 amount;
        uint32 destinationDomain;
        bytes32 mintRecipient;
        bytes32 destinationCaller;
        bytes signedQuote;
        bytes hookData;
    }

    // ========================= Events =========================

    /// @notice Emitted for each successful sponsored deposit via EIP-3009
    ///         in a batch (both standard and fee-quoted paths).
    /// @param authNonce          The EIP-3009 authorization nonce
    /// @param depositor          The depositor address
    /// @param mintRecipient      The recipient on the destination chain
    /// @param destinationDomain  The CCTP domain ID of the destination chain
    /// @param burnAmount         The amount burned via CCTP
    event SponsoredDepositForBurn(
        bytes32 indexed authNonce,
        address indexed depositor,
        bytes32 mintRecipient,
        uint32 destinationDomain,
        uint256 burnAmount
    );

    /// @notice Emitted when an EIP-3009 authorization in a batch is skipped
    ///         because the authorization nonce was already used or the
    ///         depositor's balance is insufficient.
    /// @param authNonce  The EIP-3009 authorization nonce that was skipped
    /// @param depositor  The depositor address whose entry was skipped
    event SponsoredDepositForBurnSkipped(bytes32 indexed authNonce, address indexed depositor);

    // ========================= Functions =========================

    /// @notice Executes a batch of sponsored CCTP deposits using EIP-3009
    ///         authorizations via the standard path (direct to TokenMessengerV2).
    ///
    ///         Each auth entry may produce one or more depositForBurn calls:
    ///         burnCount = authData.amount / depositData.amount.
    ///
    ///         Skip behavior: an entry is skipped (SponsoredDepositForBurnSkipped)
    ///         only when the authorization nonce has already been consumed or
    ///         the depositor's token balance is insufficient.
    /// @param _authData     Array of EIP-3009 authorization data
    /// @param _depositData  Array of standard deposit parameters
    function batchSponsorDepositForBurn(
        ReceiveWithAuthorizationDataWithFrom[] calldata _authData,
        SponsoredDepositForBurnData[] calldata _depositData
    ) external;

    /// @notice Executes a batch of sponsored CCTP deposits using EIP-3009
    ///         authorizations via the fee-quoted path (through
    ///         TokenMessengerWithFees for source-chain fee collection).
    ///
    ///         burnCount is derived from authData.amount and the per-burn cost
    ///         (depositData.amount + quoted fee) for reusable quotes (nonce == 0).
    ///         Non-reusable quotes (nonce != 0) enforce exactly one burn.
    ///
    ///         The signed quote must contain only FORWARD and/or PRE_FINALITY
    ///         items. If the quote contains a FORWARD item, hookData must be
    ///         non-empty.
    /// @param _authData     Array of EIP-3009 authorization data
    /// @param _depositData  Array of fee-quoted deposit parameters
    function batchSponsorQuotedDepositForBurn(
        ReceiveWithAuthorizationDataWithFrom[] calldata _authData,
        SponsoredQuotedDepositForBurnData[] calldata _depositData
    ) external;
}
