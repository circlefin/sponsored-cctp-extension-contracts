.PHONY: build test lint coverage snapshot deploy-local-extension verify-local-extension fork-arbitrum-sepolia deploy-arbitrum-sepolia-fork verify-arbitrum-sepolia-fork deploy-arbitrum-sepolia-live deploy-arbitrum-sepolia-live-dry-run verify-arbitrum-sepolia-live gas-current

RPC_URL ?= http://127.0.0.1:8545
FOUNDRY_BIN ?= $(HOME)/.foundry/bin
ARBITRUM_SEPOLIA_FORK_URL ?= https://sepolia-rollup.arbitrum.io/rpc

build:
	forge build

test:
	forge test -vvv

lint:
	yarn run lint

coverage:
	forge coverage

snapshot:
	forge snapshot $(SNAPSHOT_ARGS)

deploy-local-extension:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/DeployCctpExtensionV2Create2.s.sol:DeployCctpExtensionV2Create2Script --rpc-url $(RPC_URL) --broadcast -vvv

verify-local-extension:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/VerifyCctpExtensionV2.s.sol:VerifyCctpExtensionV2Script --rpc-url $(RPC_URL) -vvv

fork-arbitrum-sepolia:
	PATH="$(FOUNDRY_BIN):$(PATH)" anvil --fork-url "$(ARBITRUM_SEPOLIA_FORK_URL)" --auto-impersonate --gas-limit 30000000

deploy-arbitrum-sepolia-fork:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/DeployCctpExtensionV2Create2.s.sol:DeployCctpExtensionV2Create2Script --rpc-url $(RPC_URL) --broadcast --sender $(DEPLOYER_ADDRESS) --unlocked -vvv

verify-arbitrum-sepolia-fork:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/VerifyCctpExtensionV2.s.sol:VerifyCctpExtensionV2Script --rpc-url $(RPC_URL) -vvv

# ========================= Live Arbitrum Sepolia =========================
# These targets use DEPLOYER_PRIVATE_KEY (not --unlocked impersonation).
# Source .env.arbitrum-sepolia-live before running.

deploy-arbitrum-sepolia-live:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/DeployCctpExtensionV2Create2.s.sol:DeployCctpExtensionV2Create2Script --rpc-url $(RPC_URL) --broadcast -vvv

deploy-arbitrum-sepolia-live-dry-run:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/DeployCctpExtensionV2Create2.s.sol:DeployCctpExtensionV2Create2Script --rpc-url $(RPC_URL) -vvv

verify-arbitrum-sepolia-live:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge script script/deploy/VerifyCctpExtensionV2.s.sol:VerifyCctpExtensionV2Script --rpc-url $(RPC_URL) -vvv

gas-current:
	PATH="$(FOUNDRY_BIN):$(PATH)" forge snapshot
