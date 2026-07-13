/*
 * Copyright 2026 Circle Internet Group, Inc. All rights reserved.
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// solhint-disable one-contract-per-file
pragma solidity 0.8.28;

import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title Rescuable
/// @notice Defines a `rescuer` role that may rescue ERC-20 tokens locked in the contract.
/// @dev Forked from
///      https://github.com/circlefin/evm-cctp-contracts/blob/40a2e35a518cad1664ebc94bb951c5b43f4f13c7/src/roles/Rescuable.sol
///      Modifications: rewritten for Solidity 0.8.x, uses EIP-7201 namespaced storage for
///      upgrade-safe storage layout, uses OpenZeppelin Ownable2StepUpgradeable for ownership.
contract Rescuable is Initializable, Ownable2StepUpgradeable {
    using SafeERC20 for IERC20;

    /// @notice Emitted when the rescuer address is updated.
    /// @param oldRescuer The old rescuer address.
    /// @param newRescuer The new rescuer address.
    event RescuerChanged(address indexed oldRescuer, address indexed newRescuer);

    /// @notice Emitted when ERC-20 tokens are rescued.
    /// @param token The ERC-20 token address.
    /// @param to The recipient address.
    /// @param amount The amount rescued.
    event RescueERC20(address indexed token, address indexed to, uint256 amount); // solhint-disable-line gas-indexed-events

    /// @notice Thrown when the rescuer is set to the zero address.
    error ZeroRescuerAddress();

    /// @notice Thrown when the caller is not the rescuer.
    /// @param caller The unauthorized caller.
    error UnauthorizedRescuer(address caller);

    /// @notice Thrown when rescue recipient is invalid (zero address or self).
    /// @param recipient The invalid recipient address.
    error InvalidRescueRecipient(address recipient);

    /// @notice Initializes the `rescuer` role.
    /// @param rescuer_ The initial rescuer address.
    // solhint-disable-next-line func-name-mixedcase
    function __Rescuable_init(address rescuer_) internal onlyInitializing {
        if (rescuer_ == address(0)) revert ZeroRescuerAddress();
        _setRescuer(rescuer_);
    }

    /// @notice Restricts the caller to the `rescuer` role.
    modifier onlyRescuer() {
        _checkRescuer();
        _;
    }

    /// @notice Returns the address with the `rescuer` role.
    /// @return The address of the rescuer.
    function rescuer() public view returns (address) {
        return RescuableStorage.get().rescuer;
    }

    /// @notice Rescue ERC-20 tokens locked in this contract.
    /// @param token The ERC-20 token contract address.
    /// @param to The recipient address.
    /// @param amount The amount to withdraw.
    function rescueERC20(IERC20 token, address to, uint256 amount) external onlyRescuer {
        if (to == address(0) || to == address(this)) revert InvalidRescueRecipient(to);
        token.safeTransfer(to, amount);
        emit RescueERC20(address(token), to, amount);
    }

    /// @notice Sets the address that may call `rescueERC20`.
    /// @dev May only be called by the `owner` role.
    /// @param newRescuer The new rescuer address.
    function updateRescuer(address newRescuer) external onlyOwner {
        if (newRescuer == address(0)) revert ZeroRescuerAddress();
        _setRescuer(newRescuer);
    }

    /// @notice Reverts if `msg.sender` is not the rescuer.
    function _checkRescuer() private view {
        if (rescuer() != msg.sender) {
            revert UnauthorizedRescuer(msg.sender);
        }
    }

    /// @notice Sets the rescuer in storage and emits an event.
    /// @param newRescuer The new rescuer address.
    function _setRescuer(address newRescuer) private {
        address oldRescuer = RescuableStorage.get().rescuer;
        RescuableStorage.get().rescuer = newRescuer;
        emit RescuerChanged(oldRescuer, newRescuer);
    }
}

/// @title RescuableStorage
/// @notice Implements the EIP-7201 storage pattern for the `Rescuable` module.
library RescuableStorage {
    /// @custom:storage-location erc7201:circle.cctpextensionv2.Rescuable
    struct Data {
        /// @dev The address that is allowed to rescue ERC-20 tokens.
        address rescuer;
    }

    /// @notice EIP-7201 storage slot for the `Rescuable` module.
    /// @dev `keccak256(abi.encode(uint256(keccak256(bytes("circle.cctpextensionv2.Rescuable"))) - 1)) & ~bytes32(uint256(0xff))`
    bytes32 public constant SLOT = 0xac603a28a9c01085b0b0f7f862eed95a42d5fb1305dcca946bbb90b75438b800;

    /// @notice EIP-7201 getter for the storage slot.
    // solhint-disable-next-line use-natspec
    function get() internal pure returns (Data storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly ("memory-safe") {
            $.slot := SLOT
        }
    }
}
