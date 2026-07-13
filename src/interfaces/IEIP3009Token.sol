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

/// @title IEIP3009Token
/// @notice Minimal interface for EIP-3009 receiveWithAuthorization,
///         as implemented by FiatTokenV2 (USDC).
///         receiveWithAuthorization enforces that the payee (to) is
///         msg.sender, which guarantees that only CctpExtensionV2
///         can receive the funds.
interface IEIP3009Token {
    /// @notice Execute a transfer with a signed authorization.
    ///         The caller (msg.sender) must be the payee (to).
    /// @param from        Payer's address (authorizer)
    /// @param to          Payee's address (must be msg.sender)
    /// @param value       Amount to transfer
    /// @param validAfter  The time after which the authorization is valid
    /// @param validBefore The time before which the authorization is valid
    /// @param nonce       Unique nonce for the authorization
    /// @param v           v of the signature
    /// @param r           r of the signature
    /// @param s           s of the signature
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    /// @notice Returns whether an authorization nonce has been used or canceled.
    /// @param authorizer The authorizer address.
    /// @param nonce The authorization nonce.
    /// @return True if the nonce has been used or canceled.
    function authorizationState(address authorizer, bytes32 nonce) external view returns (bool);
}
