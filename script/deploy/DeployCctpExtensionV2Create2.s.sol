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

import {console2} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {CctpExtensionV2} from "../../src/CctpExtensionV2.sol";
import {BroadcastUtils} from "../common/BroadcastUtils.sol";
import {ICreate2Factory} from "../interfaces/ICreate2Factory.sol";

/// @title DeployCctpExtensionV2Create2Script
/// @notice Deterministically deploys the implementation + proxy using the
///         standard ERC1967Proxy constructor initialization pattern.
contract DeployCctpExtensionV2Create2Script is BroadcastUtils {
    function run() external returns (address implementation, address proxy) {
        address factory = vm.envAddress("CREATE2_FACTORY_CONTRACT_ADDRESS");
        bytes32 implementationSalt = _saltFromEnv("IMPLEMENTATION_SALT_TEXT");
        bytes32 proxySalt = _saltFromEnv("PROXY_SALT_TEXT");
        CctpExtensionV2.InitParams memory params = _loadInitParams();

        bytes memory implementationBytecode = type(CctpExtensionV2).creationCode;
        address predictedImplementation =
            ICreate2Factory(factory).computeAddress(implementationSalt, keccak256(implementationBytecode));

        bytes memory initData = abi.encodeCall(CctpExtensionV2.initialize, (params));
        bytes memory proxyBytecode =
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(predictedImplementation, initData));
        address predictedProxy = ICreate2Factory(factory).computeAddress(proxySalt, keccak256(proxyBytecode));

        console2.log("Predicted CctpExtensionV2 implementation:", predictedImplementation);
        console2.log("Predicted CctpExtensionV2 proxy:", predictedProxy);
        console2.logBytes32(implementationSalt);
        console2.logBytes32(proxySalt);

        _startBroadcastFromEnv();
        implementation = ICreate2Factory(factory).deploy(0, implementationSalt, implementationBytecode);
        require(implementation == predictedImplementation, "Implementation address mismatch");

        proxy = ICreate2Factory(factory).deploy(0, proxySalt, proxyBytecode);
        vm.stopBroadcast();

        require(proxy == predictedProxy, "Proxy address mismatch");

        CctpExtensionV2 proxied = CctpExtensionV2(proxy);
        require(proxied.owner() == params.owner, "Owner mismatch after init");
        require(proxied.pauser() == params.pauser, "Pauser mismatch after init");
        require(proxied.rescuer() == params.rescuer, "Rescuer mismatch after init");
        require(proxied.tokenMessenger() == params.tokenMessenger, "TokenMessenger mismatch after init");
        require(proxied.token() == params.token, "Token mismatch after init");
        require(
            proxied.tokenMessengerWithFees() == params.tokenMessengerWithFees,
            "TokenMessengerWithFees mismatch after init"
        );

        console2.log("CctpExtensionV2 implementation deployed at:", implementation);
        console2.log("CctpExtensionV2 proxy deployed at:", proxy);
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
