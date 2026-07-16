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

import {ICctpExtensionV2} from "./interfaces/ICctpExtensionV2.sol";
import {IEIP3009Token} from "./interfaces/IEIP3009Token.sol";
import {IFeeManager} from "./interfaces/IFeeManager.sol";
import {ITokenMessengerV2} from "./interfaces/ITokenMessengerV2.sol";
import {ITokenMessengerWithFees} from "./interfaces/ITokenMessengerWithFees.sol";
import {Rescuable} from "./modules/Rescuable.sol";
import {Pausing} from "./modules/Pausing.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title CctpExtensionV2
/// @notice Enables sponsored cross-chain token transfers using CCTP.
///         Uses batch EIP-3009 receiveWithAuthorization with nonce-bound
///         deposit parameters. Idempotent: if an authorization has already
///         been consumed, the entry is skipped.
///
///         Two routing modes with separate entry points:
///         - Standard (batchSponsorDepositForBurn): routes directly to
///           TokenMessengerV2. Fees deducted on destination chain via maxFee.
///         - Fee-quoted (batchSponsorQuotedDepositForBurn): routes to
///           TokenMessengerWithFees for source-chain fee collection. The signed
///           quote determines the fee. Quotes may be reusable (nonce == 0,
///           supports batching) or single-use (nonce != 0, single burn only).
contract CctpExtensionV2 is ICctpExtensionV2, Rescuable, Pausing, UUPSUpgradeable {
    using SafeERC20 for IERC20;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    // ========================= Structs =========================

    /// @notice Initialization parameters for CctpExtensionV2 contract.
    /// @param owner The owner address.
    /// @param pauser The pauser address.
    /// @param rescuer The rescuer address.
    /// @param tokenMessenger The CCTP TokenMessenger contract address.
    /// @param token The token contract address (e.g. USDC).
    /// @param tokenMessengerWithFees The TokenMessengerWithFees wrapper address,
    ///        or address(0) to disable source-chain fee collection.
    struct InitParams {
        address owner;
        address pauser;
        address rescuer;
        address tokenMessenger;
        address token;
        address tokenMessengerWithFees;
    }

    // ========================= State Accessors =========================

    /// @notice The CCTP TokenMessenger contract address.
    /// @return The TokenMessenger address.
    function tokenMessenger() public view returns (address) {
        return CctpExtensionV2Storage.get().tokenMessenger;
    }

    /// @notice The token contract address.
    /// @return The token address.
    function token() public view returns (address) {
        return CctpExtensionV2Storage.get().token;
    }

    /// @notice The TokenMessengerWithFees wrapper address.
    /// @return The TokenMessengerWithFees address.
    function tokenMessengerWithFees() public view returns (address) {
        return CctpExtensionV2Storage.get().tokenMessengerWithFees;
    }

    // ========================= Events =========================

    /// @notice Emitted when the TokenMessengerWithFees address is updated.
    /// @param oldAddress The previous TokenMessengerWithFees address.
    /// @param newAddress The new TokenMessengerWithFees address.
    event TokenMessengerWithFeesUpdated(address indexed oldAddress, address indexed newAddress);

    // ========================= Errors =========================

    /// @notice Thrown when a required address parameter is zero.
    error InvalidAddress(string name);

    /// @notice Thrown when the batch is empty.
    error EmptyBatch();

    /// @notice Thrown when auth and deposit arrays have different lengths.
    error ArrayLengthMismatch();

    /// @notice Thrown when a deposit amount is zero.
    error ZeroAmount();

    /// @notice Thrown when the auth nonce does not match the derived nonce.
    error AuthNonceMismatch();

    /// @notice Thrown when tokenMessengerWithFees is not configured (address(0)).
    error TokenMessengerWithFeesNotConfigured();

    /// @notice Thrown when `setTokenMessengerWithFees` is called with the current value.
    error TokenMessengerWithFeesUnchanged();

    /// @notice Thrown when authData.amount is not evenly divisible by depositData.amount.
    error AmountNotDivisible();

    /// @notice Thrown when depositData.mintRecipient is bytes32(0).
    error ZeroMintRecipient();

    /// @notice Thrown when maxFee >= depositData.amount. The fee must be strictly
    ///         less than the burn amount.
    error MaxFeeNotLessThanAmount();

    /// @notice Thrown when authData.amount is not an exact multiple of the per-burn
    ///         cost (depositData.amount + quoted fee) for reusable fee quotes.
    error FeeInclusiveAmountNotDivisible();

    /// @notice Thrown when authData.amount does not exactly equal the per-burn cost
    ///         for a non-reusable (single-use) quote.
    error AuthAmountMismatchForFees();

    /// @notice Thrown when the quoted fee token does not match the configured burn token.
    error FeeTokenMismatch();

    /// @notice Thrown when a signed quote contains an item type other than
    ///         FORWARD or PRE_FINALITY.
    error UnrecognizedQuoteItemType();

    /// @notice Thrown when a signed quote contains duplicate FORWARD or
    ///         duplicate PRE_FINALITY items.
    error DuplicateQuoteItemType();

    /// @notice Thrown when a signed quote contains a FORWARD item but hookData
    ///         is empty. Explicit hook data is required so the user-signed
    ///         intent matches the hook data executed on chain.
    error ForwardQuoteRequiresHookData();

    /// @notice Thrown when the FeeManager address resolved from TMWF is zero.
    error FeeManagerNotConfigured();

    // ========================= Initializer =========================

    /// @notice Initializes the CctpExtensionV2 contract.
    /// @param params The initialization parameters struct.
    function initialize(InitParams calldata params) external initializer {
        if (params.owner == address(0)) revert InvalidAddress("owner");
        if (params.pauser == address(0)) revert InvalidAddress("pauser");
        if (params.rescuer == address(0)) revert InvalidAddress("rescuer");
        if (params.tokenMessenger == address(0)) revert InvalidAddress("tokenMessenger");
        if (params.token == address(0)) revert InvalidAddress("token");

        __Context_init();
        __Ownable_init(params.owner);
        __Ownable2Step_init();
        __Pausing_init(params.pauser);
        __Rescuable_init(params.rescuer);

        CctpExtensionV2Storage.Data storage $ = CctpExtensionV2Storage.get();
        $.tokenMessenger = params.tokenMessenger;
        $.token = params.token;
        $.tokenMessengerWithFees = params.tokenMessengerWithFees;

        IERC20(params.token).forceApprove(params.tokenMessenger, type(uint256).max);

        if (params.tokenMessengerWithFees != address(0)) {
            IERC20(params.token).forceApprove(params.tokenMessengerWithFees, type(uint256).max);
        }
    }

    // ========================= Admin =========================

    /// @notice Sets the TokenMessengerWithFees wrapper address for source-chain
    ///         fee collection. Set to address(0) to disable. Only callable by
    ///         owner.
    /// @param _tokenMessengerWithFees New TokenMessengerWithFees address.
    function setTokenMessengerWithFees(address _tokenMessengerWithFees) external onlyOwner {
        CctpExtensionV2Storage.Data storage $ = CctpExtensionV2Storage.get();
        address _oldTmwf = $.tokenMessengerWithFees;
        if (_tokenMessengerWithFees == _oldTmwf) revert TokenMessengerWithFeesUnchanged();
        $.tokenMessengerWithFees = _tokenMessengerWithFees;
        emit TokenMessengerWithFeesUpdated(_oldTmwf, _tokenMessengerWithFees);

        if (_oldTmwf != address(0)) {
            IERC20($.token).forceApprove(_oldTmwf, 0);
        }
        if (_tokenMessengerWithFees != address(0)) {
            IERC20($.token).forceApprove(_tokenMessengerWithFees, type(uint256).max);
        }
    }

    // ========================= Ownership =========================

    /// @notice Disabled. Renouncing ownership would permanently brick admin
    ///         functions (upgrades, role rotation, fee-wrapper config).
    function renounceOwnership() public pure override {
        revert("CctpExtensionV2: renounce disabled");
    }

    // ========================= UUPS =========================

    /// @notice Authorizes an upgrade to a new implementation.
    /// @dev Only the owner can upgrade.
    /// @param newImplementation Address of the new implementation contract.
    // solhint-disable-next-line no-empty-blocks
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}

    // ========================= Standard Path =========================

    /// @inheritdoc ICctpExtensionV2
    function batchSponsorDepositForBurn(
        ReceiveWithAuthorizationDataWithFrom[] calldata _authData,
        SponsoredDepositForBurnData[] calldata _depositData
    ) external override whenNotPaused {
        uint256 batchCount = _authData.length;
        if (batchCount == 0) revert EmptyBatch();
        if (batchCount != _depositData.length) revert ArrayLengthMismatch();

        for (uint256 i = 0; i < batchCount; ++i) {
            if (_depositData[i].amount == 0) revert ZeroAmount();
            if (_authData[i].amount == 0) revert ZeroAmount();
            if (_authData[i].authNonce != _deriveStandardAuthNonce(_authData[i], _depositData[i])) {
                revert AuthNonceMismatch();
            }
            if (_depositData[i].mintRecipient == bytes32(0)) revert ZeroMintRecipient();
            if (_depositData[i].maxFee >= _depositData[i].amount) revert MaxFeeNotLessThanAmount();
            if (_authData[i].amount % _depositData[i].amount != 0) revert AmountNotDivisible();

            uint256 burnCount = _authData[i].amount / _depositData[i].amount;
            _processStandardDeposit(_authData[i], _depositData[i], burnCount);
        }
    }

    // ========================= Fee-Quoted Path =========================

    /// @inheritdoc ICctpExtensionV2
    function batchSponsorQuotedDepositForBurn(
        ReceiveWithAuthorizationDataWithFrom[] calldata _authData,
        SponsoredQuotedDepositForBurnData[] calldata _depositData
    ) external override whenNotPaused {
        uint256 batchCount = _authData.length;
        if (batchCount == 0) revert EmptyBatch();
        if (batchCount != _depositData.length) revert ArrayLengthMismatch();

        for (uint256 i = 0; i < batchCount; ++i) {
            if (_depositData[i].amount == 0) revert ZeroAmount();
            if (_authData[i].amount == 0) revert ZeroAmount();
            if (_authData[i].authNonce != _deriveQuotedAuthNonce(_authData[i], _depositData[i])) {
                revert AuthNonceMismatch();
            }
            if (_depositData[i].mintRecipient == bytes32(0)) revert ZeroMintRecipient();

            (uint256 burnCount, IFeeManager.Quote memory decodedQuote) =
                _validateQuotedAmounts(_authData[i], _depositData[i]);

            _processQuotedDeposit(_authData[i], _depositData[i], burnCount, decodedQuote);
        }
    }

    // ========================= Internal: Standard Path =========================

    /// @notice Derives the auth nonce for the standard path.
    /// @param _authData   The EIP-3009 authorization data.
    /// @param _depositData The standard deposit parameters.
    /// @return The deterministic auth nonce.
    function _deriveStandardAuthNonce(
        ReceiveWithAuthorizationDataWithFrom calldata _authData,
        SponsoredDepositForBurnData calldata _depositData
    ) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                _authData.from, _authData.amount, _authData.authValidAfter, _authData.authValidBefore, _depositData
            )
        );
    }

    /// @notice Process a standard deposit entry. Skips on consumed nonce or
    ///         insufficient balance. Routes to TokenMessengerV2.
    /// @param _authData   The EIP-3009 authorization data.
    /// @param _depositData The standard deposit parameters.
    /// @param _burnCount  Number of depositForBurn calls to make.
    function _processStandardDeposit(
        ReceiveWithAuthorizationDataWithFrom calldata _authData,
        SponsoredDepositForBurnData calldata _depositData,
        uint256 _burnCount
    ) internal {
        address _token = CctpExtensionV2Storage.get().token;

        if (IEIP3009Token(_token).authorizationState(_authData.from, _authData.authNonce)) {
            emit SponsoredDepositForBurnSkipped(_authData.authNonce, _authData.from);
            return;
        }
        if (IERC20(_token).balanceOf(_authData.from) < _authData.amount) {
            emit SponsoredDepositForBurnSkipped(_authData.authNonce, _authData.from);
            return;
        }

        IEIP3009Token(_token).receiveWithAuthorization(
            _authData.from,
            address(this),
            _authData.amount,
            _authData.authValidAfter,
            _authData.authValidBefore,
            _authData.authNonce,
            _authData.v,
            _authData.r,
            _authData.s
        );

        address _tm = CctpExtensionV2Storage.get().tokenMessenger;
        for (uint256 j = 0; j < _burnCount; ++j) {
            if (_depositData.hookData.length > 0) {
                ITokenMessengerV2(_tm).depositForBurnWithHook(
                    _depositData.amount,
                    _depositData.destinationDomain,
                    _depositData.mintRecipient,
                    _token,
                    _depositData.destinationCaller,
                    _depositData.maxFee,
                    _depositData.minFinalityThreshold,
                    _depositData.hookData
                );
            } else {
                ITokenMessengerV2(_tm).depositForBurn(
                    _depositData.amount,
                    _depositData.destinationDomain,
                    _depositData.mintRecipient,
                    _token,
                    _depositData.destinationCaller,
                    _depositData.maxFee,
                    _depositData.minFinalityThreshold
                );
            }

            emit SponsoredDepositForBurn(
                _authData.authNonce,
                _authData.from,
                _depositData.mintRecipient,
                _depositData.destinationDomain,
                _depositData.amount
            );
        }
    }

    // ========================= Internal: Fee-Quoted Path =========================

    /// @notice Derives the auth nonce for the fee-quoted path.
    /// @param _authData   The EIP-3009 authorization data.
    /// @param _depositData The fee-quoted deposit parameters.
    /// @return The deterministic auth nonce.
    function _deriveQuotedAuthNonce(
        ReceiveWithAuthorizationDataWithFrom calldata _authData,
        SponsoredQuotedDepositForBurnData calldata _depositData
    ) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                _authData.from, _authData.amount, _authData.authValidAfter, _authData.authValidBefore, _depositData
            )
        );
    }

    /// @notice Validates fee-quoted amounts and returns burn count + decoded quote.
    ///         Decodes the quote once, validates item types and fee token,
    ///         enforces hookData for FORWARD quotes, then computes burn count.
    /// @param _authData    The EIP-3009 authorization data.
    /// @param _depositData The fee-quoted deposit parameters.
    /// @return burnCount   The number of burns to execute.
    /// @return decodedQuote The decoded fee quote struct.
    function _validateQuotedAmounts(
        ReceiveWithAuthorizationDataWithFrom calldata _authData,
        SponsoredQuotedDepositForBurnData calldata _depositData
    ) internal view returns (uint256 burnCount, IFeeManager.Quote memory decodedQuote) {
        address _tmwf = CctpExtensionV2Storage.get().tokenMessengerWithFees;
        if (_tmwf == address(0)) revert TokenMessengerWithFeesNotConfigured();

        IFeeManager _feeManager = IFeeManager(ITokenMessengerWithFees(_tmwf).feeManager());
        if (address(_feeManager) == address(0)) revert FeeManagerNotConfigured();
        decodedQuote = _feeManager.decodeQuote(_depositData.signedQuote);

        // Verify fee token matches burn token
        if (decodedQuote.feeToken != CctpExtensionV2Storage.get().token) revert FeeTokenMismatch();

        // Validate quote item types, reject duplicates, and enforce hookData for FORWARD
        _validateQuoteItems(decodedQuote, _depositData.hookData);

        // Get total fee (safe to use getQuoteTotal since we validated item types)
        (uint256 totalFee,) = _feeManager.getQuoteTotal(decodedQuote);
        uint256 perBurnCost = _depositData.amount + totalFee;

        if (decodedQuote.nonce == 0) {
            // Reusable quote: auth amount must be exact multiple of per-burn cost
            if (_authData.amount % perBurnCost != 0) revert FeeInclusiveAmountNotDivisible();
            burnCount = _authData.amount / perBurnCost;
        } else {
            // Non-reusable quote: single burn only, exact match required
            if (_authData.amount != perBurnCost) revert AuthAmountMismatchForFees();
            burnCount = 1;
        }
    }

    /// @notice Validates quote items in a single pass: rejects unrecognized types,
    ///         rejects duplicate FORWARD or PRE_FINALITY items, and enforces
    ///         non-empty hookData when FORWARD is present.
    /// @param _quote    The decoded fee quote.
    /// @param _hookData The hook data from the deposit parameters.
    function _validateQuoteItems(IFeeManager.Quote memory _quote, bytes calldata _hookData) internal pure {
        bytes32 forwardHash = keccak256(bytes("FORWARD"));
        bytes32 preFinalityHash = keccak256(bytes("PRE_FINALITY"));
        bool sawForward;
        bool sawPreFinality;

        for (uint256 i = 0; i < _quote.items.length; ++i) {
            bytes32 typeHash = keccak256(bytes(_quote.items[i].quoteType));

            if (typeHash == forwardHash) {
                if (sawForward) revert DuplicateQuoteItemType();
                sawForward = true;
            } else if (typeHash == preFinalityHash) {
                if (sawPreFinality) revert DuplicateQuoteItemType();
                sawPreFinality = true;
            } else {
                revert UnrecognizedQuoteItemType();
            }
        }

        if (sawForward && _hookData.length == 0) revert ForwardQuoteRequiresHookData();
    }

    /// @notice Process a fee-quoted deposit entry. Skips on consumed nonce or
    ///         insufficient balance. Routes to TokenMessengerWithFees.
    /// @param _authData      The EIP-3009 authorization data.
    /// @param _depositData   The fee-quoted deposit parameters.
    /// @param _burnCount     Number of depositForBurn calls to make.
    /// @param _decodedQuote  The already-decoded fee quote struct.
    function _processQuotedDeposit(
        ReceiveWithAuthorizationDataWithFrom calldata _authData,
        SponsoredQuotedDepositForBurnData calldata _depositData,
        uint256 _burnCount,
        IFeeManager.Quote memory _decodedQuote
    ) internal {
        address _token = CctpExtensionV2Storage.get().token;

        if (IEIP3009Token(_token).authorizationState(_authData.from, _authData.authNonce)) {
            emit SponsoredDepositForBurnSkipped(_authData.authNonce, _authData.from);
            return;
        }
        if (IERC20(_token).balanceOf(_authData.from) < _authData.amount) {
            emit SponsoredDepositForBurnSkipped(_authData.authNonce, _authData.from);
            return;
        }

        IEIP3009Token(_token).receiveWithAuthorization(
            _authData.from,
            address(this),
            _authData.amount,
            _authData.authValidAfter,
            _authData.authValidBefore,
            _authData.authNonce,
            _authData.v,
            _authData.r,
            _authData.s
        );

        address _tmwf = CctpExtensionV2Storage.get().tokenMessengerWithFees;
        // Build the claim struct once: wraps the decoded quote with the
        // depositor as the refund target so FeeManager attributes any future
        // fee refund to the actual payer, not this contract.
        IFeeManager.DecodedQuoteClaim memory _claim = IFeeManager.DecodedQuoteClaim({
            decodedQuote: _decodedQuote,
            refundAddress: payable(_authData.from)
        });

        for (uint256 j = 0; j < _burnCount; ++j) {
            if (_depositData.hookData.length > 0) {
                ITokenMessengerWithFees(_tmwf).depositForBurnWithHookAndFees(
                    _depositData.amount,
                    _depositData.destinationDomain,
                    _depositData.mintRecipient,
                    _token,
                    _depositData.destinationCaller,
                    _depositData.hookData,
                    _claim
                );
            } else {
                ITokenMessengerWithFees(_tmwf).depositForBurnWithFees(
                    _depositData.amount,
                    _depositData.destinationDomain,
                    _depositData.mintRecipient,
                    _token,
                    _depositData.destinationCaller,
                    _claim
                );
            }

            emit SponsoredDepositForBurn(
                _authData.authNonce,
                _authData.from,
                _depositData.mintRecipient,
                _depositData.destinationDomain,
                _depositData.amount
            );
        }
    }
}

/// @title CctpExtensionV2Storage
/// @notice Implements the EIP-7201 storage pattern for the CctpExtensionV2 contract.
library CctpExtensionV2Storage {
    /// @custom:storage-location erc7201:circle.cctpextensionv2.CctpExtensionV2
    struct Data {
        /// @dev The CCTP TokenMessenger contract address.
        address tokenMessenger;
        /// @dev The token contract address (e.g. USDC).
        address token;
        /// @dev The TokenMessengerWithFees wrapper address. address(0) = disabled.
        address tokenMessengerWithFees;
    }

    /// @notice EIP-7201 storage slot for the CctpExtensionV2 contract.
    /// @dev `keccak256(abi.encode(uint256(keccak256(bytes("circle.cctpextensionv2.CctpExtensionV2"))) - 1)) & ~bytes32(uint256(0xff))`
    bytes32 public constant SLOT = 0x7d73cbf3ea4252e71f2389c4d95f574c7cd13a011cf6ce1600078d38c85de800;

    /// @notice EIP-7201 getter for the storage slot.
    // solhint-disable-next-line use-natspec
    function get() internal pure returns (Data storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly ("memory-safe") {
            $.slot := SLOT
        }
    }
}
