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

// solhint-disable import-path-check

import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

/// @title Pausing
/// @notice Defines a `pauser` role that may pause and unpause the contract.
/// @dev Forked from
///      https://github.com/circlefin/evm-gateway-contracts/blob/61baab91fb51333068cdb75074bb59224a860f50/src/modules/common/Pausing.sol
///      Modifications: pin Solidity to 0.8.28, update storage namespace to
///      circle.cctpextensionv2.Pausing.
contract Pausing is Initializable, Ownable2StepUpgradeable, PausableUpgradeable {
    /// @notice Emitted when the pauser address is updated.
    /// @param oldPauser The old pauser address.
    /// @param newPauser The new pauser address.
    event PauserChanged(address indexed oldPauser, address indexed newPauser);

    /// @notice Thrown when the pauser is set to the zero address.
    error ZeroPauserAddress();

    /// @notice Thrown when the caller is not the pauser.
    /// @param caller The unauthorized caller.
    error UnauthorizedPauser(address caller);

    /// @notice Initializes the underlying `Pausable` contract and the `pauser` role.
    /// @param pauser_ The initial pauser address.
    // solhint-disable-next-line func-name-mixedcase
    function __Pausing_init(address pauser_) internal onlyInitializing {
        if (pauser_ == address(0)) revert ZeroPauserAddress();
        __Pausable_init();
        _setPauser(pauser_);
    }

    /// @notice Restricts the caller to the `pauser` role.
    modifier onlyPauser() {
        _checkPauser();
        _;
    }

    /// @notice Returns the address with the `pauser` role.
    /// @return The address of the pauser.
    function pauser() public view returns (address) {
        return PausingStorage.get().pauser;
    }

    /// @notice Pauses the contract.
    /// @dev May only be called by the `pauser` role.
    function pause() external onlyPauser {
        _pause();
    }

    /// @notice Unpauses the contract.
    /// @dev May only be called by the `pauser` role.
    function unpause() external onlyPauser {
        _unpause();
    }

    /// @notice Sets the address that may call `pause` and `unpause`.
    /// @dev May only be called by the `owner` role.
    /// @param newPauser The new pauser address.
    function updatePauser(address newPauser) external onlyOwner {
        if (newPauser == address(0)) revert ZeroPauserAddress();
        _setPauser(newPauser);
    }

    /// @notice Reverts if `msg.sender` is not the pauser.
    function _checkPauser() private view {
        if (pauser() != msg.sender) {
            revert UnauthorizedPauser(msg.sender);
        }
    }

    /// @notice Sets the pauser in storage and emits an event.
    /// @param newPauser The new pauser address.
    function _setPauser(address newPauser) private {
        address oldPauser = PausingStorage.get().pauser;
        PausingStorage.get().pauser = newPauser;
        emit PauserChanged(oldPauser, newPauser);
    }
}

/// @title PausingStorage
/// @notice Implements the EIP-7201 storage pattern for the `Pausing` module.
library PausingStorage {
    /// @custom:storage-location erc7201:circle.cctpextensionv2.Pausing
    struct Data {
        /// @dev The address that is allowed to pause and unpause the contract.
        address pauser;
    }

    /// @notice EIP-7201 storage slot for the `Pausing` module.
    /// @dev `keccak256(abi.encode(uint256(keccak256(bytes("circle.cctpextensionv2.Pausing"))) - 1)) & ~bytes32(uint256(0xff))`
    bytes32 public constant SLOT = 0xac915e02ad73104f4ba38cdaf92c0782a3634a1bef5649332208308d2118a800;

    /// @notice EIP-7201 getter for the storage slot.
    // solhint-disable-next-line use-natspec
    function get() internal pure returns (Data storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly ("memory-safe") {
            $.slot := SLOT
        }
    }
}
