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

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {CctpExtensionV2} from "../../src/CctpExtensionV2.sol";
import {ICreate2Factory} from "../interfaces/ICreate2Factory.sol";

/// @title VerifyCctpExtensionV2Script
/// @notice Verifies a deterministic local/testnet deployment against expected
///         config and storage layout.
contract VerifyCctpExtensionV2Script is Script {
    bytes32 internal constant IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    function run() external view {
        address factory = vm.envAddress("CREATE2_FACTORY_CONTRACT_ADDRESS");
        bytes32 implementationSalt = _saltFromEnv("IMPLEMENTATION_SALT_TEXT");
        bytes32 proxySalt = _saltFromEnv("PROXY_SALT_TEXT");
        CctpExtensionV2.InitParams memory params = _loadInitParams();

        bytes memory implementationBytecode = type(CctpExtensionV2).creationCode;
        address expectedImplementation =
            ICreate2Factory(factory).computeAddress(implementationSalt, keccak256(implementationBytecode));

        bytes memory initData = abi.encodeCall(CctpExtensionV2.initialize, (params));
        bytes memory proxyBytecode =
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(expectedImplementation, initData));
        address expectedProxy = ICreate2Factory(factory).computeAddress(proxySalt, keccak256(proxyBytecode));

        require(expectedImplementation.code.length > 0, "Implementation not deployed");
        require(expectedProxy.code.length > 0, "Proxy not deployed");

        CctpExtensionV2 proxied = CctpExtensionV2(expectedProxy);
        require(proxied.owner() == params.owner, "Owner mismatch");
        require(proxied.pauser() == params.pauser, "Pauser mismatch");
        require(proxied.rescuer() == params.rescuer, "Rescuer mismatch");
        require(proxied.tokenMessenger() == params.tokenMessenger, "TokenMessenger mismatch");
        require(proxied.token() == params.token, "Token mismatch");
        require(proxied.tokenMessengerWithFees() == params.tokenMessengerWithFees, "TokenMessengerWithFees mismatch");
        require(!proxied.paused(), "Proxy unexpectedly paused");

        uint256 tokenMessengerAllowance = IERC20(params.token).allowance(expectedProxy, params.tokenMessenger);
        require(tokenMessengerAllowance == type(uint256).max, "TokenMessenger allowance mismatch");

        if (params.tokenMessengerWithFees != address(0)) {
            uint256 feeServiceAllowance = IERC20(params.token).allowance(expectedProxy, params.tokenMessengerWithFees);
            require(feeServiceAllowance == type(uint256).max, "Fee service allowance mismatch");
        }

        bytes32 implementationWord = vm.load(expectedProxy, IMPLEMENTATION_SLOT);
        address actualImplementation = address(uint160(uint256(implementationWord)));
        require(actualImplementation == expectedImplementation, "EIP-1967 implementation slot mismatch");

        console2.log("Verified implementation:", expectedImplementation);
        console2.log("Verified proxy:", expectedProxy);
        console2.log("Verified implementation slot:", actualImplementation);
    }

    function _loadInitParams() internal view returns (CctpExtensionV2.InitParams memory params) {
        params = CctpExtensionV2.InitParams({
            owner: vm.envAddress("OWNER"),
            pauser: vm.envAddress("PAUSER"),
            rescuer: vm.envAddress("RESCUER"),
            tokenMessenger: vm.envAddress("TOKEN_MESSENGER"),
            token: vm.envAddress("TOKEN"),
            tokenMessengerWithFees: vm.envOr("TOKEN_MESSENGER_WITH_FEES", address(0))
        });
    }

    function _saltFromEnv(string memory key) internal view returns (bytes32) {
        return keccak256(bytes(vm.envString(key)));
    }
}
