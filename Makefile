.PHONY: test test_v3 test_v3_check test_invariant test_fork validate_pools

# include .env file and export its env vars
# (-include to ignore error if it does not exist)
-include .env

# deps
update:; forge update

# Build & test
# change ETH_RPC_URL to another one (e.g., FTM_RPC_URL) for different chains
SEPOLIA_RPC_URL := ${SEPOLIA_RPC_URL}

# For deployments. Add all args without a comma
# ex: 0x316..FB5 "Name" 10
constructor-args := 

build  :; forge build --via-ir --skip test --sizes
sizes  :; forge build --via-ir --sizes
# Pool config (bulla_registry_export/pools.json) against its schema; part of `make test` so CI checks it
validate_pools :; yarn --silent validate:pools
test   : validate_pools
	forge test -vv --via-ir --no-match-path "**/Invariant.t.sol" --no-match-contract "Fork" --optimizer-runs 10 $(ARGS)
# The carried suite (test/foundry/*.t.sol) against a V3 pool in the V2-equivalence configuration
# (test/foundry/helpers/V3Fixture.sol), selected by the `v3` profile. The files skipped here call the
# V2.2 pool directly and do not compile against V3; test/foundry/V3_ALLOWLIST.md lists them.
V3_SKIP := TestQueueRoundingUnderflow TestRedemptionQueueOversizedRequest TestQueueIndexBug TestEmptyRedemptionGas \
	TestRedemptionQueueStealing TestAutomaticRedemptionQueueProcessing TestRedemptionQueueLimit \
	TestRedemptionQueueInsufficientFunds TestRedemptionQueueIntegration
V3_TEST := forge test --via-ir --profile v3 --match-path "test/foundry/*.t.sol" --no-match-path "test/foundry/*/*" --optimizer-runs 10 --skip $(V3_SKIP) test/foundry/v3 test/foundry/predeploy test/foundry/fork test/foundry/FundManager test/foundry/utils
test_v3 :; $(V3_TEST) -vv $(ARGS)
# Green when every test failing under V3 is in test/foundry/V3_ALLOWLIST.md and every entry there still fails
test_v3_check :; $(V3_TEST) --json | node_modules/.bin/ts-node test/foundry/tools/check-v3-allowlist.ts
test_fork :; forge test -vv --via-ir --match-path "**/fork/**" --fork-url $(ETH_RPC_URL) --optimizer-runs 10 $(ARGS)
test_invariant :; forge test -vvv --via-ir --match-path "**/Invariant.t.sol" --optimizer-runs 10 $(ARGS)
test-s   :; forge test --match-test "testFuzz_OfferLoanNeverFailsNorGeneratesKickback" -vv --via-ir
trace   :; forge test -vvvv --via-ir
coverage   :; forge coverage -vv --ir-minimum --report lcov