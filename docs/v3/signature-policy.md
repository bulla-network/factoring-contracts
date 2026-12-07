# Signature policy: `SignatureChecker` and ERC-1271

Plan section 11.3: smart wallets, Safes and session keys must be able to do everything an EOA can. This document fixes how V3 contracts verify signatures and how they authorize callers, so that no path works only for EOAs.

## Rules

1. **One verification path.** Every signature a V3 contract verifies goes through OpenZeppelin `SignatureChecker.isValidSignatureNow(signer, hash, signature)` (invariant ACL-17). No contract calls `ECDSA.recover` or `ecrecover` directly.
2. **The signer is named, never recovered.** Every signed message carries the address it claims to be from, and the contract checks the signature against that address. A function that learns the signer by recovering it cannot serve a contract account.
3. **Signatures are `bytes`.** A contract account's signature is not 65 bytes. Every signature-taking function has a `bytes` form. Where a standard fixes a `(v, r, s)` form, that form is kept for compatibility and forwards to the same path.
4. **No test on what the caller is.** No V3 contract reads `tx.origin`, and none treats "has code" or "has no code" as a reason to allow or refuse a call (invariant ACL-18). Authorization is `msg.sender` against a role, an owner, an operator approval or an allowance.
5. **EIP-712, bound to the clone.** Typed data uses a domain with `name`, `version`, `chainId` and `verifyingContract = address(this)`. V3 modules are EIP-1167 clones: a domain separator cached in an implementation immutable would carry the implementation's address and would be shared by every pool, so the separator is built from `address(this)` and `block.chainid` when used (or cached in the clone's storage with a chain-id check).
6. **Replay protection is on-chain state.** Every signed message has a nonce consumed on use and a deadline. An expired or reused message reverts (`DeadlineExpired`, `InvalidSignature`).
7. **A contract signature is checked now.** An ERC-1271 answer can change between blocks, so a signature is verified at the moment it is used and never stored as "verified".

## Where V3.0 verifies a signature

| Place | Message | Signer |
| -- | -- | -- |
| `ITrancheVault.permit(owner, spender, value, deadline, v, r, s)` | EIP-2612 `Permit` | `owner` |
| `ITrancheVault.permit(owner, spender, value, deadline, bytes signature)` | The same `Permit` struct and nonce | `owner` |

That is the whole list for V3.0. Both overloads build the same digest and call the same internal function, which uses `SignatureChecker` with `owner` as the signer. They differ from OpenZeppelin `ERC20Permit`, which recovers the signer with ECDSA and so rejects every contract account; `TrancheVault` does not inherit it. Errors are `DeadlineExpired(deadline, nowTs)` and `InvalidSignature(owner)`.

`eip712Domain()` (ERC-5267) is exposed so a wallet can build the domain without knowing the vault's name and version in advance.

## Where V3.0 deliberately does not use a signature

| Flow | How it is authorized | Why |
| -- | -- | -- |
| Request, cancel, claim, claim rewards for someone else | `setOperator` on the vault, with receivers limited to the principal and its payout sinks | A standing on-chain approval works identically for an EOA, a Safe and a session key, and can be revoked |
| Deposit in one transaction from an EOA | `depositWithPermit` calls the asset's own `permit` | The signature is verified by the asset, not by a V3 contract. Its failure is ignored when the allowance is already sufficient, so a front-run permit cannot block the deposit. Assets whose `permit` is ECDSA-only do not serve contract accounts; those accounts batch `approve` and `deposit` instead |
| Offering agreement acceptance | `AgreementSignatureRepo.recordSignature`, called by its signature approver | See below |
| Marketplace orders | Posted on-chain (plan section 8.3) | No off-chain order signatures, so Safe investors need no ERC-1271 signing |
| Retry safety of `requestRedeem` | A client idempotency key (PROVISIONAL(G24)) | No signed request exists in V3.0 |

## The offering agreement

The plan lists `ComplianceDepositPermissions` among the EIP-712 verification paths. Today it is not one: `AgreementSignatureRepo` stores a boolean per (pool, document version, participant), written by a trusted approver after the signature has been collected and checked off-chain. No contract in this repository verifies an agreement signature.

That stays as it is in V3.0: the compliance contracts are unchanged periphery. Two consequences:

- The off-chain service that checks agreement signatures must itself verify contract accounts with ERC-1271 (an `eth_call` to `isValidSignature`), or Safe investors cannot be onboarded. That is a backend requirement, outside this repository.
- If agreement signatures are ever verified on-chain, the function takes the participant's address and a `bytes` signature and follows the rules above.

The agreement is recorded per pool address, and in V3 the address the permissions contract sees is the TrancheVault (plan gap G9). An agent keeps operating until the document version changes; it then gets `ComplianceRejected(account, reasonCode, requiredDocVersion)` and hands back to a human.

## V3.1

`TapCreditModule` verifies underwriter-signed credit offers. It follows the same rules: the offer names the underwriter, the module checks it with `SignatureChecker` against its `underwriter`, the offer carries a nonce and an expiry (invariants V31-1 to V31-3). An underwriter that is a Safe signs with ERC-1271.

## Known limits

- **EIP-7702 accounts.** `SignatureChecker` (OpenZeppelin 5.3) chooses ECDSA when the signer has no code and ERC-1271 when it has. An EOA that has delegated to a contract under EIP-7702 has code, so its signatures are validated through the delegate's `isValidSignature`. A delegate without ERC-1271 support cannot sign permits; it can still call `approve`.
- **Counterfactual accounts.** A smart account that is not yet deployed cannot pass ERC-1271. ERC-6492 wrapped signatures are not supported; the account deploys first.
- **Revocation.** A Safe can change owners after signing. Because of rule 7 a permit that was valid when signed can be invalid when submitted, which is the correct outcome.
