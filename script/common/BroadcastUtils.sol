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

import {Script} from "forge-std/Script.sol";

/// @title BroadcastUtils
/// @notice Shared helpers for Foundry deploy scripts that need to support
///         either a local private key or an unlocked/impersonated sender on a
///         forked chain.
abstract contract BroadcastUtils is Script {
    function _startBroadcastFromEnv() internal returns (address broadcaster) {
        uint256 deployerPrivateKey = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));
        if (deployerPrivateKey != 0) {
            broadcaster = vm.addr(deployerPrivateKey);
            vm.startBroadcast(deployerPrivateKey);
            return broadcaster;
        }

        broadcaster = vm.envAddress("DEPLOYER_ADDRESS");
        vm.startBroadcast(broadcaster);
    }
}
