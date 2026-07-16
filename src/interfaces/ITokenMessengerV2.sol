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

/// @title ITokenMessengerV2
/// @notice Minimal interface for CCTP TokenMessengerV2 deposit functions
///         used by CctpExtensionV2. Only the functions we call are declared.
interface ITokenMessengerV2 {
    /// @notice Deposit tokens for burn and cross-chain transfer via CCTP.
    /// @param amount                Amount of tokens to burn
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    ///                              If equal to bytes32(0), any address can
    ///                              broadcast the message on the destination chain.
    /// @param maxFee                Maximum fee deducted at destination
    /// @param minFinalityThreshold  Minimum finality threshold for attestation
    function depositForBurn(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        uint256 maxFee,
        uint32 minFinalityThreshold
    ) external;

    /// @notice Deposit tokens for burn with destination hook data.
    /// @param amount                Amount of tokens to burn
    /// @param destinationDomain     CCTP domain ID of the destination chain
    /// @param mintRecipient         Recipient address on the destination chain
    /// @param burnToken             Address of the token to burn
    /// @param destinationCaller     Authorized caller on the destination domain.
    ///                              If equal to bytes32(0), any address can
    ///                              broadcast the message on the destination chain.
    /// @param maxFee                Maximum fee deducted at destination
    /// @param minFinalityThreshold  Minimum finality threshold for attestation
    /// @param hookData              Hook data for destination chain logic
    function depositForBurnWithHook(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32 destinationCaller,
        uint256 maxFee,
        uint32 minFinalityThreshold,
        bytes calldata hookData
    ) external;
}
