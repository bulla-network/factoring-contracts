.PHONY: test test_v3 test_v3_check test_invariant test_eqv check_v2_reference test_fork validate_pools halmos lemmas
.PHONY: lemmas_model lemmas_model_check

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
test   : validate_pools lemmas_model_check
	forge test -vv --via-ir --no-match-path "**/Invariant.t.sol" --no-match-contract "Fork" --optimizer-runs 10 $(ARGS)
# The carried suite (test/foundry/*.t.sol) against a V3 pool in the V2-equivalence configuration
# (test/foundry/helpers/V3Fixture.sol), selected by the `v3` profile. Tests of the V2.2 pool's own contracts
# (test/foundry/v2) call it directly and are not built here. A test of something V3 does not do is marked
# `v2Only(reason)` in the test and skipped; test/foundry/helpers/PoolFixture.sol states every intended difference.
V3_TEST := forge test --via-ir --profile v3 --match-path "test/foundry/*.t.sol" --no-match-path "test/foundry/*/*" --optimizer-runs 10 --skip test/foundry/v2 test/foundry/v3 test/foundry/predeploy test/foundry/fork test/foundry/FundManager test/foundry/utils
test_v3 :; $(V3_TEST) -vv $(ARGS)
# Green when no test fails on V3 and every `v2Only` test fails on V3 when it is run there
test_v3_check :; node_modules/.bin/ts-node test/foundry/tools/check-v3-suite.ts $(V3_TEST)
test_fork :; forge test -vv --via-ir --match-path "**/fork/**" --fork-url $(ETH_RPC_URL) --optimizer-runs 10 $(ARGS)
# The V2.2 / V3 dual run (test/foundry/v3/equivalence, DEV-3251), stateful part, deeper than in `make test`:
# the `eqv` profile (foundry.toml) runs 64 runs x depth 200 of DualRunHandler, every call followed by the EQV
# assertions on both pools; then the coverage summary (12 seeds x 150 steps).
test_eqv :; forge test -vv --via-ir --profile eqv --match-path "test/foundry/v3/equivalence/DualRunFuzz.t.sol" --optimizer-runs 10 $(ARGS)
# The frozen V2.2 reference copy (test/reference/v2_2) against the hashes in test/foundry/tools/v2-reference.manifest.json
check_v2_reference :; node_modules/.bin/ts-node test/foundry/tools/check-v2-reference.ts
# Halmos symbolic proofs of test/halmos/ on --via-ir bytecode (foundry profile `halmos`)
halmos : export FOUNDRY_PROFILE = halmos
halmos :; halmos --forge-build-out artifacts/halmos --loop 8 $(ARGS)
# Arithmetic lemmas of test/lemmas/, proved by z3 over the integers (the properties that rest on a division)
lemmas :; node_modules/.bin/ts-node test/lemmas/check.ts $(ARGS)
# The integer model the lemmas are proved on (test/lemmas/model.generated.smt2) and the test of that model
# (test/foundry/v3/math/WaterfallMathModel.generated.t.sol), both generated from contracts/libraries/WaterfallMath.sol,
# and the lemmas generated from the properties of test/foundry/v3/math/WaterfallMathProperties.t.sol
# (test/lemmas/properties.generated.smt2). Run lemmas_model after a change of the library or of the properties;
# lemmas_model_check is part of `make test`, so CI fails on a stale file.
lemmas_model :; node_modules/.bin/ts-node test/lemmas/generate-model.ts
lemmas_model_check :; node_modules/.bin/ts-node test/lemmas/generate-model.ts --check
test_invariant :; forge test -vvv --via-ir --match-path "**/Invariant.t.sol" --optimizer-runs 10 $(ARGS)
test-s   :; forge test --match-test "testFuzz_OfferLoanNeverFailsNorGeneratesKickback" -vv --via-ir
trace   :; forge test -vvvv --via-ir
coverage   :; forge coverage -vv --ir-minimum --report lcov