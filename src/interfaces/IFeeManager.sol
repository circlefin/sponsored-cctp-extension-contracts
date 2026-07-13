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

/// @title IFeeManager
/// @notice Minimal interface for the external FeeManager contract. Only the
///         functions needed by CctpExtensionV2 for quote inspection are included.
interface IFeeManager {
    /// @notice A single line item within a quote.
    /// @param quoteType  Identifier for the kind of fee (e.g. "FORWARD", "PRE_FINALITY").
    /// @param quoteArgsHash  Keccak-256 hash of the ABI-encoded quote arguments.
    /// @param amount  The fee amount denominated in the quote's feeToken.
    struct QuoteItem {
        string quoteType;
        bytes32 quoteArgsHash;
        uint256 amount;
    }

    /// @notice A server-signed bundle of fee line items.
    /// @param items     Ordered list of fee line items.
    /// @param expiry    Unix timestamp after which the quote is no longer valid.
    /// @param feeToken  Token address in which all fees are denominated.
    ///                  Use address(0) for native currency.
    /// @param nonce     Replay identifier. 0 allows reuse until expiry.
    ///                  Non-zero ties consumption to this nonce (single-use per item).
    /// @param signature Signature over the canonical encoding of the quote.
    struct Quote {
        QuoteItem[] items;
        uint256 expiry;
        address feeToken;
        uint256 nonce;
        bytes signature;
    }

    /// @notice Bundles a signed fee quote with a refund target address.
    ///         Used by callers (e.g. TokenMessengerWithFees) to declare per-call
    ///         refund attribution. The refundAddress is forwarded verbatim to
    ///         FeeManager and emitted in FeeCollected events.
    /// @param signedQuote    Version-prefixed ABI-encoded signed fee quote.
    /// @param refundAddress  Address to receive any future fee refund. Set to
    ///                       address(0) if no refund target is applicable.
    struct QuoteClaim {
        bytes signedQuote;
        address payable refundAddress;
    }

    /// @notice Decoded counterpart to QuoteClaim: bundles an already-decoded
    ///         Quote body with the runtime-supplied refund address. Used by
    ///         callers that have already decoded the wire payload and want to
    ///         skip a redundant decode at the FeeManager boundary.
    /// @param decodedQuote   Already-decoded Quote struct.
    /// @param refundAddress  Address to receive any future fee refund. Set to
    ///                       address(0) if no refund target is applicable.
    struct DecodedQuoteClaim {
        Quote decodedQuote;
        address payable refundAddress;
    }

    /// @notice Validates the version prefix and ABI-decodes a versioned
    ///         signedQuote into a Quote. Does not verify the EIP-712 signature.
    /// @param signedQuote Version-prefixed, ABI-encoded Quote struct.
    /// @return The decoded Quote struct.
    function decodeQuote(bytes calldata signedQuote) external pure returns (Quote memory);

    /// @notice Returns the sum of all fee item amounts and the fee token address
    ///         from a signed quote (bytes form, decodes internally).
    /// @param signedQuote Version-prefixed, ABI-encoded Quote struct.
    /// @return totalFee Sum of all QuoteItem amounts.
    /// @return feeToken The token in which fees are denominated.
    function getQuoteTotal(bytes calldata signedQuote) external pure returns (uint256 totalFee, address feeToken);

    /// @notice Returns the sum of all fee item amounts and the fee token address
    ///         from an already-decoded quote (avoids re-decoding).
    /// @param decodedQuote ABI-decoded Quote struct.
    /// @return totalFee Sum of all QuoteItem amounts.
    /// @return feeToken The token in which fees are denominated.
    function getQuoteTotal(Quote calldata decodedQuote) external pure returns (uint256 totalFee, address feeToken);
}
