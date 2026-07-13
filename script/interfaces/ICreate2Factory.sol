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

/// @title ICreate2Factory
/// @notice Interface for Circle-compatible CREATE2 deployment factories.
interface ICreate2Factory {
    /// @notice Deploys bytecode deterministically with CREATE2.
    /// @param amount Amount of native token to send to the deployment.
    /// @param salt CREATE2 salt.
    /// @param bytecode Full creation bytecode.
    /// @return addr The deployed address.
    function deploy(uint256 amount, bytes32 salt, bytes calldata bytecode) external payable returns (address addr);

    /// @notice Deploys bytecode deterministically, then executes calls on the
    ///         deployed contract.
    /// @param amount Amount of native token to send to the deployment.
    /// @param salt CREATE2 salt.
    /// @param bytecode Full creation bytecode.
    /// @param data Post-deployment calls to execute.
    /// @return addr The deployed address.
    function deployAndMultiCall(uint256 amount, bytes32 salt, bytes calldata bytecode, bytes[] calldata data)
        external
        payable
        returns (address addr);

    /// @notice Computes the CREATE2 address for a bytecode hash + salt pair.
    /// @param salt CREATE2 salt.
    /// @param bytecodeHash keccak256 hash of the creation bytecode.
    /// @return addr The deterministic deployment address.
    function computeAddress(bytes32 salt, bytes32 bytecodeHash) external view returns (address addr);
}
